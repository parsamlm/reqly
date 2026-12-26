import CGtk
import GtkBinding

/// Keeps the keyboard's focus on the widget in a breakpoint bin that had it as the bin's
/// breakpoint changed, as libadwaita 1.9 means to, on 1.5, 1.7 and 1.9 alike.
///
/// Laid out again, as its window narrows or widens, a breakpoint bin hides what it holds for the
/// frame in which its breakpoint changes. As that frame ends, GTK moves the focus out of what the
/// bin hides, asking the bin for it, then the widgets around it, and the window's first widget,
/// and libadwaita gives it to the bin's first widget that takes it as the bin shows again in the
/// next frame. 1.9 means to give it back to the widget that had it, but never notes which one
/// that was, and would forget it once something asks the bin for the focus, as GTK does. Another
/// bin GTK asked on the way, whose breakpoint changed in the same frame, as a composer's request
/// and response do, gives it to one of its own, and the last bin to show again has it.
///
/// So the widget that had the focus has it again in that next frame, once every bin shows what it
/// holds and the window is laid out, if it shows then, and if you haven't pressed a key or clicked
/// meanwhile. If the bin still hides what it holds in that frame, the wait ends half a second
/// later. The widget is held weakly till then, and has the focus as the window gives it, without
/// selecting the text of a field or a label, as grabbing it would; or, if it doesn't show then,
/// the one a keeper may give in its place, such as the tab that shows for one that hid. A widget
/// whose focus controller hears it leave meanwhile can ask ``keeps(in:)`` whether it comes back,
/// and wait for ``onEnd``.
///
/// GTK takes the window's default widget away too, as the frame ends, when it's in what the bin
/// hides, and never gives it back, so Enter in a field that activates it would do nothing: the
/// window has it again in the next frame, unless it has another by then.
@MainActor
final class BreakpointFocus {
    /// Runs as a wait for the bin to show what it holds again ends, whether the focus went back or
    /// not.
    var onEnd: (() -> Void)?
    private let bin: Widget
    private let keeps: (Widget) -> Bool
    /// The widget that has the focus in place of the kept one, when that one doesn't show once the
    /// bin shows what it holds again.
    private let instead: ((Widget) -> Widget?)?
    /// The widget that has the focus again once the bin shows what it holds.
    private var kept: WeakWidget?
    /// How many times the bin's breakpoint changed, so a wait ends once it changes again.
    private var changes = 0
    /// Counts your key presses and clicks in the window while a wait is on, and how many came.
    private var counter: OpaquePointer?
    private var inputs = 0

    /// Watches `bin`, an AdwBreakpointBin, keeping a focus in it for which `keeps` is true, and
    /// giving it, when the widget that had it doesn't show once the bin shows what it holds again,
    /// to the one `instead` gives for that widget, if any.
    init(
        _ bin: Widget, keeps: @escaping (Widget) -> Bool = { _ in true }, instead: ((Widget) -> Widget?)? = nil
    ) {
        self.bin = bin
        self.keeps = keeps
        self.instead = instead
        connect(bin, "notify::current-breakpoint") { [weak self] in self?.changed() }
    }

    /// Watches the breakpoint bin `window`, an AdwApplicationWindow or an AdwWindow, holds its
    /// content in, whose breakpoints are the window's, keeping a focus in it for which `keeps` is
    /// true, as ``init(_:keeps:instead:)`` does; or none, for a window without one.
    convenience init?(
        window: Widget, keeps: @escaping (Widget) -> Bool = { _ in true }, instead: ((Widget) -> Widget?)? = nil
    ) {
        guard let bin = Self.bin(of: window) else { return nil }
        self.init(bin, keeps: keeps, instead: instead)
    }

    /// A wait's counter of key presses and clicks goes too, as the window may have gone during the
    /// wait, which took it away without ending the wait.
    isolated deinit {
        stopWaiting()
    }

    /// The breakpoint bin libadwaita holds `window`'s content in, on 1.5, 1.7 and 1.9 alike.
    static func bin(of window: Widget) -> Widget? {
        var content: Widget?
        if g_type_check_instance_is_a(cast(window), adw_application_window_get_type()) != 0 {
            content = adw_application_window_get_content(cast(window))
        } else if g_type_check_instance_is_a(cast(window), adw_window_get_type()) != 0 {
            content = adw_window_get_content(cast(window))
        }
        guard let content, let bin = gtk_widget_get_parent(content),
            g_type_check_instance_is_a(cast(bin), adw_breakpoint_bin_get_type()) != 0
        else { return nil }
        return bin
    }

    /// Whether the focus goes back to a widget in `ancestor` once the bin shows what it holds.
    func keeps(in ancestor: Widget) -> Bool {
        var isIn = false
        kept?.with { isIn = $0 == ancestor || gtk_widget_is_ancestor($0, ancestor) != 0 }
        return isIn
    }

