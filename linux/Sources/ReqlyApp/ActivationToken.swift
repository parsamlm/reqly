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
///
/// The token names your last click or key. GNOME 46 forgets a key once the keyboard has moved to
/// another surface, and the key that chose a menu's entry went down in the menu, so an entry
/// chosen by a key waits for it to go up, in the window, which has the keyboard back by then:
/// see ``whenMenuKeyIsUp(_:)``. GNOME 48 and 50 keep a key while the keyboard stays in one app.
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

    /// Keeps `token`, which the desktop sent as you clicked one of Reqly's notifications, for the
    /// window presented next, as GtkApplication keeps a launch's: on Wayland as the display's
    /// activation token, and on X11 as its startup ID. GDK takes the time after "_TIME" in an X11
    /// startup ID as your last click's, and none in its place as no time at all, which X11's
    /// desktops would refuse a window's request for the focus with, so X11's is kept only with one.
    /// Gives whether it was kept.
    @discardableResult
    static func keep(_ token: String) -> Bool {
        guard let display = gdk_display_get_default() else { return false }
        let backend = typeName(raw(display))
        let function: String
        if backend == "GdkWaylandDisplay" {
            function = "gdk_wayland_display_set_startup_notification_id"
        } else if backend == "GdkX11Display", token.contains("_TIME") {
            function = "gdk_x11_display_set_startup_notification_id"
        } else {
            return false
        }
        // Each backend's own, which isn't in the headers the app is built against.
        typealias Keep = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?) -> Void
        guard let keep = Newer.lookup(function, as: Keep.self) else { return false }
        keep(display, token)
        kept = token
        return true
    }

    /// Keeps X's time now as your last click's, for the window presented next, on X11, when the
    /// desktop's server sent no token as you clicked one of Reqly's notifications, as Cinnamon's
    /// doesn't, or sent one with no time in it, which X11 can't take, as a Wayland desktop's
    /// server would send Reqly running on XWayland. Cinnamon brings one of Reqly's windows forward
    /// for the click itself, its own pick, and GTK would present the window with the time of your
    /// last click or key in Reqly, older than the click, so the window manager would keep its pick
    /// in front and only mark the window presented as wanting you. X's time now comes after the
    /// click. Nothing on Wayland, where a window comes forward only with the desktop's token.
    static func keepTimeNow() {
        guard let display = gdk_display_get_default(), typeName(raw(display)) == "GdkX11Display" else { return }
        typealias Time = @convention(c) (OpaquePointer?) -> UInt32
        guard let serverTime = Newer.lookup("gdk_x11_get_server_time", as: Time.self) else { return }
        // X gives its time for a change to a window it has, as any of Reqly's that GTK has made.
        let windows = gtk_window_get_toplevels()
        let surface = (0..<g_list_model_get_n_items(windows)).lazy.compactMap { index -> OpaquePointer? in
            guard let item = g_list_model_get_item(windows, index) else { return nil }
            g_object_unref(item)
            return gtk_native_get_surface(cast(item)).map { cast($0) }
        }.first
        guard let surface else { return }
        let time = serverTime(surface)
        guard time != 0 else { return }
        keep("reqly-notification_TIME\(time)")
    }

    /// The token ``keep(_:)`` kept last, for the self-check: GDK lets an X11 display's startup ID
    /// go as the window it's for shows.
    private(set) static var kept: String?

    /// Tells the desktop that the launch whose startup ID the display keeps, as GtkApplication
    /// keeps a later launch's, is done, for a launch that may bring no window forward, as the
    /// desktop file's Start Capturing doesn't with the icon: X11's desktops show an app as
    /// starting until they hear so, or give up. A window that shows tells them itself as it
    /// first shows, but not one that showed already. On Wayland the display keeps the token for
    /// the window that shows next.
    static func launchIsDone() {
        guard let display = gdk_display_get_default() else { return }
        // Deprecated since GTK 4.10, as a window that shows says so itself. With nil, the
        // display's own startup ID, which it then lets go.
        typealias Done = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?) -> Void
        Newer.lookup("gdk_display_notify_startup_complete", as: Done.self)?(display, nil)
    }

    // MARK: - A menu's entry chosen by a key

    /// The key that went down last in a menu, by its keycode, while it's down, and when it went
    /// down, in monotonic microseconds.
    private static var menuKey: (code: UInt32, since: Int)?
    /// What waits for it to go up.
    private static var waitingForMenuKey: [@MainActor () -> Void] = []
    /// The timeout that runs what waits, if the key doesn't go up first.
    private static var menuKeyTimeout: UInt32 = 0

    /// Follows the keys that go down and up in `button`'s menu, before its entries take them: see
    /// ``whenMenuKeyIsUp(_:)``.
    static func followKeys(inMenuOf button: Widget) {
        guard let popover = gtk_menu_button_get_popover(cast(button)) else { return }
        followKeys(in: cast(popover))
    }

    /// Follows the keys that go down and up in `popover`, a menu whose entries can bring a window
    /// to the front, before its entries take them: see ``whenMenuKeyIsUp(_:)``.
    static func followKeys(in popover: Widget) {
        let keys = gtk_event_controller_key_new()!
        gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
        connect(keys, "key-pressed") { (arguments: Arguments) in
            Self.keyWentDown(arguments.uint(2))
        }
        connect(keys, "key-released") { (arguments: Arguments) in
            Self.keyWentUp(arguments.uint(2))
        }
        gtk_widget_add_controller(cast(popover), keys)
    }

    /// A key went down, `code`, in a menu.
    static func keyWentDown(_ code: UInt32) {
        menuKey = (code, monotonicMicroseconds())
    }

    /// A key went up, `code`, in a menu or in a Reqly window, where the key that chose an entry
    /// goes up once the menu has gone and the window has the keyboard back: what waits for it runs
    /// next.
    static func keyWentUp(_ code: UInt32) {
        guard menuKey?.code == code else { return }
        menuKey = nil
        guard !waitingForMenuKey.isEmpty else { return }
        idle {
            Self.runWaitingForMenuKey()
            return false
        }
    }

    /// Whether something waits for the key that chose a menu's entry to go up.
    static var isWaitingForMenuKey: Bool { !waitingForMenuKey.isEmpty }

    /// For the self-check: how many things wait for the key that chose a menu's entry to go up.
    static var waitingForMenuKeyCount: Int { waitingForMenuKey.count }

    /// Whether a key that went down in a menu is still down, while Reqly would wait for it to go
    /// up: see ``whenMenuKeyIsUp(_:)``.
    static var isMenuKeyDown: Bool {
        guard let key = menuKey else { return false }
        return menuKeyWait(since: key.since, now: monotonicMicroseconds()) != nil
    }

    /// Runs `body` once the key that chose a menu's entry has gone up, if a key chose it, or at
    /// most half a second after it went down, and otherwise at once: GNOME 46 brings a window to
    /// the front with a token that names the key's release, but not its press, which went to the
    /// menu. After what waits already, in order, so a window doesn't come forward over one shown
    /// after it.
    static func whenMenuKeyIsUp(_ body: @escaping @MainActor () -> Void) {
        // The key's up, or its time is over, and what waits runs next.
        guard waitingForMenuKey.isEmpty else {
            waitingForMenuKey.append(body)
            return
        }
        guard let key = menuKey, let left = menuKeyWait(since: key.since, now: monotonicMicroseconds()) else {
            menuKey = nil
            body()
            return
        }
        waitingForMenuKey.append(body)
        guard menuKeyTimeout == 0 else { return }
        menuKeyTimeout = timeout(UInt32(left / 1000) + 1) {
            Self.menuKeyTimeout = 0
            Self.menuKey = nil
            Self.runWaitingForMenuKey()
            return false
        }
    }

    /// How long is left, in microseconds, at `now`, to wait for a key that went down at `since` to
    /// go up, or nil once it's over: half a second from when it went down, longer than a key's
    /// press lasts, and no longer than GNOME waits before a key held down repeats.
    nonisolated static func menuKeyWait(since: Int, now: Int) -> Int? {
        let left = since + 500_000 - now
        return left > 0 ? left : nil
    }

    /// Runs what waits, as the key's going up does, next, or the time it's given running out.
    static func runWaitingForMenuKey() {
        if menuKeyTimeout != 0 {
            g_source_remove(menuKeyTimeout)
            menuKeyTimeout = 0
        }
        let waiting = waitingForMenuKey
        waitingForMenuKey = []
        for body in waiting {
            body()
        }
    }
}
