import AppSetup
import CGio
import CGtk
import CoreInterface
import Foundation
import GtkBinding
import LinuxDesktop
import ReqlyBuild
import ReqlyModel

/// The menu of Reqly's icon in the notification area, as the Mac's menu bar item and Windows'
/// panel have it, in plain entries: whether Reqly captures, Start or Stop Capturing, the traffic,
/// the two rule kinds you switch most, Decrypt HTTPS… and Devices…, Open Reqly and Settings…, and
/// Quit Reqly. No shortcuts or access keys: Reqly's keys don't work in a panel's menu.
enum TrayMenu {
    // The entries' IDs, which clicks name.
    static let status: Int32 = 1
    static let capture: Int32 = 2
    static let traffic: Int32 = 3
    static let breakpoints: Int32 = 5
    static let slowNetwork: Int32 = 6
    static let decryptHTTPS: Int32 = 8
    static let devices: Int32 = 9
    static let openReqly: Int32 = 11
    static let settings: Int32 = 12
    /// The update entry, when there's one.
    static let update: Int32 = 13
    static let quit: Int32 = 15

    /// What the menu shows.
    struct State: Equatable {
        var capture = AppModel.Capture.stopped
        /// The port Reqly captures on, or starts on.
        var port = 9090
        /// Whether capturing couldn't start, or the session couldn't open, as the live window's
        /// status line says why, until capturing starts.
        var couldntStart = false
        /// Whether the live session has opened, and isn't still starting to capture as Reqly opens.
        var sessionIsOpen = false
        /// How many requests the live session has, and what they sent and received, once read.
        var requests = 0
        var bytes: Int64 = 0
        /// The rule kinds that are on, once the rules have loaded.
        var kindsOn: Set<RuleKind>?
        /// The update entry's words, such as "Reqly 1.1.0 Is Available…", when there's one.
        var update: String?
    }

    /// The status line, as menus write their entries.
    static func status(_ state: State) -> String {
        switch state.capture {
        case .capturing: "Capturing on Port \(state.port)"
        case .starting: "Starting…"
        case .stopping: "Stopping…"
        case .stopped: state.couldntStart ? "Couldn't Start Capturing" : "Not Capturing"
        }
    }

    /// What the icon says under the pointer, after Reqly's name, as Windows' does.
    static func tooltip(_ state: State) -> String {
        switch state.capture {
        case .capturing: "Capturing on port \(state.port)"
        case .starting: "Starting…"
        case .stopping: "Stopping…"
        case .stopped: state.couldntStart ? "Couldn't start capturing" : "Not capturing"
        }
    }

    /// The traffic, as Windows' panel sums it up: "1,234 requests · 5.6 MB", as `locale` writes the
    /// number.
    static func traffic(requests: Int, bytes: Int64, locale: Locale = .current) -> String {
        "\(ListTitle.requests(requests, locale: locale)) · \(Format.size(bytes))"
    }

    static func layout(_ state: State) -> DBusMenuLayout {
        let isCapturing = state.capture == .capturing
        let canSwitch = state.sessionIsOpen && (state.capture == .stopped || isCapturing)
        var entries: [DBusMenuEntry] = [
            .entry(status, status(state), isEnabled: false),
            .entry(capture, isCapturing ? "Stop Capturing" : "Start Capturing", isEnabled: canSwitch),
            .entry(traffic, traffic(requests: state.requests, bytes: state.bytes), isEnabled: false),
            .separator(4),
            .entry(
                breakpoints, "Breakpoints", isEnabled: state.kindsOn != nil,
                isOn: state.kindsOn?.contains(.breakpoint) ?? false),
            .entry(
                slowNetwork, "Slow Network", isEnabled: state.kindsOn != nil,
                isOn: state.kindsOn?.contains(.slowNetwork) ?? false),
            .separator(7),
            .entry(decryptHTTPS, "Decrypt HTTPS…"),
            .entry(devices, "Devices…"),
            .separator(10),
            .entry(openReqly, "Open Reqly"),
            .entry(settings, "Settings…"),
        ]
        if let update = state.update {
            entries.append(.entry(Self.update, update))
        }
        entries += [.separator(14), .entry(quit, "Quit Reqly")]
        return DBusMenuLayout(entries)
    }

