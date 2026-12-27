import AppSetup
import CGtk
import Foundation
import GtkBinding

extension SettingsDialog {
    /// The ports Reqly can listen on, as on the Mac and Windows: the ones above the well-known
    /// ports.
    static let ports = 1024...65535

    /// Settings › General: the port Reqly captures on, whether capturing starts when Reqly opens,
    /// and which of your desktop's proxy settings it changes, then whether Reqly's icon shows in
    /// the notification area, and Updates. Each change is saved at once, but a port a reverse
    /// proxy listens on, which Reqly refuses, as the Mac does.
    func generalPage() -> Widget {
        let page = adw_preferences_page_new()!
        adw_preferences_page_set_title(cast(page), "General")
        adw_preferences_page_set_name(cast(page), "general")
        adw_preferences_page_set_icon_name(cast(page), "preferences-system-symbolic")
        let capture = adw_preferences_group_new()!
        adw_preferences_group_set_title(cast(capture), "Capture")
        adw_preferences_group_set_description(cast(capture), proxyDescription())

        let port = adw_spin_row_new_with_range(Double(Self.ports.lowerBound), Double(Self.ports.upperBound), 1)!
        adw_preferences_row_set_title(cast(port), "Port")
        adw_spin_row_set_numeric(cast(port), 1)
        // A number out of range goes back to the port before, rather than to the nearest one.
        adw_spin_row_set_update_policy(cast(port), GTK_UPDATE_IF_VALID)
        adw_spin_row_set_value(cast(port), Double(model.settings.proxyPort))
        showPort(port, problem: nil)
        // Each check counts up, so only the latest answer shows.
        let checks = CheckCount()
        connect(port, "changed") { [weak self] in
            guard let self else { return }
            let check = checks.next()
            let text = string(gtk_editable_get_text(cast(port))) ?? ""
            if let problem = ConnectionWords.portProblem(text, ports: Self.ports) {
                showPort(port, problem: problem)
                return
            }
            showPort(port, problem: nil)
            // A reverse proxy may listen on it, as only the live session knows.
            checkPort(text) { [weak self] _, problem in
                guard checks.value == check, let problem else { return }
                self?.showPort(port, problem: problem)
            }
        }
        connect(port, "notify::value") { [weak self] in
            guard let self else { return }
            let check = checks.next()
            let value = Int(adw_spin_row_get_value(cast(port)))
            // A port no reverse proxy has, as the live session last said, is saved at once; for
            // another, the session's own check says why Reqly can't use it.
            let isTaken = model.connections?.reverseProxies.contains { $0.proxy.localPort == value } ?? false
            guard isTaken else {
                save { $0.proxyPort = value }
                showPort(port, problem: nil)
                return
            }
            checkPort(String(value)) { [weak self] usable, problem in
                guard checks.value == check else { return }
                if usable != nil {
                    self?.save { $0.proxyPort = value }
                }
                self?.showPort(port, problem: problem)
            }
        }
        adw_preferences_group_add(cast(capture), port)

        let starts = adw_switch_row_new()!
        adw_preferences_row_set_title(cast(starts), "Start Capturing When Reqly Opens")
        adw_switch_row_set_active(cast(starts), cBool(model.settings.startsCapturingOnLaunch))
        connect(starts, "notify::active") { [weak self] in
            let isOn = adw_switch_row_get_active(cast(starts)) != 0
            self?.save { $0.startsCapturingOnLaunch = isOn }
        }
        adw_preferences_group_add(cast(capture), starts)

        adw_preferences_page_add(cast(page), cast(capture))
        adw_preferences_page_add(cast(page), cast(notificationAreaGroup()))
        let updates = UpdatesGroup(updates: model.updates, store: model, opensLinks: !model.options.isTestRun) {
            [weak self] text in self?.toast(text)
        }
        updatesGroup = updates
        adw_preferences_page_add(cast(page), cast(updates.group))
        model.observe { updates.show() }
        // Each time Settings opens: capturing may have started on another port since, and apt
        // may have installed a newer Reqly, which Updates shows once dpkg-query has said so.
        whenPresented { [weak self] in
            guard let self else { return }
            adw_preferences_group_set_description(cast(capture), proxyDescription())
            adw_spin_row_set_value(cast(port), Double(model.settings.proxyPort))
            showPort(port, problem: nil)
            Task { [updates = model.updates] in await updates.refresh() }
            updates.show()
        }
        return page
    }

