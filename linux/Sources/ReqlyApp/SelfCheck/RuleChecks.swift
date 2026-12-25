import CGtk
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

extension SelfCheck {
    /// The Rules window and each kind's editor, with the rules' answers fetched through Reqly.
    static let rulesParts: [Part] = [
        Part(name: "rules", seconds: 300) { try await $0.checkRules() }
    ]

    /// The Rules window: its kinds and pages; a kind turned on with no rules opens it, but Slow
    /// Network; each kind made in its editor, as you'd type it, the match count following, then
    /// fetched through Reqly: Map Local from a file, Block with a status and by closing, Map
    /// Remote, Rewrite's status, header and body; Scripts' editor opening; the list's switch,
    /// Duplicate, Move, a drag, Delete and Undo, with a change made before Undo kept; Enter edits;
    /// Overview's rules with their icons; a rule from a file window's request; a newer rules file
    /// and an unreadable one; the window and an editor at 360 px. GTK warns of nothing meanwhile.
    func checkRules() async throws {
        try await startWithNoRules()
        let traffic = try await startTraffic()
        defer { traffic.server.stop() }
        do {
            let steps: [(String, () async throws -> Void)] = [
                ("the Rules window", { try await self.checkRulesWindow() }),
                ("a kind with no rules", { try await self.checkKindWithNoRules() }),
                ("each kind's editor", { try await self.checkEachKind(traffic) }),
                ("the list of rules", { try await self.checkRuleList(traffic) }),
                ("Overview's rules", { try await self.checkOverviewsRules(traffic) }),
                ("a rule from a request", { try await self.checkRulesFromRequests(traffic) }),
                ("a script chosen by keys", { try await self.checkScriptByKeys(traffic) }),
                ("a rule asked for while editing", { try await self.checkRuleWhileEditing(traffic) }),
                ("the rules file", { try await self.checkRulesFile() }),
                ("a narrow Rules window", { try await self.checkNarrowRules() }),
            ]
            for (name, step) in steps {
                try await withoutGTKWarnings(name, step)
            }
        } catch {
            await tidyRules()
            try? await stopTraffic()
            throw error
        }
        await tidyRules()
        try await stopTraffic()
    }

    /// The Rules window closed, the rules emptied and the rules file the run's own again.
    func tidyRules() async {
        if let rules = app.rulesWindow {
            if let editor = rules.editor {
                adw_dialog_close(cast(editor.dialog))
            }
            gtk_window_close(cast(rules.window))
        }
        try? await until("the Rules window to close", seconds: 5) { self.app.rulesWindow == nil }
        guard let session = model.session else { return }
        _ = await session.openRules(model.folders.rulesFile)
        await session.setRules(RuleSet())
        model.rules = await session.rules()
        await settle()
    }

    // MARK: - The window

    /// Show Rules opens it: "Rules", the seven kinds in order, Breakpoints chosen, its page with
    /// the kind's switch and "No rules yet", Add Rule, which Slow Network has none of.
    private func checkRulesWindow() async throws {
        activate("show-rules")
        try await until("Show Rules to open the Rules window") { self.app.rulesWindow != nil }
        let rules = try present(app.rulesWindow, "there's no Rules window")
        try await until("the Rules window to show") { gtk_widget_get_mapped(rules.window) != 0 }
        await settle(rules.window)
        let title = string(gtk_window_get_title(cast(rules.window))) ?? ""
        try require(title == "Rules", "the Rules window's title is “\(title)”")
        try require(belongs(rules.window, to: window.window), "the Rules window doesn't belong to the live window")
        let kinds = RulesCheckKit.words(in: rules.kindList)
        try require(kinds == RuleKind.allCases.map(\.title), "the Rules window's kinds are \(kinds)")
        try require(rules.kind == .breakpoint, "the Rules window opened on \(rules.kind)")
        let page = try present(rules.pages[.breakpoint], "there's no Breakpoints page")
        let words = RulesCheckKit.words(in: page.widget)
        for wanted in [RuleKind.breakpoint.explanation, RuleWords.noRules, RuleWords.footer(.breakpoint)] {
            try require(words.contains(wanted), "the Breakpoints page doesn't say “\(wanted)”: \(words)")
        }
        try require(gtk_widget_get_visible(rules.addButton) != 0, "Breakpoints has no Add Rule")
        rules.choose(.slowNetwork, showingPage: true)
        try require(gtk_widget_get_visible(rules.addButton) == 0, "Slow Network has Add Rule")
        rules.choose(.breakpoint, showingPage: true)
        await settle(rules.window)
        try await picturesInBothStyles("rules", of: rules.window, settling: rules.window)
        note("the Rules window: “\(title)”, the live window's, \(kinds.joined(separator: ", "))")
    }