    /// Whether the menu changed from `old` in more than the traffic, which changes with each
    /// request: such a change goes to the panels at once, so a panel open on the menu, or opened
    /// again just after a click, shows what you chose, and the traffic's at most once a second.
    static func changesMoreThanTraffic(_ new: DBusMenuLayout, from old: DBusMenuLayout) -> Bool {
        new.entries.filter { $0.id != traffic } != old.entries.filter { $0.id != traffic }
    }

    /// What a click on Start or Stop Capturing does while capturing is `capture`: true starts it,
    /// false stops it, and nil does nothing, while capturing starts or stops, as the entry is
    /// disabled then, though a panel's click may come before it heard.
    static func startsCapturing(onClickWhile capture: AppModel.Capture) -> Bool? {
        switch capture {
        case .stopped: true
        case .capturing: false
        case .starting, .stopping: nil
        }
    }
}

/// When the live window comes back while Reqly hides in the panel and its icon has gone, as
/// GNOME's goes each time the screen locks: once no watcher has come back for 10 seconds of the
/// session unlocked, as Windows brings its window back when its icon goes. A lock stops the
/// clock, and an unlock starts it again from the start. A watcher that has come back but not yet
/// answered holds the window back until it does: see ``Tray``. Times are seconds, from a clock
/// that only goes forward.
struct IconAbsence: Equatable {
    static let wait = 10.0
    /// Whether the icon has gone.
    private(set) var isGone = false
    /// Whether the session is locked, as logind last said.
    private(set) var isLocked = false
    /// Since when the icon has been gone with the session unlocked.
    private(set) var since: Double?

    mutating func iconWent(at now: Double) {
        guard !isGone else { return }
        isGone = true
        since = isLocked ? nil : now
    }

    mutating func iconCame() {
        isGone = false
        since = nil
    }

    mutating func lockChanged(isLocked locked: Bool, at now: Double) {
        guard locked != isLocked else { return }
        isLocked = locked
        since = isGone && !locked ? now : nil
    }

    /// When the window comes back, unless something changes first.
    var due: Double? { since.map { $0 + Self.wait } }

    func isDue(at now: Double) -> Bool {
        due.map { now >= $0 } ?? false
    }
}

/// Reqly's icon in the notification area, where your desktop shows one, with its menu: a
/// ``StatusNotifierItem`` and its ``DBusMenu`` on the session bus, while Settings › General says
/// to show it. While the icon shows, closing the live window hides it into the panel, which
/// goes on capturing, and Reqly runs on with no window: see ``App/closeWindow(_:)``. The icon
/// holds the application meanwhile.
///
/// When the watcher goes while Reqly hides in the panel, Reqly waits for it, and registers again
/// as soon as one comes back; if none has after 10 seconds while the session isn't locked, the
/// live window shows again: see ``IconAbsence``. One that came back in time but is slow to
/// answer, as GNOME's extension is until GNOME Shell has started, is waited for, up to the 25
/// seconds Reqly gives it.
@MainActor
final class Tray {
    unowned let app: App
    private(set) var item: StatusNotifierItem?
    /// Whether your session is locked, from logind, or a test run's stand-in for it.
    private(set) var lock: SessionLock
    private(set) var absence = IconAbsence()
    private var absenceCheck: Task<Void, Never>?
    /// Whether the icon holds the application, so it runs on with no window.
    private(set) var isHolding = false
    /// The token the panel sent for the window its click brings forward, until the click.
    private(set) var token: String?
    /// The traffic, as the live session last summed it up, read at most once a second.
    private var requests = 0
    private var bytes: Int64 = 0
    private var trafficPace = RateLimit(seconds: 1)
    /// How many times the traffic was read, for the self-check.
    private(set) var trafficReads = 0
    /// What the one-time notice said, each time, for the self-check.
    var said: [String] = []
    /// The update entry's words, and what choosing it does, when there's one.
    var update: (words: String, choose: @MainActor () -> Void)? {
        didSet { showState() }
    }

    init(app: App) {
        self.app = app
        lock = SessionLock(address: app.options.logindBus)
    }

    private var model: AppModel { app.model }

    /// Whether the icon shows: a watcher has it and a host shows icons.
    var showsIcon: Bool { item?.showsIcon ?? false }