    /// The title of the switch for the notification area's icon, as Windows' row has it, in a
    /// group of its own.
    static let notificationAreaTitle = "Show Reqly in the Notification Area"

    /// The switch for the notification area's icon, on at first, as on Windows and the Mac. While
    /// it's on and no notification area shows, its subtitle says why closing Reqly's window quits
    /// Reqly, and it changes as one comes or goes.
    private func notificationAreaGroup() -> Widget {
        let group = adw_preferences_group_new()!
        let row = adw_switch_row_new()!
        adw_preferences_row_set_title(cast(row), Self.notificationAreaTitle)
        adw_switch_row_set_active(cast(row), cBool(model.settings.showsNotificationIcon))
        connect(row, "notify::active") { [weak self] in
            let isOn = adw_switch_row_get_active(cast(row)) != 0
            guard let self, isOn != model.settings.showsNotificationIcon else { return }
            save { $0.showsNotificationIcon = isOn }
        }
        adw_preferences_group_add(cast(group), row)
        // As the setting and the notification area change elsewhere. libadwaita leaves a subtitle
        // that doesn't change as it is.
        let show: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            let isOn = model.settings.showsNotificationIcon
            if (adw_switch_row_get_active(cast(row)) != 0) != isOn {
                adw_switch_row_set_active(cast(row), cBool(isOn))
            }
            adw_action_row_set_subtitle(
                cast(row), isOn && model.notificationArea == .none ? TrayWords.noNotificationArea : "")
        }
        model.observe(show)
        show()
        return group
    }

    /// Which of your desktop's proxy settings capturing changes, as Windows' "Your network
    /// settings" says it.
    func proxyDescription() -> String {
        guard let settings = model.desktopProxy.partsToChange.settings else {
            return "This copy of Reqly doesn't change your proxy settings, so it captures only the apps you point at "
                + "127.0.0.1, port \(model.port)."
        }
        return "While capturing, Reqly points \(settings) at itself, and puts yours back when you stop, even if it "
            + "quits unexpectedly."
    }

    /// The port row's subtitle: what the port is for, why what you typed isn't one, or when a new
    /// port takes over from the one Reqly captures on.
    private func showPort(_ row: Widget, problem: String?) {
        let subtitle: String
        if let problem {
            subtitle = problem
            gtk_widget_add_css_class(row, "error")
        } else {
            gtk_widget_remove_css_class(row, "error")
            // Capturing keeps the port it started on until it starts again.
            let next = model.options.port ?? model.settings.proxyPort
            if let listening = model.listeningPort, listening != next {
                subtitle = "Reqly uses port \(next) the next time you start capturing."
            } else {
                subtitle = "Reqly listens on this port on your computer. Change it if another app already uses it."
            }
        }
        adw_action_row_set_subtitle(cast(row), subtitle)
    }

    /// Asks the live session whether Reqly can capture on the port typed, a number from 1024 to
    /// 65535 that no reverse proxy uses, as the Mac checks it, then runs `body` with the port, or
    /// with why not. Before the session has opened, only the number is checked.
    private func checkPort(_ text: String, _ body: @escaping @MainActor (Int?, String?) -> Void) {
        guard let session = model.session else {
            let problem = ConnectionWords.portProblem(text, ports: Self.ports)
            body(problem == nil ? Int(text.trimmingCharacters(in: .whitespaces)) : nil, problem)
            return
        }
        Task {
            let checked = await session.checkProxyPort(text)
            body(checked.port, checked.problem)
        }
    }

    private func save(_ change: (inout AppSettings) -> Void) {
        do {
            try model.changeSettings(change)
        } catch {
            toast("Reqly couldn't save its settings. \(error.localizedDescription)")
        }
    }
}

/// Settings › General's Updates, as the Mac's: the switch for checking once a day, this copy's
/// version with what the latest check found, and Check Now. Once a newer version is out, how it
/// gets installed: by the system's updates, with the commands that do it by hand and the system's
/// software updater, while apt has Reqly's repository; otherwise its download, on its release's
/// page, and how to turn Reqly's updates through apt on. Once apt has installed it, only that it's
/// installed. A test run, `opensLinks` false, opens no page and no program: it notes each instead,
/// for the self-check, which builds groups of its own for its own checks.
@MainActor
final class UpdatesGroup {
    let group: Widget
    let switchRow: Widget
    let versionRow: Widget
    let checkNow: Widget
    /// The source is on: the system's updates install it.
    let systemRow: Widget
    let copyButton: Widget
    let updaterButton: Widget
    /// The source is off or missing: the download, and the install page.
    let offRow: Widget
    let downloadButton: Widget
    let linkRow: Widget
    /// What a test run would have opened: addresses, and the updater's command.
    private(set) var opened: [String] = []
    private let updates: UpdatesModel
    private unowned let store: any UpdateSettings
    private let opensLinks: Bool
    private let toast: @MainActor (String) -> Void

