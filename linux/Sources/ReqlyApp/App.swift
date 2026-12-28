import AppSetup
import CGio
import CGtk
import CGtkSource
import Foundation
import GtkBinding
import LinuxDesktop
import ReqlyBuild

/// Reqly for Linux: the application, its windows and its actions.
///
/// A real run is the only Reqly: a second launch hands GApplication's activation to the first one,
/// through its name on the session bus, with the files it was given, and quits before it touches
/// anything, so two never put back each other's proxy settings. Without files, the first brings
/// back its live window; with files, it opens each in a window of its own. A test run is a
/// non-unique application, so it runs beside the Reqly that's open and opens its own files, unless
/// `--app-id` gives it an ID of its own, under which it's the only one.
///
/// The live session and its window are the app's: the window is made the first time it shows, and
/// closing it hides it. While Reqly's icon shows in the notification area, it hides into the panel
/// and goes on capturing, with the windows that belong to it, such as Rules, still open: see
/// ``Tray``. Without the icon, closing it stops capturing and closes those windows. A file's window
/// closes alone, and its session with it. Without the icon, Reqly quits once no window shows; with
/// it, once you quit, or the last file's window closes in a Reqly whose live window never showed
/// and that doesn't capture. Quit closes every session.
@MainActor
final class App {
    /// The app ID: the name a running Reqly holds on the session bus, and its desktop file's name.
    /// It's `net.reqly.Reqly` only for the package's build, and `net.reqly.Reqly.Devel` for every
    /// other: see ``Build``.
    static let id = Build.current.appID
    /// Whether this is a development build, which never checks for updates.
    static let isDevelopmentBuild = Build.current.isDevelopment
    /// Reqly for Linux's version, as About and `--version` show it.
    static let version = "1.0.0-dev"
    /// Where Sponsor Reqly goes, as on the Mac.
    static let sponsor = "https://github.com/sponsors/parsamlm"

    let options: Options
    let model: AppModel
    let application: UnsafeMutablePointer<AdwApplication>
    /// The live session's window, once it has shown.
    private(set) var liveWindow: MainWindow?
    /// The windows of the files opened, in the order they opened.
    private(set) var fileWindows: [MainWindow] = []
    /// Windows that belong to the live window, such as Rules, Devices and composers, which close as
    /// it hides: see ``addSecondary(_:belongingTo:)``.
    private(set) var secondaries: [any SecondaryWindow] = []
    /// The window each of them belongs to, by their windows: the live window, or the Rules window
    /// for a script editor, which goes with it.
    private(set) var owners: [Widget: Widget] = [:]
    /// Each file window's file, to find the window that shows a file again.
    private var fileWindowFiles: [ObjectIdentifier: OpaquePointer] = [:]
    private var selfCheck: SelfCheck?
    private(set) var isQuitting = false
    /// Every session's close, once something has started it: quitting, the session's end, or the
    /// main loop's. They share it, since each of the core's sessions closes once.
    private var closing: Task<Void, Never>?
    /// Whether every session has closed.
    private var isClosed = false
    /// The sessions of file windows that closed, and their closes, until their copies have gone.
    private var closingFiles: [ObjectIdentifier: (session: SessionModel, close: Task<Void, Never>)] = [:]
    /// The session bus's shared connection, which GApplication uses too, kept for as long as
    /// Reqly runs, with its filter.
    private(set) var sessionBus: OpaquePointer?
    /// Reqly's client of your session manager, where there's one.
    private var sessionClient: SessionManagerClient?
    /// What `run` returns when GApplication itself has nothing to report: 1 once the self-check
    /// fails.
    var exitStatus: Int32 = 0
    /// What has had your attention, by its notification's ID, while it still needs you, and the
    /// notifications sent for it, or a test run's log lines in their place: see ``Attention``.
    var attended: Set<String> = []
    var notified: [Attention] = []
    /// The toast that said each of them, held, by the same ID, to dismiss once it's answered.
    var attentionToasts: [String: OpaquePointer] = [:]
    /// Who sends the notifications, chosen as the first is sent, and the desktop's server, where
    /// Reqly sends to it itself: see ``NotificationServer``.
    var notificationServer: NotificationServer?
    var desktopNotifications: DesktopNotifications?
    /// Reqly's icon in the notification area, from the first Reqly's startup on.
    private(set) var tray: Tray?
    /// This run's own file in the Crashes folder, which a clean quit deletes, and the crash an
    /// earlier run left, until it's offered: see ``CrashOffer``.
    var runFile: CrashReports.RunFile?
    var foundCrash: CrashReports.Crash?
    /// Whether Reqly has looked for a crash, as the live window first showed.
    var hasLookedForCrashes = false
    /// Whether a run given `--smoke-crash` has started its crash.
    var hasCrashedOnPurpose = false

