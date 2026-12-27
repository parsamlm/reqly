import CGtk
import Foundation
import GtkBinding
import LinuxDesktop
import ReqlyModel

extension SelfCheck {
    /// The notification area's icon and its menu, with a stand-in for a panel on the session bus
    /// while the part runs, and one for logind on a bus of its own.
    static let trayParts: [Part] = [
        Part(name: "tray", seconds: 90) { try await $0.checkTray() }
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
    /// them; closing the live window hides it into the panel, which goes on capturing, and the
    /// watcher going and coming, with the session locked and unlocked, and with no logind; no
    /// host; the setting off and on; and Start Capturing from the desktop file and Quit Reqly in
    /// a copy of Reqly. The glyph is drawn as GTK draws symbolic icons, light on dark and dark on
    /// light. Everything is as it was once it ends, but for the icon, which shows until the
    /// stand-in goes.
    func checkTray() async throws {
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

        // 6. As Cinnamon clicks Stop Capturing, by EventGroup, with an id the menu doesn't have.
        let unknown = try await standIn.call(
            "EventGroup", of: DBusMenu.interface, at: DBusMenu.path, on: service,
            with: "([(\(TrayMenu.capture), 'clicked', <int32 0>, uint32 0), (99, 'clicked', <int32 0>, uint32 0)],)"
        ) { reply in variantChild(reply, 0) { variantChildren($0) { variantInt32($0) ?? 0 } } }.get()
        try require(unknown == [99], "EventGroup gave \(unknown), not [99]")
        try await until("capturing to stop from the menu") { model.capture == .stopped }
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
        note("EventGroup: Stop Capturing with id 99 gave ([99],), and only unknown ids, InvalidArgs")

        // 7. Breakpoints, by Event, and its checkmark.
        try await checkTrayRules(service, standIn: standIn)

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
        note("closed: the live window hid, capturing and the Rules window went on, and the notice said “\(notice)”")

        // 9. Coming back: Activate, as Cinnamon's left click, then Open Reqly after a token.
        try await standIn.call(
            "Activate", of: StatusNotifierItem.interface, at: StatusNotifierItem.path, on: service, with: "(0, 0)"
        ) { _ in () }.get()
        try await until("Activate to bring the live window back", seconds: 3) { window.isShowing }
        gtk_window_close(cast(window.window))
        try await until("the live window to hide again") { !window.isShowing }
        try require(tray.said.count == said + 1, "the notice came again: \(tray.said)")
        let openToken = "reqly-self-check-tray-open_TIME\(xTime(of: rules.window))"
        try await standIn.call(
            "ProvideXdgActivationToken", of: StatusNotifierItem.interface, at: StatusNotifierItem.path, on: service,
            with: "('\(openToken)',)"
        ) { _ in () }.get()
        try await click(TrayMenu.openReqly, on: service, standIn: standIn)
        try await until("Open Reqly to bring the live window back", seconds: 3) { window.isShowing }
        if gdk_display_get_default().map({ typeName(raw($0)) == "GdkX11Display" }) ?? false {
            try require(ActivationToken.kept == openToken, "Open Reqly kept \(ActivationToken.kept ?? "no token")")
        }
        note("Activate brought the live window back, and Open Reqly did, with the token the panel sent")

        // 10. The watcher goes and comes while Reqly hides in the panel, then the lock.
        gtk_window_close(cast(window.window))
        try await until("the live window to hide once more") { !window.isShowing }
        try await checkWatcherGoes(standIn, tray: tray, subtitle: subtitle) { try standIn.leave() }
        try await checkWatcherGoes(standIn, tray: tray, subtitle: subtitle) { standIn.vanish() }
        note("the watcher left, then vanished: Reqly stayed in the panel each time, and registered again at once")
        try await checkLock(standIn, tray: tray)

        // 11. No host: no icon, until one comes.
        standIn.setHost(false)
        try await until("Reqly to see no host", seconds: 2) { !tray.showsIcon && model.notificationArea == .none }
        try require(subtitle() == TrayWords.noNotificationArea, "with no host, the row says “\(subtitle())”")
        try require(try standIn.hasOwner(service), "with no host, Reqly's item left the bus")
        standIn.setHost(true)
        try await until("the icon to show once a host comes", seconds: 2) { tray.showsIcon }
        note("no host: no icon, and the row said so, until StatusNotifierHostRegistered")

        // 12. The setting off and on, with a file's window open, so closing the live window
        // doesn't quit.
        try await checkTraySetting(service, row: row, standIn: standIn, tray: tray)

        // 13. Start Capturing from the desktop file, and Quit Reqly, in a copy of Reqly.
        try await checkTrayCopy(standIn)

        // As it was, for the parts that follow: the setting off, so the icon's going holds nothing,
        // then on again.
        try model.changeSettings { $0.showsNotificationIcon = false }
        standIn.vanish()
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
        let wanted = [
            "Category": "ApplicationStatus", "Id": appID, "Title": "Reqly", "Status": "Active", "WindowId": "0",
            "IconName": Icons.glyphName, "IconThemePath": folder.path, "ItemIsMenu": "true", "Menu": DBusMenu.path,
        ]
        for (name, value) in wanted.sorted(by: { $0.key < $1.key }) {
            try require(properties[name] == value, "\(name) is \(properties[name] ?? "missing"), not \(value)")
        }
        let tooltip = properties["ToolTip"] ?? ""
        try require(
            tooltip.hasPrefix("('', ") && tooltip.hasSuffix("'Reqly', 'Not capturing')"), "the tooltip is \(tooltip)")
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

    // MARK: - Rules

    /// Breakpoints, by Event: the rule kind switches, and its checkmark follows, then back.
    private func checkTrayRules(_ service: String, standIn: TrayStandIn) async throws {
        try await until("the rules to load") { model.rules != nil }
        let isOn = { self.model.rules?.set.kindsOn.contains(.breakpoint) == true }
        let before = isOn()
        func checkmark() async throws -> Int32? {
            try await menuEntries(service, ids: [TrayMenu.breakpoints], names: ["toggle-state"], standIn: standIn)
                .first?.toggleState
        }
        try require(try await checkmark() == (before ? 1 : 0), "Breakpoints' checkmark isn't the rule kind's")
        try await click(TrayMenu.breakpoints, on: service, standIn: standIn)
        try await until("Breakpoints to switch from the menu") { isOn() != before }
        try require(try await checkmark() == (before ? 0 : 1), "Breakpoints' checkmark didn't follow")
        try await click(TrayMenu.breakpoints, on: service, standIn: standIn)
        try await until("Breakpoints to switch back") { isOn() == before }
        try require(try await checkmark() == (before ? 1 : 0), "Breakpoints' checkmark didn't follow back")
        note("Breakpoints: switched \(before ? "off" : "on") and back from the menu, with its checkmark")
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

    /// With the stand-in for logind: the watcher goes as the session locks, and Reqly stays in the
    /// panel while it's locked; once it's unlocked, the live window shows after 10 seconds with no
    /// watcher, and Reqly registers once one comes. With no logind, the session counts as
    /// unlocked.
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

        logind.setLocked(false)
        let unlocked = monotonicMicroseconds()
        try await until("Reqly to hear the unlock", seconds: 2) { !tray.lock.isLocked }
        try require(tray.absence.due != nil, "with the session unlocked, the 10 seconds didn't start")
        try await until("the live window to show, 10 seconds after the unlock", seconds: 13) { window.isShowing }
        let waited = Double(monotonicMicroseconds() - unlocked) / 1_000_000
        try require(waited >= IconAbsence.wait - 0.5, String(format: "the live window showed after %.1f s", waited))
        try require(model.isCapturing && !tray.isHolding, "once it showed, capturing stopped, or the icon holds Reqly")
        try standIn.comeBack()
        try await until("the icon to show once the watcher comes", seconds: 2) { tray.showsIcon && tray.isHolding }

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
                format: "the lock: hidden while locked, the live window back %.1f s after the unlock; no logind, "
                    + "unlocked", waited))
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
        note("the setting: off, Reqly's name left the bus and closing stopped capturing; on, it registered again")
    }

