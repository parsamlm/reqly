import CGtk
import Foundation
import GtkBinding
import LinuxDesktop
import ReqlyBuild
import ReqlyModel

extension SelfCheck {
    /// The notification area's icon and its menu, with a stand-in for a panel on the session bus
    /// while the part runs, and one for logind on a bus of its own.
    static let trayParts: [Part] = [
        Part(name: "tray", seconds: 120) { try await $0.checkTray() }
    ]

    /// The parts the tray part runs in copies of Reqly: started with only a file, while its
    /// stand-in serves a panel, or with a stand-in of their own once it has gone; and one under an
    /// ID of its own, which a later launch hands Start Capturing.
    static let trayCopyParts: [Part] = [
        Part(name: "tray-unseen") { try await $0.checkTrayUnseen() },
        Part(name: "tray-first-showing") { try await $0.checkTrayFirstShowing() },
        Part(name: "tray-launch") { try await $0.checkTrayLaunch() },
        Part(name: "tray-no-window") { try await $0.checkTrayNoWindow() },
    ]

    /// An entry of the menu as a panel reads it, from the properties it gives.
    struct TrayEntry: Equatable, Sendable {
        var id: Int32
        var label: String?
        var type: String?
        var isEnabled = true
        var toggleType: String?
        var toggleState: Int32?
        var childrenDisplay: String?
    }

    /// Before a panel, none shows, and Settings says why closing quits; then, with the stand-in
    /// for one, the icon and its menu as GNOME's extension, Plasma and Cinnamon read and click
    /// them, with the traffic and the update entry; closing the live window hides it into the
    /// panel, which goes on capturing, with a file's window opened and closed meanwhile; a start
    /// that fails there; the watcher going and coming, slow to answer or refusing once, with the
    /// session locked and unlocked, and with no logind; no host, as KDE and Cinnamon say it; the
    /// setting off and on; Start Capturing from the desktop file and Quit Reqly in a copy of
    /// Reqly; and two copies started with only a file. The glyph is drawn as GTK draws symbolic
    /// icons, light on dark and dark on light. Everything is as it was once it ends, but for the
    /// icon, which shows until the stand-in goes.
    func checkTray() async throws {
        // An earlier part that failed may leave a dialog over the live window, as the frame part
        // leaves About when F1 over it fails. Closing the live window would close only that:
        // libadwaita closes the dialog over a window that's asked to close, and Reqly never hears.
        if let left = visibleDialog(over: window.window) {
            note("an earlier part left \(typeName(raw(left))) over the live window, so it was closed first")
        }
        try await closeLeftovers()
        let tray = try present(app.tray, "Reqly has no notification area icon")
        _ = try await session()
        let wasCapturing = model.isCapturing
        let hadSaid = model.settings.hasSaidItGoesOn
        if model.capture != .stopped {
            await model.setCapturing(false)
        }
        try model.changeSettings {
            $0.hasSaidItGoesOn = false
            $0.showsNotificationIcon = true
        }
        let said = tray.said.count
        let standInFile = try standInFile()
        let bus = try present(ProcessInfo.processInfo.environment["DBUS_SESSION_BUS_ADDRESS"], "there's no session bus")

        // 1. Before the stand-in: no notification area, and Settings › General says so.
        try await until("Reqly to find no notification area", seconds: 5) { model.notificationArea == .none }
        window.showSettings()
        let settings = try present(window.settings, "Settings didn't open")
        try await until("Settings to open") { settings.isShowing }
        await settle()
        let row = try present(
            RulesCheckKit.descendants(of: settings.dialog).first {
                typeName(raw($0)) == "AdwSwitchRow"
                    && string(adw_preferences_row_get_title(cast($0))) == SettingsDialog.notificationAreaTitle
            }, "Settings › General has no “\(SettingsDialog.notificationAreaTitle)”")
        let subtitle = { string(adw_action_row_get_subtitle(cast(row))) ?? "" }
        try require(adw_switch_row_get_active(cast(row)) != 0, "the switch is off at first")
        try require(
            subtitle() == TrayWords.noNotificationArea, "with no notification area, the row says “\(subtitle())”")
        adw_dialog_close(cast(settings.dialog))
        try await until("Settings to close", seconds: 5) {
            !settings.isShowing && gtk_widget_get_parent(settings.dialog) == nil
        }
        await settle()
        note("no notification area: Settings › General's switch is on, and says “\(subtitle())”")
        try await checkStartCapturingWithNoIcon()

        // 2. Registration, with the host registered.
        let started = monotonicMicroseconds()
        let standIn = try TrayStandIn(address: bus)
        defer {
            standIn.vanish()
            tray.followLock(at: app.options.logindBus)
            if !window.isShowing {
                app.presentLive()
            }
        }
        try await until("Reqly to register with the watcher", seconds: 2) { !standIn.registrations.isEmpty }
        let registered = Double(monotonicMicroseconds() - started) / 1000
        let registration = standIn.registrations[0]
        let item = try present(tray.item, "the tray has no item")
        let reqly = try present(app.sessionBus.flatMap { string(g_dbus_connection_get_unique_name($0)) }, "no bus")
        try require(
            registration.service == item.busName && registration.service == "org.kde.StatusNotifierItem-\(getpid())-1",
            "Reqly registered \(registration.service), not \(item.busName)")
        try require(registration.sender == reqly, "\(registration.sender) registered, not Reqly's \(reqly)")
        try require(
            standIn.owner(of: registration.service) == reqly, "Reqly's connection doesn't own \(registration.service)")
        try await until("the icon to show", seconds: 2) { tray.showsIcon && model.notificationArea == .shows }
        try await until("Settings' row to say nothing", seconds: 2) { subtitle().isEmpty }
        let service = registration.service
        note(String(format: "registered \(service) from \(reqly), its own connection, in %.0f ms", registered))

        // 3. The item, as GNOME's extension reads it, the glyph it names, and the glyph drawn.
        try await checkTrayItem(service, standIn: standIn)
        try checkGlyph()

        // 4. The menu, as GNOME's extension reads it.
        try await checkTrayMenu(service, standIn: standIn)

        // 5. As GNOME clicks Start Capturing: the token first.
        let token = "reqly-self-check-tray_TIME\(xTime(of: window.window))"
        standIn.forgetHeard()
        try await standIn.call(
            "ProvideXdgActivationToken", of: StatusNotifierItem.interface, at: StatusNotifierItem.path, on: service,
            with: "('\(token)',)"
        ) { _ in () }.get()
        try await until("the item to keep the token", seconds: 2) { tray.token == token }
        try await click(TrayMenu.capture, on: service, standIn: standIn)
        try await until("capturing to start from the menu") { model.capture == .capturing || model.problem != nil }
        try require(model.isCapturing, model.problem ?? "capturing didn't start")
        let port = try present(model.listeningPort, "capturing has no port")
        try require(
            try DesktopProxyStandIn(file: standInFile).read().pointsAtReqly(port: port),
            "capturing from the menu didn't point the stand-in at Reqly")
        try require(tray.token == nil, "the click left the token")
        try await until("ItemsPropertiesUpdated with Stop Capturing and the port, and NewToolTip", seconds: 3) {
            let updated = standIn.heard.filter { $0.name == "ItemsPropertiesUpdated" }.map(\.parameters)
            return updated.contains { $0.contains("'Stop Capturing'") }
                && updated.contains { $0.contains("'Capturing on Port \(port)'") }
                && standIn.heard.contains { $0.name == "NewToolTip" }
        }
        let tooltip = try await trayProperties(service, standIn: standIn)["ToolTip"] ?? ""
        try require(tooltip.contains("'Capturing on port \(port)'"), "the tooltip is \(tooltip)")
        note(
            "Start Capturing, after the token: capturing on \(port), with "
                + standIn.heard.map(\.name).joined(separator: ", "))
        try await checkTrayTraffic(service, port: port, standIn: standIn, tray: tray)

        // 6. As Cinnamon clicks Stop Capturing, by EventGroup, with an id the menu doesn't have,
        // just after the panel last heard: it hears that capturing stops at once all the same, as
        // it's stopping, however long the stop then takes.
        standIn.forgetHeard()
        let stopping = monotonicMicroseconds()
        let unknown = try await standIn.call(
            "EventGroup", of: DBusMenu.interface, at: DBusMenu.path, on: service,
            with: "([(\(TrayMenu.capture), 'clicked', <int32 0>, uint32 0), (99, 'clicked', <int32 0>, uint32 0)],)"
        ) { reply in variantChild(reply, 0) { variantChildren($0) { variantInt32($0) ?? 0 } } }.get()
        try require(unknown == [99], "EventGroup gave \(unknown), not [99]")
        try await until("capturing to stop from the menu") { model.capture == .stopped }
        let heardStop = {
            standIn.heard.first { $0.name == "ItemsPropertiesUpdated" && $0.parameters.contains("'Start Capturing'") }
        }
        try await until("the panel to hear Start Capturing again", seconds: 2) { heardStop() != nil }
        let toldStop = Double(try present(heardStop(), "the panel heard no Start Capturing").at - stopping) / 1000
        try require(
            toldStop < 500, String(format: "the panel heard that capturing stops %.0f ms after the click", toldStop))
        try require(
            !(try DesktopProxyStandIn(file: standInFile).read().pointsAtReqly(port: port)),
            "stopping from the menu left the stand-in pointing at Reqly")
        let refused = await standIn.call(
            "EventGroup", of: DBusMenu.interface, at: DBusMenu.path, on: service,
            with: "([(98, 'clicked', <int32 0>, uint32 0), (99, 'clicked', <int32 0>, uint32 0)],)"
        ) { _ in () }
        guard case .failure(let refusal) = refused, refusal.description.contains("InvalidArgs") else {
            throw Failure("EventGroup with only unknown ids wasn't refused with InvalidArgs: \(refused)")
        }
        note(
            String(
                format: "EventGroup: Stop Capturing with id 99 gave ([99],), heard %.0f ms after the click, and only "
                    + "unknown ids, InvalidArgs", toldStop))

        // 7. Breakpoints and Slow Network, by Event, and their checkmarks; a panel's other events;
        // the entries that open windows, Breakpoints again with Settings open; the update entry;
        // and the menu's signals.
        try await checkTrayRules(.breakpoint, entry: TrayMenu.breakpoints, service, standIn: standIn)
        try await checkTrayRules(.slowNetwork, entry: TrayMenu.slowNetwork, service, standIn: standIn)
        try await checkTrayEvents(service, standIn: standIn)
        try await checkTrayWindows(service, standIn: standIn)
        try await checkTrayUpdateEntry(service, standIn: standIn, tray: tray)
        try await checkTraySignals(service, standIn: standIn, tray: tray)

        // 8. Closing the live window hides it into the panel, which goes on capturing, with the
        // Rules window open.
        try await click(TrayMenu.capture, on: service, standIn: standIn)
        try await until("capturing to start again") { model.isCapturing }
        let rules = try present(secondaries(RulesWindow.self).first ?? app.showRules(), "the Rules window didn't open")
        try await until("the Rules window") { gtk_widget_get_visible(rules.window) != 0 }
        gtk_window_close(cast(window.window))
        try await until("the live window to hide") { !window.isShowing }
        try await Task.sleep(for: .milliseconds(300))
        try require(model.isCapturing && !app.isQuitting, "closing the live window stopped capturing, or Reqly")
        try require(gtk_widget_get_visible(rules.window) != 0, "closing the live window closed the Rules window")
        try require(tray.isHolding, "the icon doesn't hold Reqly")
        let notice = "Reqly is still running. \(TrayWords.goesOn(isCapturing: true))"
        try require(tray.said.count == said + 1 && tray.said.last == notice, "the notice said \(tray.said)")
        try require(model.settings.hasSaidItGoesOn, "Reqly didn't keep that it said so")
        let noticeSent = Attention(.stillRunning(isCapturing: true))
        try require(app.notified.last == noticeSent, "the notice isn't among Reqly's notifications: \(app.notified)")
        note("closed: the live window hid, capturing and the Rules window went on, and the notice said “\(notice)”")
        try await checkFileWindowInPanel()
        try await checkDevicesInPanel(service, standIn: standIn, rules: rules)

        // 9. Coming back: Activate, as Cinnamon's left click; the notice's click; SecondaryActivate,
        // as GNOME's and Plasma's middle click, after a token; then Open Reqly after a token.
        let isX11 = gdk_display_get_default().map { typeName(raw($0)) == "GdkX11Display" } ?? false
        try await standIn.call(
            "Activate", of: StatusNotifierItem.interface, at: StatusNotifierItem.path, on: service, with: "(0, 0)"
        ) { _ in () }.get()
        try await until("Activate to bring the live window back", seconds: 3) { window.isShowing }
        gtk_window_close(cast(window.window))
        try await until("the live window to hide again") { !window.isShowing }
        try require(tray.said.count == said + 1, "the notice came again: \(tray.said)")
        try await checkNoticeOverDialog(noticeSent, rules: rules)
        let middleToken = "reqly-self-check-tray-middle_TIME\(xTime(of: rules.window))"
        try await standIn.call(
            "ProvideXdgActivationToken", of: StatusNotifierItem.interface, at: StatusNotifierItem.path, on: service,
            with: "('\(middleToken)',)"
        ) { _ in () }.get()
        try await standIn.call(
            "SecondaryActivate", of: StatusNotifierItem.interface, at: StatusNotifierItem.path, on: service,
            with: "(0, 0)"
        ) { _ in () }.get()
        try await until("SecondaryActivate to bring the live window back", seconds: 3) { window.isShowing }
        if isX11 {
            try require(
                ActivationToken.kept == middleToken, "SecondaryActivate kept \(ActivationToken.kept ?? "no token")")
        }
        gtk_window_close(cast(window.window))
        try await until("the live window to hide after SecondaryActivate") { !window.isShowing }
        let openToken = "reqly-self-check-tray-open_TIME\(xTime(of: rules.window))"
        try await standIn.call(
            "ProvideXdgActivationToken", of: StatusNotifierItem.interface, at: StatusNotifierItem.path, on: service,
            with: "('\(openToken)',)"
        ) { _ in () }.get()
        try await click(TrayMenu.openReqly, on: service, standIn: standIn)
        try await until("Open Reqly to bring the live window back", seconds: 3) { window.isShowing }
        if isX11 {
            try require(ActivationToken.kept == openToken, "Open Reqly kept \(ActivationToken.kept ?? "no token")")
        }
        note(
            "Activate brought the live window back, and so did the notice's click, SecondaryActivate and Open Reqly, "
                + "the last two with the token the panel sent")

        // 9b. Hidden in the panel without capturing: the notice says so; a start from the menu that
        // fails brings the live window forward; the desktop file's Start Capturing leaves it hidden.
        try await checkTrayStartFails(service, standIn: standIn, tray: tray, rules: rules)

        // 10. The watcher goes and comes while Reqly hides in the panel, answers late and refuses
        // once, then the lock.
        try await checkWatcherGoes(standIn, tray: tray, subtitle: subtitle) { try standIn.leave() }
        try await checkWatcherGoes(standIn, tray: tray, subtitle: subtitle) { standIn.vanish() }
        note("the watcher left, then vanished: Reqly stayed in the panel each time, and registered again at once")
        try await checkWatcherAnswers(standIn, bus: bus, tray: tray)
        try await checkLock(standIn, tray: tray)
        app.presentLive()
        try await until("the live window to show after the lock") { window.isShowing }

        // 11. No host: no icon, until one comes, as Cinnamon's watcher says it, by the property
        // alone, and as KDE's does, with its signals.
        for watcher in [TrayStandIn.Watcher.cinnamon, .kde] {
            standIn.setHost(false, as: watcher)
            try await until("Reqly to see no host, as \(watcher) says it", seconds: 2) {
                !tray.showsIcon && model.notificationArea == .none
            }
            try require(subtitle() == TrayWords.noNotificationArea, "with no host, the row says “\(subtitle())”")
            try require(try standIn.hasOwner(service), "with no host, Reqly's item left the bus")
            standIn.setHost(true, as: watcher)
            try await until("the icon to show once a host comes, as \(watcher) says it", seconds: 2) { tray.showsIcon }
        }
        note("no host, as Cinnamon and KDE say it: no icon, and the row said so, until one came")

        // 12. The setting off and on, with a file's window open, so closing the live window
        // doesn't quit.
        try await checkTraySetting(service, row: row, standIn: standIn, tray: tray)

        // 13. Start Capturing from the desktop file, and Quit Reqly, in a copy of Reqly.
        try await checkTrayCopy(standIn)

        // 14. Copies started with only a file, whose live window never showed, or went into the
        // panel as it first showed, and one under an ID of its own that a launch hands Start
        // Capturing to with the desktop's token.
        let session = try Self.macSession().path
        let launchID = ["--app-id", "net.reqly.SelfCheck.TrayLaunch\(getpid())"]
        for (part, options) in [
            ("tray-unseen", [session]), ("tray-first-showing", [session, "--starts-capturing", "yes"]),
            ("tray-launch", launchID),
        ] {
            try await runTrayCopy(part, options: options)
        }

        // As it was, for the parts that follow: the setting off, so the icon's going holds nothing,
        // then on again.
        try model.changeSettings { $0.showsNotificationIcon = false }
        standIn.vanish()

        // 15. A copy started with only a file, with a stand-in of its own, as this one's has gone:
        // with no window, not capturing, its live window comes back once the watcher has gone.
        try await runTrayCopy("tray-no-window", options: [session])
        try model.changeSettings {
            $0.showsNotificationIcon = true
            $0.hasSaidItGoesOn = hadSaid
        }
        try await until("Reqly to find no notification area again", seconds: 2) { model.notificationArea == .none }
        if wasCapturing != model.isCapturing {
            await model.setCapturing(wasCapturing)
        }
        if !window.isShowing {
            app.presentLive()
        }
    }