    /// Follows the setting, the live session and the traffic, and shows the icon when the setting
    /// says so.
    func start() {
        model.observe { [weak self] in self?.modelChanged() }
        model.onTraffic = { [weak self] in self?.trafficChanged() }
        lock.onChange = { [weak self] in self?.lockChanged() }
        // Connects now, so a lock is heard as it comes.
        lock.read()
        modelChanged()
    }

    /// Takes the icon away at once, as Reqly quits, rather than after its close.
    func stop() {
        absenceCheck?.cancel()
        absenceCheck = nil
        item?.stop()
        item = nil
        model.notificationArea = .off
        release()
    }

    /// A stand-in for logind, on its own bus, in place of the one the tray follows, for the
    /// self-check; nil for the system bus.
    func followLock(at address: String?) {
        lock.close()
        lock = SessionLock(address: address)
        lock.onChange = { [weak self] in self?.lockChanged() }
        lock.read()
    }

    // MARK: - The icon

    private func modelChanged() {
        guard !app.isQuitting else { return }
        if model.settings.showsNotificationIcon != (item != nil) {
            model.settings.showsNotificationIcon ? showIcon() : hideIcon()
        }
        showState()
    }

    private func showIcon() {
        guard item == nil, let connection = app.sessionBus else { return }
        let menu = DBusMenu(connection: connection, layout: TrayMenu.layout(state))
        // The ID in use, a test run's own too; the glyph's name is the build's.
        let id = string(g_application_get_application_id(cast(app.application))) ?? App.id
        let icons = Icons.folder(environment: ProcessInfo.processInfo.environment)
        // A development build's says so, as its desktop file does, beside the package's.
        let item = StatusNotifierItem(
            connection: connection, id: id, title: Build.current.name, iconName: Icons.glyphName,
            iconThemePath: icons?.path ?? "", tooltip: TrayMenu.tooltip(state), menu: menu)
        menu.onClick = { [weak self] id, _ in self?.clicked(id) }
        menu.onAboutToShow = { [weak self] in self?.readTraffic() }
        item.onActivate = { [weak self] in self?.openReqly() }
        item.onToken = { [weak self] token in self?.token = token }
        item.onChange = { [weak self] in self?.itemChanged() }
        do {
            try item.start()
        } catch {
            AppLog.write("couldn't put Reqly's icon in the notification area: \(error.message)")
            return
        }
        self.item = item
        itemChanged()
    }

    /// The setting went off: the icon goes, and Reqly doesn't go on unseen, so the live window
    /// shows again if it hid in the panel, as on Windows.
    private func hideIcon() {
        absenceCheck?.cancel()
        absenceCheck = nil
        absence = IconAbsence()
        item?.stop()
        item = nil
        model.notificationArea = .off
        if app.hidesInPanel {
            app.presentLive(fromDesktop: true)
        }
        release()
    }

    private func itemChanged() {
        guard let item else { return }
        switch item.state {
        case .off: model.notificationArea = .off
        case .registering: break
        case .noWatcher, .registered(hostShows: false): model.notificationArea = .none
        case .registered(hostShows: true): model.notificationArea = .shows
        }
        if item.showsIcon {
            absence.iconCame()
            absenceCheck?.cancel()
            absenceCheck = nil
            if !isHolding {
                isHolding = true
                g_application_hold(cast(app.application))
            }
            readTraffic()
        } else if isHolding, item.state != .registering {
            absence.iconWent(at: Self.now())
            // Whether it went with a lock: GNOME's extension goes as the screen locks.
            lock.read { [weak self] _ in self?.lockChanged() }
            checkAbsence()
        }
    }

    private func lockChanged() {
        absence.lockChanged(isLocked: lock.isLocked, at: Self.now())
        checkAbsence()
    }

