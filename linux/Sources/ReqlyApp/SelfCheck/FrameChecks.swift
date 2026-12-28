import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

extension SelfCheck {
    /// The app's frame: its windows, menus and shortcuts.
    static let frameParts: [Part] = [
        Part(name: "frame", seconds: 150) { try await $0.checkFrame() }
    ]

    /// A real notification, in a copy of Reqly the frame part starts: see ``probeNotifications()``.
    static let notificationProbeParts: [Part] = [
        Part(name: "notification-probe", seconds: 20) { try await $0.probeNotifications() }
    ]

    /// The shortcuts have their actions; the Rules button and Shift+Ctrl+B turn Breakpoints on and
    /// off, and the button says so, and Shift+Ctrl+B, Shift+Ctrl+T and Space in the Rules menu to
    /// screen readers too; Keyboard Shortcuts opens over the window Ctrl+? is pressed in, focused,
    /// and closes; the new actions wait behind a dialog; F1 opens Help, over About too, which a
    /// test run only notes; Shift+Ctrl+D runs Devices, not GTK's Inspector; a file's window has no
    /// capture switch or Rules button, the Request menu's entries in its rows' menu, and Show Live
    /// Traffic; Ctrl+W closes it, but not the live window; the new events reach the app's model.
    /// GTK warns of nothing meanwhile.
    func checkFrame() async throws {
        let window = window
        _ = try await session()
        try checkShortcutActions()
        let steps: [(String, () async throws -> Void)] = [
            ("the Rules button", { try await self.checkRulesButton(window) }),
            ("Keyboard Shortcuts", { try await self.checkShortcutsDialog(window) }),
            ("behind a dialog", { try await self.checkBehindADialog(window) }),
            ("F1", { try await self.checkHelpKey(window) }),
            ("Shift+Ctrl+D", { try await self.checkDevicesKey(window) }),
            ("a file's window", { try await self.checkFileWindow(window) }),
            ("files that don't open", { try await self.checkFilesThatDontOpen() }),
            ("the new events", { try await self.checkNewEvents() }),
            ("getting your attention", { try await self.checkAttention(window) }),
            ("a window of the live window's", { try await self.checkSecondaryWindow(window) }),
            ("the banners", { try await self.checkBanners(window) }),
            ("the Messages page", { try await self.checkMessagesPage() }),
            ("a closed file window", { try await self.checkClosedWindowGoes() }),
        ]
        for (name, step) in steps {
            let (_, lines) = try await standardError { try await step() }
            let complaints = lines.filter { $0.contains("-WARNING **") || $0.contains("-CRITICAL **") }
            try require(complaints.isEmpty, "with \(name), GTK said \(complaints.joined(separator: " | "))")
        }
    }

    /// Each shortcut Keyboard Shortcuts lists that's an action's has exactly its keys.
    private func checkShortcutActions() throws {
        let actions: [(String, String)] = [
            ("app.new-request", "<Control>n"), ("app.open", "<Control>o"), ("win.save-session", "<Control>s"),
            ("win.export-har", "<Shift><Control>e"), ("win.close", "<Control>w"), ("win.copy-url", "<Shift><Control>c"),
            ("win.copy-curl", "<Control><Alt>c"), ("app.breakpoints", "<Shift><Control>b"),
            ("app.slow-network", "<Shift><Control>t"), ("app.continue-all", "<Control><Alt>Return"),
            ("app.show-rules", "<Control><Alt>r"), ("app.devices", "<Shift><Control>d"),
            ("app.shortcuts", "<Control>question"), ("app.help", "F1"), ("app.settings", "<Control>comma"),
            ("app.quit", "<Control>q"),
        ]
        let listed = Set(
            ShortcutList.sections.flatMap(\.items).flatMap { $0.keys.split(separator: " ") }.map(String.init))
        for (action, keys) in actions {
            var given: [String] = []
            if let accels = gtk_application_get_accels_for_action(cast(app.application), action) {
                var index = 0
                while let accel = accels[index] {
                    given.append(String(cString: accel))
                    index += 1
                }
                g_strfreev(accels)
            }
            try require(given == [keys], "\(action)'s shortcut is \(given), not \(keys)")
            try require(listed.contains(keys), "Keyboard Shortcuts doesn't list \(keys)")
        }
        note("shortcuts: \(actions.map { "\($0.1) \($0.0)" }.joined(separator: ", "))")
    }

