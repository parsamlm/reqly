import CGtk
import Capture
import CoreInterface
import DeviceBridge
import Foundation
import GtkBinding
import LinuxApps

/// The Devices window, as the Mac's, without its simulators: Phones and Tablets, and Android
/// Emulators, two pages under a view switcher in the header bar, which goes to a bar at the
/// window's bottom when it's narrower than 550 sp. It belongs to the live window, beside it and
/// closed as it hides, and works on the live session. While the Phones and Tablets page shows,
/// the devices and this computer's addresses are read again every 5 s, as it may join another
/// network; while the Android Emulators page shows, adb is asked again every 10 s, as an emulator
/// that's starting up is ready a little later. Both pages' Your Android App… opens one dialog,
/// which the window keeps.
@MainActor
final class DevicesWindow: SecondaryWindow, ShowsAttention {
    /// The window's pages.
    enum Page: String, CaseIterable {
        case phones, emulators

        var title: String {
            switch self {
            case .phones: DeviceWords.phonesTitle
            case .emulators: DeviceWords.emulatorsTitle
            }
        }

        var icon: String {
            switch self {
            case .phones: "phone-symbolic"
            case .emulators: "computer-symbolic"
            }
        }
    }

    unowned let app: App
    let window: Widget
    let stack: OpaquePointer
    /// The tabs in the header bar, and the window's title, which shows in their place while
    /// they're in the bar at the bottom.
    let switcher: Widget
    let switcherBar: Widget
    let narrow: OpaquePointer
    /// Gives the keyboard's focus back to the widget that had it as the window's breakpoint
    /// changes, which takes it away for a frame, or for a tab, the chosen tab where the tabs are
    /// now.
    private var keptFocus: BreakpointFocus?
    let phones: PhonesPage
    let emulators: EmulatorsPage
    /// Your Android App…, once it has opened.
    private(set) var androidApp: AndroidAppDialog?
    let toasts: Widget
    private var observer: Int?
    private var httpsObserver: Int?
    /// Reading the devices or adb again, while a page shows.
    private var timer: UInt32?
    private var emulatorsState = EmulatorsPage.State()
    /// Whether the latest refresh of the emulators has been answered.
    private var refreshing: Task<Void, Never>?
    private(set) var isGone = false
    /// For checks: the devices and adb aren't read again on their own, as the window shows or a page
    /// does, or every few seconds, so what a check shows stays.
    var pausesRefresh = false {
        didSet { schedule() }
    }

    init(app: App) {
        self.app = app
        window = adw_application_window_new(cast(app.application))
        gtk_window_set_icon_name(cast(window), App.id)
        gtk_window_set_title(cast(window), DeviceWords.windowTitle)
        gtk_window_set_default_size(cast(window), 880, 680)
        gtk_widget_set_size_request(window, 360, 294)

        phones = PhonesPage()
        emulators = EmulatorsPage()
        stack = cast(adw_view_stack_new())
        for (page, widget) in [(Page.phones, phones.widget), (.emulators, emulators.page)] {
            adw_view_stack_add_titled_with_icon(stack, widget, page.rawValue, page.title, page.icon)
        }

        // As the details' tabs: libadwaita 1.7's inline switcher, made for a header bar, or the
        // view switcher before it.
        typealias New = @convention(c) () -> Widget?
        typealias SetStack = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
        if LibraryVersion.adwaita(atLeast: 7), let new = Newer.lookup("adw_inline_view_switcher_new", as: New.self),
            let setStack = Newer.lookup("adw_inline_view_switcher_set_stack", as: SetStack.self), let made = new()
        {
            switcher = made
            setStack(raw(made), raw(stack))
        } else {
            switcher = adw_view_switcher_new()
            adw_view_switcher_set_stack(cast(switcher), stack)
            adw_view_switcher_set_policy(cast(switcher), ADW_VIEW_SWITCHER_POLICY_WIDE)
        }
        // The tabs, or the window's title while they're at the bottom: both stay in the header
        // bar, and the breakpoint shows one, as GTK 4.14 warns as a widget screen readers have
        // read is put in place again.
        let title = adw_window_title_new(DeviceWords.windowTitle, nil)!
        gtk_widget_set_visible(title, 0)
        let titles = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_box_append(cast(titles), title)
        gtk_box_append(cast(titles), switcher)
        let header = adw_header_bar_new()!
        adw_header_bar_set_title_widget(cast(header), titles)
        switcherBar = adw_view_switcher_bar_new()
        adw_view_switcher_bar_set_stack(cast(switcherBar), stack)

        // Toasts over the pages only, so they never cover the tabs at the bottom.
        toasts = adw_toast_overlay_new()
        adw_toast_overlay_set_child(cast(toasts), cast(stack))
        let toolbar = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(toolbar), header)
        adw_toolbar_view_set_content(cast(toolbar), toasts)
        adw_toolbar_view_add_bottom_bar(cast(toolbar), switcherBar)
        adw_application_window_set_content(cast(window), toolbar)