    /// Waits until the icon has been gone for 10 seconds of the session unlocked, then asks
    /// logind once more, and shows the live window if the session still isn't locked, unless a
    /// watcher that's back hasn't answered yet: its answer, as ``itemChanged()`` hears it, says
    /// whether the icon shows, or the window does.
    private func checkAbsence() {
        absenceCheck?.cancel()
        absenceCheck = nil
        guard let due = absence.due else { return }
        absenceCheck = Task { [weak self] in
            let wait = max(0, due - Self.now())
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000) + 10))
            guard !Task.isCancelled, let self else { return }
            lock.read { [weak self] _ in
                guard let self else { return }
                absence.lockChanged(isLocked: lock.isLocked, at: Self.now())
                if absence.isDue(at: Self.now()) {
                    guard item?.state != .registering else { return }
                    gaveUp()
                } else {
                    checkAbsence()
                }
            }
        }
    }

    /// No watcher came back in time: the live window shows again if Reqly hid in the panel, and
    /// the icon holds Reqly no more, though it still registers if a watcher comes.
    private func gaveUp() {
        let shows = app.hidesInPanel
        AppLog.write(
            "no notification area came back in \(Int(IconAbsence.wait)) seconds"
                + (shows ? ", so Reqly shows its window" : ""))
        absence = IconAbsence()
        absenceCheck = nil
        if shows {
            app.presentLive(fromDesktop: true)
        }
        release()
    }

    private func release() {
        guard isHolding else { return }
        isHolding = false
        g_application_release(cast(app.application))
    }

    private static func now() -> Double {
        ProcessInfo.processInfo.systemUptime
    }

    // MARK: - The menu

    private var state: TrayMenu.State {
        TrayMenu.State(
            capture: model.capture, port: model.port, couldntStart: model.capture == .stopped && model.problem != nil,
            sessionIsOpen: model.session != nil && !model.isOpening, requests: requests, bytes: bytes,
            kindsOn: model.rules.map(\.set.kindsOn), update: update?.words)
    }

    /// The menu and the tooltip as things are now.
    private func showState() {
        guard let item else { return }
        let state = state
        let layout = TrayMenu.layout(state)
        item.menu.update(layout, atOnce: TrayMenu.changesMoreThanTraffic(layout, from: item.menu.layout))
        item.tooltip = TrayMenu.tooltip(state)
    }

    /// The live session's rows changed: the traffic is read again, at most once a second, while
    /// the icon shows.
    private func trafficChanged() {
        guard showsIcon, let wait = trafficPace.changed(at: Self.now()) else { return }
        Task { [weak self] in
            if wait > 0 {
                try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
            }
            self?.readTraffic()
        }
    }

    /// Reads the traffic now, as the menu is about to open.
    private func readTraffic() {
        trafficPace.sent(at: Self.now())
        guard let session = model.session else { return }
        trafficReads += 1
        Task { [weak self] in
            let summary = await session.trafficSummary()
            guard let self else { return }
            requests = summary.total
            bytes = summary.bytes
            showState()
        }
    }

    /// A click on an entry. Those that bring a window forward take the token the panel sent
    /// first, as Plasma's and GNOME's do, or on X11, when none came, as from Cinnamon's, X's time
    /// as the click comes. The rule kinds switch whatever dialog shows in Reqly's windows, as the
    /// Mac's and Windows' panels switch them: the dialogs' wait is for keyboard shortcuts.
    private func clicked(_ id: Int32) {
        let token = self.token
        self.token = nil
        switch id {
        case TrayMenu.capture:
            switch TrayMenu.startsCapturing(onClickWhile: model.capture) {
            case true?: startCapturing(token: token)
            case false?: Task { await model.setCapturing(false) }
            case nil: break
            }
        case TrayMenu.breakpoints:
            app.switchRuleKind(.breakpoint)
        case TrayMenu.slowNetwork:
            app.switchRuleKind(.slowNetwork)
        case TrayMenu.decryptHTTPS:
            Self.keep(token)
            app.presentLive(fromDesktop: true)?.showHTTPSSettings()
        case TrayMenu.devices:
            Self.keep(token)
            app.showDevicesFromPanel()
        case TrayMenu.openReqly:
            Self.keep(token)
            app.presentLive(fromDesktop: true)
        case TrayMenu.settings:
            Self.keep(token)
            app.presentLive(fromDesktop: true)?.showGeneralSettings()
        case TrayMenu.update:
            Self.keep(token)
            update?.choose()
        case TrayMenu.quit:
            app.quit()
        default:
            break
        }
    }

    /// A click on the icon itself, as Cinnamon's left click and GNOME's middle click send: Reqly's
    /// live window comes forward.
    private func openReqly() {
        let token = self.token
        self.token = nil
        Self.keep(token)
        app.presentLive(fromDesktop: true)
    }

    /// Start Capturing, from the menu or the desktop file's action: capturing starts without the
    /// live window, the first-showing work first if it never showed. If it can't start, the
    /// live window comes forward with the click's `token`, so its status line says why.
    func startCapturing(token: String?) {
        Task {
            await model.startCapturingUnseen()
            guard !model.isCapturing, !app.isQuitting else { return }
            Self.keep(token)
            app.presentLive(fromDesktop: true)
        }
    }

    /// Keeps `token` for the window presented next, or on X11, with none, X's time now.
    private static func keep(_ token: String?) {
        if !(token.map { ActivationToken.keep($0) } ?? false) {
            ActivationToken.keepTimeNow()
        }
    }
}