    init(options: Options) {
        self.options = options
        model = AppModel(options: options, folders: AppFolders(options: options))
        let isUnique = !options.isTestRun || options.appID != nil
        let flags = G_APPLICATION_HANDLES_OPEN.rawValue | (isUnique ? 0 : G_APPLICATION_NON_UNIQUE.rawValue)
        application = adw_application_new(options.appID ?? Self.id, GApplicationFlags(rawValue: flags))
        // No test run opens a browser or your file manager.
        Links.onlyNotes = options.isTestRun
    }

    /// Runs Reqly until it quits, and returns its exit status.
    func run() -> Int32 {
        MainLoop.runSwiftMainQueue()
        connect(application, "startup") { [weak self] in self?.startUp() }
        connect(application, "activate") { [weak self] in self?.activate() }
        connect(application, "open") { [weak self] (arguments: Arguments) in
            self?.open(files: arguments.pointer(1), count: Int(arguments.int(2)))
        }
        followTheSession()
        // The window's X11 class, as the app ID, so desktops that match windows to desktop files by
        // their class find Reqly's. On Wayland, GTK names the window by the app ID itself.
        g_set_prgname(Self.id)
        if options.startCapturing, handOverStartCapturing() {
            return 0
        }
        // The program's name and the files, which GApplication makes full paths of, or takes as
        // URIs: Reqly's own options aren't GApplication's, which would refuse them. A Reqly that's
        // running already gets the files.
        let given = [CommandLine.arguments[0]] + options.files
        var arguments: [UnsafeMutablePointer<CChar>?] = given.map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        let status = g_application_run(cast(application), Int32(given.count), &arguments)
        // When the main loop ended without Reqly's quit, as when the display went on GNOME 50.
        close(within: 5)
        // A clean quit: the run's file goes, so the next launch finds no crash of this run's.
        runFile?.delete()
        // Only now, with nothing left to do but end: the session manager ends the session, and the
        // display with it, once every app has answered.
        sessionClient?.answerTheEnd()
        return status != 0 ? status : exitStatus
    }