        // Two tabs and the window's buttons fit from about 500 pixels; narrower, the code goes
        // over its words too, and a device's or an emulator's buttons under its words.
        narrow = adw_breakpoint_new(adw_breakpoint_condition_parse("max-width: 550sp"))!
        let setters: [(Widget, String, Bool)] = [
            (switcherBar, "reveal", true), (switcher, "visible", false), (title, "visible", true),
        ]
        for (object, property, value) in setters {
            Value.bool(value).with { adw_breakpoint_add_setter(narrow, cast(object), property, $0) }
        }
        adw_application_window_add_breakpoint(cast(window), narrow)
        // The tab that had it hides as the tabs move: the chosen page's tab, where they are now,
        // has it instead, as in the details.
        let tabs = [switcher, switcherBar]
        keptFocus = BreakpointFocus(
            window: window,
            instead: { focus in
                guard tabs.contains(where: { focus == $0 || gtk_widget_is_ancestor(focus, $0) != 0 }) else {
                    return nil
                }
                return tabs.lazy.compactMap { DetailsPane.chosenTab(in: $0) }.first
            })
        for (signal, isNarrow) in [("apply", true), ("unapply", false)] {
            connect(narrow, signal) { [weak self] in
                self?.phones.narrow(isNarrow)
                self?.emulators.narrow(isNarrow)
            }
        }

        phones.onAllow = { [weak self] allows in self?.allow(allows) }
        phones.onDecide = { [weak self] request, allows in self?.decide(request, allows: allows) }
        phones.onForget = { [weak self] device in self?.forget(device) }
        phones.onStartCapturing = { [weak self] in self?.startCapturing() }
        phones.onCopied = { [weak self] in self?.toast("Copied") }
        phones.onAndroidApp = { [weak self] in self?.showAndroidApp() }
        emulators.onRefresh = { [weak self] in self?.refreshEmulators() }
        emulators.onUseReqly = { [weak self] emulator, uses in self?.setUsesReqly(emulator, uses) }
        emulators.onCopyCertificate = { [weak self] emulator in self?.copyCertificate(to: emulator) }
        emulators.onCopied = { [weak self] in self?.toast("Copied") }
        emulators.onAndroidApp = { [weak self] in self?.showAndroidApp() }

