import CGtk
import CGtkSource
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

extension SelfCheck {
    /// The script editor, the Rules window's: an example, the check with its line, Try It,
    /// typing and undo, find, Escape, its keys and sizes; then scripts through Reqly, one that
    /// changes a request and a response, and one that fails.
    static let scriptsParts: [Part] = [
        Part(name: "scripts", seconds: 420) { try await $0.checkScripts() }
    ]

    /// The script that changes a request and a response through Reqly: the test server answers
    /// /me only with an Authorization header, and the script marks its JSON.
    static let throughReqly = """
        // The self-check's script.
        function onRequest(request) {
          request.headers.set("Authorization", "Bearer self-check");
        }

        function onResponse(response, request) {
          if (response.json) {
            response.json.plan = "pro";
            console.log("plan changed for " + response.json.name);
          }
          response.headers.set("X-Script", "ran");
        }

        """

    /// The script editor's window and every part of it, then saved scripts through Reqly. GTK
    /// warns of nothing meanwhile.
    func checkScripts() async throws {
        try await startWithNoRules()
        let traffic = try await startTraffic()
        defer { traffic.server.stop() }
        do {
            _ = try await traffic.client.send(traffic.server.url(.me))
            _ = try await traffic.client.send(traffic.server.url(.json))
            let steps: [(String, () async throws -> Void)] = [
                ("the editor's window", { try await self.checkScriptWindow() }),
                ("the examples", { try await self.checkScriptExamples() }),
                ("typing and undo", { try await self.checkScriptTyping() }),
                ("the check and its line", { try await self.checkScriptProblem() }),
                ("Try It", { try await self.checkTryIt(traffic) }),
                ("a long log", { try await self.checkLongLog(traffic) }),
                ("find", { try await self.checkScriptFind() }),
                ("a script through Reqly", { try await self.checkScriptThroughReqly(traffic) }),
                ("one editor per script", { try await self.checkOneEditorPerScript() }),
                ("Save and the Rules window's changes", { try await self.checkSaveKeepsRulesChanges() }),
                ("Save, then closed at once", { try await self.checkSaveThenClose(traffic) }),
                ("a script that fails", { try await self.checkFailingScript(traffic) }),
                ("a long log in Overview", { try await self.checkLongLogInOverview(traffic) }),
                ("the editor's keys", { try await self.checkScriptKeys() }),
                ("the editor's sizes", { try await self.checkScriptSizes() }),
                ("the focus as the editor narrows", { try await self.checkScriptFocusAsItNarrows() }),
                ("a script from a request", { try await self.checkScriptFromARequest(traffic) }),
                ("new traffic and a cleared session", { try await self.checkScriptFollowsTraffic(traffic) }),
                ("a request that's gone", { try await self.checkTrialOfAGoneRequest(traffic) }),
            ]
            for (name, step) in steps {
                try await withoutGTKWarnings(name, step)
            }
        } catch {
            closeScriptEditors()
            await tidyRules()
            try? await stopTraffic()
            throw error
        }
        closeScriptEditors()
        await tidyRules()
        try await stopTraffic()
    }

    private func closeScriptEditors() {
        for editor in app.scriptEditors {
            gtk_window_destroy(cast(editor.window))
        }
    }

    /// A new script's editor, from Add Rule on Scripts' page, and the Rules window.
    private func newScriptEditor() async throws -> (RulesWindow, ScriptEditor) {
        let rules = try await openRules(on: .script)
        let before = Set(app.scriptEditors.map { ObjectIdentifier($0) })
        emit(raw(rules.addButton), "clicked")
        var found: ScriptEditor?
        try await until("the script editor to open") {
            found = self.app.scriptEditors.first { !before.contains(ObjectIdentifier($0)) }
            return found.map { gtk_widget_get_mapped($0.window) != 0 } ?? false
        }
        let editor = try present(found, "no script editor")
        await settle(editor.window)
        return (rules, editor)
    }

    /// The words of the line under the code.
    private func checkWords(_ editor: ScriptEditor) -> String {
        string(gtk_label_get_text(cast(editor.checkLabel))) ?? ""
    }

    /// Puts `code` in the editor as one step, as a paste does.
    private func put(_ code: String, in editor: ScriptEditor) {
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_begin_user_action(editor.buffer)
        gtk_text_buffer_get_bounds(editor.buffer, &start, &end)
        gtk_text_buffer_delete(editor.buffer, &start, &end)
        gtk_text_buffer_insert(editor.buffer, &start, code, -1)
        gtk_text_buffer_end_user_action(editor.buffer)
    }

    private func waitForNoProblems(_ editor: ScriptEditor, _ what: String) async throws {
        try await until("“No problems” for \(what)", seconds: 10) {
            self.checkWords(editor) == ScriptWords.noProblems
        }
    }

    // MARK: - The window