    /// The Rules button, in the list's header bar, opens the Rules menu; Breakpoints' switch and
    /// Shift+Ctrl+B turn the kind on and off in the live session, and the button's name and icon
    /// follow. With no breakpoints, turning them on opens the Rules window on them. Screen readers
    /// hear what Shift+Ctrl+B did, and Shift+Ctrl+T, which turns Slow Network on and off without
    /// opening the Rules window, and Space on Slow Network in the open Rules menu.
    private func checkRulesButton(_ window: MainWindow) async throws {
        try await until("the live session's rules") { model.rules != nil }
        try require(
            gtk_widget_is_ancestor(window.rulesButton, window.listHeader) != 0,
            "the Rules button isn't in the list's header bar")
        try require(gtk_widget_get_visible(window.rulesButton) != 0, "the Rules button is hidden")
        let name = { gtk_widget_get_tooltip_text(window.rulesButton).map { String(cString: $0) } ?? "" }
        try require(name() == "Rules", "the Rules button is named \(name())")
        let breakpointsOn = { self.model.rules?.set.kindsOn.contains(.breakpoint) == true }
        try require(!breakpointsOn(), "Breakpoints are on as the check starts")
        activate("breakpoints")
        try await until("Breakpoints to turn on") { breakpointsOn() }
        // With no breakpoints yet, the Rules window opens on them, to add one, as on the Mac.
        try await until("the Rules window to open on Breakpoints") { self.app.rulesWindow?.kind == .breakpoint }
        let rules = try present(app.rulesWindow, "there's no Rules window")
        await settle(rules.window)
        gtk_window_close(cast(rules.window))
        try await until("the Rules window to close") { self.app.rulesWindow == nil }
        try await until("the Rules button to say so") { name() == "Rules, Breakpoints on" }
        let icon = string(gtk_menu_button_get_icon_name(cast(window.rulesButton))) ?? ""
        try require(icon == RulesMenu.onIcon, "the Rules button's icon is \(icon)")
        // The status line says so too, with the note's sentence for screen readers.
        let status = { window.statusWords ?? StatusLine(status: "") }
        let words = "Breakpoints on"
        try await until("the status line to say so") { status().text.contains(" · \(words)") }
        try require(
            status().description.contains("Breakpoints are on"),
            "the status line's sentences are “\(status().description)”")
        note("Breakpoints' switch: on, the button named \(name()), with \(icon); the status line: “\(status().text)”")
        // Screen readers hear what Shift+Ctrl+B did, from the window, as nothing where the focus
        // is says it.
        let network = model.rules?.set.network ?? NetworkConditions()
        let off = RuleWords.switched(.breakpoint, isOn: false, network: network)
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            try? FakeInput.press("Shift_L", "Control_L", "b", in: window.window)
            try? await until("Shift+Ctrl+B to turn Breakpoints off") { !breakpointsOn() }
            try? await Task.sleep(for: .milliseconds(1000))
        }
        try require(!breakpointsOn(), "Shift+Ctrl+B didn't turn Breakpoints off")
        let said = heard.compactMap(\.detail)
        try require(said.contains(off), "Shift+Ctrl+B said \(said), not “\(off)”")
        try await until("the Rules button to say so") { name() == "Rules" }
        try await until("the status line to say so") { !status().text.contains(words) }
        note("Shift+Ctrl+B: off again, the button named \(name()), “\(off)” heard")
        // And Shift+Ctrl+T, on with its profile, then off.
        let slowOn = { self.model.rules?.set.kindsOn.contains(.slowNetwork) == true }
        let slow = try await AccessibilityTree.events(["object:announcement"], seconds: 6) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            try? FakeInput.press("Shift_L", "Control_L", "t", in: window.window)
            try? await until("Shift+Ctrl+T to turn Slow Network on") { slowOn() }
            try? await Task.sleep(for: .milliseconds(700))
            try? FakeInput.press("Shift_L", "Control_L", "t", in: window.window)
            try? await until("Shift+Ctrl+T to turn Slow Network off") { !slowOn() }
            try? await Task.sleep(for: .milliseconds(1000))
        }
        try require(!slowOn(), "Shift+Ctrl+T didn't turn Slow Network on and off again")
        let slowSaid = slow.compactMap(\.detail)
        let switched = [true, false].map { RuleWords.switched(.slowNetwork, isOn: $0, network: network) }
        try require(switched.allSatisfy { slowSaid.contains($0) }, "Shift+Ctrl+T said \(slowSaid), not \(switched)")
        try require(app.rulesWindow == nil, "Shift+Ctrl+T opened the Rules window")
        note("Shift+Ctrl+T: “\(switched.joined(separator: "”, then “"))”")
        // And Space on Slow Network in the open Rules menu, which stays open, as the menu's entry
        // says nothing of its change.
        let button = window.rulesButton
        gtk_menu_button_popup(cast(button))
        // Closed, if the step fails, as later parts would find it open.
        defer { gtk_menu_button_popdown(cast(button)) }
        let menu = try present(gtk_menu_button_get_popover(cast(button)), "the Rules button has no menu")
        try await until("the Rules menu to open", seconds: 3) { gtk_widget_get_mapped(cast(menu)) != 0 }
        await settle(window.window)
        let entry = try present(
            allWidgets(under: cast(menu)).first {
                typeName(raw($0)) == "GtkModelButton" && shownLabels(under: $0).contains(RuleKind.slowNetwork.title)
            }, "the Rules menu has no Slow Network")
        try require(gtk_widget_grab_focus(entry) != 0, "Slow Network in the Rules menu won't take the focus")
        let spaced = try await AccessibilityTree.events(["object:announcement"], seconds: 6) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            try? FakeInput.press("space", in: window.window)
            try? await until("Space to turn Slow Network on") { slowOn() }
            try? await Task.sleep(for: .milliseconds(700))
            try? FakeInput.press("space", in: window.window)
            try? await until("Space to turn Slow Network off") { !slowOn() }
            try? await Task.sleep(for: .milliseconds(1000))
        }
        try require(!slowOn(), "Space in the Rules menu didn't turn Slow Network on and off again")
        try require(gtk_widget_get_mapped(cast(menu)) != 0, "Space closed the Rules menu")
        let spacedSaid = spaced.compactMap(\.detail)
        try require(
            switched.allSatisfy { spacedSaid.contains($0) },
            "Space in the Rules menu said \(spacedSaid), not \(switched)")
        gtk_menu_button_popdown(cast(button))
        try await until("the Rules menu to close", seconds: 3) { gtk_widget_get_mapped(cast(menu)) == 0 }
        await settle(window.window)
        note("Space on Slow Network in the open Rules menu: “\(switched.joined(separator: "”, then “"))”")
    }

    /// Keyboard Shortcuts, Ctrl+?, opens over the live window, and again, made anew each time,
    /// with the keyboard's focus, as libadwaita 1.7 and later leave a dialog that opens again with
    /// none; Escape closes it, and Ctrl+W, which leaves the live window showing. Pressed in a
    /// window of the live window's, 640 × 400, as small as the smallest screens Reqly is for, it
    /// opens over that one, not over the live window behind, and fits it. That window, closed
    /// under it, as the live window's own windows close as it hides, takes it along, and Ctrl+?
    /// opens it again over the live window. Before libadwaita 1.8, in Reqly's own dialog, screen
    /// readers hear each shortcut's keys after its name.
    private func checkShortcutsDialog(_ window: MainWindow) async throws {
        try await checkShortcuts(over: window.window, "the live window", closingWithControlW: false, readingKeys: true)
        try await checkShortcuts(over: window.window, "the live window", closingWithControlW: true)
        try require(window.isShowing, "Ctrl+W, closing Keyboard Shortcuts, hid the live window")
        let other = FrameTestWindow(app: app, width: 640, height: 400)
        app.addSecondary(other)
        gtk_window_present(cast(other.window))
        try await until("the window of the live window's to show") { gtk_widget_get_mapped(other.window) != 0 }
        await settle(other.window)
        let name = "a window of the live window's"
        try await checkShortcuts(over: other.window, name, closingWithControlW: false)
        try await checkShortcuts(over: other.window, name, closingWithControlW: true)
        try require(
            secondaries(FrameTestWindow.self).count == 1, "Ctrl+W, closing Keyboard Shortcuts, closed \(name)")
        try require(gtk_window_is_active(cast(window.window)) == 0, "the live window took the keyboard from \(name)")
        try FakeInput.press("Control_L", "Shift_L", "slash", in: other.window)
        try await until("Ctrl+? to open Keyboard Shortcuts over \(name) again") {
            ShortcutsDialog.showing.map { hasFocus(inside: $0) } ?? false
        }
        gtk_window_destroy(cast(other.window))
        try await until("the window to close") { self.secondaries(FrameTestWindow.self).isEmpty }
        try await until("Keyboard Shortcuts to go with \(name)") { !ShortcutsDialog.isShowing }
        try await checkShortcuts(over: window.window, "the live window", closingWithControlW: false)
        note(
            "Keyboard Shortcuts: over the window Ctrl+? is pressed in, the live window or one of its own, made "
                + "anew and focused each time; Escape and Ctrl+W close it; it goes with the window it's over")
        await settle()
    }

    /// Ctrl+?, pressed in `window`, which shows, opens Keyboard Shortcuts over it, as a dialog in
    /// it, with the keyboard's focus, no wider or taller than it; Escape, or Ctrl+W
    /// `closingWithControlW`, closes it, and frees it, so the next opens anew, and `window` is
    /// still open, and the window you're in. `readingKeys`, screen readers hear Reqly's own
    /// dialog's keys.
    func checkShortcuts(
        over window: Widget, _ name: String, closingWithControlW: Bool, readingKeys: Bool = false
    ) async throws {
        try FakeInput.press("Control_L", "Shift_L", "slash", in: window)
        try await until("Ctrl+? to open Keyboard Shortcuts over \(name)") { ShortcutsDialog.isShowing }
        let shortcuts = try present(ShortcutsDialog.showing, "there's no Keyboard Shortcuts")
        let type = typeName(raw(shortcuts))
        let made = UnsafeMutablePointer<GWeakRef>.allocate(capacity: 1)
        made.initialize(to: GWeakRef())
        g_weak_ref_init(made, raw(shortcuts))
        defer {
            g_weak_ref_clear(made)
            made.deallocate()
        }
        let root = gtk_widget_get_root(shortcuts).map { cast($0) as Widget }
        try require(root == window, "Keyboard Shortcuts didn't open over \(name)")
        try await until("the keyboard's focus in Keyboard Shortcuts over \(name)") { hasFocus(inside: shortcuts) }
        await settle(window)
        let (width, height) = (gtk_widget_get_width(shortcuts), gtk_widget_get_height(shortcuts))
        let (windowWidth, windowHeight) = (gtk_widget_get_width(window), gtk_widget_get_height(window))
        try require(
            width <= windowWidth && height <= windowHeight,
            "Keyboard Shortcuts is \(width) × \(height), over \(name), \(windowWidth) × \(windowHeight)")
        if readingKeys, type == "AdwPreferencesDialog" {
            let tree = try await AccessibilityTree.read(depth: 60, children: 60)
            let rows = tree.nodes.filter { $0.name == "New Request" }
            try require(
                rows.contains { $0.description == "Ctrl+N" },
                "screen readers hear New Request in Keyboard Shortcuts as \(rows.map(\.line)), not with Ctrl+N")
            // Only by those words: Orca 48 said the keys' caps in the row instead, "Ctrl" without
            // the "?", and left the words out as too like them. And a mark by its name, which
            // Orca otherwise leaves out at its usual punctuation level.
            let row = tree.subtree { $0.role == "list item" && $0.name == "Keyboard Shortcuts" }
            let caps = row.dropFirst().filter { !$0.name.isEmpty && $0.name != "Keyboard Shortcuts" }
            try require(
                row.first?.description == "Ctrl+Question Mark" && caps.isEmpty,
                "screen readers hear Keyboard Shortcuts in Keyboard Shortcuts as \(row.map(\.line))")
            let settings = tree.nodes.filter { $0.role == "list item" && $0.name == "Settings" }
            try require(
                settings.contains { $0.description == "Ctrl+Comma" },
                "screen readers hear Settings in Keyboard Shortcuts as \(settings.map(\.line))")
            let titles = Set(ShortcutList.sections.flatMap(\.items).map(\.title))
            let marked = tree.nodes.filter {
                $0.role == "list item" && titles.contains($0.name)
                    && $0.description.contains { !($0.isLetter || $0.isNumber || " +".contains($0)) }
            }
            try require(
                marked.isEmpty, "screen readers hear marks in Keyboard Shortcuts' rows: \(marked.map(\.line))")
            note(
                "Keyboard Shortcuts' rows say their keys: New Request, Ctrl+N; Keyboard Shortcuts, Ctrl+Question "
                    + "Mark, with no key caps; Settings, Ctrl+Comma")
        }
        if closingWithControlW {
            try FakeInput.press("Control_L", "w", in: window)
        } else {
            try FakeInput.press("Escape", in: window)
        }
        let keys = closingWithControlW ? "Ctrl+W" : "Escape"
        try await until("\(keys) to close Keyboard Shortcuts over \(name)") { !ShortcutsDialog.isShowing }
        // Kept and shown again, it would open with no focus, and make GTK warn once a screen
        // reader had read it while it was closed.
        try await until("Keyboard Shortcuts to go once closed over \(name)", seconds: 10) {
            guard let object = g_weak_ref_get(made) else { return true }
            g_object_unref(object)
            return false
        }
        await settle(window)
        try require(gtk_widget_get_mapped(window) != 0, "\(keys), closing Keyboard Shortcuts, closed \(name)")
        try require(app.lastActiveWindow == window, "once Keyboard Shortcuts closed, you're not in \(name)")
        note("Keyboard Shortcuts over \(name), \(type): \(width) × \(height), focused; \(keys) closed it, and it went")
    }

    /// While About shows over the window, the new shortcuts' actions do nothing: Keyboard
    /// Shortcuts doesn't open, and Breakpoints stay off.
    private func checkBehindADialog(_ window: MainWindow) async throws {
        activate("about")
        try await until("About to open") { window.about.map { gtk_widget_get_mapped($0) != 0 } ?? false }
        await settle()
        for action in ["shortcuts", "breakpoints", "slow-network", "new-request", "devices", "show-rules", "open"] {
            activate(action)
        }
        for action in ["save-session", "export-har", "copy-url", "copy-curl"] {
            g_action_group_activate_action(cast(window.window), action, nil)
        }
        await settle()
        try require(!ShortcutsDialog.isShowing, "Keyboard Shortcuts opened over About")
        try require(model.rules?.set.kindsOn.isEmpty == true, "a rule kind turned on behind About")
        try require(window.about != nil, "About closed")
        adw_dialog_close(cast(window.about))
        try await until("About to close") { window.about == nil }
        await settle()
        note("behind About, the new actions did nothing")
    }

    /// F1 opens Help, reqly.net's docs, which a test run only notes, once, from the window and with
    /// About open over it, as Help doesn't wait for a dialog: pressed with the keyboard's focus in
    /// About, where yours is while it shows, and where libadwaita 1.7 and later keep the keys from
    /// the app's shortcuts. About, not Settings, which Reqly keeps: GTK complains as Settings opens
    /// again once screen readers have read Reqly's windows while it was closed
    /// (``settingsOpenedAgain``), as earlier parts have them do.
    private func checkHelpKey(_ window: MainWindow) async throws {
        var count = Links.opened.count
        try FakeInput.press("F1", in: window.window)
        try await until("F1 to open Help") { Links.opened.count > count && Links.opened.last == Links.help }
        activate("about")
        try await until("About to open") { window.about.map { gtk_widget_get_mapped($0) != 0 } ?? false }
        // libadwaita 1.5 doesn't close a dialog that's still opening.
        await settle()
        try require(Links.opened.count == count + 1, "F1 opened Help \(Links.opened.count - count) times")
        try await until("the keyboard's focus in About") { window.about.map { hasFocus(inside: $0) } ?? false }
        count = Links.opened.count
        try FakeInput.press("F1", in: window.window)
        try await until("F1 to open Help over About") {
            Links.opened.count > count && Links.opened.last == Links.help
        }
        adw_dialog_close(cast(try present(window.about, "About closed")))
        try await until("About to close") { window.about == nil }
        await settle()
        try require(Links.opened.count == count + 1, "F1 over About opened Help \(Links.opened.count - count) times")
        note("F1 opened Help, \(Links.help), once from the window and once over About, with the keyboard's focus in it")
    }

    /// Shift+Ctrl+D, GTK's own key for its Inspector too, runs Devices: GTK asks nothing about
    /// the Inspector, which would show a window of its own. The Devices window belongs to the live
    /// window, and isn't transient for it, which would keep it over the live window as Set Up
    /// HTTPS…, on its Phones and Tablets page, brings the live window forward with its dialog.
    private func checkDevicesKey(_ window: MainWindow) async throws {
        let devices = try present(
            g_action_map_lookup_action(cast(app.application), "devices"), "there's no app.devices")
        let runs = Counter()
        let handler = connect(devices, "activate") { runs.count += 1 }
        defer { g_signal_handler_disconnect(raw(devices), handler) }
        let before = toplevels()
        try FakeInput.press("Shift_L", "Control_L", "d", in: window.window)
        try await until("Shift+Ctrl+D to run Devices") { runs.count == 1 }
        // The Devices window, and nothing else, such as the Inspector's.
        try await until("the Devices window") { app.devicesWindow != nil }
        await settle()
        let devicesWindow = app.devicesWindow?.window
        let new = toplevels().filter { !before.contains($0) && $0 != devicesWindow }
        try require(new.isEmpty, "Shift+Ctrl+D opened \(new.map { typeName(raw($0)) }.joined(separator: ", "))")
        if let devicesWindow {
            try require(
                belongs(devicesWindow, to: window.window), "the Devices window doesn't belong to the live window")
            gtk_window_destroy(cast(devicesWindow))
        }
        try await until("the Devices window to close") { app.devicesWindow == nil }
        try require(window.isShowing, "the live window doesn't show")
        note("Shift+Ctrl+D opened Devices, which belongs to the live window, and no Inspector window opened")
    }

    /// A file's window, Mac 1.0.reqly's: its name as its title, no capture switch or Rules button,
    /// saving and exporting on, the Request menu's entries in its rows' menu, Show Live Traffic in
    /// its main menu, which brings the live window to the front, Keyboard Shortcuts over it, which
    /// Ctrl+W closes, and Ctrl+W, pressed again, closes it, but not the live window.
    private func checkFileWindow(_ window: MainWindow) async throws {
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window") { app.fileWindows.first?.list.total ?? 0 > 0 }
        let file = try present(app.fileWindows.first, "there's no file window")
        try require(app.fileWindows.count == 1, "\(app.fileWindows.count) file windows show")
        let title = string(gtk_window_get_title(cast(file.window))) ?? ""
        try require(title == "Mac 1.0.reqly", "the file's window is titled \(title)")
        try require(gtk_widget_get_visible(file.captureBox) == 0, "the file's window shows the capture switch")
        try require(gtk_widget_get_visible(file.rulesButton) == 0, "the file's window shows the Rules button")
        let status = string(gtk_label_get_text(cast(file.statusLabel))) ?? ""
        try require(status == "Mac 1.0.reqly", "the file's status line says \(status)")
        for action in ["save-session", "export-har"] {
            try require(
                g_action_group_get_action_enabled(cast(file.window), action) != 0, "the file's \(action) is off")
        }
        let rowActions = file.list.menu.actions
        for command in RequestCommand.rowCommands {
            try require(
                g_action_group_has_action(cast(rowActions), command.actionName) != 0,
                "the rows' menu has no \(command.actionName)")
        }
        note("Mac 1.0.reqly's window: \(file.list.total) requests, \(status) in its status line")
        // Decrypting is the live session's: a file's encrypted connection offers it in neither menu.
        let session = try present(file.model.session, "the file's session isn't open")
        let summaries = await session.rows(await session.rowIDs().ids)
        let tunnel = try present(summaries.first { $0.kind == .tunnel }, "Mac 1.0.reqly has no encrypted connection")
        file.list.select(id: tunnel.id)
        try await until("the encrypted connection's details") { file.details.details?.exchange.id == tunnel.id }
        await settle()
        let decrypts = g_action_group_get_action_enabled(cast(file.details.actions), "decrypt") != 0
        try require(!decrypts, "the details' menu offers to decrypt \(tunnel.host) in a file's window")
        try require(file.list.menu.decrypts?(tunnel.host) == nil, "the row's menu offers to decrypt \(tunnel.host)")
        note("\(tunnel.host)'s encrypted connection: no Decrypt in the details' menu or the row's")
        file.list.select(id: nil)
        await settle()
        try await checkLiveTrafficInFront(window, from: file)
        // The window's own Ctrl+W comes first, and closes Keyboard Shortcuts while it shows.
        try await checkShortcuts(over: file.window, "the file's window", closingWithControlW: true)
        try require(app.fileWindows.count == 1, "Ctrl+W, closing Keyboard Shortcuts, closed the file's window")

        try FakeInput.press("Control_L", "w", in: window.window)
        await settle()
        try require(window.isShowing, "Ctrl+W hid the live window")
        try require(app.fileWindows.count == 1, "Ctrl+W in the live window closed the file's window")
        try FakeInput.press("Control_L", "w", in: file.window)
        try await until("Ctrl+W to close the file's window") { app.fileWindows.isEmpty }
        try require(window.isShowing && !app.isQuitting, "closing the file's window closed the live one")
        note("Ctrl+W: the live window stays; the file's window closes")
        await settle()
    }

    /// Show Live Traffic, clicked in the file window's main menu, which F10 opens, brings the live
    /// window, which shows behind it, to the front, with a token asked for first, as GNOME's
    /// Wayland wants: here on the X screen, where GTK and GLib must take the calls without a word,
    /// though only Wayland's display keeps the token. The file's window comes back to the front. A
    /// notification's action, a paused request's or the one-time notice's, run as the desktop runs
    /// it, brings the live window forward with the desktop's own token, which GtkApplication gives
    /// the display: none is asked for. A
    /// notification Reqly sends to the desktop's server itself comes forward with the token that
    /// server sent, or on X11, when there's none X11 can take, with X's time: see
    /// ``checkDesktopNotifications``.
    private func checkLiveTrafficInFront(_ window: MainWindow, from file: MainWindow) async throws {
        gtk_window_present(cast(file.window))
        try await until("the file's window in front") { gtk_window_is_active(cast(file.window)) != 0 }
        try require(gtk_widget_get_mapped(window.window) != 0, "the live window doesn't show behind the file's")
        if let time = FakeInput.userTimeSetBack(on: file.window) {
            note("GDK's last input time, \(time.was), was later than X's, set back to \(time.now)")
        }
        ActivationToken.asksOnEveryDisplay = true
        defer { ActivationToken.asksOnEveryDisplay = false }
        let asked = ActivationToken.asked
        try FakeInput.press("F10", in: file.window)
        var menu: Widget?
        try await until("F10 to open the file's main menu", seconds: 3) {
            menu = allWidgets(under: file.window).first {
                g_type_check_instance_is_a(cast($0), gtk_popover_menu_get_type()) != 0 && gtk_widget_get_mapped($0) != 0
            }
            return menu != nil
        }
        await settle(file.window)
        let entry = try present(
            allWidgets(under: try present(menu, "no main menu")).first {
                g_type_check_instance_is_a(cast($0), gtk_label_get_type()) != 0
                    && string(gtk_label_get_text(cast($0))) == "Show Live Traffic"
            }, "the file's main menu has no Show Live Traffic")
        try FakeInput.click(entry)
        try await until("Show Live Traffic to bring the live window to the front") {
            gtk_window_is_active(cast(window.window)) != 0
        }
        try require(ActivationToken.asked == asked + 1, "\(ActivationToken.asked - asked) tokens were asked for, not 1")
        try require(menu.map { gtk_widget_get_mapped($0) == 0 } ?? true, "the main menu still shows")
        note("Show Live Traffic in the file's main menu: the live window came to the front, with a token")
        gtk_window_present(cast(file.window))
        try await until("the file's window in front again") { gtk_window_is_active(cast(file.window)) != 0 }
        await settle()
        try await checkLiveTrafficInFrontByKeys(window, from: file)

        // A paused request's notification, clicked once its request has gone on.
        let beforeNotification = ActivationToken.asked
        g_action_group_activate_action(cast(app.application), "show-paused", g_variant_new_uint64(.max))
        try await until("the notification's action to bring the live window to the front") {
            gtk_window_is_active(cast(window.window)) != 0
        }
        let asks = ActivationToken.asked - beforeNotification
        try require(asks == 0, "the notification's action asked for \(asks) tokens, not the desktop's")
        note("a notification's action, the file's window in front: the live window came to the front, no token asked")
        gtk_window_present(cast(file.window))
        try await until("the file's window in front again") { gtk_window_is_active(cast(file.window)) != 0 }
        await settle()

        // The one-time notice's, which says Reqly is still running in the panel.
        let beforeNotice = ActivationToken.asked
        app.runNotificationAction(Attention(.stillRunning(isCapturing: true)))
        try await until("the notice's action to bring the live window to the front") {
            gtk_window_is_active(cast(window.window)) != 0
        }
        let noticeAsks = ActivationToken.asked - beforeNotice
        try require(noticeAsks == 0, "the notice's action asked for \(noticeAsks) tokens, not the desktop's")
        note("the notice's action, the file's window in front: the live window came to the front, no token asked")
        gtk_window_present(cast(file.window))
        try await until("the file's window in front again") { gtk_window_is_active(cast(file.window)) != 0 }
        await settle()
        try await checkDesktopNotifications(window, from: file)
    }

    /// Reqly's notifications where nobody serves GTK's, as on Plasma, Cinnamon and Xfce, sent to a
    /// stand-in for the desktop's org.freedesktop.Notifications server, on a D-Bus of its own:
    /// each from Reqly, by its name and desktop entry, with its default action, of normal
    /// urgency, a paused request's until it's answered and a device's as long as the desktop's
    /// others. Clicked, with Plasma's token first, the live window comes to the front from behind
    /// the file's, the token kept on the display and none asked for, and clicked with none, as on
    /// Cinnamon, or with one with no time in it, which X11 can't take, it comes forward with X's
    /// time, though the file's window has had X's focus since the last input Reqly saw. Each is
    /// closed as it's withdrawn, even once it has expired, but not once you've dismissed it. Once
    /// the server starts again, its IDs mean nothing: a notification sent again takes the place of
    /// none.
    private func checkDesktopNotifications(_ window: MainWindow, from file: MainWindow) async throws {
        let bus = try await ChildServer.bus(in: try scratchFolder("notifications"), activatable: [])
        defer { bus.kill() }
        var server = try NotificationsStandIn(address: bus.firstLine)
        defer { server.stop() }
        let connection = try NotificationsStandIn.connect(to: bus.firstLine)
        defer {
            g_dbus_connection_close_sync(connection, nil, nil)
            g_object_unref(raw(connection))
        }
        let appID = string(g_application_get_application_id(cast(app.application))) ?? App.id
        let notifications = DesktopNotifications(connection: connection, desktopEntry: appID) { [app] attention in
            app.runNotificationAction(attention)
        }
        // Sends `attention`'s, and gives what the server got, once Reqly has its answer.
        func sent(_ attention: Attention) async throws -> NotificationsStandIn.Notified {
            notifications.send(attention)
            try await until("\(attention.id)'s notification at the server", seconds: 5) {
                notifications.serverID(of: attention.id) != nil
            }
            let id = notifications.serverID(of: attention.id)
            return try present(server.notified.last { $0.id == id }, "the server has no \(attention.id)")
        }

        // A paused request's, clicked once its request has gone on.
        let paused = Attention(.paused(ExchangeID(rawValue: .max), breakpoint: "API", message: "GET to 127.0.0.1"))
        let pausedSent = try await sent(paused)
        try require(pausedSent.appName == "Reqly", "the notification is from \(pausedSent.appName), not Reqly")
        try require(
            pausedSent.desktopEntry == appID,
            "the notification's desktop entry is \(pausedSent.desktopEntry ?? "none")")
        try require(
            pausedSent.summary == paused.title && pausedSent.body == paused.body,
            "the notification says \(pausedSent.summary): \(pausedSent.body)")
        try require(pausedSent.actions == ["default", ""], "the notification's actions are \(pausedSent.actions)")
        let urgency = pausedSent.urgency.map { String($0) } ?? "none"
        try require(pausedSent.urgency == 1, "the notification's urgency is \(urgency), not normal")
        try require(pausedSent.timeout == 0, "a paused request's notification goes after \(pausedSent.timeout) ms")
        // Plasma's token, here as an X11 startup ID with X's time now, as GDK takes it.
        typealias Time = @convention(c) (OpaquePointer?) -> UInt32
        let display = gtk_widget_get_display(file.window)
        let surface: OpaquePointer? = gtk_native_get_surface(cast(file.window)).map { cast($0) }
        let time = Newer.lookup("gdk_x11_get_server_time", as: Time.self).map { $0(surface) } ?? 0
        let token = "reqly-self-check-notification_TIME\(time)"
        let asked = ActivationToken.asked
        server.click(pausedSent.id, token: token)
        try await until("the notification's click to bring the live window to the front") {
            gtk_window_is_active(cast(window.window)) != 0
        }
        let asks = ActivationToken.asked - asked
        try require(asks == 0, "the notification's click asked for \(asks) tokens, not the desktop's")
        if typeName(raw(display)) == "GdkX11Display" {
            // GDK lets the startup ID go as the window shows, so what Reqly kept on the display.
            let kept = ActivationToken.kept
            try require(kept == token, "the display was given \(kept ?? "no token"), not the click's \(token)")
            // And GDK took its time, for the windows it brings forward.
            typealias UserTime = @convention(c) (OpaquePointer?) -> UInt32
            if time != 0, let userTime = Newer.lookup("gdk_x11_display_get_user_time", as: UserTime.self) {
                let had = userTime(cast(display))
                try require(had == time, "the display's time is \(had), not the click's \(time)")
            }
        }
        notifications.withdraw(paused.id)
        try await until("the paused request's notification to close", seconds: 5) {
            server.closed.contains(pausedSent.id)
        }
        gtk_window_present(cast(file.window))
        try await until("the file's window in front again") { gtk_window_is_active(cast(file.window)) != 0 }
        await settle()

        // Cinnamon's click, with no token, then a click with a token with no time in it, which X11
        // can't take, as a Wayland desktop's server would send Reqly running on XWayland, each
        // once the file's window has had X's focus since your last key or click in Reqly, as the
        // window Cinnamon picks for the click has: X, as Muffin, ignores a request for the focus
        // with a time before that.
        let tokens: [String?] = [nil, "reqly-self-check-wayland-token"]
        for (index, token) in tokens.enumerated() {
            let how = token == nil ? "with no token" : "with a token with no time"
            let tokenless = Attention(
                .paused(ExchangeID(rawValue: UInt64.max - 5 - UInt64(index)), breakpoint: "API", message: ""))
            let tokenlessSent = try await sent(tokenless)
            try FakeInput.focus(file.window)
            await settle()
            try require(gtk_window_is_active(cast(file.window)) != 0, "the file's window lost the focus X gave it")
            let (askedBefore, keptBefore) = (ActivationToken.asked, ActivationToken.kept)
            server.click(tokenlessSent.id, token: token)
            try await until("the notification's click \(how) to bring the live window to the front", seconds: 5) {
                gtk_window_is_active(cast(window.window)) != 0
            }
            let tokenlessAsks = ActivationToken.asked - askedBefore
            try require(tokenlessAsks == 0, "the notification's click \(how) asked for \(tokenlessAsks) tokens")
            if typeName(raw(display)) == "GdkX11Display" {
                let kept = ActivationToken.kept ?? "no token"
                try require(
                    kept.hasPrefix("reqly-notification_TIME") && ActivationToken.kept != keptBefore,
                    "the display was given \(kept), not X's time now, for the click \(how)")
            }
            notifications.withdraw(tokenless.id)
            try await until("the notification clicked \(how) to close", seconds: 5) {
                server.closed.contains(tokenlessSent.id)
            }
            gtk_window_present(cast(file.window))
            try await until("the file's window in front again") { gtk_window_is_active(cast(file.window)) != 0 }
            await settle()
        }

        // A device's, which expires, then is withdrawn: Plasma's list keeps it until it's closed.
        let device = Attention(deviceWaiting: "self-check", address: "192.0.2.1")
        let deviceSent = try await sent(device)
        try require(
            deviceSent.timeout == -1, "a device's notification goes after \(deviceSent.timeout) ms, not the desktop's")
        try require(deviceSent.urgency == 1 && deviceSent.desktopEntry == appID, "the device's notification's hints")
        var heard = notifications.heard
        server.close(deviceSent.id, reason: 1)
        try await until("the server's word that it expired", seconds: 5) { notifications.heard > heard }
        notifications.withdraw(device.id)
        try await until("the expired notification to close", seconds: 5) { server.closed.contains(deviceSent.id) }

        // One you dismissed, withdrawn: not closed again, as the next one's close comes after it would.
        let dismissed = Attention(.paused(ExchangeID(rawValue: UInt64.max - 1), breakpoint: "API", message: ""))
        let dismissedSent = try await sent(dismissed)
        heard = notifications.heard
        server.close(dismissedSent.id, reason: 2)
        try await until("the server's word that it was dismissed", seconds: 5) { notifications.heard > heard }
        notifications.withdraw(dismissed.id)
        let last = Attention(.paused(ExchangeID(rawValue: UInt64.max - 2), breakpoint: "API", message: ""))
        let lastSent = try await sent(last)
        notifications.withdraw(last.id)
        try await until("the last notification to close", seconds: 5) { server.closed.contains(lastSent.id) }
        try require(!server.closed.contains(dismissedSent.id), "the notification you dismissed was closed again")

        // The server starts again, as Plasma's may: its IDs, which the next gives out afresh,
        // mean nothing now, so the notification it showed, sent again, takes the place of none,
        // and is closed by the next one's ID.
        let again = Attention(.paused(ExchangeID(rawValue: UInt64.max - 3), breakpoint: "API", message: ""))
        _ = try await sent(again)
        let first = server.uniqueName
        try require(
            first != nil && notifications.server == first, "Reqly's server is \(notifications.server ?? "none")")
        server.stop()
        try await until("Reqly to hear the server go", seconds: 5) {
            notifications.server == nil && notifications.serverID(of: again.id) == nil
        }
        let next = try NotificationsStandIn(address: bus.firstLine)
        defer { next.stop() }
        server = next
        try await until("Reqly to hear of the next server", seconds: 5) { notifications.server == next.uniqueName }
        let againSent = try await sent(again)
        try require(
            againSent.replaces == 0,
            "sent again to the next server, the notification took the place of \(againSent.replaces)")
        notifications.withdraw(again.id)
        try await until("the notification sent again to close", seconds: 5) { next.closed == [againSent.id] }

        // A server that gives up the name to another while it still runs answers a call it took
        // before: Reqly closes that one there, and forgets it, as the server that took the name
        // may give its ID to another app's.
        next.holdsAnswers = true
        let late = Attention(.paused(ExchangeID(rawValue: UInt64.max - 4), breakpoint: "API", message: ""))
        notifications.send(late)
        try await until("the server to keep its answer", seconds: 5) { next.heldCount == 1 }
        let lateID = try present(next.notified.last?.id, "the server has no notification to answer")
        let taker = try NotificationsStandIn(address: bus.firstLine, replacing: true)
        server = taker
        try await until("Reqly to hear of the server that took the name", seconds: 5) {
            notifications.server == taker.uniqueName
        }
        next.answerHeld()
        try await until("the late answer's notification to close where it shows", seconds: 5) {
            next.closed.contains(lateID)
        }
        try require(notifications.serverID(of: late.id) == nil, "Reqly kept the ID of the server that gave up the name")
        notifications.withdraw(late.id)
        try? await Task.sleep(for: .milliseconds(300))
        try require(taker.closed.isEmpty, "the server that took the name was asked to close \(taker.closed)")
        note(
            "the desktop's notification server: from Reqly with its desktop entry, a paused request's until it's "
                + "answered; clicked with a token, the live window came forward with it, none asked, and with none "
                + "or one with no time, with X's time; each closed as withdrawn, an expired one too, a dismissed one "
                + "not again; once the server started again, sent again in place of none; answered late by a server "
                + "that gave up the name, closed there")
    }

    /// Show Live Traffic chosen by Enter in the file window's main menu: nothing's asked for, and
    /// the live window stays behind, while Enter is down, though the menu has gone, and once it's
    /// let go, in the file's window, the live window comes to the front, with a token. GNOME 46
    /// takes a token that names a key's release there, but not its press, which went to the menu.
    private func checkLiveTrafficInFrontByKeys(_ window: MainWindow, from file: MainWindow) async throws {
        let asked = ActivationToken.asked
        try FakeInput.press("F10", in: file.window)
        var found: Widget?
        try await until("F10 to open the file's main menu again", seconds: 3) {
            found = allWidgets(under: file.window).first {
                g_type_check_instance_is_a(cast($0), gtk_popover_menu_get_type()) != 0 && gtk_widget_get_mapped($0) != 0
            }
            return found != nil
        }
        let menu = try present(found, "no main menu")
        await settle(file.window)
        let entry = try present(
            allWidgets(under: menu).first {
                typeName(raw($0)) == "GtkModelButton" && shownLabels(under: $0).contains("Show Live Traffic")
            }, "the file's main menu has no Show Live Traffic to choose by keys")
        try require(gtk_widget_grab_focus(entry) != 0, "Show Live Traffic in the file's main menu won't take the focus")
        try FakeInput.hold("Return", in: file.window)
        let held = monotonicMicroseconds()
        do {
            try await until("Enter to close the main menu", seconds: 3) { gtk_widget_get_mapped(menu) == 0 }
            try? await Task.sleep(for: .milliseconds(150))
            // Less than half a second in all, as Reqly waits no longer for a key to go up, so on a
            // computer too busy to get here in time, there's nothing to tell.
            if ActivationToken.menuKeyWait(since: held, now: monotonicMicroseconds() + 100_000) != nil {
                try require(ActivationToken.asked == asked, "a token was asked for while Enter was still down")
                try require(
                    gtk_window_is_active(cast(window.window)) == 0,
                    "the live window came forward while Enter was still down")
            } else {
                note("the main menu took too long to close to check what waits while Enter is down")
            }
        } catch {
            try? FakeInput.letGo("Return")
            throw error
        }
        try FakeInput.letGo("Return")
        try await until("Enter, let go, to bring the live window to the front") {
            gtk_window_is_active(cast(window.window)) != 0
        }
        try require(ActivationToken.asked == asked + 1, "\(ActivationToken.asked - asked) tokens were asked for, not 1")
        note("Show Live Traffic chosen by Enter: the live window came to the front once Enter was up, with a token")
        gtk_window_present(cast(file.window))
        try await until("the file's window in front again") { gtk_window_is_active(cast(file.window)) != 0 }
        await settle()
    }

    /// A file that isn't a session, and an address that isn't on this computer, each in a window
    /// that says why, under a header bar of its own with the file's name, the main menu, which F10
    /// opens, and the window's buttons, as the panes' header bars don't show. Screen readers hear
    /// the problem as it shows. Ctrl+W closes each window.
    private func checkFilesThatDontOpen() async throws {
        let damaged = try scratchFolder("damaged").appending(path: "Damaged.reqly")
        try Data("this isn't a session".utf8).write(to: damaged)
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 6) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            app.open([damaged])
            try? await until("Damaged.reqly's window to say why it didn't open") {
                app.fileWindows.first?.showsProblem == true
            }
            try? await Task.sleep(for: .milliseconds(1000))
        }
        let file = try present(app.fileWindows.first, "Damaged.reqly got no window")
        try require(file.showsProblem, "Damaged.reqly's window doesn't say why it didn't open")
        let title = "Reqly Couldn't Open “Damaged.reqly”"
        let said = heard.compactMap(\.detail)
        try require(said.contains { $0.hasPrefix("\(title). ") }, "screen readers heard \(said), not \(title)")
        try await checkPageHeaderBar(of: file, "Damaged.reqly")
        try FakeInput.press("Control_L", "w", in: file.window)
        try await until("Ctrl+W to close Damaged.reqly's window") { app.fileWindows.isEmpty }
        note("Damaged.reqly: “\(said.first { $0.hasPrefix(title) } ?? "")”, heard as it showed")

        let address = "sftp://192.0.2.1/Saved.har"
        let remote = try present(g_file_new_for_uri(address), "GIO made no file of \(address)")
        defer { g_object_unref(raw(remote)) }
        app.open([remote])
        let elsewhere = try present(app.fileWindows.first, "\(address) got no window")
        try await until("Saved.har's window to say why it didn't open") { elsewhere.showsProblem }
        let problem = elsewhere.model.problem ?? ""
        try require(problem.contains(address), "Saved.har's window says “\(problem)”")
        try await checkPageHeaderBar(of: elsewhere, "Saved.har")
        try FakeInput.press("Control_L", "w", in: elsewhere.window)
        try await until("Ctrl+W to close Saved.har's window") { app.fileWindows.isEmpty }
        note("\(address): a window named Saved.har, saying “\(problem)”")
        await settle()
    }

    /// A file window's page while its file opens or once it couldn't: under a header bar with the
    /// file's name and the window's buttons, the main menu, which F10 opens and Escape closes.
    private func checkPageHeaderBar(of file: MainWindow, _ name: String) async throws {
        await settle(file.window)
        let windowTitle = string(gtk_window_get_title(cast(file.window))) ?? ""
        try require(windowTitle == name, "\(name)'s window is titled \(windowTitle)")
        let button = try present(file.pageMenuButton, "\(name)'s window shows no main menu")
        let header = try present(gtk_widget_get_ancestor(button, adw_header_bar_get_type()), "no header bar")
        let shownTitle = adw_header_bar_get_title_widget(cast(header)).flatMap {
            string(adw_window_title_get_title(cast($0)))
        }
        try require(shownTitle == name, "\(name)'s header bar says \(shownTitle ?? "nothing")")
        try require(
            adw_header_bar_get_show_end_title_buttons(cast(header)) != 0, "\(name)'s header bar has no window buttons")
        let popover = try present(gtk_menu_button_get_popover(cast(button)), "the main menu has no popover")
        try FakeInput.press("F10", in: file.window)
        try await until("F10 to open \(name)'s main menu", seconds: 3) { gtk_widget_get_mapped(cast(popover)) != 0 }
        await settle(file.window)
        try FakeInput.press("Escape", in: file.window)
        try await until("Escape to close the main menu", seconds: 3) { gtk_widget_get_mapped(cast(popover)) == 0 }
        await settle(file.window)
    }

    /// The events Step 5 adds reach the app's model, made up here: a device that waits, until the
    /// devices read again say it doesn't; a request resumed that the model didn't hold; and how far
    /// a file window's export got, which its session keeps, though its window listens later.
    private func checkNewEvents() async throws {
        let devices = try present(model.devices, "the live session has no devices")
        model.handle(.deviceWaiting(id: "made-up", address: "192.0.2.1", waiting: 1))
        try require(
            model.waitingDevice == AppModel.WaitingDevice(id: "made-up", address: "192.0.2.1", waiting: 1),
            "the waiting device is \(String(describing: model.waitingDevice))")
        var answered = devices
        answered.waiting = []
        model.devicesChanged(answered)
        try require(model.waitingDevice == nil, "the device still waits once the devices say none does")
        model.handle(.resumed(id: ExchangeID(rawValue: 999_999)))
        try require(model.paused.isEmpty, "\(model.paused.count) requests are held")
        let file = SessionModel(app: model, file: try Self.macSession())
        var heard: [Int] = []
        file.listen { event in
            if case .exportProgress(let done, _) = event {
                heard.append(done)
            }
        }
        file.receive(.exportProgress(done: 25, total: 40))
        try require(
            file.exportProgress?.done == 25 && heard.isEmpty, "the export's progress didn't wait for its window")
        file.startEvents()
        try require(heard == [25], "once its window listened, it heard \(heard)")
        note("a device waited, then didn't; an unknown request resumed; an export's progress waited for its window")
    }

    /// Getting your attention, as a breakpoint holds a request: with no Reqly window active, a
    /// notification, which a test run writes to its log, as GLib warns of a real one with no
    /// notification server, as a copy of Reqly finds; with the live window active, nothing more, as
    /// it shows the request itself, with About over it too; with a file's window active, a toast
    /// there, with Show; and with a window active that has no toast overlay, a notification, rather
    /// than nothing. With a dialog over the live window's details over its list, or over a file's
    /// window, as About and Keyboard Shortcuts, the toast is in the dialog, and in the window once
    /// it closes, or a notification says it where the dialog has no toasts, as Export as HAR… has
    /// none: never a toast under it.
    private func checkAttention(_ window: MainWindow) async throws {
        let probe = try await runInCopy(["notification-probe"], options: [], seconds: 45)
        for line in probe where !line.hasSuffix("parts passed") {
            note("in a copy: \(line.trimmingCharacters(in: .whitespaces))")
        }
        let attention = Attention(
            .paused(
                ExchangeID(rawValue: 999_998), breakpoint: "API",
                message: Attention.request(method: "GET", url: "http://127.0.0.1/ok")))
        defer { app.notified.removeAll { $0 == attention } }
        let (way, lines) = try await standardError { app.getAttention(attention, activeWindow: nil) }
        try require(way == .notification, "with no Reqly window active, the way was \(way)")
        let logged = "Reqly: notification: \(attention.title). GET to 127.0.0.1 waits until you continue it."
        try require(lines.contains(logged), "with no Reqly window active, Reqly wrote \(lines), not “\(logged)”")
        try require(app.notified.contains(attention), "the notification isn't kept to go once it's answered")
        let live = app.getAttention(attention, activeWindow: window.window)
        try require(live == .nothing, "with the live window active, the way was \(live)")
        // Narrow, with the details over the list, the live window's banners don't show: a toast.
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        gtk_window_set_default_size(cast(window.window), 700, height)
        try await until("the details to fold under the list") {
            adw_navigation_split_view_get_collapsed(window.inner) != 0
        }
        await settle()
        adw_navigation_split_view_set_show_content(window.inner, 1)
        try await until("the details to show over the list") { gtk_widget_get_mapped(window.listPane) == 0 }
        await settle()
        let over = app.getAttention(attention, activeWindow: window.window)
        try require(over == .toast, "with the live window's details over its list, the way was \(over)")
        try require(
            DetailsBlocks.lastToastWords == attention.title,
            "the live window's toast says \(DetailsBlocks.lastToastWords ?? "nothing"), not \(attention.title)")
        await settle()
        var underDialogs: [String] = []
        let overTheList = "the live window, its details over its list"
        underDialogs.append(
            try await checkAttention(attention, in: window, overTheList, under: "About") {
                window.showAbout()
                return window.about
            })
        adw_navigation_split_view_set_show_content(window.inner, 0)
        try await until("the list to show again") { gtk_widget_get_mapped(window.listPane) != 0 }
        await settle()
        let back = app.getAttention(attention, activeWindow: window.window)
        try require(back == .nothing, "with the live window's list back, the way was \(back)")
        // Under a dialog too, as the Mac's window under a sheet: what needs you shows behind it.
        window.showAbout()
        try await until("About to open over the live window") {
            window.about.map { visibleDialog(over: window.window) == $0 } ?? false
        }
        await settle()
        let underAbout = app.getAttention(attention, activeWindow: window.window)
        adw_dialog_close(cast(window.about))
        try await until("About to close") { window.about == nil }
        try require(underAbout == .nothing, "with About over the live window's list, the way was \(underAbout)")
        gtk_window_set_default_size(cast(window.window), width, height)
        await settle()
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window") { app.fileWindows.first?.list.total ?? 0 > 0 }
        let file = try present(app.fileWindows.first, "there's no file window")
        let inFile = app.getAttention(attention, activeWindow: file.window)
        try require(inFile == .toast, "with a file's window active, the way was \(inFile)")
        try require(
            DetailsBlocks.lastToastWords == attention.title,
            "the toast says \(DetailsBlocks.lastToastWords ?? "nothing"), not \(attention.title)")
        await settle()
        underDialogs.append(
            try await checkAttention(attention, in: file, "a file's window", under: "Keyboard Shortcuts") {
                ShortcutsDialog.present(over: file.window)
                return ShortcutsDialog.showing
            })
        underDialogs.append(
            try await checkAttention(attention, in: file, "a file's window", under: "About") {
                file.showAbout()
                return file.about
            })
        // One with no toasts with every libadwaita, where a notification says it.
        underDialogs.append(
            try await checkAttention(attention, in: file, "a file's window", under: "Export as HAR…") {
                try await self.openExportDialog(file).dialog
            })
        let bare = gtk_window_new()!
        let (elsewhere, elsewhereLines) = try await standardError { app.getAttention(attention, activeWindow: bare) }
        gtk_window_destroy(cast(bare))
        try require(
            elsewhere == .notification && elsewhereLines.contains(logged),
            "with a window active that has no toast overlay, the way was \(elsewhere), and Reqly wrote "
                + "\(elsewhereLines)")
        note(
            "attention: no window active, the log's “\(logged)”; the live window, nothing, also under About, or a "
                + "toast with its details over its list; a file's, a toast; one with no toast overlay, a notification; "
                + underDialogs.joined(separator: "; "))
        await settle()
        app.closeWindow(file)
        try await until("the file's window to close") { app.fileWindows.isEmpty }
        await settle()
    }

    /// Gets your attention for `attention`, made up, while `window`, called `name`, is the window
    /// you're in, with the dialog `open` shows over it, called `dialogName`: a toast with Show in
    /// the dialog, which has the keyboard, where it has toasts of its own, as a preferences dialog
    /// and About do, and none under it, in the window's toast overlay; and once the dialog closes,
    /// the toast in the window, as it was still up. A notification where the dialog has no toasts,
    /// with no toast under it either. Says which.
    private func checkAttention(
        _ attention: Attention, in window: MainWindow, _ name: String, under dialogName: String,
        open: () async throws -> Widget?
    ) async throws -> String {
        let title = attention.title
        gtk_window_present(cast(window.window))
        try FakeInput.focus(window.window)
        try await until("\(name) in front") { gtk_window_is_active(cast(window.window)) != 0 }
        // Without the toast before, which may still be going.
        if let toast = app.attentionToasts[attention.id] {
            DetailsBlocks.dismiss(toast)
        }
        try await until("the toast before to go from \(name)", seconds: 5) {
            !self.toastWords(in: window.window).contains(title)
        }
        app.notified.removeAll { $0 == attention }
        let dialog = try present(try await open(), "\(dialogName) didn't open over \(name)")
        try await until("\(dialogName) to show over \(name)", seconds: 5) {
            visibleDialog(over: window.window) == dialog && gtk_widget_get_mapped(dialog) != 0
        }
        await settle(window.window)
        let hasToasts =
            g_type_check_instance_is_a(cast(dialog), adw_preferences_dialog_get_type()) != 0
            || allWidgets(under: dialog).contains { typeName(raw($0)) == "AdwToastOverlay" }
        let way = app.getAttention(attention, activeWindow: window.window)
        let said: String
        if hasToasts {
            try require(way == .toast, "with \(dialogName) over \(name), the way was \(way)")
            try await until("the toast in \(dialogName) over \(name)", seconds: 2) {
                self.toastWords(in: dialog).contains(title) && RulesCheckKit.toastButton("Show", in: dialog) != nil
            }
            said = "\(dialogName) over \(name): a toast in it"
        } else {
            try require(
                way == .notification && app.notified.contains(attention),
                "with \(dialogName), which has no toasts, over \(name), the way was \(way)")
            said = "\(dialogName) over \(name): a notification, as it has no toasts"
        }
        try require(
            !toastWords(in: window.toasts).contains(title),
            "with \(dialogName) over \(name), the toast is in \(name), under the dialog")
        adw_dialog_close(cast(dialog))
        try await until("\(dialogName) over \(name) to close") { visibleDialog(over: window.window) == nil }
        guard hasToasts else { return said }
        try await until("the toast in \(name) once \(dialogName) closed", seconds: 2) {
            self.toastWords(in: window.toasts).filter { $0 == title }.count == 1
                && RulesCheckKit.toastButton("Show", in: window.toasts) != nil
        }
        return said + ", then in the window once it closed"
    }

    /// A window that belongs to the live window, as Rules, Devices and composers do: not
    /// transient for it, which would keep it over the live window as that one comes forward, found
    /// by its type, closed by Ctrl+W, but not while a dialog shows over it, and closed as the live
    /// window hides. One that belongs to it in turn, as the script editor belongs to the Rules
    /// window, goes with it.
    private func checkSecondaryWindow(_ window: MainWindow) async throws {
        func open(belongingTo owner: Widget? = nil) async throws -> FrameTestWindow {
            let made = FrameTestWindow(app: app)
            app.addSecondary(made, belongingTo: owner)
            gtk_window_present(cast(made.window))
            try await until("the window to show") { gtk_widget_get_mapped(made.window) != 0 }
            await settle(made.window)
            return made
        }
        let first = try await open()
        try require(secondaries(FrameTestWindow.self).count == 1, "the live window's windows don't have it")
        try require(belongs(first.window, to: window.window), "the window doesn't belong to the live window")
        // With a body, as Reqly's own alerts have: libadwaita 1.7 and 1.9 warn that an alert with
        // only a heading doesn't fit as it opens in a window 360 px tall or shorter, such as this one.
        let dialog = adw_alert_dialog_new("A Question", "Ctrl+W leaves the window open until it's answered.")!
        adw_alert_dialog_add_response(cast(dialog), "close", "Close")
        adw_dialog_present(cast(dialog), first.window)
        await settle(first.window)
        try FakeInput.press("Control_L", "w", in: first.window)
        await settle(first.window)
        try require(secondaries(FrameTestWindow.self).count == 1, "Ctrl+W closed the window behind its dialog")
        adw_dialog_close(cast(dialog))
        await settle(first.window)
        try FakeInput.press("Control_L", "w", in: first.window)
        try await until("Ctrl+W to close the window") { self.secondaries(FrameTestWindow.self).isEmpty }
        note("a window of the live window's: not transient for it, Ctrl+W waits behind its dialog, then closes it")
        // Closing a window closes the one that belongs to it, as closing the Rules window closes
        // its script editors.
        let owner = try await open()
        let owned = try await open(belongingTo: owner.window)
        let closed = [owner.window, owned.window]
        try require(belongs(owned.window, to: owner.window), "the window doesn't belong to the one it was opened for")
        gtk_window_close(cast(owner.window))
        try await until("the window that belongs to the closed one to close") {
            self.secondaries(FrameTestWindow.self).isEmpty
        }
        try require(closed.allSatisfy { app.owners[$0] == nil }, "the closed windows still have their owners")
        note("closing a window of the live window's closed the one that belongs to it")
        // A file's window shows meanwhile, so hiding the live window doesn't quit.
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window") { app.fileWindows.first?.list.total ?? 0 > 0 }
        let file = try present(app.fileWindows.first, "there's no file window")
        // And one that belongs to it and goes with it, as the script editor goes with the Rules
        // window: its owner's going frees it, so hiding the live window must not destroy it again.
        let parent = try await open()
        let child = try await open(belongingTo: parent.window)
        let destroyed = DestroyCount()
        for made in [parent, child] {
            connect(made.window, "destroy") { destroyed.count += 1 }
        }
        app.closeWindow(window)
        try await until("the live window to hide, and its windows with it") {
            !window.isShowing && self.secondaries(FrameTestWindow.self).isEmpty
        }
        try require(destroyed.count == 2, "hiding the live window destroyed its two windows \(destroyed.count) times")
        try require(!app.isQuitting, "hiding the live window quit Reqly")
        app.presentLive()
        try await until("the live window to show again") { window.isShowing }
        app.closeWindow(file)
        try await until("the file's window to close") { app.fileWindows.isEmpty }
        await settle()
        note("hiding the live window closes its windows, one that goes with its owner once")
    }

    /// The live window's banners say their words to screen readers once, as they show, and again
    /// only once they change, or show again, while it's the window you're in; and nothing behind
    /// another of Reqly's windows, where what needs you comes as a toast.
    private func checkBanners(_ window: MainWindow) async throws {
        let banner = window.pausedBanner
        gtk_window_present(cast(window.window))
        try FakeInput.focus(window.window)
        try await until("the live window in front") { gtk_window_is_active(cast(window.window)) != 0 }
        await settle()
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            banner.show("Request paused by breakpoint “API”", button: "Show")
            banner.show("Request paused by breakpoint “API”", button: "Show")
            banner.show("Request paused by breakpoint “Forecast”", button: "Show")
            banner.hide()
            banner.show("Request paused by breakpoint “Forecast”")
            try? await Task.sleep(for: .milliseconds(1000))
        }
        banner.hide()
        let said = heard.compactMap(\.detail)
        let expected = [
            "Request paused by breakpoint “API”", "Request paused by breakpoint “Forecast”",
            "Request paused by breakpoint “Forecast”",
        ]
        try require(said == expected, "the banner was heard saying \(said)")
        note("a banner: heard once as it shows, again as its words change, and as it shows again")

        // Behind a window of the live window's, which you're in.
        let front = FrameTestWindow(app: app)
        app.addSecondary(front)
        gtk_window_present(cast(front.window))
        try await until("the window to show") { gtk_widget_get_mapped(front.window) != 0 }
        try FakeInput.focus(front.window)
        try await until("the window in front of the live window") {
            gtk_window_is_active(cast(front.window)) != 0 && gtk_window_is_active(cast(window.window)) == 0
        }
        await settle(front.window)
        let behind = "Request paused by breakpoint “Behind”"
        let heardBehind = try await AccessibilityTree.events(["object:announcement"], seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            banner.show(behind, button: "Show")
            try? await Task.sleep(for: .milliseconds(1000))
        }
        let shown = banner.title
        banner.hide()
        gtk_window_destroy(cast(front.window))
        try await until("the window to close") { self.secondaries(FrameTestWindow.self).isEmpty }
        gtk_window_present(cast(window.window))
        try FakeInput.focus(window.window)
        try await until("the live window in front again") { gtk_window_is_active(cast(window.window)) != 0 }
        await settle()
        let saidBehind = heardBehind.compactMap(\.detail)
        try require(shown == behind, "the banner behind the window showed “\(shown ?? "")”")
        try require(!saidBehind.contains(behind), "the banner behind another window was heard saying \(saidBehind)")
        note("behind a window of the live window's, the banner shows and says nothing")
    }

    /// The details' Messages page, in Mac 1.0.reqly's window: its tab shows for the WebSocket only,
    /// Ctrl+6 chooses it, and for another request Overview shows, while Messages stays chosen.
    private func checkMessagesPage() async throws {
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window") { app.fileWindows.first?.list.total ?? 0 > 0 }
        let file = try present(app.fileWindows.first, "there's no file window")
        defer {
            app.closeWindow(file)
        }
        let session = try present(file.model.session, "the file's session isn't open")
        let summaries = await session.rows(await session.rowIDs().ids)
        let webSocket = try present(summaries.first { $0.isWebSocket }, "Mac 1.0.reqly has no WebSocket")
        let other = try present(summaries.first { !$0.isWebSocket }, "Mac 1.0.reqly has only a WebSocket")
        let details = file.details
        file.list.select(id: webSocket.id)
        try await until("the WebSocket's details") { details.summary?.id == webSocket.id }
        try require(details.has(.messages), "the WebSocket has no Messages page")
        try FakeInput.press("Control_L", "6", in: file.window)
        try await until("Ctrl+6 to show Messages") {
            string(adw_view_stack_get_visible_child_name(details.stack)) == "messages"
        }
        file.list.select(id: other.id)
        try await until("the other request's details") { details.summary?.id == other.id }
        let shown = string(adw_view_stack_get_visible_child_name(details.stack)) ?? ""
        try require(
            !details.has(.messages) && shown == "overview" && details.page == .messages,
            "for a request with no messages, \(shown) shows, with \(details.page.title) chosen")
        file.list.select(id: webSocket.id)
        try await until("Messages again, for the WebSocket") {
            details.summary?.id == webSocket.id
                && string(adw_view_stack_get_visible_child_name(details.stack)) == "messages"
        }
        details.show(page: .overview)
        note(
            "Messages: a tab for \(webSocket.path) only, Ctrl+6 chooses it; for \(other.path), Overview shows, "
                + "Messages still chosen")
        await settle()
    }

    /// A file's window, once closed, goes, with its list, its details, its main menu and the rest:
    /// nothing keeps them. Held as it closes, it and its panes know at once that it has closed, so what they left
    /// waiting does nothing. A scope chosen in the sidebar just before the window closes, as a
    /// click then Ctrl+W, still on its way to the session as the window goes, then shows nothing in
    /// the gone window, and GTK says nothing of it.
    private func checkClosedWindowGoes() async throws {
        let closed = WeakWindow()
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window") { app.fileWindows.first?.list.total ?? 0 > 0 }
        await settle()
        // The main menu, then the details' and the rows' menus and actions, which the panes keep.
        let kept = [
            "its main menu", "its details' actions", "its details' menu", "its rows' actions", "its rows' menu",
        ]
        let refs = UnsafeMutablePointer<GWeakRef>.allocate(capacity: kept.count)
        refs.initialize(repeating: GWeakRef(), count: kept.count)
        defer {
            for index in kept.indices {
                g_weak_ref_clear(refs + index)
            }
            refs.deallocate()
        }
        do {
            let window = try present(app.fileWindows.first, "there's no file window")
            closed.window = window
            let objects = [
                raw(window.menu), raw(window.details.actions), raw(window.details.menu), raw(window.list.menu.actions),
                raw(window.list.menu.menu),
            ]
            for (index, object) in objects.enumerated() {
                g_weak_ref_init(refs + index, object)
            }
            app.closeWindow(window)
            let knows = [
                ("the window", window.isClosed), ("its list", window.list.isGone),
                ("its sidebar", window.sidebar.isGone), ("its filter bar", window.filters.isGone),
            ]
            let unaware = knows.filter { !$0.1 }.map(\.0)
            try require(unaware.isEmpty, "once closed, \(unaware.joined(separator: ", ")) don't know it")
        }
        try await until("the closed window to go", seconds: 10) { closed.window == nil }
        // The panes may stay a moment longer, as a task of theirs ends.
        let left = {
            kept.indices.filter { index in
                guard let object = g_weak_ref_get(refs + index) else { return false }
                g_object_unref(object)
                return true
            }
        }
        for _ in 0..<50 where !left().isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let stayed = left()
        try require(
            stayed.isEmpty, "the closed window's \(stayed.map { kept[$0] }.joined(separator: ", ")) are still there")
        note("a file's window, closed: it and its panes know at once, and it goes, its menus and actions too")

        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window again") {
            app.fileWindows.first?.sidebar.rows.sections.joined().contains { $0.kind == .host } ?? false
        }
        await settle()
        let host: String
        do {
            let window = try present(app.fileWindows.first, "there's no file window")
            let row = try present(window.sidebar.rows.sections.joined().first { $0.kind == .host }, "no host row")
            host = row.name
            closed.window = window
            // In one turn, as nothing else runs between a click and a key that come together.
            window.sidebar.choose(row.key)
            app.closeWindow(window)
        }
        // setScope's answer comes meanwhile.
        try? await Task.sleep(for: .seconds(1))
        try await until("the closed window to go", seconds: 10) { closed.window == nil }
        note("a file's window closed as its sidebar narrows the list to \(host): nothing shows, and it goes")
    }

    /// A real GNotification, sent as a release sends one, with no notification server, as in the
    /// self-check's container, and what GLib said about it, if anything: run in a copy of Reqly,
    /// whose log keeps what GLib says away from the self-check's own output. Run by name on a
    /// desktop, it shows one there.
    func probeNotifications() async throws {
        let (_, lines) = try await standardError {
            let notification = g_notification_new("Reqly's self-check")!
            g_application_send_notification(cast(app.application), "self-check", notification)
            g_object_unref(raw(notification))
            // Long enough for the notification server's answer, or GLib's word that there's none.
            // The notification stays, so on a desktop it can be seen in its list too.
            try? await Task.sleep(for: .milliseconds(2000))
        }
        // What GLib said, without its level and time, so the report's lines don't read as a
        // warning of the self-check's own.
        let glib = lines.filter { $0.contains("GLib") }.map { line in
            line.range(of: #"\*\*: [0-9:.]+: "#, options: .regularExpression).map { String(line[$0.upperBound...]) }
                ?? line
        }
        note(
            "a GNotification with no notification server: GLib "
                + (glib.isEmpty ? "said nothing" : "warned: " + glib.joined(separator: " | ")))
    }

    /// Every toplevel window GTK has, shown or not.
    private func toplevels() -> [Widget] {
        guard let list = gtk_window_get_toplevels() else { return [] }
        return (0..<g_list_model_get_n_items(list)).compactMap { index in
            guard let item = g_list_model_get_item(list, index) else { return nil }
            g_object_unref(item)
            return cast(item) as Widget
        }
    }
}

/// How many times something ran.
@MainActor
private final class Counter {
    var count = 0
}

/// A window, held weakly, to see it go.
@MainActor
private final class WeakWindow {
    weak var window: MainWindow?
}

/// How many times windows were destroyed.
@MainActor
private final class DestroyCount {
    var count = 0
}

/// A window the frame part makes, as Rules, Devices or a composer is: an AdwApplicationWindow,
/// in a toast overlay, that belongs to the live window, 480 × 320 unless it's asked to be another
/// size.
@MainActor
private final class FrameTestWindow: SecondaryWindow {
    let window: Widget
    let toasts: Widget

    init(app: App, width: Int32 = 480, height: Int32 = 320) {
        window = adw_application_window_new(cast(app.application))
        gtk_window_set_title(cast(window), "A Window of the Live Window's")
        gtk_window_set_default_size(cast(window), width, height)
        toasts = adw_toast_overlay_new()
        adw_toast_overlay_set_child(cast(toasts), adw_status_page_new())
        adw_application_window_set_content(cast(window), toasts)
    }
}
