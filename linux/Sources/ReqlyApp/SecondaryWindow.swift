import CGtk
import GtkBinding

/// A window that belongs to the live window, such as Rules, Devices, a composer or the script
/// editor: beside it, never blocking it, and closed as it hides. ``App/addSecondary(_:belongingTo:)``
/// keeps it until then, or until it closes itself, so the self-check can reach it, by its type,
/// through ``App/secondaries``.
///
/// It isn't transient for the live window, nor the script editor for the Rules window: desktops
/// keep a transient window above its parent, so the live window, brought forward by a toast's Show
/// or a command for the live session, would stay under it, with the keyboard. So it opens where
/// the desktop opens a new window, as a file's window does, has a place of its own in the
/// desktop's list of windows, and comes forward by itself: see ``App/bringForward(_:)``.
@MainActor
protocol SecondaryWindow: AnyObject {
    /// Its GtkWindow, an AdwApplicationWindow or an AdwWindow.
    var window: Widget { get }
    /// Its AdwToastOverlay, around its content or its pages, where what needs you shows as a toast
    /// while it's the window you're in: see ``App/getAttention(_:activeWindow:)``.
    var toasts: Widget { get }
}

/// Where what needs you shows as a toast while `window` is the window you're in, the live window,
/// a file's or one of the live window's own: in `toasts`, its toast overlay, or, while a dialog
/// shows over it, in the dialog's own toasts, as a toast under the dialog is out of reach of the
/// keyboard and of screen readers until the dialog closes. Those of a preferences dialog, as
/// Settings and Keyboard Shortcuts before libadwaita 1.8 are, and the toast overlay in any other,
/// as About, a rule's editor and Your Android App… have. None in a dialog without one, such as
/// libadwaita's own Keyboard Shortcuts, Export as HAR… or a body shown whole: a notification says
/// it then.
@MainActor
func toastPlace(in window: Widget, toasts: Widget) -> Widget? {
    guard let dialog = visibleDialog(over: window) else { return toasts }
    if g_type_check_instance_is_a(cast(dialog), adw_preferences_dialog_get_type()) != 0 {
        return dialog
    }
    return firstWidget(under: dialog, of: adw_toast_overlay_get_type())
}

/// The first widget of `type` under `widget` that `matches`, depth first.
@MainActor
func firstWidget(under widget: Widget, of type: GType, where matches: (Widget) -> Bool = { _ in true }) -> Widget? {
    var child = gtk_widget_get_first_child(widget)
    while let current = child {
        if g_type_check_instance_is_a(cast(current), type) != 0, matches(current) {
            return current
        }
        if let found = firstWidget(under: current, of: type, where: matches) {
            return found
        }
        child = gtk_widget_get_next_sibling(current)
    }
    return nil
}

extension App {
    /// Keeps `secondary`, which belongs to `owner`, the live window unless it says another, such as
    /// the Rules window for the script editor, until the live window hides or its owner goes, which
    /// close it, or it closes itself. Ctrl+W closes it, unless a dialog shows over it.
    func addSecondary(_ secondary: any SecondaryWindow, belongingTo owner: Widget? = nil) {
        let window = secondary.window
        keepSecondary(secondary, owner: owner ?? liveWindow?.window)
        addKeys("<Control>w", to: window) {
            guard !showsDialog(window) else { return false }
            gtk_window_close(cast(window))
            return true
        }
        // The key that chose an entry of one of its menus goes up here, once the menu has gone.
        let keys = gtk_event_controller_key_new()!
        connect(keys, "key-released") { (arguments: Arguments) in
            ActivationToken.keyWentUp(arguments.uint(2))
        }
        gtk_widget_add_controller(window, keys)
    }
}

/// Whether an AdwDialog shows over `window`, an AdwApplicationWindow or an AdwWindow, while which
/// the window's own keys wait.
@MainActor
func showsDialog(_ window: Widget) -> Bool {
    if g_type_check_instance_is_a(cast(window), adw_application_window_get_type()) != 0 {
        return adw_application_window_get_visible_dialog(cast(window)) != nil
    }
    if g_type_check_instance_is_a(cast(window), adw_window_get_type()) != 0 {
        return adw_window_get_visible_dialog(cast(window)) != nil
    }
    return false
}

/// Gives `widget` the keyboard shortcut `keys`, such as `<Control>w`, which runs `body` while the
/// keyboard's focus is in it, or in its window for a window. `body` says whether it took the keys,
/// or let them go on to the widgets under it. With `inDialogsToo`, it runs before them, as the
/// app's shortcuts do, and while the focus is in one of its menus, or in a dialog over it, which
/// from libadwaita 1.7 on keeps the keys pressed in it from every shortcut outside it, the app's
/// among them.
@MainActor
func addKeys(
    _ keys: String, to widget: Widget, inDialogsToo: Bool = false, _ body: @escaping @MainActor () -> Bool
) {
    let shortcuts = gtk_shortcut_controller_new()!
    if inDialogsToo {
        gtk_event_controller_set_propagation_phase(shortcuts, GTK_PHASE_CAPTURE)
        gtk_event_controller_set_propagation_limit(shortcuts, GTK_LIMIT_NONE)
    }
    let trigger = gtk_shortcut_trigger_parse_string(keys)
    let action = gtk_callback_action_new(runKeys, Box<@MainActor () -> Bool>(body).retained(), releaseContext)
    gtk_shortcut_controller_add_shortcut(cast(shortcuts), gtk_shortcut_new(trigger, action))
    gtk_widget_add_controller(widget, shortcuts)
}

private let runKeys: GtkShortcutFunc = { _, _, context in
    let body = Box<@MainActor () -> Bool>.from(context)
    return MainActor.assumeIsolated { cBool(body()) }
}