    init(
        updates: UpdatesModel, store: any UpdateSettings, opensLinks: Bool,
        toast: @escaping @MainActor (String) -> Void
    ) {
        self.updates = updates
        self.store = store
        self.opensLinks = opensLinks
        self.toast = toast
        group = adw_preferences_group_new()!
        adw_preferences_group_set_title(cast(group), "Updates")

        switchRow = adw_switch_row_new()!
        adw_preferences_row_set_title(cast(switchRow), UpdateWords.switchTitle)
        adw_action_row_set_subtitle(cast(switchRow), UpdateWords.switchSubtitle)
        adw_switch_row_set_active(cast(switchRow), cBool(store.settings.checksForUpdates))
        versionRow = HTTPSWidgets.row(UpdateWords.version(updates.setup.version), updates.words)
        checkNow = HTTPSWidgets.suffixButton(UpdateWords.checkNow)
        adw_action_row_add_suffix(cast(versionRow), checkNow)

        systemRow = HTTPSWidgets.row(UpdateWords.systemInstalls, UpdateWords.orRun)
        copyButton = HTTPSWidgets.copyButton(UpdateWords.command, label: "Copy the commands") { toast("Copied") }
        updaterButton = HTTPSWidgets.suffixButton(UpdateWords.openUpdater)
        adw_action_row_add_suffix(cast(systemRow), copyButton)
        adw_action_row_add_suffix(cast(systemRow), updaterButton)

        offRow = HTTPSWidgets.row(UpdateWords.sourceIsOff)
        downloadButton = HTTPSWidgets.suffixButton("")
        gtk_widget_add_css_class(downloadButton, "suggested-action")
        adw_action_row_add_suffix(cast(offRow), downloadButton)
        linkRow = HTTPSWidgets.row(UpdateWords.howToTurnOn, "reqly.net/docs/install")
        let external = gtk_image_new_from_icon_name("adw-external-link-symbolic")!
        adw_action_row_add_suffix(cast(linkRow), external)
        gtk_list_box_row_set_activatable(cast(linkRow), 1)

        for row in [switchRow, versionRow, systemRow, offRow, linkRow] {
            adw_preferences_group_add(cast(group), row)
        }
        connect(switchRow, "notify::active") { [weak self] in self?.switched() }
        connect(checkNow, "clicked") { [weak self] in self?.check() }
        connect(updaterButton, "clicked") { [weak self] in self?.openUpdater() }
        connect(downloadButton, "clicked") { [weak self] in
            guard let self, let version = updates.available else { return }
            open(UpdateWords.releasePage(version))
        }
        connect(linkRow, "activated") { [weak self] in self?.open(UpdateWords.installPage) }
        show()
    }

    /// Shows what the update check knows now.
    func show() {
        let isOn = store.settings.checksForUpdates
        if (adw_switch_row_get_active(cast(switchRow)) != 0) != isOn {
            adw_switch_row_set_active(cast(switchRow), cBool(isOn))
        }
        adw_action_row_set_subtitle(cast(versionRow), updates.words)
        gtk_widget_set_visible(checkNow, cBool(updates.canCheck))
        gtk_widget_set_sensitive(checkNow, cBool(!updates.isChecking))
        let found = updates.installed == nil ? updates.available : nil
        let sourceIsOn = updates.source == .on
        gtk_widget_set_visible(systemRow, cBool(found != nil && sourceIsOn))
        gtk_widget_set_visible(updaterButton, cBool(updates.softwareUpdater != nil))
        gtk_widget_set_visible(offRow, cBool(found != nil && !sourceIsOn))
        gtk_widget_set_visible(linkRow, cBool(found != nil && !sourceIsOn))
        if let found {
            gtk_button_set_label(cast(downloadButton), UpdateWords.download(found))
        }
    }

    private func switched() {
        let isOn = adw_switch_row_get_active(cast(switchRow)) != 0
        guard isOn != store.settings.checksForUpdates else { return }
        do {
            try store.changeSettings { $0.checksForUpdates = isOn }
        } catch {
            toast("Reqly couldn't save its settings. \(error.localizedDescription)")
        }
        updates.reschedule()
    }