    /// The bin's breakpoint changed. If it was laid out before, it now hides what it holds for this
    /// frame, and the widget in it with the focus has it again in the next: or, as the breakpoint
    /// changes again before then, the one that had it first, unless you've since moved it.
    private func changed() {
        changes += 1
        keepDefault()
        var earlier: Widget?
        if inputs == 0 {
            kept?.with { earlier = $0 }
        }
        let wasWaiting = kept != nil
        stopWaiting()
        guard let root = gtk_widget_get_root(bin), let focus = earlier ?? gtk_root_get_focus(root),
            focus == bin || gtk_widget_is_ancestor(focus, bin) != 0, keeps(focus), gtk_widget_get_mapped(bin) != 0,
            let held = adw_breakpoint_bin_get_child(cast(bin)), gtk_widget_get_child_visible(held) == 0
        else {
            if wasWaiting {
                onEnd?()
            }
            return
        }
        kept = WeakWidget(focus)
        countInputs(in: cast(root))
        let change = changes
        // From the next frame, however late it comes.
        var until: Int?
        // Added before the bin's own as it changed, so it runs after it, in the next frame.
        tick(bin) { [weak self] in
            guard let self, changes == change else { return false }
            guard let held = adw_breakpoint_bin_get_child(cast(bin)) else {
                end()
                return false
            }
            guard gtk_widget_get_child_visible(held) != 0 else {
                let now = monotonicMicroseconds()
                let deadline = until ?? now + 500_000
                until = deadline
                if now < deadline {
                    return true
                }
                end()
                return false
            }
            focusOnceLaidOut(change)
            return false
        }
    }

    /// Gives the kept widget the focus once the window is laid out in this frame, after every bin
    /// that shows again has given it to one of its own widgets.
    private func focusOnceLaidOut(_ change: Int) {
        guard let clock = gtk_widget_get_frame_clock(bin) else {
            end()
            return
        }
        g_object_ref(raw(clock))
        let handler = LayoutHandler()
        handler.id = connect(clock, "layout") { [weak self] in
            g_signal_handler_disconnect(raw(clock), handler.id)
            defer { g_object_unref(raw(clock)) }
            guard let self, changes == change else { return }
            if inputs == 0, let root = gtk_widget_get_root(bin) {
                kept?.with { kept in
                    let widget = gtk_widget_get_mapped(kept) != 0 ? kept : instead?(kept)
                    if let widget, gtk_root_get_focus(root) != widget, gtk_widget_get_mapped(widget) != 0 {
                        gtk_root_set_focus(root, widget)
                    }
                }
            }
            end()
        }
        gdk_frame_clock_request_phase(clock, GDK_FRAME_CLOCK_PHASE_LAYOUT)
    }

    /// As the bin hides what it holds, the window's default widget, if it's in the bin, is the
    /// window's again in the next frame, after GTK has taken it away as this one ended, unless the
    /// window has another by then or the widget has left it.
    private func keepDefault() {
        guard gtk_widget_get_mapped(bin) != 0, let held = adw_breakpoint_bin_get_child(cast(bin)),
            gtk_widget_get_child_visible(held) == 0, let root = gtk_widget_get_root(bin),
            g_type_check_instance_is_a(cast(root), gtk_window_get_type()) != 0,
            let widget = gtk_window_get_default_widget(cast(root)), gtk_widget_is_ancestor(widget, bin) != 0
        else { return }
        let kept = WeakWidget(widget)
        tick(bin) { [weak self] in
            guard let self, let root = gtk_widget_get_root(bin), gtk_window_get_default_widget(cast(root)) == nil
            else { return false }
            kept.with { widget in
                if gtk_widget_get_root(widget) == root {
                    gtk_window_set_default_widget(cast(root), widget)
                }
            }
            return false
        }
    }

    /// Counts your key presses, but for Shift, Ctrl and the like on their own, and your clicks, in
    /// `root`, before its widgets have them, until the wait ends.
    private func countInputs(in root: Widget) {
        inputs = 0
        let counter: OpaquePointer = cast(gtk_event_controller_legacy_new())
        gtk_event_controller_set_propagation_phase(cast(counter), GTK_PHASE_CAPTURE)
        connect(counter, "event") { [weak self] (arguments: Arguments) in
            guard let self, let event: OpaquePointer = cast(arguments.pointer(1)) else { return }
            let type = gdk_event_get_event_type(event)
            if type == GDK_BUTTON_PRESS || type == GDK_TOUCH_BEGIN
                || (type == GDK_KEY_PRESS && gdk_key_event_is_modifier(event) == 0)
            {
                inputs += 1
            }
        }
        // Held till the wait ends, as the window may go first.
        g_object_ref(raw(counter))
        gtk_widget_add_controller(root, cast(counter))
        self.counter = counter
    }

    private func end() {
        stopWaiting()
        onEnd?()
    }

    private func stopWaiting() {
        kept = nil
        if let counter {
            if let owner = gtk_event_controller_get_widget(cast(counter)) {
                gtk_widget_remove_controller(owner, cast(counter))
            }
            g_object_unref(raw(counter))
            self.counter = nil
        }
    }
}

/// A frame clock's handler's ID, for a handler that disconnects itself.
@MainActor
private final class LayoutHandler {
    var id: UInt = 0
}

/// A widget held weakly, as GObject's weak references hold one: gone once the widget is.
private final class WeakWidget {
    private let reference = UnsafeMutablePointer<GWeakRef>.allocate(capacity: 1)

    init(_ widget: Widget) {
        reference.initialize(to: GWeakRef())
        g_weak_ref_init(reference, raw(widget))
    }

    deinit {
        g_weak_ref_clear(reference)
        reference.deallocate()
    }

    /// Runs `body` with the widget, held meanwhile, unless it has gone.
    func with(_ body: (Widget) -> Void) {
        guard let object = g_weak_ref_get(reference) else { return }
        body(cast(object))
        g_object_unref(object)
    }
}