    /// How Reqly hears that you're logging out. GNOME's and Cinnamon's logout sends no signal: the
    /// session manager asks each app whether the session may end, shows its confirmation, then
    /// ends the session, and with it the display, which ends Reqly at once. Where there's a
    /// session manager, Reqly is its client: see ``SessionManagerClient``. Elsewhere GTK follows
    /// the session, as on Xfce: 4.14 and 4.18 only for an app that registers, and 4.22 always,
    /// ignoring the property; then Reqly closes when it's asked.
    private func followTheSession() {
        // Before GTK's startup, so the filter is there before GTK asks the portal anything.
        guard let bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nil, nil) else { return }
        sessionBus = bus
        ScreenReader.follow(on: bus)
        // The portal's word that the session ends never reaches GTK: GTK 4.18 hands GApplication
        // the wrong object then and logs a critical, 4.22 quits with the display about to go, and
        // a portal left from an earlier session, as Cinnamon's can be, says so to each app as it
        // starts. Reqly quits when its session manager, or you, say so.
        g_dbus_connection_add_filter(bus, dropThePortalsEnd, nil, nil)
        if SessionManagerClient.isRunning(on: bus) {
            let client = SessionManagerClient(connection: bus)
            client.atEnd = { [weak self] in self?.sessionEnded() }
            client.atStop = { [weak self] in self?.quit() }
            sessionClient = client
            return
        }
        if gtk_get_minor_version() < 22 {
            set(raw(application), "register-session", .bool(true))
        }
        connect(application, "query-end") { [weak self] in self?.sessionEnding() }
    }

    /// The desktop file's Start Capturing, `--start-capturing`: a Reqly that's running gets it as
    /// its `start-capturing` action, through GApplication's name on the session bus, with the
    /// desktop's token for its window, and this one quits. Otherwise this one is the first, and
    /// captures as its live window first shows. Whether it was handed over.
    private func handOverStartCapturing() -> Bool {
        var error: UnsafeMutablePointer<GError>?
        guard g_application_register(cast(application), nil, &error) != 0 else {
            AppLog.write("couldn't hand Start Capturing to the Reqly that's running: \(message(error))")
            return false
        }
        guard g_application_get_is_remote(cast(application)) != 0 else { return false }
        guard let connection = g_application_get_dbus_connection(cast(application)),
            let path = g_application_get_dbus_object_path(cast(application))
        else { return true }
        // GtkApplication hands on a launch's token only from a display, which this Reqly never
        // opens, so the token goes as GtkApplication's would, which the Reqly that's running
        // keeps for its window. The call waits for the answer, so it's there before this one ends.
        let call = variantTuple([
            g_variant_new_string("start-capturing"), variantArray(of: "v", []),
            variantArray(of: "{sv}", Self.launchToken(Self.startingEnvironment())),
        ])
        let id = string(g_application_get_application_id(cast(application))) ?? Self.id
        if let answer = g_dbus_connection_call_sync(
            connection, id, path, "org.gtk.Actions", "Activate", call, nil, G_DBUS_CALL_FLAGS_NONE, 5000, nil, &error)
        {
            g_variant_unref(answer)
        } else {
            AppLog.write("couldn't hand Start Capturing to the Reqly that's running: \(message(error))")
        }
        return true
    }

    /// The environment this launch started with, as the desktop set it. GDK takes the desktop's
    /// token out of the environment as it loads, so the apps Reqly starts don't inherit it, but
    /// Linux keeps the first one in /proc.
    private static func startingEnvironment() -> [String: String] {
        let data = (try? Data(contentsOf: URL(filePath: "/proc/self/environ"))) ?? Data()
        var environment: [String: String] = [:]
        for entry in data.split(separator: 0) {
            let line = String(decoding: entry, as: UTF8.self)
            guard let equals = line.firstIndex(of: "=") else { continue }
            environment[String(line[..<equals])] = String(line[line.index(after: equals)...])
        }
        return environment
    }

    /// The token the desktop gave this launch, in `environment`, as GtkApplication's platform data
    /// names it: Wayland's activation token and X11's startup ID, each falling back to the other,
    /// as desktops set both, or one.
    private static func launchToken(_ environment: [String: String]) -> [OpaquePointer?] {
        let wayland = environment["XDG_ACTIVATION_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
        let x11 = environment["DESKTOP_STARTUP_ID"].flatMap { $0.isEmpty ? nil : $0 }
        let tokens = [("activation-token", wayland ?? x11), ("desktop-startup-id", x11 ?? wayland)]
        return tokens.compactMap { name, token in
            token.map {
                g_variant_new_dict_entry(g_variant_new_string(name), g_variant_new_variant(g_variant_new_string($0)))
            }
        }
    }

    /// The first Reqly only: its styles, its actions and the signals it quits on, its own file in
    /// the Crashes folder, then the session.
    private func startUp() {
        Styles.install(theme: options.theme)
        // A development build's windows have libadwaita's striped header bars, as GNOME's own
        // development builds do, so they're never taken for an installed Reqly's.
        if Self.isDevelopmentBuild {
            connect(application, "window-added") { (arguments: Arguments) in
                gtk_widget_add_css_class(cast(arguments.object(1)), "devel")
            }
        }
        Icons.install()
        Icons.installAppIcon()
        PreviewView.clearOpened()
        // GtkSourceView's types and translations, once, before any code view.
        gtk_source_init()
        addActions()
        followAttention()
        // Ctrl+C in its terminal ends Reqly with SIGINT, closing the terminal with SIGHUP, and
        // some desktops' logout with SIGTERM. Each quits as the menu does, so your proxy settings
        // go back.
        for signal in [SIGTERM, SIGINT, SIGHUP] {
            onSignal(signal) { [weak self] in
                self?.quit()
                return true
            }
        }
        sessionClient?.register(appID: options.appID ?? Self.id)
        startCrashReports()
        model.open()
        let tray = Tray(app: self)
        self.tray = tray
        tray.start()
        followUpdates()
    }

    /// You've confirmed the logout, and the session manager waits for Reqly's answer before it
    /// ends the session: Reqly closes, as quitting does, so capturing stops, which puts your proxy
    /// settings back, and the session's folder goes. Then it quits, and answers once its main loop
    /// has ended.
    private func sessionEnded() {
        AppLog.write("the session is ending, so Reqly closes")
        isQuitting = true
        // gnome-session waits a minute and a half for the answer, and Cinnamon's half a minute.
        close(within: 5)
        g_application_quit(cast(application))
    }

    /// You're logging out where GTK follows the session: it asks whether the session may end, and
    /// waits for the answer, which GTK sends once this returns. So Reqly closes now, as quitting
    /// does: capturing stops, which puts your proxy settings back, and the session's folder goes.
    /// Then the main loop ends, before your desktop goes, which would end Reqly at once. If the
    /// logout is called off, Reqly has quit, as apps do on a Mac.
    private func sessionEnding() {
        AppLog.write("the session is ending, so Reqly closes")
        isQuitting = true
        stopHearingTheSessionManager()
        // The session manager and the portal wait a second for the answer, then go on without it.
        close(within: 0.75)
        g_application_quit(cast(application))
    }

    /// From the question on, what the session manager says reaches GTK no more: the session's
    /// end, which comes once every app has answered, a stop, or a logout called off. Reqly quits
    /// whatever it says. GTK's handler for the session manager's client signals keeps a pointer
    /// to the object GTK frees as Reqly quits, and never lets go of it, so the session's end would
    /// reach freed memory whenever the main loop runs after that: while Reqly's close still runs,
    /// when it took longer than the session manager waits, and while GTK hands a clipboard Reqly
    /// owns to X11's clipboard manager. Nor does GTK's own handling of the session's end run,
    /// which logs a warning with GTK 4.14 and a critical with 4.18, even when a session manager
    /// ends the session while Reqly still closes, before it has answered.
    private func stopHearingTheSessionManager() {
        guard let connection = g_application_get_dbus_connection(cast(application)) else { return }
        g_dbus_connection_add_filter(connection, dropSessionManagerSignals, nil, nil)
    }

    /// Closes every session, unless they're closed, and waits for it at most `seconds`, running
    /// the main loop, which runs the close meanwhile: capturing stops, so your proxy settings go
    /// back before Reqly ends, and the sessions' folders go. The watcher puts the settings back if
    /// Reqly ends before that. Call it only from a GLib callback, such as a signal's handler,
    /// never from a Swift task: GLib doesn't run Swift's main queue again while it's running a
    /// task from it, so the close would wait for the deadline.
    private func close(within seconds: Double) {
        guard !isClosed else { return }
        // Launches and files that come meanwhile, as the main loop runs, get no window.
        isQuitting = true
        withdrawNotifications()
        tray?.stop()
        model.updates.stop()
        let task = startClosing()
        let done = Closing()
        Task {
            await task.value
            done.isDone = true
        }
        let deadline = monotonicMicroseconds() + Int(seconds * 1_000_000)
        // Wakes the loop now and then, so the deadline is seen even while nothing happens.
        let tick = timeout(25) { true }
        while !done.isDone, monotonicMicroseconds() < deadline {
            g_main_context_iteration(nil, 1)
        }
        g_source_remove(tick)
    }

    /// Starts every session's close, or returns the one that's under way: the live one, which
    /// stops capturing first, and each file window's, which deletes its copy, together. A file's
    /// session that's still opening isn't waited for: its open can't be stopped, and takes a while
    /// for a big session or HAR file. No Reqly holds its copy once this one ends, so the next
    /// Reqly deletes it as it starts.
    private func startClosing() -> Task<Void, Never> {
        if let closing {
            return closing
        }
        // An export would go on from a closed session, without what it can't read.
        KeptDialogs.stopExports()
        let files = fileWindows.map(\.model).filter { !$0.isOpening }
        let closed = closingFiles.values.filter { !$0.session.isOpening }.map(\.close)
        let task = Task { [model] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await model.close() }
                for file in files {
                    group.addTask { await file.close() }
                }
                for close in closed {
                    group.addTask { await close.value }
                }
            }
            self.isClosed = true
        }
        closing = task
        return task
    }

    // MARK: - Windows

    /// A launch without files, the first or a later one: the live window shows, made the first
    /// time, or brought back; not while Reqly quits, as the window would go at once.
    private func activate() {
        guard !isQuitting else {
            AppLog.write("a launch came as Reqly quits, so it shows nothing")
            return
        }
        presentLive(fromDesktop: true)
    }

    /// Shows the live window, made the first time, brought back once it was closed, or brought to
    /// the front, as every command for the live session does first, and returns it; while Reqly
    /// quits, nothing. Shown behind another Reqly window, which asked for it, it gets a token to
    /// come to the front with first: see ``ActivationToken``. For a launch or a notification's
    /// action, `fromDesktop`, the display keeps what the desktop gave for it, if anything, so no
    /// token is asked for here, as one would name a Reqly window you didn't click, whichever is
    /// active. GtkApplication gives the display a launch's token, and the token of a click on a
    /// notification GLib sent. For a click on one Reqly sent to the desktop's own server,
    /// ``DesktopNotifications`` keeps the token that server sent, as Plasma's does. On X11, when
    /// it sent none, as Cinnamon's, or one with no time in it, it keeps X's time as the click
    /// comes instead: see ``ActivationToken/keepTimeNow()``.
    @discardableResult
    func presentLive(fromDesktop: Bool = false) -> MainWindow? {
        guard !isQuitting else { return nil }
        if let liveWindow {
            let isBehind = activeReqlyWindow.map { $0 != liveWindow.window } ?? false
            if !fromDesktop, gtk_widget_get_mapped(liveWindow.window) != 0, isBehind {
                ActivationToken.handOver(to: liveWindow.window)
            }
            liveWindow.present()
            return liveWindow
        }
        let window = MainWindow(app: self, model: model.live)
        liveWindow = window
        window.present()
        startSelfCheck()
        return window
    }

    /// A launch with files, the first or a later one, through GApplication: each in a window of
    /// its own, made here, before GApplication goes on, so a first launch with only files keeps
    /// running. Nothing captures, and the live window doesn't show.
    private func open(files: UnsafeMutableRawPointer?, count: Int) {
        guard let files, count > 0 else { return }
        guard !isQuitting else {
            AppLog.write("files came as Reqly quits, so they don't open")
            return
        }
        let list = files.assumingMemoryBound(to: OpaquePointer?.self)
        open((0..<count).compactMap { list[$0] })
        startSelfCheck()
    }

    /// Opens each of `files` in a window of its own, or brings forward the window that shows it.
    /// A file that can't be opened gets its window too, which says why.
    func open(_ urls: [URL]) {
        let files = urls.map { g_file_new_for_path($0.path)! }
        open(files)
        for file in files {
            g_object_unref(raw(file))
        }
    }

    /// The same, for GIO's files, as GApplication gives them, which may be addresses that aren't
    /// on this computer.
    func open(_ files: [OpaquePointer]) {
        // A window made now would go at once, and its session wouldn't close.
        guard !isQuitting else { return }
        for file in files {
            if let shown = window(showing: file) {
                shown.present()
                continue
            }
            guard let path = takeString(g_file_get_path(file)) else {
                // An address with no path on this computer, as a URI on the command line that
                // GVfs hasn't mounted: its window says so, rather than a first launch ending with
                // no window and nothing said.
                let address = takeString(g_file_get_parse_name(file)) ?? ""
                let base = takeString(g_file_get_basename(file)).flatMap { $0 == "/" ? nil : $0 }
                AppLog.write("can't open \(address), which isn't a file on this computer")
                let session = SessionModel(app: model, notOnThisComputer: address, name: base ?? address)
                addFileWindow(MainWindow(app: self, model: session), showing: file)
                continue
            }
            let session = SessionModel(app: model, file: URL(filePath: path))
            let window = MainWindow(app: self, model: session)
            session.openFile()
            addFileWindow(window, showing: file)
        }
    }

    /// Keeps `window`, which shows `file`, and shows it.
    private func addFileWindow(_ window: MainWindow, showing file: OpaquePointer) {
        fileWindows.append(window)
        fileWindowFiles[ObjectIdentifier(window)] = file
        g_object_ref(raw(file))
        window.present()
    }

    /// The file window that shows `file`, the same file as GIO compares them, case and all.
    private func window(showing file: OpaquePointer) -> MainWindow? {
        fileWindows.first { window in
            fileWindowFiles[ObjectIdentifier(window)].map { g_file_equal($0, file) != 0 } ?? false
        }
    }

    /// The window `window` asked to close, with its close button or Ctrl+W: a file's window
    /// closes, and its session with it. While the icon shows in the notification area, the live
    /// window hides into the panel, which goes on capturing, with the windows that belong to it
    /// still open, and Reqly runs on, saying so the first time. Without the icon, the live window
    /// hides, which stops capturing and closes the windows that belong to it, and once no window
    /// shows, Reqly quits. With it, the last file window's closing quits only a Reqly whose live
    /// window never showed and that doesn't capture, as on Windows.
    func closeWindow(_ window: MainWindow) {
        if window === liveWindow, goesOnInPanel {
            hideLive(intoPanel: true)
            sayItGoesOn()
            return
        }
        let showsOthers =
            fileWindows.contains { $0 !== window } || (liveWindow.map { $0 !== window && $0.isShowing } ?? false)
        let goesOn = goesOnInPanel && (model.liveWindowHasShown || model.capture != .stopped)
        // Quitting holds the application first, so it doesn't end with its last window, before
        // the sessions have closed.
        if !showsOthers, !goesOn {
            quit()
        }
        if window === liveWindow {
            hideLive()
        } else if let index = fileWindows.firstIndex(where: { $0 === window }) {
            fileWindows.remove(at: index)
            if let file = fileWindowFiles.removeValue(forKey: ObjectIdentifier(window)) {
                g_object_unref(raw(file))
            }
            window.closed()
            gtk_window_destroy(cast(window.window))
            if !isQuitting {
                let session = window.model
                let key = ObjectIdentifier(session)
                let close = Task { [weak self] in
                    await session.close()
                    self?.closingFiles[key] = nil
                }
                closingFiles[key] = (session, close)
            }
        }
    }

    /// The live window goes, but its session and list stay: capturing stops, which puts your
    /// proxy settings back, and the windows that belong to it close; or, hidden `intoPanel`, both
    /// go on. Show Live Traffic, Open Reqly in the panel, or a launch without files, brings it
    /// back.
    private func hideLive(intoPanel: Bool = false) {
        guard let liveWindow, liveWindow.isShowing else { return }
        // The newest first, reading the list again each time: a window that goes with the one it
        // belongs to, as the script editor goes with the Rules window, is freed as that one goes,
        // and its "destroy" takes it out of the list.
        while !intoPanel, let window = secondaries.last?.window {
            gtk_window_destroy(cast(window))
            secondaries.removeAll { $0.window == window }
        }
        gtk_widget_set_visible(liveWindow.window, 0)
        if !isQuitting {
            model.liveWindowHidden(keepsCapturing: intoPanel)
        }
    }

    /// Keeps `secondary`, which belongs to `owner`'s window, until its window goes: as it closes,
    /// as the live window hides, or as its owner goes, which takes it along, as the Rules window
    /// takes its script editors. GTK destroys a window with another only when it's transient for
    /// that one, which a secondary window never is.
    func keepSecondary(_ secondary: any SecondaryWindow, owner: Widget?) {
        let window = secondary.window
        secondaries.append(secondary)
        owners[window] = owner
        connect(window, "destroy") { [weak self] in
            guard let self else { return }
            secondaries.removeAll { $0.window == window }
            owners[window] = nil
            // Each is looked up again first: one that went meanwhile, with another, is freed.
            for owned in secondaries.map(\.window) where owners[owned] == window {
                gtk_window_destroy(cast(owned))
            }
        }
    }

    /// Brings `window`, one of Reqly's that shows, to the front, or shows it. Behind another
    /// Reqly window, it gets a token first, as the live window does: see ``ActivationToken``. A
    /// window that belongs to the live window isn't transient for it, so it doesn't come along as
    /// the live window comes forward, and comes forward by itself. Chosen in a menu by a key, it
    /// comes forward once the key is up: see ``ActivationToken/whenMenuKeyIsUp(_:)``.
    func bringForward(_ window: Widget) {
        let waits = Self.waitsToBringForward(
            shows: gtk_widget_get_mapped(window) != 0,
            activeIsAnother: activeReqlyWindow.map { $0 != window },
            menuKeyIsDown: ActivationToken.isMenuKeyDown)
        guard waits else {
            gtk_window_present(cast(window))
            return
        }
        // Held while it waits, as it may close meanwhile.
        g_object_ref(raw(window))
        ActivationToken.whenMenuKeyIsUp { [weak self] in
            defer { g_object_unref(raw(window)) }
            guard let self, gtk_widget_get_mapped(window) != 0 else { return }
            if let active = self.activeReqlyWindow, active != window {
                ActivationToken.handOver(to: window)
            }
            gtk_window_present(cast(window))
        }
    }

    /// Whether ``bringForward(_:)`` brings a window that `shows` forward once a menu's key is up,
    /// rather than at once: when another Reqly window is active, as `activeIsAnother` says, or
    /// none is, as it's nil, while a menu's key is down. GTK 4.14 and 4.18 say for a moment, as a
    /// menu opens or closes, that its window isn't active, and 4.22 as one opens, though the window
    /// keeps the keyboard throughout; an entry chosen by a key may ask for a window in that moment.
    nonisolated static func waitsToBringForward(shows: Bool, activeIsAnother: Bool?, menuKeyIsDown: Bool) -> Bool {
        shows && (activeIsAnother ?? menuKeyIsDown)
    }

    /// The Reqly window in front, the live window or a file's, or the live window when none of
    /// them is.
    var windowInFront: MainWindow? {
        let active = gtk_application_get_active_window(cast(application)).map { cast($0) as Widget }
        return ([liveWindow].compactMap { $0 } + fileWindows).first { $0.window == active } ?? liveWindow
    }

    /// The Reqly window you were in last, or are in, whichever it is: the live window, a file's,
    /// or one that belongs to the live window, such as Rules, a composer or the script editor; or
    /// the window in front, when GTK knows of none.
    var lastActiveWindow: Widget? {
        gtk_application_get_active_window(cast(application)).map { cast($0) as Widget } ?? windowInFront?.window
    }

    /// Whether a dialog shows over the window in front, while which shortcuts wait.
    var dialogShows: Bool {
        guard let active = gtk_application_get_active_window(cast(application)).map({ cast($0) as Widget }) else {
            return false
        }
        return visibleDialog(over: active) != nil
    }

    /// Starts the self-check, once, as the first window shows, when the run asks for it.
    private func startSelfCheck() {
        guard selfCheck == nil, let report = options.smokeReport else { return }
        let check = SelfCheck(app: self, report: URL(filePath: report), names: options.smokeParts)
        selfCheck = check
        Task { await check.run() }
    }

    // MARK: - Quitting

    /// Quits Reqly, whichever way you quit: from the menu, by closing the last window, with a
    /// signal, or as the self-check ends. Capturing stops first, which puts your desktop's proxy
    /// back, and every session's folder goes. The application holds on until then, rather than
    /// ending as its last window goes, and until a self-check has written its report.
    func quit() {
        guard !isQuitting else { return }
        isQuitting = true
        withdrawNotifications()
        g_application_hold(cast(application))
        // The icon goes at once, rather than after the close.
        tray?.stop()
        model.updates.stop()
        let closing = startClosing()
        Task {
            await closing.value
            await selfCheck?.finished()
            g_application_quit(cast(application))
        }
    }
}