    /// Turning on a kind with no rules opens the Rules window on it, from the Rules menu's switch;
    /// turned off there with the focus on its switch, screen readers hear only the switch say so;
    /// Slow Network doesn't open it, as it has no rules.
    private func checkKindWithNoRules() async throws {
        if let rules = app.rulesWindow {
            gtk_window_close(cast(rules.window))
            try await until("the Rules window to close") { self.app.rulesWindow == nil }
        }
        activate("map-local")
        try await until("Map Local to turn on, and the Rules window to open on it") {
            self.model.rules?.set.kindsOn.contains(.mapLocal) == true && self.app.rulesWindow?.kind == .mapLocal
        }
        let rules = try present(app.rulesWindow, "there's no Rules window")
        await settle(rules.window)
        let page = try present(rules.pages[.mapLocal], "there's no Map Local page")
        try require(adw_switch_row_get_active(cast(page.switchRow)) != 0, "Map Local's switch is off on its page")
        // With the keyboard's focus on the kind's switch, which says its own state as it turns, its
        // entry in the Rules menu, or its shortcut, says nothing more.
        try FakeInput.focus(rules.window)
        gtk_widget_grab_focus(page.switchRow)
        try await until("the focus on Map Local's switch, in the Rules window in front") {
            rules.hasFocus(onSwitchOf: .mapLocal)
        }
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 60, children: 60)
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            activate("map-local")
            try? await until("Map Local to turn off") { self.model.rules?.set.kindsOn.contains(.mapLocal) == false }
            try? await Task.sleep(for: .milliseconds(1000))
        }
        try await until("Map Local to turn off") { self.model.rules?.set.kindsOn.contains(.mapLocal) == false }
        try await until("its switch to say so") { adw_switch_row_get_active(cast(page.switchRow)) == 0 }
        let off = RuleWords.switched(.mapLocal, isOn: false, network: model.rules?.set.network ?? NetworkConditions())
        let said = heard.compactMap(\.detail)
        try require(!said.contains(off), "with the focus on Map Local's switch, screen readers heard \(said)")
        gtk_window_close(cast(rules.window))
        try await until("the Rules window to close") { self.app.rulesWindow == nil }
        activate("slow-network")
        try await until("Slow Network to turn on") { self.model.rules?.set.kindsOn.contains(.slowNetwork) == true }
        await settle()
        try require(app.rulesWindow == nil, "turning Slow Network on opened the Rules window")
        activate("slow-network")
        try await until("Slow Network to turn off") {
            self.model.rules?.set.kindsOn.contains(.slowNetwork) == false
        }
        note(
            "Map Local, turned on with no rules, opened the Rules window on it, and off with the focus on its "
                + "switch said nothing more; Slow Network didn't open it")
    }

    // MARK: - Each kind

    /// A new rule of `kind`'s editor, from Add Rule on its page.
    func newRuleEditor(_ kind: RuleKind) async throws -> (RulesWindow, RuleEditor) {
        let rules = try await openRules(on: kind)
        emit(raw(rules.addButton), "clicked")
        try await until("\(kind.title)'s editor to open") {
            rules.editor.map { gtk_widget_get_mapped($0.dialog) != 0 } ?? false
        }
        let editor = try present(rules.editor, "there's no editor")
        await settle(rules.window)
        let title = string(adw_dialog_get_title(cast(editor.dialog))) ?? ""
        try require(title == RuleWords.editorTitle(kind, isNew: true), "the editor's title is “\(title)”")
        return (rules, editor)
    }

    /// Types the match into `editor`: the test server's host, `path`, any method.
    func typeMatch(_ editor: RuleEditor, port: Int, path: String) {
        RulesCheckKit.type("127.0.0.1:\(port)", in: editor.hostRow)
        RulesCheckKit.type(path, in: editor.pathRow)
    }

    /// Saves `editor`'s rule with Save, Ctrl+Return (`withKeys`) or Enter in the field with the
    /// focus (`withEnter`), and waits for it in the rules, its kind on.
    func save(
        _ editor: RuleEditor, in rules: RulesWindow, kind: RuleKind, withKeys: Bool = false, withEnter: Bool = false
    ) async throws -> Rule {
        try await until("Save to be on") { gtk_widget_get_sensitive(editor.saveButton) != 0 }
        let before = Set(model.rules?.set.rules.map(\.id) ?? [])
        if withKeys {
            try FakeInput.press("Control_L", "Return", in: rules.window)
        } else if withEnter {
            try FakeInput.press("Return", in: rules.window)
        } else {
            emit(raw(editor.saveButton), "clicked")
        }
        try await until("the editor to close, and the rule to be saved, its kind on") {
            rules.editor == nil && self.model.rules?.set.kindsOn.contains(kind) == true
                && self.model.rules?.set.rules.contains { !before.contains($0.id) && $0.kind == kind } == true
        }
        await settle(rules.window)
        return try present(
            model.rules?.set.rules.last { !before.contains($0.id) }, "the new rule isn't in the rules")
    }

    /// With Save off, Enter in a field and Ctrl+Return each say `editor`'s problem, as screen
    /// readers hear nothing of Save being off; and the editor stays.
    private func checkSaysProblem(_ editor: RuleEditor, in rules: RulesWindow) async throws {
        let problem = try present(editor.problem, "the editor has no problem")
        gtk_widget_grab_focus(editor.hostRow)
        await settle(rules.window)
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 60, children: 60)
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 5) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            try? FakeInput.press("Return", in: rules.window)
            try? await Task.sleep(for: .milliseconds(700))
            try? FakeInput.press("Control_L", "Return", in: rules.window)
            try? await Task.sleep(for: .milliseconds(1000))
        }
        let said = heard.filter { $0.detail == problem }.count
        try require(said == 2, "with Save off, Enter and Ctrl+Return said “\(problem)” \(said) times, not twice")
        try require(rules.editor === editor && editor.problem == problem, "the editor went, or its problem changed")
        note("with Save off, Enter in a field and Ctrl+Return each say “\(problem)”")
    }

    /// Types `number` in a spin row with the keys, as you would: its field takes the focus, its
    /// text is selected, then each digit goes in. GTK reads it only on Enter, or as the focus
    /// leaves it.
    private func typeNumber(_ number: String, in row: Widget, window: Widget) async throws {
        let field = try present(RuleEditor.numberField(of: row), "the spin row has no field")
        gtk_widget_grab_focus(field)
        await settle(window)
        try FakeInput.press("Control_L", "a", in: window)
        for digit in number {
            try FakeInput.press(String(digit), in: window)
        }
        await settle(window)
    }

    /// The rows of `titles`, which choose one of them, as screen readers have them once `chosen`
    /// is chosen: radio buttons called by their titles, in order, the chosen one checked, with no
    /// check box, described by nothing, which GTK 4.14 said as their name again, and their
    /// `checks` no Tab stops of their own. Gives them in a line, for a note.
    func requireChoiceRows(_ titles: [String], chosen: String, checks: [Widget]) async throws -> String {
        try require(
            checks.count == titles.count && checks.allSatisfy { gtk_widget_get_can_focus($0) == 0 },
            "the checks of “\(titles.joined(separator: "”, “"))” are Tab stops of their own")
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 70, children: 200)
        let rows = try await AccessibilityTree.read(depth: 70, children: 200).nodes.filter {
            ["radio button", "check box"].contains($0.role) && titles.contains($0.name)
        }
        let said = rows.map { "\($0.role) “\($0.name)”" + ($0.has("checked") ? ", checked" : "") }
        let expected = titles.map { "radio button “\($0)”" + ($0 == chosen ? ", checked" : "") }
        try require(said == expected, "screen readers have the choices as \(said)")
        let described = rows.filter { !$0.description.isEmpty || $0.relations["described-by"] != nil }
        try require(
            described.isEmpty,
            "screen readers have the choices described: "
                + described.map { "“\($0.name)” by “\($0.description)”, \($0.relations["described-by"] ?? [])" }
                .joined(separator: "; "))
        return said.joined(separator: "; ")
    }

    /// Tab and the arrows in `rows`, which choose one of them with their `checks`, in `window`, as
    /// in GTK's own radio buttons: one Tab stop, the chosen row, whichever it is, which Tab comes
    /// to from `before` and leaves for what follows the group with that row chosen, `after`, and
    /// Shift+Tab back; Down and Up choose the row after or before, with the focus, and stay at the
    /// ends rather than leave the group, Home and End choose the first and the last, and the
    /// list's other keys, such as Page Down, leave the focus on the chosen row; in `after`, when
    /// it's a row of the same list, such as Block's Status, the list's Down keys leave the focus
    /// there, and its Up keys put it on the chosen row, through no other, after Tab and after a
    /// click on its title, which puts the list's cursor on it; a click on a row or its
    /// check chooses the row, with the focus. Ends with the first row chosen and the focus back
    /// where it was, and gives what it did, for a note.
    func requireChoiceKeys(
        _ rows: [Widget], checks: [Widget], before: Widget, after: (Int) -> Widget, in window: Widget
    ) async throws -> String {
        let focus = { gtk_root_get_focus(cast(window)).map { cast($0) as Widget } }
        let start = focus()
        let isIn = { (focus: Widget, widget: Widget) in focus == widget || gtk_widget_is_ancestor(focus, widget) != 0 }
        let has = { (widget: Widget) in focus().map { isIn($0, widget) } ?? false }
        let chosen = { checks.firstIndex { gtk_check_button_get_active(cast($0)) != 0 } }
        let title = { (index: Int) in string(adw_preferences_row_get_title(cast(rows[index]))) ?? "" }
        // Where the focus is, and what's chosen, for a failure.
        func place() -> String {
            let row = focus().flatMap { focus in rows.firstIndex { isIn(focus, $0) } }
            return row.map { "“\(title($0))”" } ?? focus().map { typeName(raw($0)) } ?? "nothing"
        }
        func state() -> String {
            "\(place()), with “\(chosen().map(title) ?? "none")” chosen"
        }
        func expect(_ what: String, _ condition: () -> Bool) async throws {
            do {
                try await until(what, seconds: 3, condition)
            } catch {
                throw Failure("\(what), but the focus went to \(state())")
            }
        }
        for index in [rows.count - 1, 0] {
            let name = title(index)
            gtk_check_button_set_active(cast(checks[index]), 1)
            gtk_widget_grab_focus(before)
            try await expect("the focus to go before the choices") { has(before) }
            await settle(window)
            try FakeInput.press("Tab", in: window)
            try await expect("Tab to come to “\(name)”, chosen") { focus() == rows[index] }
            try FakeInput.press("Tab", in: window)
            try await expect("Tab to leave the choices from “\(name)”") { has(after(index)) }
            try FakeInput.press("Shift_L", "Tab", in: window)
            try await expect("Shift+Tab to come back to “\(name)”, chosen") { focus() == rows[index] }
            try FakeInput.press("Shift_L", "Tab", in: window)
            try await expect("Shift+Tab to leave the choices from “\(name)”") { has(before) }
        }
        gtk_widget_grab_focus(rows[0])
        try await expect("the focus to go to “\(title(0))”") { focus() == rows[0] }
        for index in rows.indices.dropFirst() {
            try FakeInput.press("Down", in: window)
            try await expect("Down to choose “\(title(index))”") { focus() == rows[index] && chosen() == index }
        }
        let last = rows.count - 1
        try FakeInput.press("Down", in: window)
        await settle(window)
        try require(focus() == rows[last] && chosen() == last, "Down on the last choice went to \(state())")
        for index in rows.indices.dropLast().reversed() {
            try FakeInput.press("Up", in: window)
            try await expect("Up to choose “\(title(index))”") { focus() == rows[index] && chosen() == index }
        }
        try FakeInput.press("Up", in: window)
        await settle(window)
        try require(focus() == rows[0] && chosen() == 0, "Up on the first choice went to \(state())")
        // Home and End choose the first and the last, and Ctrl+Down and Ctrl+Up as Down and Up do.
        try FakeInput.press("End", in: window)
        try await expect("End to choose “\(title(last))”") { focus() == rows[last] && chosen() == last }
        try FakeInput.press("Home", in: window)
        try await expect("Home to choose “\(title(0))”") { focus() == rows[0] && chosen() == 0 }
        try FakeInput.press("Control_L", "Down", in: window)
        try await expect("Ctrl+Down to choose “\(title(1))”") { focus() == rows[1] && chosen() == 1 }
        try FakeInput.press("Control_L", "Up", in: window)
        try await expect("Ctrl+Up to choose “\(title(0))”") { focus() == rows[0] && chosen() == 0 }
        // The list's other keys that move the focus leave it on the chosen row, which would
        // otherwise be a second Tab stop in the group, and so do Left and Right.
        let stays: [(String, () throws -> Void)] = [
            ("Page Down", { try FakeInput.press("Next", in: window) }),
            ("Page Up", { try FakeInput.press("Prior", in: window) }),
            ("Shift+Down", { try FakeInput.press("Shift_L", "Down", in: window) }),
            ("Shift+End", { try FakeInput.press("Shift_L", "End", in: window) }),
            ("Ctrl+Shift+Down", { try FakeInput.press("Control_L", "Shift_L", "Down", in: window) }),
            ("Right", { try FakeInput.press("Right", in: window) }),
            ("Left", { try FakeInput.press("Left", in: window) }),
        ]
        for (keys, press) in stays {
            try press()
            await settle(window)
            try require(
                focus() == rows[0] && chosen() == 0, "\(keys) on “\(title(0))”, chosen, went to \(state())")
        }
        // From a row past the group in the same list, such as Block's Status, the list's keys that
        // the row doesn't take would go from the chosen row, where the list's cursor stays as Tab
        // leaves the group: the Down ones do nothing there, rather than take the focus up through
        // the row after the chosen one, and the Up ones go up to the chosen row, through no other.
        var pastNote = ""
        let past = after(0)
        if let list = gtk_widget_get_parent(rows[0]), gtk_widget_get_parent(past) == list {
            let isRow = g_type_check_instance_is_a(cast(past), adw_preferences_row_get_type()) != 0
            let name = (isRow ? string(adw_preferences_row_get_title(cast(past))) : nil) ?? typeName(raw(past))
            let unchosen = rows.indices.dropFirst().map { "“\(title($0))”" }
            let fromPast: [(keys: String, isDown: Bool, press: () throws -> Void)] = [
                ("Ctrl+Down", true, { try FakeInput.press("Control_L", "Down", in: window) }),
                ("Shift+Down", true, { try FakeInput.press("Shift_L", "Down", in: window) }),
                ("Ctrl+Shift+Down", true, { try FakeInput.press("Control_L", "Shift_L", "Down", in: window) }),
                ("Ctrl+Down on the keypad", true, { try FakeInput.press("Control_L", "KP_Down", in: window) }),
                ("Shift+Page Down", true, { try FakeInput.press("Shift_L", "Next", in: window) }),
                ("Ctrl+Shift+Page Down", true, { try FakeInput.press("Control_L", "Shift_L", "Next", in: window) }),
                ("Shift+Page Down on the keypad", true, { try FakeInput.press("Shift_L", "KP_Next", in: window) }),
                ("Ctrl+Up", false, { try FakeInput.press("Control_L", "Up", in: window) }),
            ]
            // After a click on the row's title too, which puts the list's cursor on the row.
            let titleLabel = Self.widgets(under: past).first {
                typeName(raw($0)) == "GtkLabel" && string(gtk_label_get_text(cast($0))) == name
            }
            let clicked: [(keys: String, isDown: Bool, press: () throws -> Void)] = [
                ("Ctrl+Up, after a click on its title", false, { try FakeInput.press("Control_L", "Up", in: window) }),
                ("Shift+Up, after a click on its title", false, { try FakeInput.press("Shift_L", "Up", in: window) }),
            ]
            for (keys, isDown, press) in fromPast + (titleLabel == nil ? [] : clicked) {
                gtk_widget_grab_focus(rows[0])
                try await expect("the focus to go to “\(title(0))”") { focus() == rows[0] }
                if let titleLabel, keys.hasSuffix("after a click on its title") {
                    try FakeInput.click(titleLabel)
                    try await expect("a click on \(name)'s title to go to \(name)") { has(past) }
                    await settle(window)
                } else {
                    try FakeInput.press("Tab", in: window)
                    try await expect("Tab to go on to \(name) from “\(title(0))”") { has(past) }
                }
                var went: [String] = []
                let watch = connect(window, "notify::focus-widget") { went.append(place()) }
                try press()
                await settle(window)
                g_signal_handler_disconnect(raw(window), watch)
                let isUp = (has(past) || focus() == rows[0]) && !went.contains(where: unchosen.contains)
                let isRight = isDown ? has(past) && went.isEmpty : isUp
                try require(
                    isRight && chosen() == 0,
                    "\(keys) in \(name), with “\(title(0))” chosen, moved the focus to "
                        + (went.isEmpty ? "nothing" : went.joined(separator: ", then ")) + ", ending on \(state())")
            }
            pastNote =
                ", nor do the list's keys in \(name), where the Down ones do nothing"
                + (titleLabel == nil ? "" : ", after Tab and after a click on its title")
        }
        // A click on a row's check chooses the row, and the focus goes with it, as it would to one
        // of GTK's own radio buttons, and so does a click on the row.
        gtk_widget_grab_focus(rows[0])
        try await expect("the focus to go to “\(title(0))”") { focus() == rows[0] }
        try FakeInput.click(checks[1])
        try await expect("a click on the check of “\(title(1))” to choose it") { chosen() == 1 }
        await settle(window)
        try require(focus() == rows[1], "a click on the check of “\(title(1))” chose it, with the focus on \(state())")
        try FakeInput.click(rows[0])
        try await expect("a click on “\(title(0))” to choose it") { chosen() == 0 }
        await settle(window)
        try require(focus() == rows[0], "a click on “\(title(0))” chose it, with the focus on \(state())")
        if let start {
            gtk_widget_grab_focus(start)
        }
        return "one Tab stop, the chosen row, either way; Down and Up choose, staying at the ends, and Home and End; "
            + "no key leaves the focus on a row that isn't chosen\(pastNote); a click on a row or its check chooses "
            + "it, with the focus"
    }

    /// Escape in a new Block editor with animations off, as GNOME's Reduce Animation has it, right
    /// as the focus comes to the way that isn't chosen, which has ChoiceRows give the focus to the
    /// chosen one once GTK is idle: libadwaita takes the editor away at once, and its rows go with
    /// it before then. Nothing reads them once they've gone, which GTK would complain of, as their
    /// checks are no longer check buttons to it.
    private func checkChoiceRowsGoing() async throws {
        let settings = gtk_settings_get_default()
        set(raw(settings), "gtk-enable-animations", .bool(false))
        defer { gtk_settings_reset_property(settings, "gtk-enable-animations") }
        let chosenCheck = UnsafeMutablePointer<GWeakRef>.allocate(capacity: 1)
        chosenCheck.initialize(to: GWeakRef())
        defer {
            g_weak_ref_clear(chosenCheck)
            chosenCheck.deallocate()
        }
        let step = "Escape in the Block editor, with animations off, as the focus came to a way that isn't chosen"
        try await withoutGTKWarnings(step) {
            let rules = try await openRules(on: .block)
            do {
                let (_, editor) = try await newRuleEditor(.block)
                let withStatus = try present(editor.kindRows["with-status"], "Block has no “\(RuleWords.withAStatus)”")
                let closing = try present(editor.kindRows["closing-row"], "Block has no “\(RuleWords.byClosing)”")
                gtk_check_button_set_active(cast(withStatus), 1)
                gtk_widget_grab_focus(editor.methodRow)
                await settle(rules.window)
                g_weak_ref_init(chosenCheck, raw(withStatus))
                // Before GTK is idle, as Escape handled before it would.
                gtk_widget_grab_focus(closing)
                adw_dialog_close(cast(editor.dialog))
            }
            // The self-check's own hold on the editor went at the end of the scope above.
            if let check = g_weak_ref_get(chosenCheck) {
                g_object_unref(check)
                throw Failure("the Block editor's rows stayed once it closed with animations off")
            }
            try require(rules.editor == nil, "the Block editor stayed once it closed")
            await settle(rules.window)
        }
        note(
            "Block, with animations off: Escape as the focus came to “\(RuleWords.byClosing)”, not chosen, took the "
                + "editor away at once, its rows gone before GTK was idle, and GTK said nothing")
    }

    /// Map Local from a file, Block with a status and by closing, Map Remote and Rewrite, each made
    /// in its editor and fetched through Reqly; Breakpoint's choices; Scripts' editor.
    private func checkEachKind(_ traffic: Traffic) async throws {
        let server = traffic.server
        let client = traffic.client
        let port = server.port
        _ = try await client.send(server.url(.json))
        // Map Local, from a file, with a status of its own; its type from the file's extension.
        let folder = try scratchFolder("map-local")
        let file = folder.appending(path: "forecast.json")
        try Data(#"{"from":"Map Local"}"#.utf8).write(to: file)
        var (rules, editor) = try await newRuleEditor(.mapLocal)
        try require(
            editor.problem == "Choose a file to answer with." && gtk_widget_get_sensitive(editor.saveButton) == 0,
            "a new Map Local rule's problem is \(editor.problem ?? "none"), and Save is on")
        try await checkSaysProblem(editor, in: rules)
        typeMatch(editor, port: port, path: "/json")
        try await until("the match count to follow the typing") {
            string(gtk_label_get_text(cast(editor.countLabel))) == "Matches 1 request captured so far"
        }
        let named = "Named “127.0.0.1:\(port)/json” unless you name it."
        let matchNote = string(adw_preferences_group_get_description(cast(editor.matchGroup))) ?? ""
        try require(matchNote.hasSuffix(named), "the match's note says “\(matchNote)”")
        RulesCheckKit.type("/local", in: editor.pathRow)
        try await until("the match count to follow the path") {
            string(gtk_label_get_text(cast(editor.countLabel))) == "Matches no requests captured so far"
        }
        let fileRow = try present(editor.kindRows["file"], "Map Local has no File")
        RulesCheckKit.type(file.path, in: fileRow)
        try require(RulesCheckKit.button("Choose…", in: fileRow) != nil, "Map Local's File has no Choose…")
        let statusRow = try present(editor.kindRows["status"], "Map Local has no Status")
        try await typeNumber("201", in: statusRow, window: rules.window)
        try await picturesInBothStyles("rule-editor-map-local", of: rules.window, settling: rules.window)
        // Its Status as screen readers have it: by its name, rather than its number.
        _ = try await AccessibilityTree.read(depth: 70, children: 200)
        let fields = try await AccessibilityTree.read(depth: 70, children: 200).nodes.filter {
            $0.role == "spin button"
        }
        try require(
            fields.contains { $0.name == "Status" },
            "screen readers have Map Local's number fields as \(fields.map(\.name))")
        // Enter in Status saves, with the status typed.
        let mapLocal = try await save(editor, in: rules, kind: .mapLocal, withEnter: true)
        let local = try await client.send("http://127.0.0.1:\(port)/local")
        let localType = HTTPWire.value("Content-Type", in: local.headers) ?? ""
        try require(
            local.status == 201 && local.text == #"{"from":"Map Local"}"# && localType.hasPrefix("application/json"),
            "Map Local answered \(local.status), \(localType), “\(local.text)”")
        note(
            "Map Local: “\(mapLocal.name)”, 201 typed in Status, which screen readers call Status, and Enter there "
                + "saved it; it answered 201 from \(file.lastPathComponent)")

        // Block with a status, typed, then Ctrl+Return at once, and by closing the connection.
        (rules, editor) = try await newRuleEditor(.block)
        typeMatch(editor, port: port, path: "/blocked")
        try await typeNumber("451", in: try present(editor.kindRows["block-status"], "no Status"), window: rules.window)
        let blocked = try await save(editor, in: rules, kind: .block, withKeys: true)
        let answer = try await client.send("http://127.0.0.1:\(port)/blocked")
        try require(answer.status == 451, "the Block rule answered \(answer.status)")
        (rules, editor) = try await newRuleEditor(.block)
        typeMatch(editor, port: port, path: "/closed")
        let status = try present(editor.kindRows["block-status"], "Block has no Status")
        gtk_check_button_set_active(cast(editor.kindRows["closing"]), 1)
        try await until("the status to turn off") { gtk_widget_get_sensitive(status) == 0 }
        let checks = [editor.kindRows["with-status"], editor.kindRows["closing"]].compactMap { $0 }
        let ways = try await requireChoiceRows(
            [RuleWords.withAStatus, RuleWords.byClosing], chosen: RuleWords.byClosing, checks: checks)
        // One Tab stop, which goes on to Status with a status, and the arrows choose.
        let cancel = editor.cancelButton
        let keys = try await requireChoiceKeys(
            [editor.kindRows["with-status-row"], editor.kindRows["closing-row"]].compactMap { $0 }, checks: checks,
            before: editor.methodRow, after: { $0 == 0 ? status : cancel }, in: rules.window)
        gtk_check_button_set_active(cast(checks[1]), 1)
        try await until("the status to turn off again") { gtk_widget_get_sensitive(status) == 0 }
        try await picturesInBothStyles("rule-editor-block", of: rules.window, settling: rules.window)
        _ = try await save(editor, in: rules, kind: .block)
        do {
            let closed = try await client.send("http://127.0.0.1:\(port)/closed")
            throw Failure("the closing Block rule answered \(closed.status)")
        } catch is Loopback.Failed {}
        note(
            "Block: “\(blocked.name)”, 451 typed, then Ctrl+Return, answered 451, and the closing one closed the "
                + "connection; its ways, as screen readers have them: \(ways); by keys: \(keys)")
        try await checkChoiceRowsGoing()

        // Map Remote, to another of the server's paths, the query kept.
        (rules, editor) = try await newRuleEditor(.mapRemote)
        typeMatch(editor, port: port, path: "/moved")
        let destination = try present(editor.kindRows["destination"], "Map Remote has no Send to")
        RulesCheckKit.type("ftp://elsewhere", in: destination)
        try await until("Map Remote's problem") {
            editor.problem == "Enter a URL that starts with http:// or https://."
                && gtk_widget_get_sensitive(editor.saveButton) == 0
        }
        RulesCheckKit.type("http://127.0.0.1:\(port)/json", in: destination)
        _ = try await save(editor, in: rules, kind: .mapRemote)
        let moved = try await client.send("http://127.0.0.1:\(port)/moved?days=3")
        try require(moved.status == 200 && moved.text.contains("Tehran"), "Map Remote answered \(moved.status)")
        note("Map Remote: ftp:// refused, then /moved answered with /json's forecast")

        // Rewrite: a status, a header and the body, each a change of its own.
        (rules, editor) = try await newRuleEditor(.rewrite)
        typeMatch(editor, port: port, path: "/rewritten")
        let first = try present(editor.changeRowsAt(0), "a new Rewrite rule has no change")
        adw_combo_row_set_selected(cast(first.rows.change), 5)
        adw_spin_row_set_value(cast(first.rows.status), 299)
        let addChange = try present(editor.kindRows["add-change"], "Rewrite has no Add Change")
        emit(raw(addChange), "clicked")
        let second = try present(editor.changeRowsAt(1), "Add Change added none")
        adw_combo_row_set_selected(cast(second.rows.part), 1)
        RulesCheckKit.type("X-Reqly-Check", in: second.rows.name)
        RulesCheckKit.type("rewritten", in: second.rows.value)
        emit(raw(addChange), "clicked")
        let third = try present(editor.changeRowsAt(2), "Add Change added none")
        adw_combo_row_set_selected(cast(third.rows.change), 4)
        adw_combo_row_set_selected(cast(third.rows.part), 1)
        RulesCheckKit.type("ok", in: third.rows.name)
        RulesCheckKit.type("rewritten ok", in: third.rows.value)
        let subtitle = string(adw_expander_row_get_subtitle(cast(second.expander))) ?? ""
        try require(subtitle == "X-Reqly-Check: rewritten · Response", "the header change's line is “\(subtitle)”")
        try await picturesInBothStyles("rule-editor-rewrite", of: rules.window, settling: rules.window)
        let rewrite = try await save(editor, in: rules, kind: .rewrite)
        let rewritten = try await client.send("http://127.0.0.1:\(port)/rewritten")
        try require(
            rewritten.status == 299 && HTTPWire.value("X-Reqly-Check", in: rewritten.headers) == "rewritten"
                && rewritten.text == "rewritten ok",
            "Rewrite answered \(rewritten.status), “\(rewritten.text)”")
        note("Rewrite: “\(rewrite.name)”, \(rewrite.tag), answered 299 with its header and body")

        // A breakpoint's choices, then Escape cancels.
        (rules, editor) = try await newRuleEditor(.breakpoint)
        let pause = try present(editor.kindRows["pause"], "a breakpoint has no Pause")
        try require(adw_combo_row_get_selected(cast(pause)) == 2, "a new breakpoint doesn't pause both")
        try FakeInput.press("Escape", in: rules.window)
        try await until("Escape to close the editor") { rules.editor == nil }
        try require(
            model.rules?.set.rules.contains { $0.kind == .breakpoint } == false, "Escape saved the breakpoint")

        // Scripts have an editor of their own, a window of the Rules window's: the scripts part
        // checks it.
        let scripts = try await openRules(on: .script)
        emit(raw(scripts.addButton), "clicked")
        try await until("the script editor") {
            self.app.scriptEditors.contains { gtk_widget_get_mapped($0.window) != 0 }
        }
        let scriptEditor = try present(app.scriptEditors.first, "no script editor")
        let heading = string(gtk_window_get_title(cast(scriptEditor.window))) ?? ""
        try require(heading == "New Script", "the script editor's title is “\(heading)”")
        await settle(scriptEditor.window)
        scriptEditor.close()
        try await until("the script editor to close", seconds: 5) { scriptEditor.isGone }
        note("Breakpoint: Request, Response or Both, Both first; Escape cancelled; Scripts: “\(heading)”")
    }

    // MARK: - The list

    /// On Block's page: each rule's row; its switch; its menu, which gives the focus back to the
    /// row as Escape closes it; Duplicate; Move Up; a drag; Delete with Undo, a change made before
    /// Undo kept; Enter edits; the rows as screen readers have them.
    private func checkRuleList(_ traffic: Traffic) async throws {
        let rules = try await openRules(on: .block)
        let page = try present(rules.pages[.block], "there's no Block page")
        let port = traffic.server.port
        try await until("Block's two rules") { page.slots.count == 2 }
        func names() -> [String] { page.slots.map(\.rule.name) }
        let blocked = "127.0.0.1:\(port)/blocked"
        let closed = "127.0.0.1:\(port)/closed"
        try require(names() == [blocked, closed], "Block's rules are \(names())")
        let words = RulesCheckKit.words(in: page.slots[0].row)
        for wanted in [blocked, "Any method · 127.0.0.1:\(port)/blocked", "451"] {
            try require(words.contains(wanted), "the first rule's row doesn't say “\(wanted)”: \(words)")
        }
        try require(
            RulesCheckKit.words(in: page.slots[1].row).contains("Close"), "the closing rule's tag isn't Close")

        // Its switch turns it off and on.
        gtk_switch_set_active(cast(page.slots[0].toggle), 0)
        try await until("the rule to turn off") {
            self.model.rules?.set.rules.first { $0.name == blocked }?.isOn == false
        }
        let off = try await traffic.client.send("http://127.0.0.1:\(port)/blocked")
        try require(off.status == 200, "the rule that's off still answered \(off.status)")
        try require(
            gtk_widget_has_css_class(page.slots[0].row, "off") != 0, "the row of a rule that's off isn't dimmed")
        gtk_switch_set_active(cast(page.slots[0].toggle), 1)
        try await until("the rule to turn on") {
            self.model.rules?.set.rules.first { $0.name == blocked }?.isOn == true
        }

        // Duplicate, from the row's menu, which Shift+F10 opens.
        gtk_widget_grab_focus(page.slots[0].row)
        try FakeInput.press("Shift_L", "F10", in: rules.window)
        try await until("Shift+F10 to open the row's menu") { page.isMenuOpen }
        let entries = Self.entries(of: page.menu)
        try require(
            entries == ["Edit…", "Duplicate", "Move Up", "Move Down", "Delete"], "the row's menu has \(entries)")
        // As GTK shows them: each on but Move Up, on the first rule.
        try await until("the first rule's menu items to be on, but Move Up") {
            self.menuItemsOn(page) == ["Edit…", "Duplicate", "Move Down", "Delete"]
        }
        // Escape closes it, and the row has the focus again.
        try FakeInput.press("Escape", in: rules.window)
        try await until("Escape to close the row's menu") { !page.isMenuOpen }
        await settle(rules.window)
        try require(
            gtk_root_get_focus(cast(rules.window)).map { $0 == page.slots[0].row } ?? false,
            "once Escape closed the row's menu, its row doesn't have the focus")
        try FakeInput.press("Shift_L", "F10", in: rules.window)
        try await until("Shift+F10 to open the row's menu again") { page.isMenuOpen }
        try await until("the first rule's menu items to be on again, but Move Up") {
            self.menuItemsOn(page) == ["Edit…", "Duplicate", "Move Down", "Delete"]
        }
        gtk_widget_activate(try menuItem("Duplicate", of: page))
        try await until("Duplicate to add a copy") { names() == [blocked, closed, "\(blocked) copy"] }
        try await until("the menu to close") { !page.isMenuOpen }

        // Move Up, on the copy, which the menu can't move down.
        gtk_widget_grab_focus(page.slots[2].row)
        _ = page.openMenuOnFocus()
        try await until("the last rule's menu items to be on, but Move Down") {
            self.menuItemsOn(page) == ["Edit…", "Duplicate", "Move Up", "Delete"]
        }
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 60, children: 200)
        let moveUp = try menuItem("Move Up", of: page)
        let kinds = ["object:announcement", "object:property-change:accessible-name"]
        let heard = try await AccessibilityTree.events(kinds, seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            gtk_widget_activate(moveUp)
            try? await Task.sleep(for: .milliseconds(1000))
        }
        try await until("Move Up to move the copy") { names() == [blocked, "\(blocked) copy", closed] }
        let moved = RuleWords.moved(place: 2, of: 3)
        try require(
            heard.contains { $0.detail == moved }, "Move Up didn't say “\(moved)”: \(heard.compactMap(\.detail))")
        // The two rows that swapped rules tell screen readers their new names, as libadwaita's
        // titles alone don't.
        let renamed = heard.filter { $0.type == kinds[1] && $0.role == "list item" }.compactMap(\.detail)
        try require(
            renamed.contains("\(blocked) copy") && renamed.contains(closed),
            "as Move Up swapped two rows' rules, screen readers heard them named \(renamed)")
        try await until("the menu to close") { !page.isMenuOpen }
        try await until("the copy's row to keep the focus") {
            gtk_root_get_focus(cast(rules.window)).map { $0 == page.slots[1].row } ?? false
        }

        // A drag: the closing rule, onto the top half of the first row, goes first. The copy's row
        // has the focus, which goes straight to the dragged rule's row, not first after the copy
        // to the last row, which screen readers would say too.
        await settle(rules.window)
        var focusMoves: [Widget?] = []
        let watch = connect(rules.window, "notify::focus-widget") {
            focusMoves.append(gtk_root_get_focus(cast(rules.window)))
        }
        try FakeInput.drag(page.slots[2].row, to: page.slots[0].row, at: 0.25)
        try await until("the drag to move the closing rule first", seconds: 5) {
            names() == [closed, blocked, "\(blocked) copy"]
        }
        try await until("the dragged rule's row to have the focus") {
            gtk_root_get_focus(cast(rules.window)).map { $0 == page.slots[0].row } ?? false
        }
        g_signal_handler_disconnect(raw(rules.window), watch)
        try require(
            !focusMoves.contains { $0 == page.slots[2].row },
            "as the drag moved the copy's rule, the focus went with it to the last row first")
        note("rows: the switch, Duplicate, Move Up and a drag: \(names())")

        // Delete, with the Delete key, then a change, then Undo, which puts it back where it was.
        await settle(rules.window)
        gtk_widget_grab_focus(page.slots[1].row)
        try FakeInput.press("Delete", in: rules.window)
        try await until("Delete to delete the rule") { names() == [closed, "\(blocked) copy"] }
        try await until("the toast to say so") {
            RulesCheckKit.toastWords(in: rules.window).contains(RuleWords.deleted)
        }
        let undo = try present(RulesCheckKit.toastButton("Undo", in: rules.window), "the toast has no Undo")
        gtk_switch_set_active(cast(page.slots[0].toggle), 0)
        try await until("the closing rule to turn off") {
            self.model.rules?.set.rules.first { $0.name == closed }?.isOn == false
        }
        emit(raw(undo), "clicked")
        try await until("Undo to put the rule back where it was") {
            names() == [closed, blocked, "\(blocked) copy"]
        }
        try require(
            model.rules?.set.rules.first { $0.name == closed }?.isOn == false,
            "Undo undid the change made after the rule was deleted")
        note("Delete, a change, then Undo: \(names()), the closing rule still off")

        // Enter edits.
        await settle(rules.window)
        gtk_widget_grab_focus(page.slots[1].row)
        try FakeInput.press("Return", in: rules.window)
        try await until("Enter to edit the rule") { rules.editor != nil }
        let editor = try present(rules.editor, "no editor")
        let title = string(adw_dialog_get_title(cast(editor.dialog))) ?? ""
        try require(title == "Edit Block Rule", "Enter opened “\(title)”")
        try require(RulesCheckKit.text(editor.pathRow) == "/blocked", "the editor's path isn't the rule's")
        await settle(rules.window)
        emit(raw(editor.cancelButton), "clicked")
        try await until("Cancel to close the editor") { rules.editor == nil }

        // As screen readers have the rows.
        _ = try await AccessibilityTree.read(depth: 60, children: 200)
        let tree = try await AccessibilityTree.read(depth: 60, children: 200)
        // libadwaita's rows are described by relations, as Orca reads them.
        let rows = tree.nodes.filter {
            $0.role == "list item"
                && $0.relations["described-by"]?.first?.hasPrefix("Any method · 127.0.0.1:\(port)") == true
        }
        note(
            "rule rows, as screen readers have them: "
                + rows.map { "“\($0.name)”, described by \($0.relations["described-by"] ?? [])" }.joined(
                    separator: "; "))
        try require(rows.count >= 3, "screen readers have \(rows.count) rule rows with what they match")
        // Each row's name is its rule's, its own rather than its title's, which libadwaita labels
        // it by.
        try require(
            Set(names()).isSubset(of: rows.map(\.name)) && rows.allSatisfy { $0.relations["labelled-by"] == nil },
            "screen readers have the rule rows named \(rows.map(\.name)), labelled by "
                + "\(rows.compactMap { $0.relations["labelled-by"] })")
        let heardOff = rows.filter { $0.relations["described-by"]?.last?.hasSuffix(". Off") == true }.map(\.name)
        try require(heardOff == [closed], "the rows screen readers hear as off are \(heardOff), not the closing rule's")
        let switches = tree.nodes.filter { $0.name == "Use This Rule" }
        try require(switches.count >= 3, "screen readers have \(switches.count) Use This Rule switches")
        // A kind that's on says so in words, as its dot does in color.
        let on = tree.nodes.filter { $0.role == "list item" && $0.description == "On" }.map(\.name)
        note("kinds that screen readers hear are on: \(on)")
        try require(on.contains("Block") && !on.contains("Scripts"), "screen readers hear \(on) as on")
        await settle(rules.window)
        try await picturesInBothStyles("rules-block", of: rules.window, settling: rules.window)
    }

    /// The item `entry` of a rule's menu, as GTK shows it while the menu is open.
    private func menuItem(_ entry: String, of page: RuleListPage) throws -> Widget {
        try present(
            RulesCheckKit.descendants(of: page.popover).first {
                typeName(raw($0)) == "GtkModelButton" && stringProperty(raw($0), "text") == entry
            }, "the row's menu has no \(entry)")
    }

    /// The items of a rule's menu that are on, as GTK shows them: an item whose action GTK can't
    /// find is off.
    private func menuItemsOn(_ page: RuleListPage) -> [String] {
        RulesCheckKit.descendants(of: page.popover).filter {
            typeName(raw($0)) == "GtkModelButton" && gtk_widget_get_sensitive($0) != 0
        }.compactMap { stringProperty(raw($0), "text") }
    }

    // MARK: - Overview

    /// A request a rule acted on lists it on Overview, after its kind's icon, with "<kind>: <name>"
    /// as its tooltip.
    private func checkOverviewsRules(_ traffic: Traffic) async throws {
        let session = try await session()
        let port = traffic.server.port
        let summary = try await newestRequest(session) { $0.path == "/rewritten" && $0.port == port }
        let details = window.details
        window.list.select(id: summary.id)
        details.show(page: .overview)
        try await until("Overview to show the rewritten request") {
            details.shown == summary.id && details.isBuilt(.overview)
        }
        let box = try present(details.pages[.overview], "Overview has no box")
        let icons = RulesCheckKit.descendants(of: box).filter {
            typeName(raw($0)) == "GtkImage" && string(gtk_image_get_icon_name(cast($0))) == RuleKind.rewrite.icon
        }
        let icon = try present(icons.first, "Overview's rule has no Rewrite icon")
        let tooltip = string(gtk_widget_get_tooltip_text(icon)) ?? ""
        try require(tooltip == "Rewrite: 127.0.0.1:\(port)/rewritten", "the rule's icon says “\(tooltip)”")
        note("Overview: the Rewrite rule after its icon, “\(tooltip)”")
        window.list.select(id: nil)
        await settle()
    }

    // MARK: - From a request

    /// Add Rule ▸ Map Local… on a live request with a response offers Save the Response as a
    /// File…; on a file window's request, the editor opens in the live Rules window, its match from
    /// the request, with nothing to save.
    private func checkRulesFromRequests(_ traffic: Traffic) async throws {
        let session = try await session()
        let summary = try await newestRequest(session) { $0.path == "/json" && $0.port == traffic.server.port }
        window.run(.addRule(.mapLocal), on: summary)
        try await until("Add Rule ▸ Map Local… to open its editor") { self.app.rulesWindow?.editor != nil }
        var rules = try present(app.rulesWindow, "no Rules window")
        var editor = try present(rules.editor, "no editor")
        try require(RulesCheckKit.text(editor.pathRow) == "/json", "the rule from the request has no path")
        let saveResponse = try present(editor.kindRows["save-response"], "Map Local has no Save the Response")
        try await until("Save the Response as a File… to show") { gtk_widget_get_visible(saveResponse) != 0 }
        await settle(rules.window)
        // Saved where you choose, in your home folder, it's the file to answer with, with `~`.
        let responses = URL(filePath: NSHomeDirectory()).appending(path: "Responses", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: responses, withIntermediateDirectories: true)
        let before = Set(RulesCheckKit.toplevels())
        emit(raw(saveResponse), "clicked")
        var dialog: Widget?
        try await until("the file dialog", seconds: 10) {
            dialog = RulesCheckKit.toplevels().first { !before.contains($0) && gtk_widget_get_mapped($0) != 0 }
            return dialog != nil
        }
        let chooser = try present(dialog, "no file dialog")
        let suggested = takeString(gtk_file_chooser_get_current_name(cast(chooser))) ?? ""
        try require(suggested == "json.json", "Save the Response suggests “\(suggested)”")
        // GTK's own dialog, as Docker has no portal: once it has read its folder, the file in
        // ~/Responses, then Save. Changing the folder while GTK 4.14 reads the first one makes it
        // say it couldn't show it, in a window of its own, which goes.
        await settle(chooser)
        let target = g_file_new_for_path(responses.appending(path: "json.json").path)
        _ = gtk_file_chooser_set_file(cast(chooser), target, nil)
        g_object_unref(raw(target))
        await settle(chooser)
        try? await Task.sleep(for: .milliseconds(500))
        for left in RulesCheckKit.toplevels() where typeName(raw(left)) == "GtkMessageDialog" {
            gtk_window_destroy(cast(left))
        }
        gtk_dialog_response(cast(chooser), GTK_RESPONSE_ACCEPT.rawValue)
        try await until("the file dialog to close", seconds: 5) {
            !RulesCheckKit.toplevels().contains { $0 == chooser && gtk_widget_get_mapped($0) != 0 }
        }
        let fileRow = try present(editor.kindRows["file"], "Map Local has no File")
        do {
            try await until("the saved response to be the file to answer with", seconds: 10) {
                RulesCheckKit.text(fileRow) == "~/Responses/json.json"
            }
        } catch {
            let shown = RulesCheckKit.toplevels().filter { gtk_widget_get_mapped($0) != 0 }.map {
                "\(typeName(raw($0))) “\(string(gtk_window_get_title(cast($0))) ?? "")”"
            }
            throw Failure("\(error); the file row says “\(RulesCheckKit.text(fileRow))”; windows: \(shown)")
        }
        let savedBody = try String(contentsOf: responses.appending(path: "json.json"), encoding: .utf8)
        try require(savedBody.contains("Tehran"), "the saved response says “\(savedBody.prefix(40))”")
        let type = RulesCheckKit.text(try present(editor.kindRows["type"], "no Content type"))
        let status = adw_spin_row_get_value(cast(editor.kindRows["status"]))
        try require(type == "application/json" && status == 200, "the saved response's type is \(type), \(status)")
        await settle(rules.window)
        emit(raw(editor.cancelButton), "clicked")
        try await until("the editor to close") { rules.editor == nil }

        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window") { self.app.fileWindows.first?.list.total ?? 0 > 0 }
        let file = try present(app.fileWindows.first, "there's no file window")
        // Ctrl+Alt+R, in the file's window, shows the live window's Rules window.
        gtk_window_close(cast(rules.window))
        try await until("the Rules window to close") { self.app.rulesWindow == nil }
        await settle()
        try FakeInput.press("Control_L", "Alt_L", "r", in: file.window)
        try await until("Ctrl+Alt+R in a file's window to show the live window's Rules window") {
            self.app.rulesWindow.map { self.belongs($0.window, to: self.window.window) } ?? false
        }
        await settle()
        let fileSession = try present(file.model.session, "the file has no session")
        let saved = try await newestRequest(fileSession) { $0.kind == .http && $0.status != nil }
        file.run(.addRule(.mapLocal), on: saved)
        try await until("the live Rules window's editor") { self.app.rulesWindow?.editor != nil }
        rules = try present(app.rulesWindow, "no Rules window")
        editor = try present(rules.editor, "no editor")
        try require(editor.draft.exchange == nil, "the draft from a file's request kept its exchange")
        let host = RulesCheckKit.text(editor.hostRow)
        try require(host.hasPrefix(saved.host), "the rule from the file's request is for \(host), not \(saved.host)")
        await settle(rules.window)
        try require(
            gtk_widget_get_visible(editor.kindRows["save-response"]!) == 0,
            "a file's request offers Save the Response as a File…")
        emit(raw(editor.cancelButton), "clicked")
        try await until("the editor to close") { rules.editor == nil }
        app.closeWindow(file)
        try await until("the file's window to close") { self.app.fileWindows.isEmpty }
        await settle()
        note(
            "Add Rule ▸ Map Local…: on a live request, Save the Response as a File… saved json.json, the file to "
                + "answer with, as ~/Responses/json.json, 200, application/json; Ctrl+Alt+R in a file's window showed "
                + "Rules; on Mac 1.0.reqly's request, "
                + "\(host)\(saved.path) in the live Rules window, with nothing to save")
    }

    /// Add Rule ▸ Script… chosen by Enter in a request's menu in the live window, with the Rules
    /// window open behind it: nothing comes forward while Enter is down, though the menu has gone,
    /// and once it's up, the Rules window does, and the new script editor over it, in front.
    /// GNOME 46 takes a token that names a key's release there, but not its press, which went to
    /// the menu.
    private func checkScriptByKeys(_ traffic: Traffic) async throws {
        let session = try await session()
        let summary = try await newestRequest(session) { $0.path == "/json" && $0.port == traffic.server.port }
        let rules = try await openRules(on: .mapLocal)
        let window = window
        let list = window.list
        let editors = Set(app.scriptEditors.map { ObjectIdentifier($0) })
        let newEditor = { self.app.scriptEditors.first { !editors.contains(ObjectIdentifier($0)) && !$0.isGone } }
        // In front of the Rules window, after the file dialog of Add Rule ▸ Map Local….
        try await bringToTheFront(window)
        adw_navigation_split_view_set_show_content(window.inner, 0)
        list.select(id: summary.id)
        try await until("the request to be chosen", seconds: 3) { list.selected == summary.id }
        _ = list.focusSelection()
        try await until("its row to have the focus", seconds: 3) {
            list.rowWidget(of: summary.id).map { row in self.focusWidget.map { window.isInside($0, row) } ?? false }
                ?? false
        }
        try FakeInput.press("Menu", in: window.window)
        try await until("the Menu key to open the request's menu", seconds: 3) { list.menu.isOpen }
        await settle()
        let entry = { (text: String) in
            RulesCheckKit.descendants(of: list.menu.popover).first {
                typeName(raw($0)) == "GtkModelButton" && stringProperty(raw($0), "text") == text
                    && gtk_widget_get_mapped($0) != 0
            }
        }
        let addRule = try present(entry("Add Rule"), "the request's menu has no Add Rule")
        try require(gtk_widget_grab_focus(addRule) != 0, "Add Rule in the request's menu won't take the focus")
        try FakeInput.press("Return", in: window.window)
        var found: Widget?
        try await until("Enter to show Add Rule's entries", seconds: 3) {
            found = entry(RuleKind.script.addRuleTitle)
            return found != nil
        }
        await settle()
        let script = try present(found, "Add Rule has no \(RuleKind.script.addRuleTitle)")
        try require(gtk_widget_grab_focus(script) != 0, "Add Rule ▸ Script… won't take the focus")
        try FakeInput.hold("Return", in: window.window)
        let held = monotonicMicroseconds()
        do {
            try await until("Enter to close the request's menu", seconds: 3) { !list.menu.isOpen }
            // The Rules window, once the session has made the draft, waits for Enter.
            try await until("Add Rule ▸ Script… to bring the Rules window forward", seconds: 3) {
                ActivationToken.isWaitingForMenuKey || newEditor() != nil
            }
            // Less than half a second in all, as Reqly waits no longer for a key to go up, so on a
            // computer too busy to get here in time, there's nothing to tell.
            if ActivationToken.menuKeyWait(since: held, now: monotonicMicroseconds() + 100_000) != nil {
                // The Rules window comes forward twice, as it shows and as it shows the draft, and
                // the editor opens: each waits. A window that came forward at once doesn't.
                let waiting = ActivationToken.waitingForMenuKeyCount
                try require(
                    waiting >= 3, "only \(waiting) of the Rules window's and the editor's 3 steps waited for Enter")
                // Watched for a while, as a window that comes forward is active only once GDK
                // has heard so, and for any other window being active rather than for the live
                // window being: GTK says for a moment, as a menu closes, that its window isn't.
                var forward: [Widget] = []
                let watched = monotonicMicroseconds()
                while monotonicMicroseconds() - watched < 60_000 {
                    try require(newEditor() == nil, "the script editor opened while Enter was still down")
                    for other in RulesCheckKit.toplevels()
                    where other != window.window && gtk_window_is_active(cast(other)) != 0 && !forward.contains(other) {
                        forward.append(other)
                    }
                    try await Task.sleep(for: .milliseconds(10))
                }
                try require(
                    forward.isEmpty,
                    "a window came forward while Enter was still down: "
                        + forward.map { string(gtk_window_get_title(cast($0))) ?? typeName(raw($0)) }
                        .joined(separator: ", "))
            } else {
                note("the request's menu took too long to close to check what waits while Enter is down")
            }
        } catch {
            try? FakeInput.letGo("Return")
            throw error
        }
        try FakeInput.letGo("Return")
        try await until("Enter, let go, to open the script editor", seconds: 5) {
            newEditor() != nil && !ActivationToken.isWaitingForMenuKey
        }
        let editor = try present(newEditor(), "no script editor")
        await settle(editor.window)
        try require(
            gtk_window_is_active(cast(editor.window)) != 0,
            "the new script editor isn't in front"
                + (gtk_window_is_active(cast(rules.window)) != 0 ? ": the Rules window is, over it" : ""))
        editor.close()
        try await until("the script editor to close", seconds: 5) { editor.isGone }
        await settle()
        note("Add Rule ▸ Script… chosen by Enter: nothing came forward until Enter was up, then the editor, in front")
    }

    // MARK: - While editing

    /// Add Rule ▸ on a request while an editor shows: the editor and its page stay, a toast in it
    /// says the new rule waits, and its editor opens, on its kind's page, once the first closes.
    private func checkRuleWhileEditing(_ traffic: Traffic) async throws {
        let session = try await session()
        let summary = try await newestRequest(session) { $0.path == "/json" && $0.port == traffic.server.port }
        let (rules, first) = try await newRuleEditor(.breakpoint)
        window.run(.addRule(.mapLocal), on: summary)
        let waits = "“New Map Local Rule” opens once you save or cancel this one."
        try await until("a toast in the editor to say the new rule waits") {
            RulesCheckKit.toastWords(in: first.dialog).contains(waits)
        }
        try require(
            rules.editor === first && rules.kind == .breakpoint && rules.waitingDraft?.kind == .mapLocal,
            "with an editor open, Add Rule ▸ Map Local… left the page on \(rules.kind)")
        await settle(rules.window)
        try await picturesInBothStyles("rule-editor-waits", of: rules.window, settling: rules.window)
        emit(raw(first.cancelButton), "clicked")
        try await until("the waiting rule's editor to open, on its kind's page") {
            rules.kind == .mapLocal
                && (rules.editor.map { $0 !== first && gtk_widget_get_mapped($0.dialog) != 0 } ?? false)
        }
        let second = try present(rules.editor, "no editor")
        let title = string(adw_dialog_get_title(cast(second.dialog))) ?? ""
        try require(
            title == "New Map Local Rule" && RulesCheckKit.text(second.pathRow) == "/json",
            "the rule that waited opened as “\(title)”, for \(RulesCheckKit.text(second.pathRow))")
        await settle(rules.window)
        emit(raw(second.cancelButton), "clicked")
        try await until("the editor to close") { rules.editor == nil }
        note("Add Rule ▸ Map Local… with a breakpoint's editor open: “\(waits)”, then its editor once that one closed")
    }

    // MARK: - The rules file

    /// A newer Reqly's rules file, and one Reqly can't read, each say so in the window's banner.
    private func checkRulesFile() async throws {
        let session = try await session()
        let rules = try await openRules(on: .breakpoint)
        let folder = try scratchFolder("rules-files")
        let newer = folder.appending(path: "Newer.json")
        try Data(#"{"version":99,"ruleSet":{"rules":[],"kindsOn":[]}}"#.utf8).write(to: newer)
        model.rules = await session.openRules(newer)
        let newerWords =
            "A newer version of Reqly saved the rules, so this one can't use them. Changes you make here aren't saved."
        try await until("the banner to say the file is a newer Reqly's") { rules.problemBanner.title == newerWords }
        await settle(rules.window)
        try await picturesInBothStyles("rules-newer-file", of: rules.window, settling: rules.window)
        let unreadable = folder.appending(path: "Rules.json")
        try Data("not the rules".utf8).write(to: unreadable)
        model.rules = await session.openRules(unreadable)
        try await until("the banner to say the file couldn't be read") {
            rules.problemBanner.title?.hasPrefix("Reqly couldn't read its saved rules") == true
        }
        try require(
            FileManager.default.fileExists(atPath: folder.appending(path: "Rules (unreadable).json").path),
            "the unreadable file wasn't moved aside")
        let said = rules.problemBanner.title ?? ""
        model.rules = await session.openRules(model.folders.rulesFile)
        try await until("the banner to go") { !rules.problemBanner.isShowing }
        note("the rules file: a newer one, “\(newerWords)”; an unreadable one, “\(said)”")
    }

    // MARK: - Narrow

    /// At 360 px the kinds and the page fold into one, and an editor is a sheet from the bottom.
    private func checkNarrowRules() async throws {
        let rules = try await openRules(on: .block)
        gtk_window_set_default_size(cast(rules.window), 360, 640)
        try await until("the Rules window to fold") { adw_navigation_split_view_get_collapsed(rules.split) != 0 }
        await settle(rules.window)
        let width = gtk_widget_get_width(rules.window)
        try require(width <= 400, "the Rules window is \(width) wide")
        try await picturesInBothStyles("rules-360", of: rules.window, settling: rules.window)
        let page = try present(rules.pages[.block], "no Block page")
        try await until("Block's rules") { !page.slots.isEmpty }
        rules.editRule(page.slots[0].rule.id)
        try await until("the editor to open") { rules.editor.map { gtk_widget_get_mapped($0.dialog) != 0 } ?? false }
        await settle(rules.window)
        try await picturesInBothStyles("rule-editor-360", of: rules.window, settling: rules.window)
        let editor = try present(rules.editor, "no editor")
        emit(raw(editor.cancelButton), "clicked")
        try await until("the editor to close") { rules.editor == nil }
        let banner = try await checkNarrowBanner(rules)
        adw_navigation_split_view_set_show_content(rules.split, 0)
        await settle(rules.window)
        try await picturesInBothStyles("rules-360-kinds", of: rules.window, settling: rules.window)
        gtk_window_set_default_size(cast(rules.window), 860, 640)
        try await until("the Rules window to unfold") { adw_navigation_split_view_get_collapsed(rules.split) == 0 }
        await settle(rules.window)
        note(
            "at 360 px: the kinds and the page folded into one, \(width) px; an editor showed from the bottom; "
                + "the rules file's banner \(banner)")
    }

    /// The rules file's problem at 360 px, with the text at 1 and at 1.25: its banner whole, once
    /// it has slid in, over the page, its words wrapped and none cut off. The text size changes
    /// while the window is wide, as GTK 4.14 complains of the labels of the kinds, out of sight in a
    /// folded window, as it measures them again.
    private func checkNarrowBanner(_ rules: RulesWindow) async throws -> String {
        let session = try await session()
        let newer = try scratchFolder("rules-files-narrow").appending(path: "Newer.json")
        try Data(#"{"version":99,"ruleSet":{"rules":[],"kindsOn":[]}}"#.utf8).write(to: newer)
        model.rules = await session.openRules(newer)
        let settings = gtk_settings_get_default()
        defer { gtk_settings_reset_property(settings, "gtk-xft-dpi") }
        let revealer = try present(
            RulesCheckKit.descendants(of: rules.problemBanner.widget).first { typeName(raw($0)) == "GtkRevealer" },
            "the banner has no revealer")
        let words = try present(RulesWindow.wordsLabel(of: rules.problemBanner.widget), "the banner has no words")
        var said: [String] = []
        for scale in [1.0, 1.25] {
            if scale != 1 {
                try await textSize(scale, in: rules)
            }
            var bannerBounds = graphene_rect_t()
            var pageBounds = graphene_rect_t()
            var needed: Int32 = 0
            let page = try present(rules.pages[rules.kind]?.widget, "no page")
            func measure() {
                _ = gtk_widget_compute_bounds(rules.problemBanner.widget, rules.window, &bannerBounds)
                _ = gtk_widget_compute_bounds(page, rules.window, &pageBounds)
                var natural: Int32 = 0
                if let content = gtk_revealer_get_child(cast(revealer)) {
                    gtk_widget_measure(
                        content, GTK_ORIENTATION_VERTICAL, Int32(bannerBounds.size.width), &needed, &natural, nil, nil)
                }
            }
            do {
                try await until("the banner to show whole, over the page, with the text at \(scale)", seconds: 5) {
                    measure()
                    return gtk_revealer_get_child_revealed(cast(revealer)) != 0 && needed > 0
                        && Int32(bannerBounds.size.height.rounded()) >= needed
                        && pageBounds.origin.y >= bannerBounds.origin.y + bannerBounds.size.height - 0.5
                        && pango_layout_is_ellipsized(gtk_label_get_layout(cast(words))) == 0
                }
            } catch {
                let cut = pango_layout_is_ellipsized(gtk_label_get_layout(cast(words))) != 0
                throw Failure(
                    "\(error): the banner has \(bannerBounds.size.height) px of the \(needed) it needs, and the page "
                        + "starts at \(pageBounds.origin.y), the banner at \(bannerBounds.origin.y); its words "
                        + (cut ? "are cut off" : "show whole"))
            }
            await settle(rules.window)
            let tag = scale == 1 ? "100" : "125"
            try await picturesInBothStyles("rules-banner-360-\(tag)", of: rules.window, settling: rules.window)
            said.append("\(Int(bannerBounds.size.height)) of \(needed) px at \(scale)")
        }
        try await textSize(1, in: rules)
        model.rules = await session.openRules(model.folders.rulesFile)
        try await until("the banner to go") { !rules.problemBanner.isShowing }
        return said.joined(separator: ", ")
    }

    /// The text at `scale`, changed while the Rules window is wide, then the window at 360 px again,
    /// on the page it showed.
    private func textSize(_ scale: Double, in rules: RulesWindow) async throws {
        let settings = gtk_settings_get_default()
        let dpi = Int32(96 * 1024 * scale)
        let kind = rules.kind
        gtk_window_set_default_size(cast(rules.window), 860, 640)
        try await until("the Rules window to unfold") { adw_navigation_split_view_get_collapsed(rules.split) == 0 }
        await settle(rules.window)
        if scale == 1 {
            gtk_settings_reset_property(settings, "gtk-xft-dpi")
        } else {
            set(raw(settings), "gtk-xft-dpi", .int(dpi))
        }
        await settle(rules.window)
        gtk_window_set_default_size(cast(rules.window), 360, 640)
        try await until("the Rules window to fold") { adw_navigation_split_view_get_collapsed(rules.split) != 0 }
        rules.choose(kind, showingPage: true)
        await settle(rules.window)
    }
}
