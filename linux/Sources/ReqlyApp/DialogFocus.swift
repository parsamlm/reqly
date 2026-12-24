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
// alert's default button or Export…, takes the focus before GTK has realized it, and GTK tells
// screen readers of a focus only on a realized widget, so Orca heard nothing until Tab.

/// Presents a dialog the window keeps, over `window`, and gives it the keyboard's focus once it
/// shows, if libadwaita didn't: in the second frame, as libadwaita does, to its first widget that
/// takes the focus, as on its first opening.
@MainActor
func presentKept(_ dialog: Widget, over window: Widget) {
    // The widget the last opening focused may have gone with its page, or may not take the focus
    // now, as Continue doesn't until the places are read.
    if gtk_widget_get_mapped(dialog) == 0 {
        adw_dialog_set_focus(cast(dialog), nil)
    }
    presentHeard(dialog, over: window)
}

/// Presents `dialog` over `window`, and, in the second frame, as libadwaita gives it the focus,
/// tells screen readers where the focus is in it, or gives it the focus if libadwaita didn't.
@MainActor
func presentHeard(_ dialog: Widget, over window: Widget) {
    adw_dialog_present(cast(dialog), window)
    // Added after libadwaita's own as the dialog showed, so it runs after it in each frame.
    var frames = 0
    tick(dialog) {
        frames += 1
        guard frames >= 2 else { return true }
        guard isVisibleDialog(dialog) else { return false }
        if let focus = shownFocus(of: dialog), isInside(focus, dialog) {
            tellFocus(focus)
        } else {
            gtk_widget_grab_focus(dialog)
        }
        return false
    }
}

/// Tells screen readers that `widget` has the keyboard's focus, which it took before GTK realized
/// it. Orca says nothing again of a widget it has as the focus already.
@MainActor
private func tellFocus(_ widget: Widget) {
    typealias Update = @convention(c) (UnsafeMutableRawPointer?, UInt32) -> Void
    if gtk_get_minor_version() >= 18,
        let update = Newer.lookup("gtk_accessible_update_platform_state", as: Update.self)
    {
        update(raw(widget), UInt32(GTK_ACCESSIBLE_PLATFORM_STATE_FOCUSED.rawValue))
    } else if !LibraryVersion.adwaita(atLeast: 6), let root = gtk_widget_get_root(widget) {
        // GTK 4.14 has no call for it, so the focus goes to nothing and back, which libadwaita 1.5
        // keeps as the dialog's own focus without moving it.
        gtk_root_set_focus(root, nil)
        gtk_widget_grab_focus(widget)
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
