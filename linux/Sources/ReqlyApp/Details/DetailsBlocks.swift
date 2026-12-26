import CGtk
import GtkBinding

/// The pieces the details' pages are built from: a section's title over its content, a card of
/// rows, each a name and its value, and the lines and buttons between them.
///
/// Each row is one Tab stop: its value, which you can select and copy, and which screen readers
/// name by the row's name, as GTK has the name's label say it, or by both, before GTK 4.16; or for
/// a secret, its Show button.
@MainActor
enum DetailsBlocks {
    /// The toast ``toast(_:from:button:isUrgent:onButton:)`` added last in each place, an overlay,
    /// or a preferences dialog such as Settings, held: its words, whether it has a button, and
    /// whether it showed at once. Each place keeps its own, as a toast in another window or in
    /// Settings changes nothing of the toasts that wait in this one, until its next toast takes its
    /// place, or the place goes, as its window closes.
    private static var lastToasts: [Widget: LastToast] = [:]
    private typealias LastToast = (words: String, toast: OpaquePointer, hasButton: Bool, showedAtOnce: Bool)

    /// The words of the toast added last, anywhere, and how long it shows, in seconds, or 0 for
    /// until it's used or closed.
    private static var lastAdded: (words: String, timeout: UInt32)?

    /// The words of the toast added last, for the self-check.
    static var lastToastWords: String? { lastAdded?.words }

    /// How long the toast added last shows, in seconds, or 0 for until it's used or closed, for
    /// the self-check.
    static var lastToastTimeout: UInt32? { lastAdded?.timeout }

    /// The place each toast is in, from when it's added until it goes: see ``dismiss(_:)``.
    private static var places: [OpaquePointer: Widget] = [:]

    /// Each place where a toast showed at once moments ago, while libadwaita may still slide the
    /// toasts there, with the toasts to dismiss once it can't: see ``dismiss(_:)``.
    private static var settling: [Widget: Settling] = [:]

    /// How long after a toast that shows at once is added libadwaita may still slide toasts in its
    /// place, in its frame clock's microseconds: the toast it takes the place of slides away for
    /// 300 ms, and may have slid in for up to 500 ms from moments before; with a little to spare.
    private static let slideTime = 550_000

    /// A place where libadwaita may still slide toasts.
    private final class Settling {
        /// The frame time by which every slide there has ended.
        var until: Int
        /// Whether a frame has reached `until`, so every slide ended in it or before.
        var reached = false
        /// The toasts to dismiss once a frame has, each held.
        var toasts: [OpaquePointer] = []

        init(until: Int) {
            self.until = until
        }
    }