    /// Check Now. The button turns insensitive while the check runs, which gives the keyboard's
    /// focus to nothing, so once the check is done the focus goes back to it, or to its row once
    /// the button has gone, as when a newer version is installed, unless it has moved elsewhere
    /// meanwhile. Screen readers hear what the check found, which only the row's words show.
    func check() {
        let root = gtk_widget_get_root(checkNow)
        let hadFocus = root.map { gtk_root_get_focus($0) == checkNow } ?? false
        Task { [weak self, updates] in
            await updates.check()
            guard let self else { return }
            if hadFocus, let dialog = gtk_widget_get_ancestor(group, adw_dialog_get_type()), !hasFocus(inside: dialog) {
                let canFocus = gtk_widget_get_visible(checkNow) != 0 && gtk_widget_get_sensitive(checkNow) != 0
                refocus(canFocus ? checkNow : versionRow, in: dialog)
            }
            announce(versionRow, updates.words)
        }
    }

    /// As Settings opens on General to show the update: the keyboard's focus goes to this copy's
    /// version row, which brings Updates into view in a short window, and screen readers start
    /// there, once the dialog has its own focus, which libadwaita gives it in its second frame or a
    /// frame or two later. Check for Updates…, a new version's notification and the panel's update
    /// entry each do this.
    func focusVersion() {
        guard let dialog = gtk_widget_get_ancestor(group, adw_dialog_get_type()) else { return }
        var frames = 0
        tick(dialog) { [weak self] in
            frames += 1
            guard let self, frames <= 60 else { return false }
            guard frames >= 3, hasFocus(inside: dialog) else { return true }
            refocus(versionRow, in: dialog)
            return false
        }
    }

    /// Check for Updates…, as Settings opens on General: the focus on this copy's version row, as
    /// ``focusVersion()`` gives it, and a check, where this copy checks, as Check Now does, so
    /// screen readers hear what the check found. The row, rather than Check Now, as the button is
    /// insensitive while the check runs.
    func checkFromMenu() {
        focusVersion()
        if updates.canCheck {
            check()
        }
    }

    /// Opens `address` in your browser, as GTK's launcher does: through the portal, or GIO.
    private func open(_ address: String) {
        guard opensLinks else {
            opened.append(address)
            AppLog.write("a test run opens no page: \(address)")
            return
        }
        guard let launcher = gtk_uri_launcher_new(address) else { return }
        let window: UnsafeMutablePointer<GtkWindow>? = gtk_widget_get_root(group).map { cast($0) }
        let (callback, context) = whenReady { [weak self] source, result in
            var error: UnsafeMutablePointer<GError>?
            if gtk_uri_launcher_launch_finish(cast(source), result, &error) == 0 {
                AppLog.write("couldn't open \(address): \(message(error))")
                self?.toast("Reqly couldn't open \(address).")
            }
            g_object_unref(raw(launcher))
        }
        gtk_uri_launcher_launch(launcher, window, nil, callback, context)
    }

    /// Opens the system's software updater, which tells your desktop it's starting.
    private func openUpdater() {
        guard let command = updates.softwareUpdater else { return }
        let line = command.joined(separator: " ")
        guard opensLinks else {
            opened.append(line)
            AppLog.write("a test run opens no program: \(line)")
            return
        }
        var error: UnsafeMutablePointer<GError>?
        // G_APP_INFO_CREATE_SUPPORTS_STARTUP_NOTIFICATION, which Swift doesn't see by its name.
        let supportsStartupNotification = GAppInfoCreateFlags(rawValue: 1 << 2)
        guard
            let app = g_app_info_create_from_commandline(
                line, UpdateWords.openUpdater, supportsStartupNotification, &error)
        else {
            AppLog.write("couldn't start \(line): \(message(error))")
            toast("Reqly couldn't open the software updater.")
            return
        }
        defer { g_object_unref(raw(app)) }
        let context = gtk_widget_get_display(group).flatMap { gdk_display_get_app_launch_context($0) }
        defer {
            if let context { g_object_unref(raw(context)) }
        }
        if g_app_info_launch(app, nil, context.map { cast($0) }, &error) == 0 {
            AppLog.write("couldn't start \(line): \(message(error))")
            toast("Reqly couldn't open the software updater.")
        }
    }
}