    /// Add Rule on Scripts' page: "New Script", a window of its own that belongs to the Rules
    /// window, not modal, at its size; the starter code, checked; the match's placeholders; the
    /// examples' titles; the Script Reference, its icon in the theme; the names screen readers hear.
    private func checkScriptWindow() async throws {
        let (rules, editor) = try await newScriptEditor()
        let title = string(gtk_window_get_title(cast(editor.window))) ?? ""
        try require(title == "New Script", "the editor's title is “\(title)”")
        try require(belongs(editor.window, to: rules.window), "the editor doesn't belong to the Rules window")
        try require(gtk_window_get_modal(cast(editor.window)) == 0, "the editor is modal")
        try require(typeName(raw(editor.window)) == "AdwWindow", "the editor is a \(typeName(raw(editor.window)))")
        let wanted = ScriptWords.openingSize(within: MainWindow.workArea())
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(editor.window), &width, &height)
        try require(
            Int(width) == wanted.width && Int(height) == wanted.height,
            "the editor opened at \(width) × \(height), not \(wanted.width) × \(wanted.height)")
        try require(editor.code == ScriptExamples.starter, "a new script doesn't start with the starter code")
        try await waitForNoProblems(editor, "the starter")
        let placeholders = [editor.hostEntry, editor.pathEntry].map {
            string(gtk_entry_get_placeholder_text(cast($0))) ?? ""
        }
        try require(placeholders == ["Any host", "Any path"], "Host and Path say \(placeholders)")
        let name = string(gtk_entry_get_placeholder_text(cast(editor.nameEntry))) ?? ""
        try require(name == editor.draft.defaultName, "Name's placeholder is “\(name)”")
        let menu = try present(gtk_menu_button_get_menu_model(cast(editor.examplesButton)), "no Examples menu")
        let titles = (0..<g_menu_model_get_n_items(menu)).compactMap { index -> String? in
            guard let value = g_menu_model_get_item_attribute_value(menu, index, "label", nil) else { return nil }
            defer { g_variant_unref(value) }
            return string(g_variant_get_string(value, nil))
        }
        let expected = [
            "Add a Header to Requests", "Change a JSON Response", "Answer Without the Server",
            "Send Requests to Another Server", "Remember a Token From a Sign-In", "Log What Passes",
        ]
        try require(titles == expected, "the Examples menu has \(titles)")
        // The Script Reference, with every entry.
        let theme = gtk_icon_theme_get_for_display(gdk_display_get_default())
        for icon in [ScriptEditor.referenceIcon, ScriptEditor.examplesIcon] {
            try require(gtk_icon_theme_has_icon(theme, icon) != 0, "the icon theme has no \(icon)")
        }
        let popover: Widget = cast(
            try present(gtk_menu_button_get_popover(cast(editor.referenceButton)), "no Script Reference"))
        gtk_menu_button_popup(cast(editor.referenceButton))
        try await until("the Script Reference to show") { gtk_widget_get_mapped(popover) != 0 }
        await settle(editor.window)
        let words = RulesCheckKit.words(in: popover)
        for entry in ScriptWords.reference {
            try require(words.contains(entry.name) && words.contains(entry.text), "the reference lacks \(entry.name)")
        }
        try require(words.contains(ScriptWords.referenceNote), "the reference lacks its note")
        try await picturesInBothStyles("script-reference", of: popover, settling: editor.window)
        gtk_menu_button_popdown(cast(editor.referenceButton))
        try await until("the Script Reference to go") { gtk_widget_get_mapped(popover) == 0 }
        // What screen readers hear.
        let tree = try await AccessibilityTree.read(depth: 70, children: 200)
        let named = Set(tree.nodes.map(\.name))
        for wanted in ["Script", "Name", "Host", "Path", "Method", "Try it on", "Script Reference", "Save", "Cancel"] {
            try require(named.contains(wanted), "screen readers have nothing called “\(wanted)”")
        }
        try await picturesInBothStyles("script-editor", of: editor.window, settling: editor.window)
        note(
            "the editor: “\(title)”, an AdwWindow of the Rules window's, not modal, \(width) × \(height); "
                + "the starter, “No problems”; \(titles.count) examples; the reference; names for screen readers")
        editor.close()
        try await until("the editor to close") { editor.isGone }
    }

    /// Each example: its code, its title as the name while Name is blank, and no problems; one
    /// step undo takes back.
    private func checkScriptExamples() async throws {
        let (_, editor) = try await newScriptEditor()
        defer { editor.close() }
        for example in ScriptExamples.all {
            gtk_widget_activate_action_variant(editor.window, "editor.example", g_variant_new_string(example.id))
            try require(editor.code == example.code, "the \(example.id) example's code isn't in the editor")
            try await waitForNoProblems(editor, example.title)
        }
        let name = RulesCheckKit.text(editor.nameEntry)
        try require(name == "Add a Header to Requests", "the examples named the script “\(name)”")
        // Undo takes back one example at a time, to the starter.
        gtk_widget_grab_focus(editor.view)
        await settle(editor.window)
        for _ in ScriptExamples.all {
            try FakeInput.press("Control_L", "z", in: editor.window)
            await settle(editor.window)
        }
        try require(editor.code == ScriptExamples.starter, "undo didn't take every example back to the starter")
        note("examples: each in, checked “No problems”, the first named it; undo took each back, one step each")
    }

    // MARK: - Typing

    /// Typing a quote turns the rest of its line into a string; undo takes it back, and the
    /// colors with it.
    private func checkScriptTyping() async throws {
        let (_, editor) = try await newScriptEditor()
        defer { editor.close() }
        put(Self.throughReqly, in: editor)
        await settle(editor.window)
        let text = Self.throughReqly
        let function = try present(text.range(of: "function onRequest"), "no function").lowerBound
        let functionAt = text.distance(from: text.startIndex, to: function)
        let quoted = try present(text.range(of: "\"Authorization\""), "no string").lowerBound
        let quotedAt = text.distance(from: text.startIndex, to: quoted) + 1
        try require(editor.color(at: functionAt) == "literal", "function is \(editor.color(at: functionAt))")
        try require(editor.color(at: quotedAt) == "string", "a string is \(editor.color(at: quotedAt))")
        let before = editor.code
        // The caret at the start of the function's line, then a quote, typed.
        var place = GtkTextIter()
        gtk_text_buffer_get_iter_at_offset(editor.buffer, &place, Int32(functionAt))
        gtk_text_buffer_place_cursor(editor.buffer, &place)
        gtk_widget_grab_focus(editor.view)
        await settle(editor.window)
        try FakeInput.press("Shift_L", "apostrophe", in: editor.window)
        try await until("the quote to be typed") { editor.code.count == before.count + 1 }
        await settle(editor.window)
        let typed = editor.code
        try require(
            typed == String(text[..<function]) + "\"" + String(text[function...]),
            "the quote went in elsewhere")
        let colored = editor.color(at: functionAt + 1)
        try require(colored == "string", "after the quote, function is \(colored)")
        try FakeInput.press("Control_L", "z", in: editor.window)
        try await until("undo to take the quote back") { editor.code == before }
        await settle(editor.window)
        try require(
            editor.color(at: functionAt) == "literal", "after undo, function is \(editor.color(at: functionAt))")
        try require(editor.color(at: quotedAt) == "string", "after undo, a string is \(editor.color(at: quotedAt))")
        try FakeInput.press("Shift_L", "Control_L", "z", in: editor.window)
        try await until("redo to put it back") { editor.code == typed }
        try FakeInput.press("Control_L", "z", in: editor.window)
        try await until("undo again") { editor.code == before }
        // Tab puts two spaces.
        gtk_text_buffer_get_end_iter(editor.buffer, &place)
        gtk_text_buffer_place_cursor(editor.buffer, &place)
        try FakeInput.press("Tab", in: editor.window)
        try await until("Tab to put two spaces") { editor.code == before + "  " }
        note("typing: a quote made function a string; undo took it back, colors and all; redo; Tab, two spaces")
    }

    // MARK: - The check

    /// A syntax error on line 3: "Checking…" at once, the problem with its line once typing has
    /// stopped 350 ms, Show the Line and the margin's mark, Save and Try It off; fixed, "No
    /// problems". A script with neither function: the draft's problem.
    private func checkScriptProblem() async throws {
        let (_, editor) = try await newScriptEditor()
        defer { editor.close() }
        try await waitForNoProblems(editor, "the starter")
        let broken = "function onRequest(request) {\n  request.headers.set(\"A\", \"b\");\n  let = ;\n}\n"
        let start = monotonicMicroseconds()
        put(broken, in: editor)
        try require(checkWords(editor) == ScriptWords.checking, "at once, the check says “\(checkWords(editor))”")
        try await until("the problem", seconds: 10) { editor.syntaxProblem != nil }
        let waited = Double(monotonicMicroseconds() - start) / 1000
        try require(waited >= 340, "the check came after \(Int(waited)) ms, before typing had stopped 350 ms")
        let problem = try present(editor.syntaxProblem, "no problem")
        try require(
            problem.line == 3, "the problem “\(problem.message)” is on line \(problem.line.map(String.init) ?? "none")")
        try require(checkWords(editor) == problem.message, "the check says “\(checkWords(editor))”")
        try require(gtk_widget_get_visible(editor.showLineButton) != 0, "no Show the Line")
        try require(editor.markedLine == 3, "the margin marks line \(editor.markedLine.map(String.init) ?? "none")")
        try require(gtk_widget_get_sensitive(editor.saveButton) == 0, "Save is on with a syntax error")
        let saveSays = string(gtk_widget_get_tooltip_text(editor.saveButton)) ?? ""
        try require(saveSays == problem.message, "Save's description is “\(saveSays)”")
        try require(gtk_widget_get_sensitive(editor.tryButton) == 0, "Try It is on with a syntax error")
        // Enter in a field and Ctrl+Return each say it, as screen readers hear nothing of Save
        // being off.
        gtk_widget_grab_focus(editor.hostEntry)
        await settle(editor.window)
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 70, children: 200)
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 5) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            try? FakeInput.press("Return", in: editor.window)
            try? await Task.sleep(for: .milliseconds(700))
            try? FakeInput.press("Control_L", "Return", in: editor.window)
            try? await Task.sleep(for: .milliseconds(1000))
        }
        let said = heard.filter { $0.detail == problem.message }.count
        try require(said == 2, "with Save off, Enter and Ctrl+Return said the problem \(said) times, not twice")
        try require(!editor.isGone && editor.syntaxProblem != nil, "the editor went, or its problem did")
        note("a syntax error: Enter in a field and Ctrl+Return each say it")
        emit(raw(editor.showLineButton), "clicked")
        await settle(editor.window)
        try require(editor.caretLine == 3, "Show the Line put the caret on line \(editor.caretLine)")
        try require(gtk_widget_has_focus(editor.view) != 0, "Show the Line left the focus out of the code")
        try await picturesInBothStyles("script-problem", of: editor.window, settling: editor.window)
        put("// Nothing to run.\n", in: editor)
        try await until("the draft's problem", seconds: 10) {
            self.checkWords(editor) == "Write an onRequest or onResponse function."
        }
        try require(editor.markedLine == nil, "the margin still marks a line")
        try require(gtk_widget_get_sensitive(editor.saveButton) == 0, "Save is on with no function")
        put(Self.throughReqly, in: editor)
        try await waitForNoProblems(editor, "the fixed script")
        note(
            "the check: “Checking…” at once, “\(problem.message)” after \(Int(waited)) ms, line 3 marked, "
                + "Show the Line; no function: the draft's problem; fixed: “No problems”")
    }

    // MARK: - Try It

    /// The match counted, the requests to try it on, newest first; Try It shows each part's
    /// result and its log, and editing the code clears them.
    private func checkTryIt(_ traffic: Traffic) async throws {
        let (_, editor) = try await newScriptEditor()
        defer { editor.close() }
        let before = RulesCheckKit.words(in: editor.resultsBox)
        try require(before == [ScriptWords.beforeTrying], "before trying, the results say \(before)")
        RulesCheckKit.type("127.0.0.1:\(traffic.server.port)", in: editor.hostEntry)
        RulesCheckKit.type("/me", in: editor.pathEntry)
        try await until("the match count to follow the match", seconds: 10) {
            string(gtk_label_get_text(cast(editor.countLabel))) == "Matches 1 request captured so far"
        }
        try require(editor.matching.first?.path == "/me", "Try It On offers \(editor.matching.map(\.path))")
        put(Self.throughReqly, in: editor)
        try await waitForNoProblems(editor, "the script")
        try await until("Try It to be on") { gtk_widget_get_sensitive(editor.tryButton) != 0 }
        // From the keyboard: Try It keeps the focus once it's done.
        gtk_widget_grab_focus(editor.tryButton)
        emit(raw(editor.tryButton), "clicked")
        try await until("Try It's results", seconds: 10) { editor.trials != nil }
        await settle(editor.window)
        let focus = gtk_root_get_focus(cast(editor.window))
        try require(
            focus == editor.tryButton,
            "after Try It, the focus is on \(focus.map { typeName(raw($0)) } ?? "nothing"), not Try It")
        let trials = try present(editor.trials, "no results")
        let words = RulesCheckKit.words(in: editor.resultsBox)
        try require(
            trials.map(\.part) == [.request, .response] && words.contains("onRequest") && words.contains("onResponse"),
            "Try It found \(words)")
        try require(!trials.contains { $0.failed }, "a trial failed: \(trials.map(\.detail))")
        try require(
            words.contains { $0.contains("plan changed for") }, "the results don't show the log: \(words)")
        try await picturesInBothStyles("script-try-it", of: editor.window, settling: editor.window)
        var end = GtkTextIter()
        gtk_text_buffer_get_end_iter(editor.buffer, &end)
        gtk_text_buffer_insert(editor.buffer, &end, "\n", -1)
        try require(editor.trials == nil, "editing the code left the results")
        try require(
            RulesCheckKit.words(in: editor.resultsBox) == [ScriptWords.beforeTrying],
            "editing the code didn't clear the results")
        note("Try It on “\(RuleDraft.describe(editor.matching[0]))”: \(trials.map(\.detail).joined(separator: " / "))")
    }

    /// A script that logs a line of 200,000 characters: Try It comes back at once, its card a few
    /// lines high, the line cut short with "…".
    private func checkLongLog(_ traffic: Traffic) async throws {
        let (_, editor) = try await newScriptEditor()
        defer { editor.close() }
        RulesCheckKit.type("127.0.0.1:\(traffic.server.port)", in: editor.hostEntry)
        RulesCheckKit.type("/me", in: editor.pathEntry)
        try await until("Try It On to offer /me", seconds: 10) { editor.matching.first?.path == "/me" }
        put("function onRequest(request) {\n  console.log(\"x\".repeat(200000));\n}\n", in: editor)
        try await waitForNoProblems(editor, "the long log")
        try await until("Try It to be on") { gtk_widget_get_sensitive(editor.tryButton) != 0 }
        // The window's frames from Try It on: the results' frame comes soon, and none takes long.
        let frames = FrameTimes()
        let clock = try present(gtk_widget_get_frame_clock(editor.window), "the editor has no frame clock")
        let handler = connect(clock, "after-paint") { frames.all.append(monotonicMicroseconds()) }
        defer { g_signal_handler_disconnect(raw(clock), handler) }
        let start = monotonicMicroseconds()
        emit(raw(editor.tryButton), "clicked")
        try await until("Try It's results", seconds: 10) { editor.trials != nil }
        let answered = monotonicMicroseconds()
        try await until("a frame with the results", seconds: 10) { frames.all.contains { $0 > answered } }
        await settle(editor.window)
        let shownAfter = ((frames.all.first { $0 > answered } ?? answered) - start) / 1000
        let longest = zip(frames.all.dropFirst(), frames.all).map { ($0 - $1) / 1000 }.max() ?? 0
        let logged = editor.trials?.first?.logs.first?.count ?? 0
        try require(logged == 200_000, "the script logged \(logged) characters")
        let shown = RulesCheckKit.words(in: editor.resultsBox).first { $0.hasPrefix("xxx") } ?? ""
        try require(
            shown.count == ScriptWords.lineCharacters + 1 && shown.hasSuffix("…"),
            "the results show \(shown.count) characters of the line")
        let height = gtk_widget_get_height(editor.resultsBox)
        try require(height > 0 && height < 300, "the results are \(height) px high")
        try require(shownAfter < 3000, "Try It's results came in a frame \(shownAfter) ms after it was clicked")
        note(
            "a 200,000-character log line: shown as \(shown.count) characters, \(shownAfter) ms after Try It, "
                + "\(height) px high; the longest time between frames \(longest) ms")
    }

    /// Add Rule ▸ Script… on a live request: the Rules window's editor, its match from the
    /// request, Try It On on that request.
    private func checkScriptFromARequest(_ traffic: Traffic) async throws {
        let session = try await session()
        let summary = try await newestRequest(session) { $0.path == "/json" && $0.port == traffic.server.port }
        let before = Set(app.scriptEditors.map { ObjectIdentifier($0) })
        window.run(.addRule(.script), on: summary)
        var found: ScriptEditor?
        try await until("Add Rule ▸ Script… to open the script editor") {
            found = self.app.scriptEditors.first { !before.contains(ObjectIdentifier($0)) }
            return found.map { gtk_widget_get_mapped($0.window) != 0 } ?? false
        }
        let editor = try present(found, "no script editor")
        defer { editor.close() }
        let rules = try present(app.rulesWindow, "no Rules window")
        try require(belongs(editor.window, to: rules.window), "the editor doesn't belong to the Rules window")
        try require(
            RulesCheckKit.text(editor.hostEntry) == "127.0.0.1:\(traffic.server.port)"
                && RulesCheckKit.text(editor.pathEntry) == "/json",
            "the script's match isn't the request's")
        try await until("Try It On to offer the request", seconds: 10) { editor.trialRequest == summary.id }
        try require(rules.kind == .script, "the Rules window shows \(rules.kind)")
        note("Add Rule ▸ Script…: the Rules window's, on Scripts, its match the request's, Try It On on it")
    }

    /// While the editor is open, new requests join the match count and Try It On, newest first,
    /// the request chosen staying chosen; clearing the session empties them.
    private func checkScriptFollowsTraffic(_ traffic: Traffic) async throws {
        let (_, editor) = try await newScriptEditor()
        defer { editor.close() }
        let port = traffic.server.port
        RulesCheckKit.type("127.0.0.1:\(port)", in: editor.hostEntry)
        RulesCheckKit.type("/text", in: editor.pathEntry)
        let session = try await session()
        let before = await session.checkRuleDraft(editor.draft).matching?.count ?? 0
        let count = { string(gtk_label_get_text(cast(editor.countLabel))) ?? "" }
        try await until("the match count for /text", seconds: 10) {
            editor.matching.count == before && editor.matching.allSatisfy { $0.path == "/text" }
                && count() == ScriptWords.matchCount(before)
        }
        let chosen = editor.trialRequest
        for _ in 0..<3 {
            _ = try await traffic.client.send(traffic.server.url(.text))
        }
        try await until("the match count to follow the new requests", seconds: 10) {
            editor.matching.count == before + 3 && count() == ScriptWords.matchCount(before + 3)
        }
        let newest = try await newestRequest(session) { $0.path == "/text" && $0.port == port }
        try require(editor.matching.first?.id == newest.id, "Try It On doesn't offer the newest request first")
        try require(
            chosen == nil || editor.trialRequest == chosen, "the request chosen to try it on changed as requests came")
        let list: OpaquePointer = cast(gtk_drop_down_get_model(cast(editor.tryChoice)))
        let offered = g_list_model_get_n_items(cast(list))
        try require(Int(offered) == before + 3, "Try It On offers \(offered) requests")
        await session.clear()
        try await until("clearing the session to empty Try It On and the match count", seconds: 10) {
            editor.matching.isEmpty && count() == ScriptWords.matchCount(0)
                && gtk_widget_get_sensitive(editor.tryChoice) == 0 && gtk_widget_get_sensitive(editor.tryButton) == 0
        }
        note("following traffic: \(before) → \(before + 3) /text requests, newest first; cleared: “\(count())”")
    }

    /// The request a script was to be tried on goes as Try It starts, the session cleared before
    /// the editor hears of it: "The request isn't there anymore."
    private func checkTrialOfAGoneRequest(_ traffic: Traffic) async throws {
        _ = try await traffic.client.send(traffic.server.url(.json))
        let (_, editor) = try await newScriptEditor()
        defer { editor.close() }
        try await until("a request to try it on", seconds: 10) { !editor.matching.isEmpty }
        try await until("Try It to be on") { gtk_widget_get_sensitive(editor.tryButton) != 0 }
        let session = try await session()
        await session.clear()
        try require(editor.trialRequest != nil, "the editor heard of the clear before Try It could start")
        emit(raw(editor.tryButton), "clicked")
        try await until("Try It's answer", seconds: 10) { editor.trials != nil }
        let words = RulesCheckKit.words(in: editor.resultsBox)
        try require(words == [ScriptWords.requestGone], "a gone request's results say \(words)")
        note("a gone request: “\(words[0])”")
    }

    // MARK: - Find

    /// Ctrl+F opens the find bar, and screen readers hear its field take the focus from the first
    /// time; typing finds; Ctrl+G and Shift+Ctrl+G go on and back, round; Escape closes only the
    /// find bar, then does nothing.
    private func checkScriptFind() async throws {
        let (_, editor) = try await newScriptEditor()
        defer { editor.close() }
        put(Self.throughReqly, in: editor)
        var start = GtkTextIter()
        gtk_text_buffer_get_start_iter(editor.buffer, &start)
        gtk_text_buffer_place_cursor(editor.buffer, &start)
        gtk_widget_grab_focus(editor.view)
        await settle(editor.window)
        // GTK tells screen readers nothing of a widget it hasn't realized, and the bar gives its
        // field the focus before the field first shows.
        let text = gtk_editable_get_delegate(cast(editor.searchEntry)).map { cast($0) as Widget } ?? editor.searchEntry
        try require(
            gtk_search_bar_get_search_mode(cast(editor.searchBar)) == 0 && gtk_widget_get_realized(text) != 0,
            "the find bar's field isn't realized before it first shows")
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 70, children: 200)
        let focused = try await AccessibilityTree.events(Self.findFieldEvents, seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            try? FakeInput.press("Control_L", "f", in: editor.window)
            try? await Task.sleep(for: .milliseconds(1000))
        }
        try await until("Ctrl+F to open the find bar") {
            gtk_search_bar_get_search_mode(cast(editor.searchBar)) != 0 && gtk_widget_has_focus(editor.searchEntry) != 0
                || gtk_root_get_focus(cast(editor.window)).map { gtk_widget_is_ancestor($0, editor.searchEntry) != 0 }
                    ?? false
        }
        try require(
            Self.heardFindField("Find in Script", in: focused),
            "the first Ctrl+F told screen readers \(Self.described(focused))")
        RulesCheckKit.type("headers", in: editor.searchEntry)
        let found = { string(gtk_label_get_text(cast(editor.foundLabel))) ?? "" }
        try await until("the first match", seconds: 5) { editor.selectedText == "headers" && found() == "1 of 2" }
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 70, children: 200)
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            try? FakeInput.press("Control_L", "g", in: editor.window)
            try? await Task.sleep(for: .milliseconds(1000))
        }
        try await until("Ctrl+G to the second") { found() == "2 of 2" }
        let said = heard.compactMap(\.detail)
        try require(said.filter { $0 == "2 of 2" }.count == 1, "Ctrl+G said \(said), not “2 of 2” once")
        try FakeInput.press("Control_L", "g", in: editor.window)
        try await until("Ctrl+G round to the first") { found() == "1 of 2" }
        try FakeInput.press("Shift_L", "Control_L", "g", in: editor.window)
        try await until("Shift+Ctrl+G back to the second") { found() == "2 of 2" }
        try await picturesInBothStyles("script-find", of: editor.window, settling: editor.window)
        let notFound = try await AccessibilityTree.events(["object:announcement"], seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            RulesCheckKit.type("nowhere-to-be-found", in: editor.searchEntry)
            try? await Task.sleep(for: .milliseconds(1500))
        }
        try await until("“Not found”", seconds: 5) { found() == "Not found" }
        try require(
            notFound.contains { $0.detail == "Not found" },
            "typing what's nowhere didn't say “Not found”: \(notFound.compactMap(\.detail))")
        note("Find: Ctrl+G says “2 of 2”, and typing what's nowhere says “Not found”")
        try FakeInput.press("Escape", in: editor.window)
        try await until("Escape to close the find bar") { gtk_search_bar_get_search_mode(cast(editor.searchBar)) == 0 }
        await settle(editor.window)
        try require(!editor.isGone, "Escape closed the editor")
        try require(gtk_widget_has_focus(editor.view) != 0, "the focus didn't go back to the code")
        try FakeInput.press("Escape", in: editor.window)
        await settle(editor.window)
        try require(!editor.isGone && gtk_widget_get_mapped(editor.window) != 0, "a second Escape closed the editor")
        // The bar's close button, named for screen readers, closes it too.
        editor.openFind()
        try await until("the find bar to open again") { gtk_search_bar_get_search_mode(cast(editor.searchBar)) != 0 }
        await settle(editor.window)
        let close = try present(
            RulesCheckKit.button(ScriptWords.closeFind, in: editor.searchBar), "the find bar's close button has no name"
        )
        let tree = try await AccessibilityTree.read(depth: 70, children: 200)
        try require(
            tree.nodes.contains { $0.name == ScriptWords.closeFind }, "screen readers have nothing called “Close Find”")
        emit(raw(close), "clicked")
        try await until("Close Find to close the find bar") {
            gtk_search_bar_get_search_mode(cast(editor.searchBar)) == 0
        }
        await settle(editor.window)
        try require(gtk_widget_has_focus(editor.view) != 0, "Close Find didn't put the focus back in the code")
        note(
            "find: Ctrl+F, “1 of 2”, Ctrl+G, round, Shift+Ctrl+G, “Not found”; Escape closed only the bar; "
                + "“Close Find” closed it too")
    }

    // MARK: - Through Reqly

    /// A script saved from the editor turns Scripts on; through Reqly, it adds the header the test
    /// server wants and changes the JSON it answers; Overview shows what it logged.
    private func checkScriptThroughReqly(_ traffic: Traffic) async throws {
        let (rules, editor) = try await newScriptEditor()
        let port = traffic.server.port
        RulesCheckKit.type("127.0.0.1:\(port)", in: editor.hostEntry)
        RulesCheckKit.type("/me", in: editor.pathEntry)
        RulesCheckKit.type("Sign In", in: editor.nameEntry)
        put(Self.throughReqly, in: editor)
        try await waitForNoProblems(editor, "the script")
        try await until("Save to be on") { gtk_widget_get_sensitive(editor.saveButton) != 0 }
        emit(raw(editor.saveButton), "clicked")
        try await until("the editor to close, and Scripts to be on with the script", seconds: 10) {
            editor.isGone && self.model.rules?.set.kindsOn.contains(.script) == true
                && self.model.rules?.set.rules.contains { $0.kind == .script && $0.name == "Sign In" } == true
        }
        await settle(rules.window)
        let rows = RulesCheckKit.words(in: try present(rules.pages[.script], "no Scripts page").widget)
        try require(rows.contains("Sign In"), "the Scripts page doesn't list the script: \(rows)")
        let answer = try await traffic.client.send(traffic.server.url(.me))
        try require(
            answer.status == 200 && answer.text.contains("\"plan\":\"pro\"")
                && HTTPWire.value("X-Script", in: answer.headers) == "ran",
            "through Reqly, /me answered \(answer.status), “\(answer.text)”")
        // What it logged, in the request's Overview.
        let session = try await session()
        let summary = try await newestRequest(session) { $0.path == "/me" && $0.port == port && $0.status == 200 }
        let words = try await overviewWords(of: summary)
        try require(words.contains { $0.contains("plan changed for Parsa") }, "Overview doesn't show the log: \(words)")
        try require(
            words.contains { $0.contains("Sign In · onResponse") }, "Overview doesn't name the script: \(words)")
        note(
            "through Reqly: /me answered 200 with the header the script added, “plan”: “pro” and X-Script; "
                + "Overview has “Sign In · onResponse” and its log")
    }

    /// The words of the live window's Overview of `summary`.
    private func overviewWords(of summary: ExchangeSummary) async throws -> [String] {
        let details = window.details
        window.list.select(id: summary.id)
        details.show(page: .overview)
        try await until("Overview to show the request") { details.shown == summary.id && details.isBuilt(.overview) }
        await settle()
        let box = try present(details.pages[.overview], "Overview has no box")
        let words = RulesCheckKit.words(in: box)
        window.list.select(id: nil)
        await settle()
        return words
    }

    /// Edit… on a saved script brings its editor forward rather than opening another; deleting the
    /// rule closes it.
    private func checkOneEditorPerScript() async throws {
        let rules = try await openRules(on: .script)
        let rule = try present(model.rules?.set.rules.first { $0.kind == .script }, "no script saved")
        rules.editRule(rule.id)
        try await until("Edit… to open the script's editor") { self.app.scriptEditors.count == 1 }
        let editor = app.scriptEditors[0]
        try await until("the editor to show") { gtk_widget_get_mapped(editor.window) != 0 }
        let title = string(gtk_window_get_title(cast(editor.window))) ?? ""
        try require(title == "Edit Script", "a saved script's editor is “\(title)”")
        try require(editor.code == Self.throughReqly, "the saved script's code isn't in its editor")
        // Edit… again, as Edit… does it, its draft awaited here: the editor opens or comes forward
        // as the draft is handed over.
        let again = try await session().ruleDraft(rule.id)
        rules.edit(again)
        try require(app.scriptEditors.count == 1, "Edit… again opened \(app.scriptEditors.count) editors")
        let page = try present(rules.pages[.script], "no Scripts page")
        page.delete(rule.id)
        try await until("deleting the script to close its editor", seconds: 10) { editor.isGone }
        if let undo = RulesCheckKit.toastButton("Undo", in: rules.window) {
            emit(raw(undo), "clicked")
        }
        try await until("Undo to put the script back", seconds: 10) {
            self.model.rules?.set.rules.contains { $0.id == rule.id } == true
        }
        note("one editor per script: “\(title)”, Edit… again brought it forward; Delete closed it; Undo")
    }

    /// The Rules window stays usable while a saved script's editor is open: Save keeps the
    /// script's switch as the Rules window has it now, and a script deleted as Save starts, before
    /// the editor hears of it, stays deleted, its editor closed.
    private func checkSaveKeepsRulesChanges() async throws {
        let rules = try await openRules(on: .script)
        let rule = try present(
            model.rules?.set.rules.first { $0.kind == .script && $0.name == "Sign In" }, "no Sign In script")
        let editor = try await openEditor(of: rule.id, in: rules)
        // Off in the Rules window, as its switch does it, while the editor is open.
        await rules.changeRules { await $0.setRuleOn(rule.id, isOn: false) }
        var end = GtkTextIter()
        gtk_text_buffer_get_end_iter(editor.buffer, &end)
        gtk_text_buffer_insert(editor.buffer, &end, "// Edited while off.\n", -1)
        try await waitForNoProblems(editor, "the edited script")
        try await until("Save to be on") { gtk_widget_get_sensitive(editor.saveButton) != 0 }
        emit(raw(editor.saveButton), "clicked")
        try await until("Save to close the editor", seconds: 10) { editor.isGone }
        let saved = try present(model.rules?.set.rules.first { $0.id == rule.id }, "Save lost the script")
        try require(!saved.isOn, "Save turned the script back on")
        guard case .script(let script) = saved.action, script.code.hasSuffix("// Edited while off.\n") else {
            throw Failure("Save didn't save the edited code")
        }
        // Deleted as Save starts.
        let again = try await openEditor(of: rule.id, in: rules)
        put("function onRequest(request) {}\n", in: again)
        try await waitForNoProblems(again, "the script")
        try await until("Save to be on") { gtk_widget_get_sensitive(again.saveButton) != 0 }
        let session = try await session()
        await session.removeRules([rule.id])
        emit(raw(again.saveButton), "clicked")
        try await until("Save to close the deleted script's editor", seconds: 10) { again.isGone }
        let after = await session.rules()
        model.rules = after
        try require(!after.set.rules.contains { $0.id == rule.id }, "Save put the deleted script back")
        note("Save kept the script off as the Rules window turned it, and didn't bring back a deleted one")
    }

    /// The editor of the saved rule `id`, as Edit… opens it.
    private func openEditor(of id: UUID, in rules: RulesWindow) async throws -> ScriptEditor {
        rules.editRule(id)
        var found: ScriptEditor?
        try await until("Edit… to open the script's editor") {
            found = self.app.scriptEditors.first { $0.draft.id == id && !$0.isGone }
            return found.map { gtk_widget_get_mapped($0.window) != 0 } ?? false
        }
        let editor = try present(found, "no script editor")
        await settle(editor.window)
        return editor
    }

    /// Save, then the editor closed at once, before the save is done: the script is saved, and the
    /// app's rules and the Rules window have it, Scripts on.
    private func checkSaveThenClose(_ traffic: Traffic) async throws {
        let (rules, editor) = try await newScriptEditor()
        RulesCheckKit.type("127.0.0.1:\(traffic.server.port)", in: editor.hostEntry)
        RulesCheckKit.type("/closed-at-once", in: editor.pathEntry)
        RulesCheckKit.type("Closed at Once", in: editor.nameEntry)
        put("function onRequest(request) {}\n", in: editor)
        try await waitForNoProblems(editor, "the script")
        try await until("Save to be on") { gtk_widget_get_sensitive(editor.saveButton) != 0 }
        emit(raw(editor.saveButton), "clicked")
        editor.close()
        try require(editor.isGone, "the editor didn't close at once")
        try await until("the app's rules to have the script saved as its editor closed", seconds: 10) {
            self.model.rules?.set.rules.contains { $0.name == "Closed at Once" } == true
        }
        let session = try await session()
        let state = await session.rules()
        try require(
            state.set.rules.contains { $0.name == "Closed at Once" } && state.set.kindsOn.contains(.script),
            "the session doesn't have the script, Scripts on")
        try require(model.rules?.set.kindsOn.contains(.script) == true, "the app's rules have Scripts off")
        await settle(rules.window)
        let rows = RulesCheckKit.words(in: try present(rules.pages[.script], "no Scripts page").widget)
        try require(rows.contains("Closed at Once"), "the Scripts page doesn't list the script: \(rows)")
        note("Save, then closed at once: saved, in the app's rules and on the Scripts page")
    }

    /// A script that fails leaves the traffic as it was, and its Overview says why.
    private func checkFailingScript(_ traffic: Traffic) async throws {
        let (_, editor) = try await newScriptEditor()
        let port = traffic.server.port
        RulesCheckKit.type("127.0.0.1:\(port)", in: editor.hostEntry)
        RulesCheckKit.type("/text", in: editor.pathEntry)
        RulesCheckKit.type("Broken", in: editor.nameEntry)
        put("function onRequest(request) {\n  throw new Error(\"broken on purpose\");\n}\n", in: editor)
        try await waitForNoProblems(editor, "the failing script")
        try await until("Save to be on") { gtk_widget_get_sensitive(editor.saveButton) != 0 }
        try FakeInput.press("Control_L", "Return", in: editor.window)
        try await until("Ctrl+Return to save it", seconds: 10) {
            editor.isGone && self.model.rules?.set.rules.contains { $0.name == "Broken" } == true
        }
        let answer = try await traffic.client.send(traffic.server.url(.text))
        try require(
            answer.status == 200 && answer.text.hasPrefix("Clear skies"),
            "the failing script changed /text: \(answer.status), “\(answer.text)”")
        let session = try await session()
        let summary = try await newestRequest(session) { $0.path == "/text" && $0.port == port }
        let words = try await overviewWords(of: summary)
        let failure = words.first { $0.contains("broken on purpose") }
        try require(failure != nil, "Overview doesn't say why the script failed: \(words)")
        note("a failing script, saved with Ctrl+Return: /text went as it was; Overview says “\(failure ?? "")”")
    }

    /// A saved script that logs a 200,000-character line: the request's Overview, beside the list,
    /// shows it cut short, as Try It does, and doesn't hold the window up laying it out (whole,
    /// it held GTK 4.14 up for minutes).
    private func checkLongLogInOverview(_ traffic: Traffic) async throws {
        let (_, editor) = try await newScriptEditor()
        let port = traffic.server.port
        RulesCheckKit.type("127.0.0.1:\(port)", in: editor.hostEntry)
        RulesCheckKit.type("/json", in: editor.pathEntry)
        RulesCheckKit.type("Long Log", in: editor.nameEntry)
        put("function onRequest(request) {\n  console.log(\"x\".repeat(200000));\n}\n", in: editor)
        try await waitForNoProblems(editor, "the long log")
        try await until("Save to be on") { gtk_widget_get_sensitive(editor.saveButton) != 0 }
        emit(raw(editor.saveButton), "clicked")
        try await until("Save to close the editor", seconds: 10) {
            editor.isGone && self.model.rules?.set.rules.contains { $0.name == "Long Log" } == true
        }
        let session = try await session()
        let before = Set(await session.rowIDs().ids)
        let answer = try await traffic.client.send(traffic.server.url(.json))
        let ids = model.rules?.set.rules.filter { $0.name == "Long Log" }.map(\.id) ?? []
        await session.removeRules(ids)
        model.rules = await session.rules()
        try require(answer.status == 200, "/json answered \(answer.status) through the long log's script")
        // Only a row that wasn't there before: the session has an earlier /json.
        let summary = try await newestRequest(session) {
            !before.contains($0.id) && $0.path == "/json" && $0.port == port && $0.status == 200
        }
        // Wide enough for the details beside the list, where the line was laid out whole.
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        defer { gtk_window_set_default_size(cast(window.window), width, height) }
        gtk_window_set_default_size(cast(window.window), 1280, 760)
        try await until("the details to show beside the list", seconds: 5) {
            gtk_widget_get_width(self.window.window) > 1260
                && adw_navigation_split_view_get_collapsed(self.window.inner) == 0
        }
        let watch = ThreadWatch()
        watch.start()
        defer { watch.stop() }
        let start = monotonicMicroseconds()
        window.list.select(id: summary.id)
        window.details.show(page: .overview)
        defer { window.list.select(id: nil) }
        try await until("Overview to show the request") {
            self.window.details.shown == summary.id && self.window.details.isBuilt(.overview)
        }
        await settle()
        let waits = watch.waits(from: start)
        let box = try present(window.details.pages[.overview], "Overview has no box")
        let label = try present(
            RulesCheckKit.descendants(of: box).first {
                typeName(raw($0)) == "GtkLabel" && (string(gtk_label_get_text(cast($0))) ?? "").hasPrefix("xxx")
            }, "Overview doesn't show the long log")
        let shown = string(gtk_label_get_text(cast(label))) ?? ""
        try require(
            shown.count == ScriptWords.lineCharacters + 1 && shown.hasSuffix("…"),
            "Overview shows \(shown.count) characters of the line")
        let labelHeight = gtk_widget_get_height(label)
        try require(
            gtk_widget_get_mapped(label) != 0 && labelHeight > 0 && labelHeight < 300,
            "Overview's log is \(labelHeight) px high")
        try require(waits.longest < 500, "Overview of the long log kept the window waiting \(Int(waits.longest)) ms")
        note(
            "a saved script's 200,000-character log line: Overview beside the list shows \(shown.count) characters, "
                + "\(labelHeight) px high; \(waits)")
    }

    // MARK: - Keys and sizes

    /// Keyboard Shortcuts, Ctrl+?, opens over the editor, an AdwWindow, not over the windows
    /// behind it, and Escape and Ctrl+W close it, but not the editor; behind it, with Save on,
    /// Ctrl+F doesn't open the find bar, which would take the keyboard from it, and Ctrl+Return
    /// doesn't save. Ctrl+W closes the editor, Cancel too; the Rules window stays.
    private func checkScriptKeys() async throws {
        var (rules, editor) = try await newScriptEditor()
        let scripts = { self.model.rules?.set.rules.filter { $0.kind == .script }.count ?? 0 }
        let saved = scripts()
        try await checkShortcuts(over: editor.window, "the script editor", closingWithControlW: false)
        try await checkShortcuts(over: editor.window, "the script editor", closingWithControlW: true)
        try require(!editor.isGone, "Ctrl+W, closing Keyboard Shortcuts, closed the script editor")
        RulesCheckKit.type("Behind", in: editor.nameEntry)
        RulesCheckKit.type("127.0.0.1", in: editor.hostEntry)
        RulesCheckKit.type("/behind", in: editor.pathEntry)
        try await waitForNoProblems(editor, "the starter code")
        try await until("Save to be on") { gtk_widget_get_sensitive(editor.saveButton) != 0 }
        try FakeInput.press("Control_L", "Shift_L", "slash", in: editor.window)
        try await until("Ctrl+? to open Keyboard Shortcuts over the script editor") {
            ShortcutsDialog.showing.map { hasFocus(inside: $0) } ?? false
        }
        try FakeInput.press("Control_L", "f", in: editor.window)
        await settle(editor.window)
        let shortcuts = try present(ShortcutsDialog.showing, "Ctrl+F closed Keyboard Shortcuts")
        try require(
            gtk_search_bar_get_search_mode(cast(editor.searchBar)) == 0, "Ctrl+F opened Find behind Keyboard Shortcuts")
        try require(hasFocus(inside: shortcuts), "Ctrl+F took the keyboard from Keyboard Shortcuts")
        try FakeInput.press("Control_L", "Return", in: editor.window)
        await settle(editor.window)
        try require(!editor.isGone && scripts() == saved, "Ctrl+Return saved the script behind Keyboard Shortcuts")
        if let shortcuts = ShortcutsDialog.showing {
            adw_dialog_close(cast(shortcuts))
        }
        try await until("Keyboard Shortcuts to close") { !ShortcutsDialog.isShowing }
        put("// Changed, then closed.\nfunction onRequest(request) {}\n", in: editor)
        try FakeInput.press("Control_L", "w", in: editor.window)
        try await until("Ctrl+W to close the editor") { editor.isGone }
        try require(
            app.rulesWindow != nil && gtk_widget_get_mapped(rules.window) != 0, "Ctrl+W closed the Rules window")
        try require(scripts() == saved, "Ctrl+W saved the script")
        (rules, editor) = try await newScriptEditor()
        emit(raw(editor.cancelButton), "clicked")
        try await until("Cancel to close the editor") { editor.isGone }
        (rules, editor) = try await newScriptEditor()
        gtk_window_close(cast(rules.window))
        try await until("closing the Rules window to close the editor too") { editor.isGone }
        note(
            "keys: Keyboard Shortcuts over the editor, which Escape and Ctrl+W closed, and Ctrl+F and Ctrl+Return "
                + "waited behind; Ctrl+W and Cancel closed the editor, saving nothing; it went with the Rules window")
    }

    /// At 360, 700 and 1280 pixels wide, with the text at 1 and 1.25, everything fits: up to
    /// 600 sp, the match's fields one over the other. The code, which has the focus as the editor
    /// opens, keeps it as the window narrows and widens, and its cursor doesn't blink meanwhile, so
    /// each size settles sooner than after 5 s of the cursor's frames.
    private func checkScriptSizes() async throws {
        set(raw(gtk_settings_get_default()), "gtk-cursor-blink", .bool(false))
        defer { gtk_settings_reset_property(gtk_settings_get_default(), "gtk-cursor-blink") }
        let (_, editor) = try await newScriptEditor()
        defer {
            gtk_settings_reset_property(gtk_settings_get_default(), "gtk-xft-dpi")
            editor.close()
        }
        put(Self.throughReqly, in: editor)
        var pictures: [String] = []
        var widths: [String] = []
        // Each side of the breakpoints, more than the 20 pixels GTK may take off away from them,
        // the window's buttons as Docker's GTK has them, with Minimize and Maximize.
        for width: Int32 in [360, 480, 590, 700, 1280] {
            for text in [1.0, 1.25] {
                try await resizeWindow(editor.window, to: width, text: text)
                let content = try present(adw_window_get_content(cast(editor.window)), "the editor has no content")
                var minimum: Int32 = 0
                gtk_widget_measure(content, GTK_ORIENTATION_HORIZONTAL, -1, &minimum, nil, nil, nil)
                let has = gtk_widget_get_width(content)
                if minimum > has || has > width {
                    // What needs the room, for the report.
                    var wide: [String] = []
                    for widget in allWidgets(under: content) where gtk_widget_get_visible(widget) != 0 {
                        var need: Int32 = 0
                        gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &need, nil, nil, nil)
                        if need > 150 {
                            wide.append("\(typeName(raw(widget))) \(need)")
                        }
                    }
                    note("at \(width), text \(text): \(wide.joined(separator: ", "))")
                }
                try require(
                    minimum <= has && has <= width,
                    "at \(width) pixels, text \(text), the editor needs \(minimum) of \(has)")
                let isNarrow = gtk_orientable_get_orientation(cast(editor.matchRows[0])) == GTK_ORIENTATION_VERTICAL
                let hasTitle =
                    adw_header_bar_get_show_title(
                        cast(
                            try present(
                                RulesCheckKit.descendants(of: editor.window).first {
                                    typeName(raw($0)) == "AdwHeaderBar"
                                },
                                "no header bar"))) != 0
                try require(
                    hasTitle == (Double(width) > 450 * text), "at \(width), text \(text), the title shows: \(hasTitle)")
                let shouldBe = Double(width) <= 600 * text
                try require(isNarrow == shouldBe, "at \(width) pixels, text \(text), the fields stack: \(isNarrow)")
                widths.append("\(width)@\(text): \(minimum)/\(has)")
                if width == 360 {
                    let name = text == 1 ? "script-editor-360" : "script-editor-360-text-1.25"
                    pictures.append(try await picturesInBothStyles(of: editor.window, settling: editor.window, name))
                }
            }
        }
        // As the desktop changes its window buttons, the narrow editor's follow, still without
        // Minimize, Maximize or its icon.
        try await resizeWindow(editor.window, to: 480)
        let header = try present(
            RulesCheckKit.descendants(of: editor.window).first { typeName(raw($0)) == "AdwHeaderBar" }, "no header bar")
        let settings = gtk_settings_get_default()
        let layout = { string(adw_header_bar_get_decoration_layout(cast(header))) ?? "" }
        let desktops = stringProperty(raw(settings), "gtk-decoration-layout") ?? ""
        try require(
            layout() == ScriptWords.narrowLayout(desktops), "at 480 pixels, the window's buttons are “\(layout())”")
        set(raw(settings), "gtk-decoration-layout", .string("close,minimize,maximize:icon"))
        defer { gtk_settings_reset_property(settings, "gtk-decoration-layout") }
        await settle(editor.window)
        try require(layout() == "close:", "with the buttons on the left, the narrow editor's are “\(layout())”")
        note(
            "sizes: \(widths.joined(separator: ", ")); the narrow editor's buttons “\(ScriptWords.narrowLayout(desktops))”, "
                + "then “close:”; \(pictures.joined(separator: ", "))")
    }

    /// The code, and then the host's field, keep the keyboard's focus as the window's breakpoints
    /// change, which hides all it holds for a frame: from 700 pixels to 560, past 600 sp, and back,
    /// then to 520, and to 420, past 450 sp, and back. Save stays the window's default widget,
    /// which GTK takes away as it moves the focus, and Enter in the name's field then saves. The
    /// cursor doesn't blink meanwhile, as GNOME can have it, so each size settles sooner than after
    /// 5 s of the cursor's frames.
    private func checkScriptFocusAsItNarrows() async throws {
        let settings = gtk_settings_get_default()
        set(raw(settings), "gtk-cursor-blink", .bool(false))
        defer { gtk_settings_reset_property(settings, "gtk-cursor-blink") }
        let (_, editor) = try await newScriptEditor()
        defer { editor.close() }
        let names = [(editor.narrow, "600 sp"), (editor.narrowest, "450 sp")]
        let current = {
            let breakpoint = adw_window_get_current_breakpoint(cast(editor.window))
            return names.first { $0.0 == breakpoint }?.1 ?? "none"
        }
        let focus = { gtk_root_get_focus(cast(editor.window)) }
        let saveIsDefault = { gtk_window_get_default_widget(cast(editor.window)) == editor.saveButton }
        let widths: [(pixels: Int32, breakpoint: String)] = [
            (560, "600 sp"), (700, "none"), (520, "600 sp"), (420, "450 sp"), (520, "600 sp"),
        ]
        for (name, widget) in [("the code", editor.view), ("the host's field", editor.hostEntry)] {
            try await resizeWindow(editor.window, to: 700)
            gtk_widget_grab_focus(widget)
            try await until("\(name) to have the focus", seconds: 3) {
                focus().map { $0 == widget || gtk_widget_is_ancestor($0, widget) != 0 } == true
            }
            let had = try present(focus(), "nothing has the focus")
            try require(saveIsDefault(), "at 700 pixels, Save isn't the window's default widget")
            for shown in widths {
                try await resizeWindow(editor.window, to: shown.pixels)
                try require(
                    current() == shown.breakpoint,
                    "at \(shown.pixels) pixels, the editor's breakpoint is \(current()), not \(shown.breakpoint)")
                let now = focus()
                try require(
                    now == had,
                    "at \(shown.pixels) pixels, the \(now.map { typeName(raw($0)) } ?? "nothing") has the focus, not "
                        + name)
                let isDefault = gtk_window_get_default_widget(cast(editor.window)).map { typeName(raw($0)) }
                try require(
                    saveIsDefault(),
                    "at \(shown.pixels) pixels, with \(name) focused, the window's default widget is "
                        + "\(isDefault ?? "none"), not Save")
            }
        }
        // Enter in the name's field, which activates the default widget, saves the script there.
        RulesCheckKit.type("Narrowed", in: editor.nameEntry)
        RulesCheckKit.type("127.0.0.1", in: editor.hostEntry)
        RulesCheckKit.type("/narrowed", in: editor.pathEntry)
        try await waitForNoProblems(editor, "the starter code")
        try await until("Save to be on") { gtk_widget_get_sensitive(editor.saveButton) != 0 }
        gtk_widget_grab_focus(editor.nameEntry)
        try await until("the name's field to have the focus", seconds: 3) {
            focus().map { gtk_widget_is_ancestor($0, editor.nameEntry) != 0 || $0 == editor.nameEntry } == true
        }
        try FakeInput.press("Return", in: editor.window)
        try await until("Enter in the name's field at 520 pixels to save the script", seconds: 10) {
            editor.isGone && self.model.rules?.set.rules.contains { $0.name == "Narrowed" } == true
        }
        note(
            "the focus as the editor narrows: the code, and the host's field, kept it at 560 pixels, past 600 sp, and "
                + "back at 700, then at 520, and at 420, past 450 sp, and back at 520, Save the window's default "
                + "widget at each, and Enter in the name's field then saved the script")
    }
}

/// The times a window's frames ended.
@MainActor
private final class FrameTimes {
    var all: [Int] = []
}