    /// A section: its title, how many it holds, and `end`, such as Copy Headers, beside them, over
    /// `content`, each piece under the one before.
    static func section(_ title: String, count: Int? = nil, end: [Widget] = [], content: [Widget]) -> Widget {
        let section = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)!
        let top = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        let heading = label(title)
        gtk_widget_add_css_class(heading, "heading")
        gtk_box_append(cast(top), heading)
        if let count {
            let number = label(Format.count(count))
            gtk_widget_add_css_class(number, "dim-label")
            gtk_widget_add_css_class(number, "numeric")
            gtk_box_append(cast(top), number)
            // Said with the title, as "Headers, 12".
            setAccessibleLabel(heading, "\(title), \(Format.count(count))")
            setAccessibleHidden(number, true)
        }
        let room = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_set_hexpand(room, 1)
        gtk_box_append(cast(top), room)
        for widget in end {
            gtk_widget_set_valign(widget, GTK_ALIGN_CENTER)
            gtk_box_append(cast(top), widget)
        }
        gtk_box_append(cast(section), top)
        for widget in content {
            gtk_box_append(cast(section), widget)
        }
        return section
    }

    /// A card of `rows`, one under the other.
    static func card(_ rows: [Widget]) -> Widget {
        let card = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_widget_add_css_class(card, "card")
        gtk_widget_add_css_class(card, "details-rows")
        for row in rows {
            gtk_box_append(cast(card), row)
        }
        return card
    }

    /// A card of `rows`' names and values.
    static func card(_ rows: [DetailsRow]) -> Widget {
        card(rows.map { row($0.name, value: $0.value, isCode: $0.isCode) })
    }

    /// A row: its name, dim, and its value beside it, which you can select, both wrapping. A value
    /// that `isCode` is in a monospace font, and with `isHeader`, so is its name, as a header's.
    static func row(_ name: String, value: String, isCode: Bool = false, isHeader: Bool = false) -> Widget {
        let shown = label(value)
        gtk_label_set_selectable(cast(shown), 1)
        if isCode {
            gtk_widget_add_css_class(shown, "monospace")
        }
        return row(name, isHeader: isHeader, value: [shown], labelling: shown)
    }

    /// A row of `name`, with `value`'s widgets beside it, the first of which takes the room left,
    /// each on the name's first line. `labelling`, the widget that has the row's Tab stop, takes
    /// the name's words as its own. A grid rather than a box, which gives a long name beside a
    /// one-line value the width of its own one line, out of line with the others, where a grid
    /// wraps it in the 14 characters every name has.
    static func row(_ name: String, isHeader: Bool = false, value: [Widget], labelling: Widget?) -> Widget {
        let row = gtk_grid_new()!
        gtk_grid_set_column_spacing(cast(row), 12)
        gtk_widget_add_css_class(row, "details-row")
        let title = label(name)
        gtk_widget_add_css_class(title, "dim-label")
        gtk_widget_add_css_class(title, "details-name")
        if isHeader {
            gtk_widget_add_css_class(title, "monospace")
        }
        gtk_label_set_width_chars(cast(title), 14)
        gtk_label_set_max_width_chars(cast(title), 14)
        gtk_widget_set_valign(title, GTK_ALIGN_BASELINE_FILL)
        gtk_grid_attach(cast(row), title, 0, 0, 1, 1)
        for (index, widget) in value.enumerated() {
            gtk_widget_set_hexpand(widget, cBool(index == 0))
            gtk_widget_set_valign(widget, GTK_ALIGN_BASELINE_FILL)
            gtk_grid_attach(cast(row), widget, Int32(index + 1), 0, 1, 1)
        }
        if let labelling {
            nameValue(labelling, by: title)
        }
        return row
    }

    /// Has screen readers say `value`, a label that's a Tab stop, after `name`, the label of what
    /// it is, such as "Server" and "BaseHTTP/0.6": named by it. Orca 46, GTK 4.14's, says such a
    /// label's name in place of its words, "Server Server", so before GTK 4.16 its name is both
    /// instead, as the words are set once.
    static func nameValue(_ value: Widget, by name: Widget) {
        guard gtk_get_minor_version() < 16 else {
            setAccessibleRelation(value, GTK_ACCESSIBLE_RELATION_LABELLED_BY, [name])
            return
        }
        let words = { (label: Widget) in string(gtk_label_get_text(cast(label))) ?? "" }
        setAccessibleLabel(value, spokenValue(words(value), named: words(name)))
    }

    /// A value's name as GTK 4.14's screen readers hear it, the name of what it is first:
    /// "Server, BaseHTTP/0.6".
    nonisolated static func spokenValue(_ value: String, named name: String) -> String {
        "\(name), \(value)"
    }

    /// A label for text that wraps, from the leading edge, with no markup.
    static func label(_ text: String) -> Widget {
        let label = gtk_label_new(text)!
        gtk_label_set_xalign(cast(label), 0)
        gtk_label_set_wrap(cast(label), 1)
        gtk_label_set_wrap_mode(cast(label), PANGO_WRAP_WORD_CHAR)
        return label
    }

    /// A dim line, such as "No response yet."
    static func note(_ text: String) -> Widget {
        let note = label(text)
        gtk_widget_add_css_class(note, "dim-label")
        return note
    }

    /// An icon on its own, which screen readers skip, since the words beside it say what it means.
    static func icon(_ name: String) -> Widget {
        let icon = gtk_image_new_from_icon_name(name)!
        gtk_widget_set_valign(icon, GTK_ALIGN_START)
        setAccessibleHidden(icon, true)
        return icon
    }

    /// A flat button with an icon, named `label` for screen readers and its tooltip.
    static func iconButton(_ icon: String, _ label: String, tooltip: String? = nil) -> Widget {
        let button = gtk_button_new_from_icon_name(icon)!
        gtk_widget_add_css_class(button, "flat")
        gtk_widget_set_tooltip_text(button, tooltip ?? label)
        setAccessibleLabel(button, label)
        return button
    }

    /// A flat button with words, such as Show.
    static func textButton(_ label: String) -> Widget {
        let button = gtk_button_new_with_label(label)!
        gtk_widget_add_css_class(button, "flat")
        gtk_widget_set_valign(button, GTK_ALIGN_START)
        return button
    }

    /// A button that copies what `text` gives when you click it, and says so in a toast.
    static func copyButton(_ label: String, _ text: @escaping @MainActor () -> String) -> Widget {
        let button = iconButton("edit-copy-symbolic", label)
        connect(button, "clicked") {
            gdk_clipboard_set_text(gtk_widget_get_clipboard(button), text())
            toast("Copied", from: button)
        }
        return button
    }

    /// Says `words` at the bottom of `widget`'s window, as a toast, such as "Copied": plain text,
    /// not Pango markup, since they may hold a path or a message. Every Reqly window has a toast
    /// overlay around its content, and `widget` is in it, or is it; Settings, an
    /// AdwPreferencesDialog, has its own. libadwaita says a toast to screen readers itself from
    /// 1.7, with its button, as the self-check hears, but 1.5 doesn't, so there they hear it from
    /// here, with the button too, as they do when no toast can show. A toast with the same words
    /// as the one before in its window takes its place, so quick copies show one "Copied", said
    /// once, rather than one after another. With `button`, such as Undo or Show, the toast has a
    /// button that runs `onButton`, and stays while a screen reader runs until it's used or
    /// closed, as Tab may take longer to reach it than libadwaita's 5 s; an urgent one shows at
    /// once, before toasts that wait, as every toast does while a screen reader runs. A toast with
    /// a button that one showing at once takes the place of shows again after it; one without,
    /// which has shown and been heard, goes, rather than come back out of turn, maybe minutes
    /// later, once a toast that stays is closed, whatever toasts other windows showed meanwhile.
    /// Gives the toast, which its overlay holds, or nil when none could show.
    @discardableResult
    static func toast(
        _ words: String, from widget: Widget, button: String? = nil, isUrgent: Bool = false,
        onButton: (@MainActor () -> Void)? = nil
    ) -> OpaquePointer? {
        let isSettings = g_type_check_instance_is_a(cast(widget), adw_preferences_dialog_get_type()) != 0
        let overlay = isSettings ? nil : gtk_widget_get_ancestor(widget, adw_toast_overlay_get_type())
        var shown: OpaquePointer?
        if let place = isSettings ? widget : overlay, let toast = adw_toast_new(words) {
            adw_toast_set_use_markup(toast, 0)
            let screenReaderRuns = ScreenReader.isRunning
            if let button {
                adw_toast_set_button_label(toast, button)
                if let onButton {
                    connect(raw(toast), "button-clicked") { onButton() }
                }
                if screenReaderRuns {
                    adw_toast_set_timeout(toast, 0)
                }
            }
            // One that stays would keep the toasts after it waiting, out of view, and unheard from
            // libadwaita 1.7, which says a toast as it shows: each shows at once, and the one it
            // takes the place of shows again after it.
            let showsAtOnce = isUrgent || screenReaderRuns
            if showsAtOnce {
                adw_toast_set_priority(toast, ADW_TOAST_PRIORITY_HIGH)
            }
            g_object_ref(raw(toast))
            places[toast] = place
            connect(raw(toast), "dismissed") {
                if places[toast] == place {
                    places[toast] = nil
                }
            }
            if isSettings {
                adw_preferences_dialog_add_toast(cast(widget), toast)
            } else {
                adw_toast_overlay_add_toast(cast(overlay), toast)
            }
            if let last = lastToasts[place] {
                // The one before here goes only once this one is in: dismissed first, it would let
                // a toast that waits, such as one that stays while a screen reader runs, show for a
                // moment, and from libadwaita 1.7 be said again. Where this one shows at once, the
                // one before waits behind it now, so it goes at once, as nothing shows as it goes;
                // and one without a button that showed at once, and so was heard, goes too, rather
                // than show again after this one. Either way it's still sliding away, if it showed,
                // and libadwaita lets it go once it has. Gone already, it changes nothing.
                if showsAtOnce, last.words == words || (last.showedAtOnce && !last.hasButton) {
                    adw_toast_dismiss(last.toast)
                } else if last.words == words {
                    dismiss(last.toast)
                }
                g_object_unref(raw(last.toast))
            } else {
                // Once the place goes, so does what it kept; and once it's hidden, nothing slides
                // there, as libadwaita ends every slide as it hides, before this runs.
                connect(place, "destroy") { forget(place) }
                connect(place, "unmap", after: true) { settled(place) }
            }
            if showsAtOnce {
                settle(place)
            }
            lastToasts[place] = (words, toast, button != nil, showsAtOnce)
            lastAdded = (words, adw_toast_get_timeout(toast))
            shown = toast
        }
        if !(isSettings || overlay != nil) {
            announce(widget, words)
        } else if !LibraryVersion.adwaita(atLeast: 7) {
            announce(widget, spokenToast(words, button: button))
        }
        return shown
    }

    /// Lets go of the toast `place` added last, and of those it was to dismiss, as the place goes,
    /// and with it every toast in it.
    private static func forget(_ place: Widget) {
        if let last = lastToasts.removeValue(forKey: place) {
            g_object_unref(raw(last.toast))
        }
        for toast in settling.removeValue(forKey: place)?.toasts ?? [] {
            g_object_unref(raw(toast))
        }
        places = places.filter { $0.value != place }
    }

    /// Whether `toast`, which ``toast(_:from:button:isUrgent:onButton:)`` gave, and which you hold,
    /// is still up: showing, or waiting to, in its place, rather than gone, by itself after its
    /// time, as its button was used or it was closed, or with its place.
    static func isUp(_ toast: OpaquePointer) -> Bool {
        places[toast] != nil
    }

    /// Dismisses `toast`: at once, unless a toast showed at once in its place moments ago, while
    /// libadwaita may still slide the toasts there: then once it can't. libadwaita 1.5 ends Reqly
    /// when a toast comes back while it's still sliding away, as it would if the one that showed in
    /// its place went too soon; and libadwaita 1.5 to 1.9 lose track of a toast's slide in once
    /// that toast is moved aside, sliding still: dismissed before the slide in ends, the toast
    /// goes, and as it ends libadwaita writes to what it freed, which may end Reqly. Gone already,
    /// it changes nothing.
    static func dismiss(_ toast: OpaquePointer) {
        guard let place = places[toast], let state = settling[place] else {
            adw_toast_dismiss(toast)
            return
        }
        g_object_ref(raw(toast))
        state.toasts.append(toast)
    }

    /// Has `place`'s toasts dismissed only once libadwaita can't be sliding any there, as a toast
    /// has just shown at once there: once a frame has reached ``slideTime`` from now, as libadwaita
    /// times its slides by the frames, in the frame after it, so every slide that ends by then has
    /// ended. Nothing slides in a place that's hidden, as libadwaita ends each slide at once there.
    private static func settle(_ place: Widget) {
        guard gtk_widget_get_mapped(place) != 0, let clock = gtk_widget_get_frame_clock(place) else { return }
        let until = gdk_frame_clock_get_frame_time(clock) + slideTime
        if let state = settling[place] {
            state.until = max(state.until, until)
            state.reached = false
            return
        }
        let state = Settling(until: until)
        settling[place] = state
        tick(place) { clock in
            guard settling[place] === state else { return false }
            guard state.reached else {
                state.reached = clock.map { gdk_frame_clock_get_frame_time($0) >= state.until } ?? false
                return true
            }
            settled(place)
            return false
        }
    }

    /// Dismisses the toasts that waited in `place`, as nothing slides there now.
    private static func settled(_ place: Widget) {
        for toast in settling.removeValue(forKey: place)?.toasts ?? [] {
            adw_toast_dismiss(toast)
            g_object_unref(raw(toast))
        }
    }

    /// What screen readers hear of a toast before libadwaita 1.7, which says nothing of it: its
    /// words, then its button, if it has one, such as "Rule deleted. Undo button".
    nonisolated static func spokenToast(_ words: String, button: String?) -> String {
        guard let button else { return words }
        guard let last = words.last else { return "\(button) button" }
        return words + (".!?…".contains(last) ? " " : ". ") + "\(button) button"
    }

    /// A page's scroller, which screen readers call by its name. It scrolls up and down, and
    /// sideways only when what the page holds can't be narrower than the pane, such as a body's
    /// modes in the narrowest, so the page never makes the details wider than their pane.
    static func scroller(named name: String) -> Widget {
        let scroller = namedScroller(name)
        gtk_scrolled_window_set_policy(cast(scroller), GTK_POLICY_AUTOMATIC, GTK_POLICY_AUTOMATIC)
        return scroller
    }

    /// Takes every child out of `box`, which lets go of each.
    static func empty(_ box: Widget) {
        while let child = gtk_widget_get_first_child(box) {
            gtk_box_remove(cast(box), child)
        }
    }
}