extension App {
    /// Whether Reqly hides in the panel: the live window doesn't show, but it has shown, or
    /// capturing goes on without it, as a start from the panel's menu leaves it, or no window of
    /// Reqly's shows at all, as once the only file's window has closed and Stop Capturing came
    /// from the menu, as on Windows.
    var hidesInPanel: Bool {
        !(liveWindow?.isShowing ?? false)
            && (model.liveWindowHasShown || model.capture != .stopped || fileWindows.isEmpty)
    }

    /// Whether closing the live window hides it into the panel, which goes on capturing, rather
    /// than stopping capturing, and Reqly quitting with its last window: while the icon shows.
    var goesOnInPanel: Bool { !isQuitting && tray?.showsIcon == true }

    /// The live window hid into the panel: the first time, one notification says so, or a test
    /// run's log. It says Reqly goes on capturing only while it does, as on Windows. It's sent as
    /// Reqly's other notifications are, to the desktop's server where Reqly sends to it itself, and
    /// withdrawn with them as Reqly quits; its click brings the live window back.
    func sayItGoesOn() {
        guard !model.settings.hasSaidItGoesOn else { return }
        do {
            try model.changeSettings { $0.hasSaidItGoesOn = true }
        } catch {
            AppLog.write("couldn't save that Reqly said it goes on in the panel: \(error.localizedDescription)")
        }
        let notice = Attention(.stillRunning(isCapturing: model.isCapturing))
        tray?.said.append("\(notice.title). \(notice.body)")
        sendNotification(notice)
    }

    /// Devices… in the panel's menu: the Devices window alone, as the Mac's and Windows' panels open
    /// it, made if it isn't open, belonging to the live window, which stays as it is, hidden in
    /// the panel or not. Before the live window was ever made, as in a Reqly started with only a
    /// file, the live window shows first, as Devices in the main menu shows it.
    func showDevicesFromPanel() {
        guard !isQuitting else { return }
        guard let liveWindow else {
            presentLive(fromDesktop: true)?.showDevices()
            return
        }
        liveWindow.showDevices()
    }

    /// The desktop file's Start Capturing, `app.start-capturing`, which a later launch with
    /// `--start-capturing` sends the Reqly that runs, with the token the desktop gave it, as the
    /// panel's menu does it: with the icon, capturing starts and the window stays as it is;
    /// without one, the live window shows, as a launch shows it, and capturing starts. Either way
    /// the desktop hears that the launch is done, as with the icon no window may show.
    func startCapturingFromDesktop() {
        guard !isQuitting else { return }
        defer { ActivationToken.launchIsDone() }
        if let tray, tray.showsIcon {
            tray.startCapturing(token: nil)
            return
        }
        presentLive(fromDesktop: true)
        Task { await model.startCapturingUnseen() }
    }
}

/// The tray's words that aren't the menu's.
enum TrayWords {
    /// The one-time notice, after "Reqly is still running".
    static func goesOn(isCapturing: Bool) -> String {
        (isCapturing ? "It goes on capturing. " : "") + "To open it again or quit it, use its icon in your panel."
    }

    /// Settings › General's row, when no notification area shows.
    static let noNotificationArea =
        "Your desktop shows no notification area, so closing Reqly's window quits Reqly. On GNOME, the AppIndicator "
        + "extension adds one."
}