    /// With no notification area, the desktop file's Start Capturing, as a later launch hands it
    /// to the Reqly that runs, brings the live window back, closed while a file's window kept
    /// Reqly running, and starts capturing.
    private func checkStartCapturingWithNoIcon() async throws {
        let files = app.fileWindows.count
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window, with no notification area") {
            self.app.fileWindows.count > files && self.app.fileWindows.last?.list.total ?? 0 > 0
        }
        let file = try present(app.fileWindows.last, "Mac 1.0.reqly's window didn't open")
        gtk_window_close(cast(window.window))
        try await until("the live window to hide, with no notification area") { !window.isShowing }
        try require(!app.isQuitting, "closing the live window quit Reqly, with a file's window open")
        app.startCapturingFromDesktop()
        try await until("the desktop file's Start Capturing to capture, with no notification area") {
            model.capture == .capturing || model.problem != nil
        }
        try require(model.isCapturing, model.problem ?? "capturing didn't start")
        try require(window.isShowing, "with no notification area, the desktop file's Start Capturing left Reqly hidden")
        await model.setCapturing(false)
        app.closeWindow(file)
        try await until("the file's window to close") { self.app.fileWindows.count == files }
        note("no notification area: the desktop file's Start Capturing brought the live window back, and captured")
    }

    // MARK: - What GNOME's extension reads

    /// The item's methods, as Introspect lists them, its properties, as GetAll gives them, and the
    /// glyph in the folder IconThemePath names.
    private func checkTrayItem(_ service: String, standIn: TrayStandIn) async throws {
        let xml = try await standIn.call(
            "Introspect", of: "org.freedesktop.DBus.Introspectable", at: StatusNotifierItem.path, on: service
        ) { variantChild($0, 0) { variantString($0) } ?? "" }.get()
        for method in ["Activate", "SecondaryActivate", "ContextMenu", "Scroll", "ProvideXdgActivationToken"] {
            try require(xml.contains("<method name=\"\(method)\""), "Introspect lists no \(method)")
        }
        let properties = try await trayProperties(service, standIn: standIn)
        let appID = string(g_application_get_application_id(cast(app.application))) ?? App.id
        let folder = try present(Icons.folder(environment: ProcessInfo.processInfo.environment), "no icons' folder")
        // A development build's title says so.
        let wanted = [
            "Category": "ApplicationStatus", "Id": appID, "Title": Build.current.name, "Status": "Active",
            "WindowId": "0",
            "IconName": Icons.glyphName, "IconThemePath": folder.path, "ItemIsMenu": "true", "Menu": DBusMenu.path,
        ]
        for (name, value) in wanted.sorted(by: { $0.key < $1.key }) {
            try require(properties[name] == value, "\(name) is \(properties[name] ?? "missing"), not \(value)")
        }
        let tooltip = properties["ToolTip"] ?? ""
        try require(
            tooltip.hasPrefix("('', ") && tooltip.hasSuffix("'\(Build.current.name)', 'Not capturing')"),
            "the tooltip is \(tooltip)")
        for file in [
            folder.appending(path: "\(Icons.glyphName).svg"),
            folder.appending(path: "hicolor/symbolic/apps/\(Icons.glyphName).svg"),
        ] {
            let svg = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            try require(svg == Icons.glyph, "\(file.path) isn't the glyph")
        }
        try require(
            !Icons.glyph.contains("mask") && !Icons.glyph.contains("clip")
                && Icons.glyph.contains("current-color-scheme"),
            "the glyph has a mask or a clip path, or no current-color-scheme style")
        // The package's program names the glyph the package installs.
        if !Icons.usesCheckoutIcons(program: ProxyGuard.currentExecutable) {
            let installed = "/usr/share/icons/hicolor/symbolic/apps/\(Icons.glyphName).svg"
            let svg = (try? String(contentsOf: URL(filePath: installed), encoding: .utf8)) ?? ""
            try require(svg == Icons.glyph, "\(installed) isn't the glyph")
            note("the package's glyph: \(installed)")
        }
        note(
            "the item: Introspect lists Activate and ProvideXdgActivationToken; \(Icons.glyphName) in \(folder.path), "
                + "tooltip \(tooltip)")
    }

    /// The item's properties, as GetAll gives them: strings and paths as they are, the rest as
    /// GLib prints them.
    private func trayProperties(_ service: String, standIn: TrayStandIn) async throws -> [String: String] {
        try await standIn.call(
            "GetAll", of: "org.freedesktop.DBus.Properties", at: StatusNotifierItem.path, on: service,
            with: "('\(StatusNotifierItem.interface)',)"
        ) { reply in
            let pairs = variantChild(reply, 0) { all in
                variantChildren(all) { pair -> (String, String) in
                    let name = variantChild(pair, 0) { variantString($0) } ?? ""
                    let value = variantChild(pair, 1) { boxed -> String in
                        let value = g_variant_get_variant(boxed)!
                        defer { g_variant_unref(value) }
                        return ["s", "o"].contains(variantType(value))
                            ? String(cString: g_variant_get_string(value, nil))
                            : takeString(g_variant_print(value, 0)) ?? ""
                    }
                    return (name, value)
                }
            }
            return Dictionary(pairs) { $1 }
        }.get()
    }

    /// The menu, as GNOME's extension reads it: its layout with only the properties it names,
    /// every entry's properties, then AboutToShow. Its words are the plan's.
    private func checkTrayMenu(_ service: String, standIn: TrayStandIn) async throws {
        let layout = try await standIn.call(
            "GetLayout", of: DBusMenu.interface, at: DBusMenu.path, on: service,
            with: "(0, -1, ['type', 'children-display'])"
        ) { reply in
            variantChild(reply, 1) { root -> (TrayEntry, [TrayEntry]) in
                let entry = variantChild(root, 1) { Self.trayEntry(0, $0) }
                let children = variantChild(root, 2) { children in
                    variantChildren(children) { boxed -> TrayEntry in
                        let node = g_variant_get_variant(boxed)!
                        defer { g_variant_unref(node) }
                        let id = variantChild(node, 0) { variantInt32($0) } ?? -1
                        return variantChild(node, 1) { Self.trayEntry(id, $0) }
                    }
                }
                return (entry, children)
            }
        }.get()
        try require(layout.0.childrenDisplay == "submenu", "the menu's root isn't a submenu: \(layout.0)")
        try require(
            layout.1.allSatisfy { $0.label == nil && $0.toggleState == nil },
            "GetLayout gave properties it wasn't asked for: \(layout.1)")
        let ids = layout.1.map(\.id)
        let entries = try await menuEntries(service, ids: ids, names: [], standIn: standIn)
        try require(entries.map(\.id) == ids, "GetGroupProperties gave \(entries.map(\.id)), not \(ids)")
        try require(
            entries.map { $0.type == "separator" } == layout.1.map { $0.type == "separator" },
            "GetLayout's separators aren't GetGroupProperties'")
        let words = entries.map { $0.type == "separator" ? "—" : $0.label ?? "?" }
        let traffic = try present(entries.first { $0.id == TrayMenu.traffic }?.label, "the menu has no traffic")
        let wanted = [
            "Not Capturing", "Start Capturing", traffic, "—", "Breakpoints", "Slow Network", "—", "Decrypt HTTPS…",
            "Devices…", "—", "Open Reqly", "Settings…", "—", "Quit Reqly",
        ]
        try require(words == wanted, "the menu says \(words)")
        try require(traffic.contains(" requests · ") || traffic.contains(" request · "), "the traffic says \(traffic)")
        let disabled = entries.filter { !$0.isEnabled }.map(\.id)
        try require(disabled == [TrayMenu.status, TrayMenu.traffic], "the disabled entries are \(disabled)")
        let checks = entries.filter { $0.toggleType == "checkmark" }.map(\.id)
        try require(checks == [TrayMenu.breakpoints, TrayMenu.slowNetwork], "the checkmarks are \(checks)")
        let shown = try await standIn.call(
            "AboutToShow", of: DBusMenu.interface, at: DBusMenu.path, on: service, with: "(0,)"
        ) { variantChild($0, 0) { variantBool($0) } }.get()
        try require(shown == false, "AboutToShow(0) asks for the layout again")
        note("the menu: \(words.joined(separator: " | "))")
    }

    /// Entries' properties, as GetGroupProperties gives them, all of them when `names` is empty.
    private func menuEntries(
        _ service: String, ids: [Int32], names: [String], standIn: TrayStandIn
    ) async throws -> [TrayEntry] {
        let list = ids.map(String.init).joined(separator: ", ")
        let named = names.isEmpty ? "@as []" : "[" + names.map { "'\($0)'" }.joined(separator: ", ") + "]"
        return try await standIn.call(
            "GetGroupProperties", of: DBusMenu.interface, at: DBusMenu.path, on: service,
            with: "(@ai [\(list)], \(named))"
        ) { reply in
            variantChild(reply, 0) { groups in
                variantChildren(groups) { group -> TrayEntry in
                    let id = variantChild(group, 0) { variantInt32($0) } ?? -1
                    return variantChild(group, 1) { Self.trayEntry(id, $0) }
                }
            }
        }.get()
    }

    private static func trayEntry(_ id: Int32, _ properties: OpaquePointer) -> TrayEntry {
        func value<T>(_ key: String, _ read: (OpaquePointer) -> T?) -> T? {
            guard let value = g_variant_lookup_value(properties, key, nil) else { return nil }
            defer { g_variant_unref(value) }
            return read(value)
        }
        return TrayEntry(
            id: id, label: value("label", variantString), type: value("type", variantString),
            isEnabled: value("enabled", variantBool) ?? true, toggleType: value("toggle-type", variantString),
            toggleState: value("toggle-state", variantInt32), childrenDisplay: value("children-display", variantString))
    }

    /// Sends a token for the next click, as GNOME's extension and Plasma do, named for `what`, with
    /// X's time now, as X11's desktops have it, and gives it.
    private func provideToken(
        _ what: String, _ service: String, standIn: TrayStandIn, timeOf other: Widget? = nil
    ) async throws -> String {
        let token = "reqly-self-check-tray-\(what)_TIME\(xTime(of: other ?? window.window))"
        try await standIn.call(
            "ProvideXdgActivationToken", of: StatusNotifierItem.interface, at: StatusNotifierItem.path, on: service,
            with: "('\(token)',)"
        ) { _ in () }.get()
        return token
    }

    /// Clicks the entry `id`, as GNOME's extension sends a click.
    private func click(_ id: Int32, on service: String, standIn: TrayStandIn) async throws {
        try await standIn.call(
            "Event", of: DBusMenu.interface, at: DBusMenu.path, on: service,
            with: "(\(id), 'clicked', <int32 0>, uint32 0)"
        ) { _ in () }.get()
    }

    /// X's time now, for a token the stand-in sends as a panel on X11 would, or 0 elsewhere.
    private func xTime(of window: Widget) -> UInt32 {
        typealias Time = @convention(c) (OpaquePointer?) -> UInt32
        let surface: OpaquePointer? = gtk_native_get_surface(cast(window)).map { cast($0) }
        return Newer.lookup("gdk_x11_get_server_time", as: Time.self).map { $0(surface) } ?? 0
    }

    // MARK: - The traffic

    /// One request through Reqly, while it captures: the panel hears the traffic line count it.
    /// Then a burst, a request every 150 ms: the traffic is read at most once a second.
    private func checkTrayTraffic(_ service: String, port: Int, standIn: TrayStandIn, tray: Tray) async throws {
        let session = try await session()
        let before = await session.trafficSummary().total
        let server = try TestServer()
        defer { server.stop() }
        let answer = try await ProxyClient(proxyPort: port).send(server.url(.ok, "tray"))
        try require(answer.status == 200, "the request through Reqly got \(answer.status)")
        let words = ListTitle.requests(before + 1)
        try await until("the panel to hear the traffic line say \(words)", seconds: 3) {
            standIn.heard.contains {
                $0.name == "ItemsPropertiesUpdated" && $0.parameters.contains("'\(DBusMenuEntry.label(words)) · ")
            }
        }
        let line = try await menuEntries(service, ids: [TrayMenu.traffic], names: ["label"], standIn: standIn).first?
            .label
        let reads = tray.trafficReads
        let burst = monotonicMicroseconds()
        for index in 0..<8 {
            let sent = try await ProxyClient(proxyPort: port).send(server.url(.ok, "tray-burst-\(index)"))
            try require(sent.status == 200, "a request of the burst through Reqly got \(sent.status)")
            try await Task.sleep(for: .milliseconds(150))
        }
        try await Task.sleep(for: .milliseconds(800))
        let seconds = Double(monotonicMicroseconds() - burst) / 1_000_000
        let read = tray.trafficReads - reads
        try require(
            read >= 1 && Double(read) <= seconds.rounded(.up) + 1,
            String(format: "8 requests in %.1f s had the traffic read \(read) times", seconds))
        note(
            String(
                format: "a request through Reqly: the traffic line says “\(line ?? "nothing")”; 8 more in %.1f s "
                    + "had it read \(read) times", seconds))
    }

    // MARK: - Rules

    /// The rule kind `kind`, by Event on its `entry`: it switches, and its checkmark follows, then
    /// back.
    private func checkTrayRules(
        _ kind: RuleKind, entry: Int32, _ service: String, standIn: TrayStandIn
    ) async throws {
        try await until("the rules to load") { model.rules != nil }
        let isOn = { self.model.rules?.set.kindsOn.contains(kind) == true }
        let before = isOn()
        let name = kind == .breakpoint ? "Breakpoints" : "Slow Network"
        func checkmark() async throws -> Int32? {
            try await menuEntries(service, ids: [entry], names: ["toggle-state"], standIn: standIn).first?.toggleState
        }
        try require(try await checkmark() == (before ? 1 : 0), "\(name)' checkmark isn't the rule kind's")
        try await click(entry, on: service, standIn: standIn)
        try await until("\(name) to switch from the menu", seconds: 3) { isOn() != before }
        try require(try await checkmark() == (before ? 0 : 1), "\(name)' checkmark didn't follow")
        try await click(entry, on: service, standIn: standIn)
        try await until("\(name) to switch back", seconds: 3) { isOn() == before }
        try require(try await checkmark() == (before ? 1 : 0), "\(name)' checkmark didn't follow back")
        note("\(name): switched \(before ? "off" : "on") and back from the menu, with its checkmark")
    }

    /// A panel's events that aren't clicks, "hovered", "opened" and "closed", on Quit Reqly, Start
    /// Capturing and Settings…, change nothing; and GetGroupProperties gives only the names asked
    /// for.
    private func checkTrayEvents(_ service: String, standIn: TrayStandIn) async throws {
        let capture = model.capture
        for (entry, event) in [(TrayMenu.quit, "hovered"), (TrayMenu.capture, "opened"), (TrayMenu.settings, "closed")]
        {
            try await standIn.call(
                "Event", of: DBusMenu.interface, at: DBusMenu.path, on: service,
                with: "(\(entry), '\(event)', <int32 0>, uint32 0)"
            ) { _ in () }.get()
        }
        try await Task.sleep(for: .milliseconds(300))
        try require(
            !app.isQuitting && model.capture == capture && !(window.settings?.isShowing ?? false),
            "a panel's hovered, opened or closed did what a click does")
        let labelOnly = try present(
            try await menuEntries(service, ids: [TrayMenu.breakpoints], names: ["label"], standIn: standIn).first,
            "GetGroupProperties gave nothing for Breakpoints")
        try require(
            labelOnly.label == "Breakpoints" && labelOnly.toggleType == nil && labelOnly.toggleState == nil,
            "GetGroupProperties for the label alone gave \(labelOnly)")
        note("hovered, opened and closed changed nothing; GetGroupProperties for the label gave it alone")
    }

    /// Decrypt HTTPS… opens Settings on its HTTPS page, Settings… on General, whatever it showed
    /// last, without the subpage it showed, and Devices… the Devices window, each with the token
    /// the panel sent first. Breakpoints switches with Settings open, as dialogs hold up only the
    /// keyboard's shortcuts.
    private func checkTrayWindows(_ service: String, standIn: TrayStandIn) async throws {
        let isX11 = gdk_display_get_default().map { typeName(raw($0)) == "GdkX11Display" } ?? false
        func keptToken(_ token: String, _ entry: String) throws {
            try require(!isX11 || ActivationToken.kept == token, "\(entry) kept \(ActivationToken.kept ?? "no token")")
        }
        let httpsToken = try await provideToken("https", service, standIn: standIn)
        try await click(TrayMenu.decryptHTTPS, on: service, standIn: standIn)
        try await until("Decrypt HTTPS… to open Settings", seconds: 3) { window.settings?.isShowing == true }
        try keptToken(httpsToken, "Decrypt HTTPS…")
        let settings = try present(window.settings, "Settings didn't open")
        let page = { string(adw_preferences_dialog_get_visible_page_name(cast(settings.dialog))) ?? "" }
        try require(page() == "https", "Decrypt HTTPS… opened Settings on \(page()), not HTTPS")
        await settle()
        // A subpage, as an editor's, which Settings keeps as it closes.
        let subpage: Widget = cast(adw_navigation_page_new(gtk_label_new("Self-check"), "Self-check"))
        g_object_ref_sink(raw(subpage))
        defer { g_object_unref(raw(subpage)) }
        adw_preferences_dialog_push_subpage(cast(settings.dialog), cast(subpage))
        try await until("the subpage to show", seconds: 3) { gtk_widget_get_mapped(subpage) != 0 }
        await settle()
        adw_dialog_close(cast(settings.dialog))
        try await until("Settings to close", seconds: 5) { !settings.isShowing }
        await settle()
        let settingsToken = try await provideToken("settings", service, standIn: standIn)
        try await click(TrayMenu.settings, on: service, standIn: standIn)
        try await until("Settings… to open Settings", seconds: 3) { settings.isShowing }
        try keptToken(settingsToken, "Settings…")
        try require(page() == "general", "Settings… opened Settings on \(page()), not General")
        try await until("Settings… to leave the subpage Settings showed", seconds: 3) {
            gtk_widget_get_mapped(subpage) == 0
        }
        await settle()

        // Where GTK takes the live window as the one in front, as the self-check's X screen does.
        let dialogShows = app.dialogShows
        let isOn = { self.model.rules?.set.kindsOn.contains(.breakpoint) == true }
        let before = isOn()
        try await click(TrayMenu.breakpoints, on: service, standIn: standIn)
        try await until("Breakpoints to switch from the menu with Settings open", seconds: 3) { isOn() != before }
        try await click(TrayMenu.breakpoints, on: service, standIn: standIn)
        try await until("Breakpoints to switch back with Settings open", seconds: 3) { isOn() == before }
        adw_dialog_close(cast(settings.dialog))
        try await until("Settings to close", seconds: 5) { !settings.isShowing }
        await settle()

        let devicesToken = try await provideToken("devices", service, standIn: standIn)
        try await click(TrayMenu.devices, on: service, standIn: standIn)
        try await until("Devices… to open the Devices window", seconds: 3) {
            app.devicesWindow.map { gtk_widget_get_mapped($0.window) != 0 } ?? false
        }
        try keptToken(devicesToken, "Devices…")
        try await closeDevicesWindow()
        note(
            "Decrypt HTTPS… opened Settings on HTTPS, Settings… then on General, without the subpage it showed, "
                + "Breakpoints switched with it open (a dialog showing: \(dialogShows)), and Devices… opened the "
                + "Devices window, each with the panel's token")
    }

    /// The update entry, as part D's: it comes with LayoutUpdated, as Quit Reqly's neighbour, and
    /// runs as it's chosen, then goes with LayoutUpdated again.
    private func checkTrayUpdateEntry(_ service: String, standIn: TrayStandIn, tray: Tray) async throws {
        var chosen = 0
        let words = "Reqly 9.9.9 Is Available…"
        standIn.forgetHeard()
        tray.update = (words, { chosen += 1 })
        try await until("LayoutUpdated with the update entry", seconds: 2) {
            standIn.heard.contains { $0.name == "LayoutUpdated" }
        }
        let ids = try await menuIDs(service, standIn: standIn)
        try require(
            Array(ids.suffix(3)) == [TrayMenu.update, 14, TrayMenu.quit], "with the update entry, the menu is \(ids)")
        let label = try await menuEntries(service, ids: [TrayMenu.update], names: ["label"], standIn: standIn).first
        try require(label?.label == words, "the update entry says \(label?.label ?? "nothing")")
        let token = try await provideToken("update", service, standIn: standIn)
        try await click(TrayMenu.update, on: service, standIn: standIn)
        try await until("the update entry to run", seconds: 2) { chosen == 1 }
        if gdk_display_get_default().map({ typeName(raw($0)) == "GdkX11Display" }) ?? false {
            try require(ActivationToken.kept == token, "the update entry kept \(ActivationToken.kept ?? "no token")")
        }
        standIn.forgetHeard()
        tray.update = nil
        try await until("LayoutUpdated without the update entry", seconds: 2) {
            standIn.heard.contains { $0.name == "LayoutUpdated" }
        }
        let after = try await menuIDs(service, standIn: standIn)
        try require(!after.contains(TrayMenu.update), "without the update entry, the menu is \(after)")
        note("the update entry came and went with LayoutUpdated, and ran as it was chosen")
    }

    /// The menu's signals: changes to the traffic alone, three in a moment, go as two
    /// ItemsPropertiesUpdated, the first at once and the last a second later, without the second;
    /// and AboutToShow reads the traffic again, as GNOME's extension and Plasma send it as the menu
    /// opens, and AboutToShowGroup, as Cinnamon's libdbusmenu sends it, to a menu of version 3.
    private func checkTraySignals(_ service: String, standIn: TrayStandIn, tray: Tray) async throws {
        let item = try present(tray.item, "the tray has no item")
        let original = item.menu.layout
        let traffic = try present(
            original.entries.firstIndex { $0.id == TrayMenu.traffic }, "the menu has no traffic line")
        // A second after the last signal, so the first goes at once.
        try await Task.sleep(for: .milliseconds(1100))
        standIn.forgetHeard()
        for count in 1...3 {
            var changed = original
            changed.entries[traffic].label = "self-check \(count)"
            item.menu.update(changed)
        }
        try await Task.sleep(for: .milliseconds(1500))
        let updates = standIn.heard.filter { $0.name == "ItemsPropertiesUpdated" }.map(\.parameters)
        try require(
            updates.count == 2 && updates[0].contains("'self-check 1'")
                && !updates.contains { $0.contains("'self-check 2'") },
            "three changes to the traffic in a moment went as \(updates)")
        item.menu.update(original)

        let reads = tray.trafficReads
        let shown = try await standIn.call(
            "AboutToShow", of: DBusMenu.interface, at: DBusMenu.path, on: service, with: "(0,)"
        ) { variantChild($0, 0) { variantBool($0) } }.get()
        try require(shown == false, "AboutToShow(0) asks for the layout again")
        try await until("AboutToShow to read the traffic", seconds: 2) { tray.trafficReads > reads }
        let groupReads = tray.trafficReads
        let group = try await standIn.call(
            "AboutToShowGroup", of: DBusMenu.interface, at: DBusMenu.path, on: service, with: "([0],)"
        ) { reply in
            (0..<2).map { index in variantChild(reply, index) { variantChildren($0) { variantInt32($0) ?? 0 } } }
        }.get()
        try require(group == [[], []], "AboutToShowGroup([0]) gave \(group), not ([], [])")
        try await until("AboutToShowGroup to read the traffic", seconds: 2) { tray.trafficReads > groupReads }
        note(
            "three changes to the traffic in a moment went as two ItemsPropertiesUpdated; AboutToShow and "
                + "AboutToShowGroup read it again")
    }

    /// The menu's IDs, as GetLayout gives them.
    private func menuIDs(_ service: String, standIn: TrayStandIn) async throws -> [Int32] {
        try await standIn.call(
            "GetLayout", of: DBusMenu.interface, at: DBusMenu.path, on: service, with: "(0, -1, ['type'])"
        ) { reply in
            variantChild(reply, 1) { root in
                variantChild(root, 2) { children in
                    variantChildren(children) { boxed -> Int32 in
                        let node = g_variant_get_variant(boxed)!
                        defer { g_variant_unref(node) }
                        return variantChild(node, 0) { variantInt32($0) } ?? -1
                    }
                }
            }
        }.get()
    }

    // MARK: - In the panel

    /// A file's window, opened and closed while Reqly hides in the panel: Reqly runs on, still
    /// capturing, and the live window stays hidden.
    private func checkFileWindowInPanel() async throws {
        let files = app.fileWindows.count
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window, while Reqly hides in the panel") {
            self.app.fileWindows.count > files && self.app.fileWindows.last?.list.total ?? 0 > 0
        }
        let file = try present(app.fileWindows.last, "Mac 1.0.reqly's window didn't open")
        app.closeWindow(file)
        try await until("the file's window to close") { self.app.fileWindows.count == files }
        try await Task.sleep(for: .milliseconds(300))
        try require(
            !app.isQuitting && model.isCapturing && !window.isShowing,
            "closing a file's window while Reqly hid in the panel quit Reqly, stopped capturing or showed the "
                + "live window")
        note("a file's window, opened and closed while Reqly hid in the panel: Reqly ran on, capturing")
    }

    /// Devices… while Reqly hides in the panel: the Devices window opens alone, with the token the
    /// panel sent, as the Mac's and Windows' panels open it, and the live window stays hidden.
    private func checkDevicesInPanel(_ service: String, standIn: TrayStandIn, rules: RulesWindow) async throws {
        let token = try await provideToken("devices-in-panel", service, standIn: standIn, timeOf: rules.window)
        try await click(TrayMenu.devices, on: service, standIn: standIn)
        try await until("Devices… to open the Devices window, while Reqly hides in the panel", seconds: 3) {
            app.devicesWindow.map { gtk_widget_get_mapped($0.window) != 0 } ?? false
        }
        try await Task.sleep(for: .milliseconds(300))
        try require(!window.isShowing, "Devices…, while Reqly hid in the panel, brought the live window back")
        if gdk_display_get_default().map({ typeName(raw($0)) == "GdkX11Display" }) ?? false {
            try require(ActivationToken.kept == token, "Devices… kept \(ActivationToken.kept ?? "no token")")
        }
        try await closeDevicesWindow()
        try require(
            !app.isQuitting && model.isCapturing && !window.isShowing,
            "closing the Devices window, while Reqly hid in the panel, quit Reqly, stopped capturing or showed the "
                + "live window")
        note("Devices…, while Reqly hid in the panel: the Devices window opened alone, with the panel's token")
    }

    /// The notice's click, with a dialog over the Rules window, which is in front: the live window
    /// comes back all the same, as the click comes from the desktop, not a key in Reqly's windows,
    /// whose shortcuts wait for a dialog.
    private func checkNoticeOverDialog(_ notice: Attention, rules: RulesWindow) async throws {
        gtk_window_present(cast(rules.window))
        try FakeInput.focus(rules.window)
        try await until("the Rules window to be in front") { gtk_window_is_active(cast(rules.window)) != 0 }
        let dialog: Widget = cast(adw_alert_dialog_new("Self-check", "A dialog over the Rules window"))
        adw_alert_dialog_add_response(cast(dialog), "close", "Close")
        adw_dialog_present(cast(dialog), rules.window)
        try await until("the dialog over the Rules window", seconds: 3) { app.dialogShows }
        app.runNotificationAction(notice)
        try await until("the notice's click to bring the live window back, with a dialog showing", seconds: 3) {
            window.isShowing
        }
        adw_dialog_force_close(cast(dialog))
        await settle()
        gtk_window_close(cast(window.window))
        try await until("the live window to hide after the notice's click") { !window.isShowing }
        note("the notice's click brought the live window back, with a dialog over the Rules window in front")
    }

    /// Hidden in the panel without capturing: the notice leaves out that Reqly goes on capturing;
    /// Start Capturing from the menu on a port another app has fails, and brings the live window
    /// forward with the click's token, the menu saying why; and the desktop file's Start Capturing,
    /// with the icon, captures and leaves the live window hidden.
    private func checkTrayStartFails(
        _ service: String, standIn: TrayStandIn, tray: Tray, rules: RulesWindow
    ) async throws {
        try await click(TrayMenu.capture, on: service, standIn: standIn)
        try await until("capturing to stop from the menu") { model.capture == .stopped }
        try model.changeSettings { $0.hasSaidItGoesOn = false }
        gtk_window_close(cast(window.window))
        try await until("the live window to hide without capturing") { !window.isShowing }
        let quiet = "Reqly is still running. \(TrayWords.goesOn(isCapturing: false))"
        try require(tray.said.last == quiet, "without capturing, the notice said \(tray.said.last ?? "nothing")")

        let taken = try Loopback.listen(port: model.port)
        let failToken = "reqly-self-check-tray-fails_TIME\(xTime(of: rules.window))"
        try await standIn.call(
            "ProvideXdgActivationToken", of: StatusNotifierItem.interface, at: StatusNotifierItem.path, on: service,
            with: "('\(failToken)',)"
        ) { _ in () }.get()
        try await click(TrayMenu.capture, on: service, standIn: standIn)
        try await until("the start to fail and bring the live window forward", seconds: 5) {
            model.problem != nil && model.capture == .stopped && window.isShowing
        }
        close(taken.socket)
        let status = try await menuEntries(service, ids: [TrayMenu.status], names: ["label"], standIn: standIn)
        let says = status.first?.label ?? "nothing"
        try require(says == "Couldn't Start Capturing", "the status line says \(says)")
        if gdk_display_get_default().map({ typeName(raw($0)) == "GdkX11Display" }) ?? false {
            try require(
                ActivationToken.kept == failToken, "the failed start kept \(ActivationToken.kept ?? "no token")")
        }

        gtk_window_close(cast(window.window))
        try await until("the live window to hide once more") { !window.isShowing }
        app.startCapturingFromDesktop()
        try await until("the desktop file's Start Capturing to capture") { model.isCapturing }
        try await Task.sleep(for: .milliseconds(300))
        try require(!window.isShowing, "the desktop file's Start Capturing showed the live window, with the icon there")
        note(
            "hidden without capturing: the notice said “\(quiet)”; a start on a port in use brought the live window "
                + "forward, the menu saying “Couldn't Start Capturing”; the desktop file's Start Capturing left it "
                + "hidden")
    }

    // MARK: - The watcher and the lock

    /// The watcher goes, by `going`, while Reqly hides in the panel: Reqly stays there, and
    /// Settings' row says no notification area shows, until the watcher comes back, and Reqly
    /// registers again within a second.
    private func checkWatcherGoes(
        _ standIn: TrayStandIn, tray: Tray, subtitle: () -> String, going: () throws -> Void
    ) async throws {
        let registered = standIn.registrations.count
        try going()
        try await until("Reqly to see the watcher go", seconds: 2) { model.notificationArea == .none }
        try require(subtitle() == TrayWords.noNotificationArea, "with the watcher gone, the row says “\(subtitle())”")
        try await Task.sleep(for: .milliseconds(300))
        try require(!window.isShowing && model.isCapturing, "the watcher's going brought the live window back")
        try require(tray.absence.due != nil, "the 10 seconds didn't start")
        try standIn.comeBack()
        try await until("Reqly to register again", seconds: 1) { standIn.registrations.count > registered }
        try await until("the icon to show again", seconds: 2) { tray.showsIcon && subtitle().isEmpty }
        try require(tray.absence.due == nil && !window.isShowing, "the icon came back, but the 10 seconds go on")
    }

    /// The watcher comes back, slow to answer, as GNOME's extension is until GNOME Shell has
    /// started, then goes before it answers, refusing Reqly as it does, while another takes its
    /// name, as GNOME's waits behind one that had the name first, and answers later still, past
    /// GDBus's usual 5 seconds and the 10 since the first went: only the second's answer counts,
    /// and the live window waits for it, as a watcher is back. Then the first comes back and
    /// refuses once: Reqly asks again a few seconds later. The live window stays hidden.
    private func checkWatcherAnswers(_ standIn: TrayStandIn, bus: String, tray: Tray) async throws {
        try standIn.leave()
        let left = monotonicMicroseconds()
        try await until("Reqly to see the watcher go", seconds: 2) { model.notificationArea == .none }
        standIn.answersNextLate = 1
        standIn.refusesNext = true
        let asked = standIn.asked
        try standIn.comeBack()
        try await until("Reqly to register with the watcher that came back", seconds: 2) { standIn.asked > asked }
        try standIn.leave()
        let other = try TrayStandIn(address: bus)
        defer { other.vanish() }
        other.answersNextLate = IconAbsence.wait + 1 - Double(monotonicMicroseconds() - left) / 1_000_000
        try await until("the icon to show once the other watcher answers", seconds: 14) { tray.showsIcon }
        let late = Double(monotonicMicroseconds() - left) / 1_000_000
        try require(
            other.registrations.count == 1 && late >= IconAbsence.wait,
            String(format: "the other watcher took \(other.registrations.count) items, the last %.1f s on", late))
        try require(
            !window.isShowing && tray.isHolding && model.isCapturing,
            "the live window came back while a watcher that was back hadn't answered, or capturing stopped")

        other.vanish()
        try await until("Reqly to see the other watcher go", seconds: 2) { model.notificationArea == .none }
        standIn.refusesNext = true
        let refused = monotonicMicroseconds()
        try standIn.comeBack()
        try await until("the icon to show once Reqly asks the watcher again", seconds: 6) { tray.showsIcon }
        let again = Double(monotonicMicroseconds() - refused) / 1_000_000
        try require(
            again >= StatusNotifierItem.retrySeconds - 0.5 && !window.isShowing && model.isCapturing,
            String(format: "the icon showed %.1f s after a refusal, or the live window came back", again))
        note(
            String(
                format: "a watcher that refused late, after another took its name and answered %.1f s after the "
                    + "first went: only the second's answer counted, and the live window waited; one that refused at "
                    + "once: Reqly asked again, and the icon showed after %.1f s", late, again))
    }

    /// With the stand-in for logind: the watcher goes as the session locks, and Reqly stays in the
    /// panel while it's locked; once it's unlocked, the live window shows after 10 seconds with no
    /// watcher, and Reqly registers once one comes. logind says so from the session's own path,
    /// not the one Reqly reads. A lock that comes without a word as those 10 seconds run, Reqly
    /// reads as they end, asking logind once more, and stays in the panel; one that comes as the
    /// icon goes, Reqly reads then. With no logind, the session counts as unlocked.
    private func checkLock(_ standIn: TrayStandIn, tray: Tray) async throws {
        let bus = try await ChildServer.bus(in: try scratchFolder("logind"), activatable: [])
        defer { bus.kill() }
        let logind = try LogindStandIn(address: bus.firstLine)
        defer { logind.stop() }
        tray.followLock(at: bus.firstLine)
        try await until("Reqly to ask the stand-in for logind", seconds: 2) { tray.lock.logindAnswered }
        logind.setLocked(true)
        try await until("Reqly to hear the session lock", seconds: 2) { tray.lock.isLocked }
        try standIn.leave()
        try await until("Reqly to see the watcher go with the lock", seconds: 2) { model.notificationArea == .none }
        try await Task.sleep(for: .seconds(1))
        try require(!window.isShowing && tray.absence.due == nil, "with the session locked, the 10 seconds started")

        // Unlocked, then locked again without a word as the 10 seconds run: Reqly asks logind once
        // more as they end, and stays in the panel.
        logind.setLocked(false)
        let firstUnlock = monotonicMicroseconds()
        try await until("Reqly to hear the unlock", seconds: 2) { !tray.lock.isLocked }
        try require(tray.absence.due != nil, "with the session unlocked, the 10 seconds didn't start")
        logind.setLocked(true, says: false)
        try await Task.sleep(for: .seconds(IconAbsence.wait / 2))
        try require(!tray.lock.isLocked, "Reqly read the lock that came without a word before the 10 seconds ended")
        try await until("Reqly to ask logind as the 10 seconds ended", seconds: 8) { tray.lock.isLocked }
        let reread = Double(monotonicMicroseconds() - firstUnlock) / 1_000_000
        try await Task.sleep(for: .milliseconds(300))
        try require(
            !window.isShowing && tray.absence.due == nil,
            "locked without a word as the 10 seconds ran, the live window showed, or the 10 seconds went on")

        logind.setLocked(false)
        let unlocked = monotonicMicroseconds()
        try await until("Reqly to hear the unlock again", seconds: 2) { !tray.lock.isLocked }
        try require(tray.absence.due != nil, "with the session unlocked again, the 10 seconds didn't start")
        try await until("the live window to show, 10 seconds after the unlock", seconds: 13) { window.isShowing }
        let waited = Double(monotonicMicroseconds() - unlocked) / 1_000_000
        try require(waited >= IconAbsence.wait - 0.5, String(format: "the live window showed after %.1f s", waited))
        try require(model.isCapturing && !tray.isHolding, "once it showed, capturing stopped, or the icon holds Reqly")
        try standIn.comeBack()
        try await until("the icon to show once the watcher comes", seconds: 2) { tray.showsIcon && tray.isHolding }

        // Locked without a word, as Reqly hides in the panel: it asks logind as the icon goes.
        gtk_window_close(cast(window.window))
        try await until("the live window to hide again") { !window.isShowing }
        logind.setLocked(true, says: false)
        try standIn.leave()
        try await until("Reqly to see the watcher go") { model.notificationArea == .none }
        try await until("Reqly to ask logind as the icon went", seconds: 2) { tray.lock.isLocked }
        try require(tray.absence.due == nil, "with the session locked as the icon went, the 10 seconds started")
        logind.setLocked(false)
        try await until("Reqly to hear the last unlock", seconds: 2) { !tray.lock.isLocked }
        try standIn.comeBack()
        try await until("the icon to show after the unlock", seconds: 2) { tray.showsIcon && tray.absence.due == nil }

        // No logind: the session counts as unlocked.
        let none = SessionLock(address: "unix:path=\(scratch.path)/no-logind")
        defer { none.close() }
        var answer: Bool?
        none.read { answer = $0 }
        try await until("the lock to find no logind", seconds: 2) { answer != nil }
        try require(answer == false && !none.isLocked && !none.logindAnswered, "with no logind, the session is locked")
        tray.followLock(at: app.options.logindBus)
        note(
            String(
                format:
                    "the lock, said from \(LogindStandIn.ownPath): hidden while locked; locked without a word as "
                    + "the 10 seconds ran, read after %.1f s, hidden; the live window back %.1f s after the unlock; "
                    + "a lock without a word, read as the icon went; no logind, unlocked", reread, waited))
    }

    // MARK: - The setting

    /// Off, Reqly's name leaves the bus, and closing the live window hides it and stops capturing,
    /// closing the Rules window, as with no icon; on, it registers again.
    private func checkTraySetting(
        _ service: String, row: Widget, standIn: TrayStandIn, tray: Tray
    ) async throws {
        // A run may have files' windows open already: this one is the newest.
        let files = app.fileWindows.count
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window") {
            self.app.fileWindows.count > files && self.app.fileWindows.last?.list.total ?? 0 > 0
        }
        let file = try present(app.fileWindows.last, "Mac 1.0.reqly's window didn't open")
        // Changed elsewhere, the row follows.
        try model.changeSettings { $0.showsNotificationIcon = false }
        try await until("the row's switch to follow the setting off", seconds: 2) {
            adw_switch_row_get_active(cast(row)) == 0 && tray.item == nil
        }
        try model.changeSettings { $0.showsNotificationIcon = true }
        try await until("the row's switch to follow the setting on", seconds: 2) {
            adw_switch_row_get_active(cast(row)) != 0 && tray.showsIcon
        }
        adw_switch_row_set_active(cast(row), 0)
        try await until("Reqly's name to leave the bus", seconds: 2) {
            tray.item == nil && (try? standIn.hasOwner(service)) == false
        }
        try require(!model.settings.showsNotificationIcon, "the switch didn't turn the setting off")
        try require(model.notificationArea == .off, "with the setting off, Reqly says \(model.notificationArea)")
        try require(
            string(adw_action_row_get_subtitle(cast(row))) ?? "" == "", "with the setting off, the row says why")
        try require(!tray.isHolding, "with the setting off, the icon holds Reqly")
        gtk_window_close(cast(window.window))
        try await until("the live window to hide and capturing to stop") {
            !self.window.isShowing && self.model.capture == .stopped
        }
        // The Rules window has gone, so only the list says so.
        try require(
            secondaries(RulesWindow.self).isEmpty, "with no icon, closing the live window left the Rules window open")
        try require(!app.isQuitting, "closing the live window quit Reqly, with a file's window open")
        app.presentLive()
        try await until("the live window to show again") { self.window.isShowing }
        app.closeWindow(file)
        try await until("the file's window to close") { self.app.fileWindows.count == files }
        let registered = standIn.registrations.count
        adw_switch_row_set_active(cast(row), 1)
        try await until("Reqly to register again with the setting on", seconds: 2) {
            standIn.registrations.count > registered && tray.showsIcon
        }
        note(
            "the setting: the row followed it off and on; off, Reqly's name left the bus and closing stopped "
                + "capturing; on, it registered again")
    }

    // MARK: - A copy of Reqly

    /// A copy of Reqly, the only one under an ID of its own, started with `--start-capturing`, as
    /// the desktop file's Start Capturing starts it: it captures, and registers its own icon.
    /// Stop Capturing from its menu stops it; another launch with `--start-capturing` hands it to
    /// the copy, which captures again, and quits with status 0, with no session of its own; and
    /// Quit Reqly from the copy's menu ends it with status 0, with the stand-in's settings back,
    /// its icon gone from the bus as it starts quitting, rather than once its slow close has ended.
    private func checkTrayCopy(_ standIn: TrayStandIn) async throws {
        let id = "net.reqly.SelfCheck.Tray\(getpid())"
        let files = try ChildFiles("tray", in: scratch)
        try JSONEncoder().encode(Self.yourProxySettings).write(to: files.standIn)
        let registered = standIn.registrations.count
        let copy = try ChildRun(
            files.arguments() + ["--app-id", id, "--port", "0", "--start-capturing", "--close-delay", "2000"],
            environment: ["GTK_A11Y": "none"])
        defer { copy.stop() }
        try await until("the copy to register its icon", seconds: 30) { standIn.registrations.count > registered }
        let service = standIn.registrations[registered].service
        try require(service != "org.kde.StatusNotifierItem-\(getpid())-1", "the copy registered this Reqly's item")
        func status() async -> String? {
            try? await menuEntries(service, ids: [TrayMenu.status], names: ["label"], standIn: standIn).first?.label
        }
        func untilItsMenu(_ what: String, _ condition: (String?) -> Bool) async throws {
            let limit = monotonicMicroseconds() + 20_000_000
            while !condition(await status()) {
                if Task.isCancelled || monotonicMicroseconds() >= limit {
                    throw Failure("gave up waiting for \(what): its menu says \(await status() ?? "nothing")")
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        try await untilItsMenu("the copy to capture as it starts") { $0?.hasPrefix("Capturing on Port ") == true }
        try require(
            try DesktopProxyStandIn(file: files.standIn).read() != Self.yourProxySettings,
            "the copy captures, but its stand-in has your settings")
        try await click(TrayMenu.capture, on: service, standIn: standIn)
        try await untilItsMenu("the copy to stop capturing") { $0 == "Not Capturing" }
        try require(
            try DesktopProxyStandIn(file: files.standIn).read() == Self.yourProxySettings,
            "the copy stopped capturing, but its stand-in hasn't your settings")
        note("a copy, \(copy.identifier), started with --start-capturing: it captured, and stopped from its menu")

        let second = try ChildFiles("tray-second", in: scratch)
        let two = try ChildRun(second.arguments() + ["--app-id", id, "--start-capturing"])
        defer { two.stop() }
        let secondStatus = await two.wait()
        noteCrash(secondStatus, of: second, as: "the launch with --start-capturing")
        try require(
            secondStatus == 0,
            "the launch with --start-capturing ended with \(secondStatus.map(String.init) ?? "a signal")")
        try require(
            !FileManager.default.fileExists(atPath: second.sessions.path),
            "the launch with --start-capturing opened a session")
        try await untilItsMenu("the copy to capture as the launch asked") {
            $0?.hasPrefix("Capturing on Port ") == true
        }
        note("a launch with --start-capturing, \(two.identifier), handed it over, and quit with status 0")

        let quitting = monotonicMicroseconds()
        try await click(TrayMenu.quit, on: service, standIn: standIn)
        try await until("the copy's item to leave the bus as it quits", seconds: 2) {
            (try? standIn.hasOwner(service)) == false
        }
        let left = Double(monotonicMicroseconds() - quitting) / 1_000_000
        let status = await copy.wait()
        let ended = Double(monotonicMicroseconds() - quitting) / 1_000_000
        try require(
            ended - left >= 1.5, String(format: "the copy's item left the bus %.1f s after Quit, as it ended", left))
        noteCrash(status, of: files, as: "the copy")
        try require(status == 0, "Quit Reqly ended the copy with \(status.map(String.init) ?? "a signal")")
        try require(
            try DesktopProxyStandIn(file: files.standIn).read() == Self.yourProxySettings,
            "once the copy quit, its stand-in hasn't your settings")
        try require(
            !FileManager.default.fileExists(atPath: files.restoreFile.path),
            "once the copy quit, its restore file is there")
        try require((try? standIn.hasOwner(service)) == false, "once the copy quit, its item is on the bus")
        let complaints = files.log.split(separator: "\n").filter {
            $0.contains("-CRITICAL **") || $0.contains("-WARNING **")
        }
        try require(complaints.isEmpty, "the copy's log has \(complaints.joined(separator: " | "))")
        note(
            String(
                format: "Quit Reqly, while it captured, took its icon away after %.1f s, ended the copy with status 0 "
                    + "after %.1f s, and put its stand-in's settings back", left, ended))
    }

    // MARK: - Copies of Reqly with parts of their own

    /// Runs `part` in a copy of Reqly with `options`, and notes what it noted.
    private func runTrayCopy(_ part: String, options: [String]) async throws {
        let lines = try await runInCopy([part], options: options)
        try require(lines.contains { $0.hasPrefix("PASS \(part) ") }, "the copy's \(part): \(lines)")
        for line in lines where line.hasPrefix(" ") {
            note("\(part): \(line.trimmingCharacters(in: .whitespaces))")
        }
    }

    /// In a copy of Reqly started with only a file, while the tray part's stand-in serves a panel:
    /// Start Capturing from its menu does the live window's first showing's work, which opens the
    /// connections, without showing it; closing the file's window, its only window, leaves it
    /// running in the panel, capturing, as the icon holds it; and once it doesn't capture, closing
    /// a file's window again quits it, as its live window never showed.
    func checkTrayUnseen() async throws {
        let tray = try present(app.tray, "Reqly has no notification area icon")
        let file = try present(app.fileWindows.first, "there's no file window")
        try require(app.liveWindow == nil, "the live window showed, in a Reqly started with a file")
        try await until("the icon to show", seconds: 10) { tray.showsIcon }
        try await until("the session to open", seconds: 10) { model.session != nil && !model.isOpening }
        try require(model.connections == nil, "the connections opened before the live window showed")
        tray.startCapturing(token: nil)
        try await until("capturing to start from the menu") { model.isCapturing || model.problem != nil }
        try require(model.isCapturing, model.problem ?? "capturing didn't start")
        try require(model.connections != nil, "capturing started from the menu without the connections")
        try require(app.liveWindow == nil, "Start Capturing from the menu showed the live window")
        app.closeWindow(file)
        try await Task.sleep(for: .milliseconds(500))
        try require(
            !app.isQuitting && model.isCapturing && app.fileWindows.isEmpty,
            "closing its only window, while it captured from the menu, quit Reqly or stopped capturing")
        note("captured from the menu, with the connections open, and ran on in the panel once its only window closed")

        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window again") { self.app.fileWindows.first?.list.total ?? 0 > 0 }
        let again = try present(app.fileWindows.first, "Mac 1.0.reqly's window didn't open again")
        await model.setCapturing(false)
        try require(model.capture == .stopped, "capturing didn't stop")
        app.closeWindow(again)
        try require(
            app.isQuitting, "not capturing, with its live window never shown, closing its last window didn't quit")
        note("not capturing, it quit as its file's window closed")
    }

    /// In a copy of Reqly started with only a file, with `--starts-capturing yes`, while the tray
    /// part's stand-in serves a panel: the live window shown, then closed into the panel at once,
    /// before its first showing's work has run, still starts capturing, as you asked for that as
    /// Reqly opens.
    func checkTrayFirstShowing() async throws {
        let tray = try present(app.tray, "Reqly has no notification area icon")
        try require(app.liveWindow == nil && model.options.startsCapturing == true, "the copy isn't as it should be")
        try await until("the icon to show", seconds: 10) { tray.showsIcon }
        try await until("the session to open", seconds: 10) { model.session != nil && !model.isOpening }
        // In one go, so the work, which waits for the certificate first, hasn't run yet.
        let live = try present(app.presentLive(), "the live window didn't show")
        app.closeWindow(live)
        try require(!live.isShowing && model.liveWindowIsInPanel, "the live window didn't go into the panel")
        try await until("capturing to start, with the live window in the panel", seconds: 10) {
            model.isCapturing || model.problem != nil
        }
        try require(model.isCapturing && !live.isShowing, model.problem ?? "the live window came back")
        note("the live window went into the panel as it first showed, and capturing started all the same")
        await model.setCapturing(false)
    }

    /// In a copy of Reqly under an ID of its own, while the tray part's stand-in serves a panel: a
    /// launch with `--start-capturing`, and the token a desktop gives a launch, hands it the action
    /// with that token, as GtkApplication hands a launch's on, which the display keeps; with the
    /// icon there, capturing starts, and the desktop hears that the launch is done, as no window
    /// shows. On X11, GDK takes the time in the token as your last input's, and lets the startup
    /// ID go once it's done.
    func checkTrayLaunch() async throws {
        let tray = try present(app.tray, "Reqly has no notification area icon")
        let id = try present(app.options.appID, "the copy has no ID of its own")
        try await until("the icon to show", seconds: 10) { tray.showsIcon }
        try await until("the session to open", seconds: 10) { model.session != nil && !model.isOpening }
        try require(!model.isCapturing, "the copy captures as it starts")
        let token = "reqly-self-check-launch_TIME4242"
        let files = try ChildFiles("launch", in: scratch)
        let launch = try ChildRun(
            files.arguments() + ["--app-id", id, "--start-capturing"],
            environment: ["DESKTOP_STARTUP_ID": token, "XDG_ACTIVATION_TOKEN": token])
        defer { launch.stop() }
        let status = await launch.wait()
        noteCrash(status, of: files, as: "the launch with --start-capturing")
        try require(
            status == 0, "the launch with --start-capturing ended with \(status.map(String.init) ?? "a signal")")
        try await until("capturing to start as the launch asked") { model.isCapturing || model.problem != nil }
        try require(model.isCapturing, model.problem ?? "capturing didn't start")
        guard let display = gdk_display_get_default(), typeName(raw(display)) == "GdkX11Display" else {
            note("a launch with --start-capturing and a token started capturing; not on X11, so no time to read")
            await model.setCapturing(false)
            return
        }
        typealias Time = @convention(c) (OpaquePointer?) -> UInt32
        typealias StartupID = @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
        let userTime = try present(Newer.lookup("gdk_x11_display_get_user_time", as: Time.self), "GDK has no time")
        let startupID = try present(
            Newer.lookup("gdk_x11_display_get_startup_notification_id", as: StartupID.self), "GDK has no startup ID")
        let time = userTime(display)
        try require(time == 4242, "the launch's token didn't come with Start Capturing: GDK's last input is at \(time)")
        let kept = startupID(display).map { String(cString: $0) }
        try require(kept == nil, "the launch isn't done: the display keeps its startup ID, \(kept ?? "")")
        note("a launch with --start-capturing handed over the desktop's token, and with the icon, the launch was done")
        await model.setCapturing(false)
    }

    /// In a copy of Reqly started with only a file, with a stand-in of its own for a panel: once it
    /// runs with no window, not capturing, as Stop Capturing from its menu leaves it after its only
    /// window closed, the live window shows 10 seconds after the watcher goes, rather than Reqly
    /// ending unseen.
    func checkTrayNoWindow() async throws {
        let tray = try present(app.tray, "Reqly has no notification area icon")
        let file = try present(app.fileWindows.first, "there's no file window")
        let bus = try present(ProcessInfo.processInfo.environment["DBUS_SESSION_BUS_ADDRESS"], "there's no session bus")
        let standIn = try TrayStandIn(address: bus)
        defer { standIn.vanish() }
        try await until("the icon to show", seconds: 10) { tray.showsIcon }
        try await until("the session to open", seconds: 10) { model.session != nil && !model.isOpening }
        tray.startCapturing(token: nil)
        try await until("capturing to start from the menu") { model.isCapturing || model.problem != nil }
        try require(model.isCapturing, model.problem ?? "capturing didn't start")
        app.closeWindow(file)
        await model.setCapturing(false)
        try require(
            app.fileWindows.isEmpty && app.liveWindow == nil && model.capture == .stopped && tray.isHolding
                && !app.isQuitting,
            "the copy isn't running with no window, not capturing, held by its icon")
        try standIn.leave()
        let left = monotonicMicroseconds()
        try await until("the live window to show once the watcher has gone", seconds: 13) {
            app.liveWindow?.isShowing == true || app.isQuitting
        }
        let waited = Double(monotonicMicroseconds() - left) / 1_000_000
        try require(!app.isQuitting, String(format: "Reqly quit unseen %.1f s after the watcher went", waited))
        let after = String(format: "%.1f s after the watcher went", waited)
        try require(waited >= IconAbsence.wait - 0.5, "the live window showed \(after)")
        note("with no window, not capturing: the live window showed \(after)")
    }

    // MARK: - The glyph

    /// The glyph as GTK finds it by name and draws a symbolic icon, in a panel's text color: light
    /// on a dark panel and dark on a light one, at 16, 22 and 24 pixels, with enough pixels in the
    /// text's color to catch a glyph GTK doesn't recolor. At 16 pixels, on the grid it's drawn on, a
    /// few pixels are where they should be: the bars' and the band's in the text's color, the disc's,
    /// below the band, in the gap between the band and the line and in the line's row, where the
    /// line stops at the disc, partway between the text's color and the panel's, and the panel's
    /// above and below each bar, above the disc and in the corner, which catches a glyph drawn
    /// wrong, such as one whose band touches the line or whose line runs through the disc. The text
    /// check in ``checkTrayItem(_:standIn:)`` keeps masks and clip paths out.
    private func checkGlyph() throws {
        guard let display = gdk_display_get_default(), let theme = gtk_icon_theme_get_for_display(display),
            let native = gtk_widget_get_native(window.window), let renderer = gtk_native_get_renderer(native)
        else { throw Failure("there's nothing to draw the glyph with") }
        let schemes: [(name: String, text: GdkRGBA, panel: GdkRGBA)] = [
            (
                "dark", GdkRGBA(red: 1, green: 1, blue: 1, alpha: 1),
                GdkRGBA(red: 0.14, green: 0.14, blue: 0.14, alpha: 1)
            ),
            (
                "light", GdkRGBA(red: 0.13, green: 0.13, blue: 0.13, alpha: 1),
                GdkRGBA(red: 0.98, green: 0.98, blue: 0.98, alpha: 1)
            ),
        ]
        var found: [String] = []
        var paths: Set<String> = []
        for size in [16, 22, 24] {
            let icon = try present(
                gtk_icon_theme_lookup_icon(
                    theme, Icons.glyphName, nil, Int32(size), 1, GTK_TEXT_DIR_NONE, GtkIconLookupFlags(rawValue: 0)),
                "GTK found no \(Icons.glyphName)")
            defer { g_object_unref(raw(icon)) }
            try require(gtk_icon_paintable_is_symbolic(icon) != 0, "GTK doesn't take \(Icons.glyphName) as symbolic")
            if let file = gtk_icon_paintable_get_file(icon) {
                paths.insert(takeString(g_file_get_path(file)) ?? "?")
                g_object_unref(raw(file))
            }
            for scheme in schemes {
                // The panel, with 4 pixels around the glyph.
                let side = Float(size + 8)
                let snapshot = gtk_snapshot_new()!
                var whole = graphene_rect_t()
                graphene_rect_init(&whole, 0, 0, side, side)
                var panel = scheme.panel
                gtk_snapshot_append_color(snapshot, &panel, &whole)
                var corner = graphene_point_t(x: 4, y: 4)
                gtk_snapshot_translate(snapshot, &corner)
                // The text's color, then error's, warning's and success's, which the glyph doesn't use.
                let colors = [scheme.text, scheme.text, scheme.text, scheme.text]
                colors.withUnsafeBufferPointer {
                    gtk_symbolic_paintable_snapshot_symbolic(
                        cast(icon), cast(snapshot), Double(size), Double(size), $0.baseAddress, gsize($0.count))
                }
                guard let node = gtk_snapshot_free_to_node(snapshot) else { throw Failure("the glyph drew nothing") }
                defer { gsk_render_node_unref(node) }
                guard let texture = gsk_renderer_render_texture(renderer, node, &whole) else {
                    throw Failure("the renderer drew nothing for the glyph")
                }
                defer { g_object_unref(raw(texture)) }
                let file = try picture("tray-glyph-\(size)-\(scheme.name).png")
                guard gdk_texture_save_to_png(texture, file.path) != 0 else {
                    throw Failure("couldn't save \(file.path)")
                }
                let width = Int(gdk_texture_get_width(texture))
                let height = Int(gdk_texture_get_height(texture))
                var bytes = [UInt8](repeating: 0, count: width * height * 4)
                bytes.withUnsafeMutableBufferPointer { gdk_texture_download(texture, $0.baseAddress, gsize(width * 4)) }
                // The glyph's own pixels: light on the dark panel, dark on the light one. Its lines
                // are a pixel high on its grid, so it has fewer of them than its size: with GTK 4.14,
                // 4.18 and 4.22, 12 at 16 pixels, 16 at 22 and 18 at 24, or 28 on 4.22's dark panel.
                // A glyph GTK doesn't recolor has none on the dark panel, so 3 catches that, and stays
                // below the bars' own 4 at 16 pixels, so a glyph that's lost its band fails on the band.
                let wantsLight = scheme.name == "dark"
                let glyphPixels = stride(from: 0, to: bytes.count, by: 4).filter { pixel in
                    let channels = bytes[pixel..<pixel + 3]
                    return wantsLight ? channels.allSatisfy { $0 >= 0xC0 } : channels.allSatisfy { $0 <= 0x40 }
                }.count
                try require(
                    glyphPixels >= 3,
                    "at \(size) pixels, on a \(scheme.name) panel, the glyph has \(glyphPixels) "
                        + "\(wantsLight ? "light" : "dark") pixels")
                var drawn = "\(size) px \(scheme.name): \(glyphPixels)"
                if size == 16 {
                    let shares = try checkGlyphPixels(
                        bytes, width: width, text: scheme.text, panel: scheme.panel, scheme.name)
                    drawn += String(
                        format: " (the disc at %.0f%%, the gap at %.0f%%)", shares.disc * 100, shares.gap * 100)
                }
                found.append(drawn)
            }
        }
        let from = paths.sorted().joined(separator: ", ")
        note("the glyph, from \(from), drawn light and dark: \(found.joined(separator: "; "))")
    }

    /// Pixels of the glyph drawn at 16 pixels, 4 in from the picture's corner, each wholly inside
    /// one of its shapes: the left bar's and the right one's, at x 2 and 13 of row 7, the line's
    /// only row, and the band's, the line inside the disc, at x 7 of row 5, in the text's color;
    /// the disc's, at 38% of it, at x 8 of row 9, of row 7, the line's row, where the line stops at
    /// the disc, and of row 6, the gap between the band and the line, partway from the panel's color
    /// to the text's, as GTK blends it, and not the text's; and outside the shapes, at x 2 and 13 of
    /// rows 6 and 8, above and below each bar, at x 8 of row 1, above the disc, and at x 0 of row 0,
    /// the panel's. So a glyph whose band touches the line, whose line, or either half of it, is 2
    /// pixels high or whose line runs through the disc fails. Returns how far the disc at row 9 and
    /// the gap are from the panel's color to the text's.
    private func checkGlyphPixels(
        _ bytes: [UInt8], width: Int, text: GdkRGBA, panel: GdkRGBA, _ scheme: String
    ) throws -> (disc: Double, gap: Double) {
        func value(_ x: Int, _ y: Int) -> Double {
            let pixel = ((y + 4) * width + x + 4) * 4
            return (0..<3).map { Double(bytes[pixel + $0]) }.reduce(0, +) / 3 / 255
        }
        let textValue = Double(text.red + text.green + text.blue) / 3
        let panelValue = Double(panel.red + panel.green + panel.blue) / 3
        func share(_ found: Double) -> Double { (found - panelValue) / (textValue - panelValue) }
        let isText = { (found: Double) in abs(found - textValue) < 0.1 }
        let isPanel = { (found: Double) in abs(found - panelValue) < 0.1 }
        // GTK 4.14, 4.18 and 4.22 blend the disc in sRGB, so it's 38% of the way on both panels. A
        // GTK that blended in linear light would put it about 60% of the way on the dark panel and
        // 22% on the light one. The text's color is past 88%.
        let isDisc = { (found: Double) in (0.15...0.75).contains(share(found)) }
        let wanted: [(x: Int, y: Int, what: String, isRight: (Double) -> Bool)] = [
            (2, 7, "the left bar", isText), (13, 7, "the right bar", isText), (7, 5, "the band", isText),
            (8, 9, "the disc", isDisc), (8, 7, "the disc in the line's row", isDisc),
            (8, 6, "the gap between the band and the line", isDisc),
            (2, 6, "above the left bar", isPanel), (2, 8, "below the left bar", isPanel),
            (13, 6, "above the right bar", isPanel), (13, 8, "below the right bar", isPanel),
            (8, 1, "above the disc", isPanel), (0, 0, "the corner", isPanel),
        ]
        for pixel in wanted {
            let found = value(pixel.x, pixel.y)
            try require(
                pixel.isRight(found),
                "at 16 pixels, on a \(scheme) panel, \(pixel.what) at (\(pixel.x), \(pixel.y)) is "
                    + String(
                        format: "%.2f, %.0f%% of the way from the panel's %.2f to the text's %.2f", found,
                        share(found) * 100, panelValue, textValue))
        }
        return (share(value(8, 9)), share(value(8, 6)))
    }
}
