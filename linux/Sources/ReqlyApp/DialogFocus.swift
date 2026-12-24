import CGtk
import GtkBinding

// The keyboard's focus in the dialogs over the window. Two things leave it on nothing while a
// dialog shows, so Escape doesn't close the dialog, Tab has to bring the focus in first, and F10
// opens the main menu over it, where Enter makes GTK log a critical:
//
// - libadwaita 1.7 and later never focus a dialog that opens again once it has been closed with
//   adw_dialog_close, as Set Up's Cancel and Done close it, and as the window's close closes the
//   dialog that's open. Settings and Set Up HTTPS… are kept, and open again.
// - GTK gives the focus to nothing when the widget that has it turns insensitive, as Continue and
//   Remove Certificate… do while Reqly works.
//
// And screen readers can hear nothing of a dialog as it opens: the widget it focuses, such as an
// alert's default button or Export…, takes the focus before GTK has realized it, a frame or so
// before it shows on a first opening, and GTK tells screen readers of a focus only on a realized
// widget, so Orca heard nothing until Tab.

/// Presents a dialog the window keeps, over `window`, and gives it the keyboard's focus once it
/// shows, if libadwaita didn't: in the second frame, as libadwaita does, to its first widget that
/// takes the focus, as on its first opening. Screen readers hear where the focus is, as with
/// ``presentHeard(_:over:)``.
@MainActor
func presentKept(_ dialog: Widget, over window: Widget) {
    // The widget the last opening focused may have gone with its page, or may not take the focus
    // now, as Continue doesn't until the places are read.
    if gtk_widget_get_mapped(dialog) == 0 {
        adw_dialog_set_focus(cast(dialog), nil)
    }
    present(dialog, over: window, focusing: true)
}

/// Presents `dialog`, such as an alert, over `window`, and tells screen readers where the
/// keyboard's focus is in it once that shows, if it took the focus before GTK realized it.
@MainActor
func presentHeard(_ dialog: Widget, over window: Widget) {
    present(dialog, over: window, focusing: false)
}

/// Presents `dialog` over `window`, and, while it opens, for a second at most, tells screen readers
/// of each widget in it that took the keyboard's focus before GTK realized it, once it shows; and,
/// if `focusing`, gives the dialog the focus in the second frame if nothing in it that shows has
/// it.
@MainActor
private func present(_ dialog: Widget, over window: Widget, focusing: Bool) {
    guard let root = gtk_widget_get_root(window) else {
        adw_dialog_present(cast(dialog), window)
        return
    }
    // This opening. One before it that's still watching, as the dialog closed at once, stops,
    // rather than tell of the focus too.
    let opening = UInt(bitPattern: g_object_get_data(cast(dialog), openingKey)) &+ 1
    g_object_set_data(cast(dialog), openingKey, UnsafeMutableRawPointer(bitPattern: opening))
    // The widget with the focus, while it's in the dialog and took it before GTK realized it, so
    // screen readers weren't told. GTK tells them as the focus moves, so this follows each move.
    var unheard: Widget?
    let watch = connect(raw(root), "notify::focus-widget", whileAlive: raw(dialog)) {
        if let focus = gtk_root_get_focus(root), isInside(focus, dialog), gtk_widget_get_realized(focus) == 0 {
            unheard = focus
        } else {
            unheard = nil
        }
    }
    adw_dialog_present(cast(dialog), window)
    // Added after libadwaita's own as the dialog showed, so it runs after it in each frame.
    var frames = 0
    tick(dialog) {
        frames += 1
        let isThisOpening = UInt(bitPattern: g_object_get_data(cast(dialog), openingKey)) == opening
        if isThisOpening, frames <= 60, frames < 2 || isVisibleDialog(dialog) {
            if focusing, frames == 2, !hasFocus(inside: dialog) {
                gtk_widget_grab_focus(dialog)
            }
            // A widget that shows has been realized.
            if let focus = unheard, gtk_root_get_focus(root) == focus, gtk_widget_get_mapped(focus) != 0 {
                unheard = nil
                tellFocus(focus, in: dialog)
            }
            // Done once libadwaita has given the dialog the focus, in the dialog's second frame,
            // which may be a frame or two after this one's, and screen readers have heard where.
            if frames < 4 || unheard != nil || !hasFocus(inside: dialog) {
                return true
            }
        }
        g_signal_handler_disconnect(raw(root), watch)
        return false
    }
}

private let openingKey = "reqly-dialog-opening"