/// Whether closing has finished, for ``App/close(within:)``.
@MainActor
private final class Closing {
    var isDone = false
}

/// The interfaces the session manager's signals to an app come on: gnome-session's to a client,
/// which Cinnamon's and MATE's session managers share, Xfce's, and the portal's session states.
private let sessionManagerInterfaces: Set<String> = [
    "org.gnome.SessionManager.ClientPrivate", "org.xfce.Session.Client", "org.freedesktop.portal.Inhibit",
]

/// A filter on the session bus that drops the portal's word that the session ends before GDBus
/// hands it on. GDBus runs it on a thread of its own, for every message in or out.
private let dropThePortalsEnd: GDBusMessageFilterFunction = { _, message, incoming, _ in
    guard incoming != 0, let message, g_dbus_message_get_message_type(message) == G_DBUS_MESSAGE_TYPE_SIGNAL,
        string(g_dbus_message_get_interface(message)) == "org.freedesktop.portal.Inhibit",
        string(g_dbus_message_get_member(message)) == "StateChanged",
        sessionState(g_dbus_message_get_body(message)) == 3
    else { return message }
    g_object_unref(raw(message))
    return nil
}

/// The session's state in the portal's StateChanged: 1 while it runs, 2 as the session manager
/// asks whether it may end, 3 as it ends.
private func sessionState(_ body: OpaquePointer?) -> UInt32? {
    guard let body, string(g_variant_get_type_string(body)) == "(oa{sv})" else { return nil }
    let states = g_variant_get_child_value(body, 1)
    defer { g_variant_unref(states) }
    guard let state = g_variant_lookup_value(states, "session-state", nil) else { return nil }
    defer { g_variant_unref(state) }
    return g_variant_classify(state) == G_VARIANT_CLASS_UINT32 ? g_variant_get_uint32(state) : nil
}

/// A filter on the session bus that drops the session manager's signals before GDBus hands them
/// on. GDBus runs it on a thread of its own, for every message in or out.
private let dropSessionManagerSignals: GDBusMessageFilterFunction = { _, message, incoming, _ in
    guard incoming != 0, let message, g_dbus_message_get_message_type(message) == G_DBUS_MESSAGE_TYPE_SIGNAL,
        let interface = g_dbus_message_get_interface(message),
        sessionManagerInterfaces.contains(String(cString: interface))
    else { return message }
    // The filter owns what it's handed, and drops a message by releasing it.
    g_object_unref(raw(message))
    return nil
}