    // MARK: - A copy of Reqly

    /// A copy of Reqly, the only one under an ID of its own, started with `--start-capturing`, as
    /// the desktop file's Start Capturing starts it: it captures, and registers its own icon.
    /// Stop Capturing from its menu stops it; another launch with `--start-capturing` hands it to
    /// the copy, which captures again, and quits with status 0, with no session of its own; and
    /// Quit Reqly from the copy's menu ends it with status 0, with the stand-in's settings back.
    private func checkTrayCopy(_ standIn: TrayStandIn) async throws {
        let id = "net.reqly.SelfCheck.Tray\(getpid())"
        let files = try ChildFiles("tray", in: scratch)
        try JSONEncoder().encode(Self.yourProxySettings).write(to: files.standIn)
        let registered = standIn.registrations.count
        let copy = try ChildRun(
            files.arguments() + ["--app-id", id, "--port", "0", "--start-capturing"], environment: ["GTK_A11Y": "none"])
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

        try await click(TrayMenu.quit, on: service, standIn: standIn)
        let status = await copy.wait()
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
        note("Quit Reqly, while it captured, ended the copy with status 0, and put its stand-in's settings back")
    }

    // MARK: - The glyph

    /// The glyph as GTK finds it by name and draws a symbolic icon, in a panel's text color: light
    /// on a dark panel and dark on a light one, at 16, 22 and 24 pixels. A mask or a clip path would
    /// leave it black on the dark panel.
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
                // The glyph's own pixels: light on the dark panel, dark on the light one.
                let wantsLight = scheme.name == "dark"
                let glyphPixels = stride(from: 0, to: bytes.count, by: 4).filter { pixel in
                    let channels = bytes[pixel..<pixel + 3]
                    return wantsLight ? channels.allSatisfy { $0 >= 0xC0 } : channels.allSatisfy { $0 <= 0x40 }
                }.count
                try require(
                    glyphPixels >= size,
                    "at \(size) pixels, on a \(scheme.name) panel, the glyph has \(glyphPixels) "
                        + "\(wantsLight ? "light" : "dark") pixels")
                found.append("\(size) px \(scheme.name): \(glyphPixels)")
            }
        }
        let from = paths.sorted().joined(separator: ", ")
        note("the glyph, from \(from), drawn light and dark: \(found.joined(separator: ", "))")
    }
}