/// Tells screen readers that `widget`, in `dialog`, has the keyboard's focus, which it took before
/// GTK realized it. Orca says nothing again of a widget it has as the focus already.
@MainActor
private func tellFocus(_ widget: Widget, in dialog: Widget) {
    typealias Update = @convention(c) (UnsafeMutableRawPointer?, UInt32) -> Void
    if gtk_get_minor_version() >= 18,
        let update = Newer.lookup("gtk_accessible_update_platform_state", as: Update.self)
    {
        update(raw(widget), UInt32(GTK_ACCESSIBLE_PLATFORM_STATE_FOCUSED.rawValue))
    } else if !LibraryVersion.adwaita(atLeast: 6), let root = gtk_widget_get_root(widget) {
        // GTK 4.14 has no call for it, so the focus goes to nothing and back, which libadwaita 1.5
        // keeps as the dialog's own focus without moving it. A field keeps what's selected in it,
        // which taking the focus again would choose afresh.
        let isField = g_type_check_instance_is_a(cast(widget), gtk_editable_get_type()) != 0
        var start: Int32 = 0
        var end: Int32 = 0
        if isField {
            gtk_editable_get_selection_bounds(cast(widget), &start, &end)
        }
        gtk_root_set_focus(root, nil)
        if gtk_widget_grab_focus(widget) == 0 {
            gtk_widget_grab_focus(dialog)
        } else if isField {
            gtk_editable_select_region(cast(widget), start, end)
        }
    }
}

/// Names an alert by its heading and describes it by its body, for screen readers, as
/// libadwaita 1.6 and later do: libadwaita 1.5's say only "dialog".
@MainActor
func nameAlert(_ alert: Widget) {
    guard !LibraryVersion.adwaita(atLeast: 6) else { return }
    setAccessibleLabel(alert, string(adw_alert_dialog_get_heading(cast(alert))) ?? "")
    setAccessibleDescription(alert, string(adw_alert_dialog_get_body(cast(alert))) ?? "")
}

/// Gives `widget` the keyboard's focus, while `dialog` is the dialog that shows and the focus is
/// in it or on nothing, as when the button that had it turned insensitive. Not while `dialog`
/// closes, or has a dialog over it, which has the focus.
@MainActor
func refocus(_ widget: Widget, in dialog: Widget) {
    guard isVisibleDialog(dialog) else { return }
    if let focus = shownFocus(of: dialog), !isInside(focus, dialog) {
        return
    }
    gtk_widget_grab_focus(widget)
}

/// The dialog that shows over `window`, on top of any others, unless one is closing: an
/// AdwApplicationWindow's, or an AdwWindow's, such as the script editor's, which Keyboard
/// Shortcuts can show over. Another window has none.
@MainActor
func visibleDialog(over window: Widget) -> Widget? {
    if g_type_check_instance_is_a(cast(window), adw_application_window_get_type()) != 0 {
        return adw_application_window_get_visible_dialog(cast(window)).map { cast($0) as Widget }
    }
    if g_type_check_instance_is_a(cast(window), adw_window_get_type()) != 0 {
        return adw_window_get_visible_dialog(cast(window)).map { cast($0) as Widget }
    }
    return nil
}

/// Whether `dialog` is the one that shows over its window: presented, on top, and not closing.
@MainActor
private func isVisibleDialog(_ dialog: Widget) -> Bool {
    guard let root = gtk_widget_get_root(dialog) else { return false }
    return visibleDialog(over: cast(root)) == dialog
}

/// Whether the keyboard's focus is on a widget that shows in `dialog`.
@MainActor
func hasFocus(inside dialog: Widget) -> Bool {
    shownFocus(of: dialog).map { isInside($0, dialog) } ?? false
}

/// The widget with the keyboard's focus in `dialog`'s window, unless it doesn't show: libadwaita
/// gives the focus back to the widget that had it before a dialog went over, even once it's
/// hidden, as Settings' Set Up HTTPS… is once Set Up HTTPS… has set it up.
@MainActor
private func shownFocus(of dialog: Widget) -> Widget? {
    guard let root = gtk_widget_get_root(dialog), let focus = gtk_root_get_focus(root),
        gtk_widget_get_mapped(focus) != 0
    else { return nil }
    return focus
}

@MainActor
private func isInside(_ widget: Widget, _ dialog: Widget) -> Bool {
    widget == dialog || gtk_widget_is_ancestor(widget, dialog) != 0
}

/// Whether the keyboard's focus is in a one-line field in `widget`, a dialog or a window, such as
/// an entry row's or a spin row's, where Enter can't make a new line, as it does in a text view
/// or a script's code.
@MainActor
func isInAField(_ widget: Widget) -> Bool {
    guard let focus = shownFocus(of: widget), isInside(focus, widget) else { return false }
    return g_type_check_instance_is_a(cast(focus), gtk_text_get_type()) != 0
}