        connect(stack, "notify::visible-child-name") { [weak self] in self?.schedule() }
        connect(window, "map") { [weak self] in self?.schedule() }
        connect(window, "unmap") { [weak self] in self?.schedule() }
        connect(window, "destroy") { [weak self] in self?.gone() }
        observer = app.model.observe { [weak self] in self?.update() }
        httpsObserver = app.model.https.observe { [weak self] in self?.update() }
        update()
    }

    /// Shows the window, or brings it to the front, on `page`, or the one it showed.
    func present(on page: Page? = nil) {
        if let page {
            adw_view_stack_set_visible_child_name(stack, page.rawValue)
        }
        app.bringForward(window)
    }

    /// The page that shows.
    var page: Page {
        string(adw_view_stack_get_visible_child_name(stack)).flatMap(Page.init(rawValue:)) ?? .phones
    }

    /// A device that waits shows in Waiting for You, while the Phones and Tablets page shows.
    func shows(_ attention: Attention) -> Bool {
        guard case .deviceWaiting = attention.subject else { return false }
        return page == .phones
    }

    /// Says `words` in a toast, which screen readers hear, over the pages, with `button`, if any.
    func toast(
        _ words: String, button: String? = nil, isUrgent: Bool = false, onButton: (@MainActor () -> Void)? = nil
    ) {
        guard !isGone else { return }
        DetailsBlocks.toast(words, from: toasts, button: button, isUrgent: isUrgent, onButton: onButton)
    }

    /// Shows Your Android App… over the window, made the first time.
    func showAndroidApp() {
        guard !isGone else { return }
        let dialog = androidApp ?? makeAndroidApp()
        androidApp = dialog
        dialog.present(over: window)
    }

    private func makeAndroidApp() -> AndroidAppDialog {
        let made = AndroidAppDialog()
        connect(made.dialog, "closed") { [weak self] in self?.keepFocusAfterAndroidApp() }
        return made
    }

    /// Once Your Android App has closed, the focus on what shows: libadwaita gives it back to the
    /// button that opened it, even once it's hidden, as Phones and Tablets' is once the 5 s refresh
    /// finds no address, or devices are turned off. Then it goes to Allow Devices on This Network,
    /// as when the devices that wait have gone.
    private func keepFocusAfterAndroidApp() {
        idle { [weak self] in
            guard let self, !isGone, visibleDialog(over: window) == nil else { return false }
            let focus = gtk_root_get_focus(cast(window))
            if focus.map({ gtk_widget_get_mapped($0) == 0 }) ?? true {
                let button = page == .phones ? phones.androidAppButton : emulators.androidAppButton
                gtk_widget_grab_focus(gtk_widget_get_mapped(button) != 0 ? button : phones.allowRow)
            }
            return false
        }
    }

    /// The window went: it hears the app no more, and reads nothing more.
    private func gone() {
        isGone = true
        if let observer {
            app.model.stopObserving(observer)
        }
        if let httpsObserver {
            app.model.https.stopObserving(httpsObserver)
        }
        observer = nil
        httpsObserver = nil
        if let timer {
            g_source_remove(timer)
        }
        timer = nil
        refreshing?.cancel()
    }

    // MARK: - What the pages show

    private func update() {
        guard !isGone else { return }
        let model = app.model
        phones.update(phonesState)
        emulatorsState.isCapturing = model.isCapturing
        emulatorsState.port = model.port
        emulatorsState.hasCertificate = model.https.state?.certificate != nil
        emulators.show(emulatorsState)
    }

    /// The Phones and Tablets page's state, from the app's model.
    var phonesState: PhonesPage.State {
        let model = app.model
        var devices = model.devices
        if let allowsPending {
            devices?.allowsNetworkDevices = allowsPending
        }
        var waiting = model.devices?.waiting ?? []
        // A device the latest event named, which the devices read last didn't have yet.
        if let device = model.waitingDevice, !waiting.contains(where: { $0.id == device.id }) {
            waiting.append(DevicesBook.Request(id: device.id, address: device.address))
        }
        return PhonesPage.State(
            devices: devices, waiting: waiting, isCapturing: model.isCapturing,
            captureIsBusy: model.capture == .starting || model.capture == .stopping, port: model.port,
            certificateName: model.https.state?.certificate != nil ? model.https.state?.certificateName : nil,
            ufwIsOn: ufwIsOn)
    }

    /// Whether ufw is on, as its file said when the devices were last read.
    private var ufwIsOn = false

    /// Reads the devices or adb again now and every so often, for the page that shows, while the
    /// window shows.
    private func schedule() {
        if let timer {
            g_source_remove(timer)
            self.timer = nil
        }
        guard !isGone, !pausesRefresh, gtk_widget_get_mapped(window) != 0 else { return }
        let page = page
        switch page {
        case .phones: refreshDevices()
        case .emulators: refreshEmulators()
        }
        timer = timeout(page == .phones ? 5000 : 10_000) { [weak self] in
            guard let self, !isGone else { return false }
            switch page {
            case .phones: refreshDevices()
            case .emulators: refreshEmulators()
            }
            return true
        }
    }

    // MARK: - Phones and tablets

    /// Reads the devices again, with this computer's addresses, and whether ufw is on.
    func refreshDevices() {
        guard let session = app.model.session else { return }
        Task {
            let ufw = await Task.detached { Ufw.isEnabled() }.value
            let state = await session.devices()
            guard !isGone else { return }
            ufwIsOn = ufw
            app.model.devicesChanged(state)
        }
    }

    /// Whether devices on the network are allowed, as you last turned the switch, until the live
    /// session has answered, so the switch doesn't flip back meanwhile, as the setting, saved first,
    /// changes the window, or the devices read again before the session has them.
    private var allowsPending: Bool?
    /// How many times the switch was turned, so only the latest answer ends ``allowsPending``.
    private var allowsTurns = 0

    private func allow(_ allows: Bool) {
        guard let session = app.model.session else { return }
        allowsPending = allows
        allowsTurns += 1
        let turn = allowsTurns
        do {
            try app.model.changeSettings { $0.allowsNetworkDevices = allows }
        } catch {
            AppLog.write("couldn't save whether devices on the network are allowed: \(error)")
        }
        Task {
            let state = await session.setAllowsNetworkDevices(allows)
            if turn == allowsTurns {
                allowsPending = nil
            }
            app.model.devicesChanged(state)
        }
    }

    private func decide(_ request: DevicesBook.Request, allows: Bool) {
        guard let session = app.model.session else { return }
        Task {
            let state = await session.decideDevice(request.id, allow: allows)
            app.model.devicesChanged(state)
        }
    }

    private func forget(_ device: DevicesState.Known) {
        guard let session = app.model.session else { return }
        Task {
            let state = await session.forgetDevice(device.id)
            app.model.devicesChanged(state)
            toast("Reqly asks again the next time “\(DeviceWords.name(of: device))” connects.")
        }
    }

    private func startCapturing() {
        Task { await app.model.setCapturing(true) }
    }

    // MARK: - Android emulators

    /// Asks adb which emulators run, unless it's being asked already or the window has gone.
    func refreshEmulators() {
        guard !isGone, let session = app.model.session, refreshing == nil else { return }
        emulatorsState.isRefreshing = true
        update()
        refreshing = Task {
            let found = await session.emulators(port: app.model.port)
            refreshing = nil
            guard !isGone else { return }
            emulatorsState.emulators = found
            emulatorsState.isRefreshing = false
            update()
        }
    }

    private func setUsesReqly(_ emulator: AndroidEmulator, _ uses: Bool) {
        let port = app.model.port
        change(emulator) { session throws(Problem) in
            try await session.setEmulatorUsesReqly(serial: emulator.id, isOn: uses, port: port)
        }
    }

    private func copyCertificate(to emulator: AndroidEmulator) {
        guard let certificate = app.model.https.state?.certificate else { return }
        change(emulator) { session throws(Problem) in
            try await session.copyCertificateToEmulator(serial: emulator.id, certificate: certificate)
        }
    }

    /// Changes `emulator` with `body`, with a spinner meanwhile, then asks adb again; what
    /// happened goes under the emulator, and screen readers hear it.
    private func change(
        _ emulator: AndroidEmulator, _ body: @escaping (SessionHost) async throws(Problem) -> CheckResult
    ) {
        guard let session = app.model.session, !emulatorsState.busy.contains(emulator.id) else { return }
        emulatorsState.busy.insert(emulator.id)
        emulatorsState.notes[emulator.id] = nil
        update()
        Task {
            let note: String?
            do {
                let result = try await body(session)
                note = result.problem ?? result.note
            } catch let problem as Problem {
                note = problem.code == .notAvailable ? EmulatorWords.adbMissing : problem.message
            } catch {
                note = error.localizedDescription
            }
            guard !isGone else { return }
            emulatorsState.busy.remove(emulator.id)
            emulatorsState.notes[emulator.id] = note
            if let note {
                toast(note)
            }
            // What the emulator does now.
            await refreshing?.value
            refreshEmulators()
            await refreshing?.value
            guard !isGone, let row = emulatorsState.emulators?.emulators.first(where: { $0.emulator.id == emulator.id })
            else { return }
            if note == nil {
                announce(
                    window, "\(row.emulator.name): \(EmulatorWords.status(of: row.emulator, usesReqly: row.usesReqly))")
            }
        }
    }
}

extension App {
    /// The Devices window, while it's open.
    var devicesWindow: DevicesWindow? {
        secondaries.lazy.compactMap { $0 as? DevicesWindow }.first
    }
}
