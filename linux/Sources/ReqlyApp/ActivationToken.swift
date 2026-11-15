import CGtk
import GtkBinding

/// The token a Reqly window shown behind another of Reqly's needs to come to the front on Wayland,
/// as when a file window's main menu asks for the live window.
///
/// GNOME lets a window take the focus only with a token from a recent click or key in the window
/// that has it. GTK asks for one itself as it presents a window that shows, for the surface GDK
/// last heard has the keyboard; after a main menu's entry, that's still the menu's popover, which
/// has gone, so GNOME only says that Reqly is ready. Here GDK first hears from the compositor
/// that the keyboard is back in the window in front, then the display's launch context asks for a
/// token for it, and the display keeps it for the window presented next, which takes it, as with
/// the token a launch from the desktop brings: GtkApplication keeps those the same way, in GTK
/// 4.14, 4.18 and 4.22. X11 needs none: GTK presents a window there with the time of your last
/// click or key, and its launch context would tell the desktop that an app is starting.
@MainActor
enum ActivationToken {
    /// Whether a token is asked for on any display, as the self-check does on its X screen, to
    /// check that GTK and GLib take the calls without a word; only Wayland's display keeps it.
    static var asksOnEveryDisplay = false
    /// How many tokens have been asked for, for the self-check.
    private(set) static var asked = 0

    /// Asks for a token for the window in front, which the display keeps for `window`, presented
    /// next.
    static func handOver(to window: Widget) {
        guard let display = gtk_widget_get_display(window) else { return }
        let isWayland = typeName(raw(display)) == "GdkWaylandDisplay"
        guard isWayland || asksOnEveryDisplay else { return }
        // The compositor's word that the menu's popover has gone, and the keyboard with it.
        gdk_display_sync(display)
        guard let context = gdk_display_get_app_launch_context(display) else { return }
        defer { g_object_unref(raw(context)) }
        // GLib before 2.82 wants an app, which GDK's Wayland launch context doesn't read.
        let app = g_app_info_create_from_commandline("reqly", "Reqly", G_APP_INFO_CREATE_NONE, nil)
        defer {
            if let app { g_object_unref(raw(app)) }
        }
        guard let token = g_app_launch_context_get_startup_notify_id(cast(context), app, nil) else { return }
        defer { g_free(token) }
        asked += 1
        // GDK's Wayland backend's own, deprecated since GTK 4.10 for gtk_window_set_startup_id,
        // which keeps the token on the window until it next shows, where it can't be taken back
        // (GTK crashes on nil), and where a launch's own token would be passed over for it.
        typealias Keep = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?) -> Void
        if isWayland, let keep = Newer.lookup("gdk_wayland_display_set_startup_notification_id", as: Keep.self) {
            keep(display, token)
        }
    }
}
