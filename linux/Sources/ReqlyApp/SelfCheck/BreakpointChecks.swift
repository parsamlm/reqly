import CGtk
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

extension SelfCheck {
    /// Breakpoints: the paused editor in the live window and in the composer, Continue, Cancel
    /// Request and Continue All.
    static let breakpointsParts: [Part] = [
        Part(name: "breakpoints", seconds: 300) { try await $0.checkBreakpoints() }
    ]

    /// Breakpoints made in their editor hold requests and responses through Reqly. A request sent
    /// from the composer, held: its row selected and the paused editor in the live window's
    /// details, with its banner, its line, its fields and its headers; the same edit in the
    /// composer's response: a header added there shows here, marked "Changed" for screen readers too,
    /// a header removed there goes here, a body typed there shows here once the typing stops, and a
    /// focus on a header's value there stays as its tabs go under its pages at 1000 pixels and back
    /// at 1180, a header added here meanwhile shown there once the focus leaves; a bad URL's
    /// problem in both; Continue with Ctrl+Return and an edited URL, and both editors go.
    /// A held response, its status and body changed; a request and then its response held, the
    /// keyboard's focus going from the request's editor to the response's and on to the page's tab,
    /// and Tab from the heading's last button then reaching the page, going to the editor of one
    /// that pauses while it's in the page, staying where it was as another pauses, and going to its
    /// editor with a toast's Show; Cancel Request; two held, each shown in turn, the banner saying
    /// two are held; one hidden by the search, shown at once; Continue All, with Ctrl+Alt+Return
    /// from the composer's window; Clear while held, the editor gone within 8 s, as Windows checks;
    /// a narrow window's banner and Show; and capturing stopped with a request held, as the live
    /// window hides. GTK warns of nothing meanwhile.
    func checkBreakpoints() async throws {
        // Wide enough for the details beside the list, where the paused editor shows by itself.
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        defer { gtk_window_set_default_size(cast(window.window), width, height) }
        _ = try await session()
        await settle()
        gtk_window_set_default_size(cast(window.window), 1280, 760)
        try await until("the details to show beside the list", seconds: 5) {
            gtk_widget_get_width(self.window.window) > 1260
                && adw_navigation_split_view_get_collapsed(self.window.inner) == 0
        }
        try await startWithNoRules()
        let traffic = try await startTraffic()
        defer { traffic.server.stop() }
        do {
            let steps: [(String, () async throws -> Void)] = [
                ("breakpoints from their editor", { try await self.makeBreakpoints(traffic) }),
                ("a held request in both editors", { try await self.checkHeldRequest(traffic) }),
                ("a held response", { try await self.checkHeldResponse(traffic) }),
                ("a request and its response held", { try await self.checkBothHeld(traffic) }),
                ("Cancel Request", { try await self.checkCancelRequest(traffic) }),
                ("two held, each shown", { try await self.checkTwoHeld(traffic) }),
                ("held, hidden by the search", { try await self.checkHiddenWhileHeld(traffic) }),
                ("Continue All", { try await self.checkContinueAll(traffic) }),
                ("Clear while held", { try await self.checkClearWhileHeld(traffic) }),
                ("a narrow window", { try await self.checkNarrowWhileHeld(traffic) }),
                ("capturing stopped while held", { try await self.checkStopWhileHeld(traffic) }),
            ]
            for (name, step) in steps {
                try await withoutGTKWarnings(name, step)
            }
        } catch {
            if let session = model.session {
                await session.continueAllPaused()
            }
            await tidyBreakpoints()
            throw error
        }
        await tidyBreakpoints()
    }

    private func tidyBreakpoints() async {
        if let session = model.session {
            await session.setSearch("")
        }
        for file in app.fileWindows {
            app.closeWindow(file)
        }
        if !window.isShowing {
            app.presentLive()
        }
        await tidyRules()
        try? await stopTraffic()
    }

    // MARK: - Helpers

    /// The live window's paused editor, once its details show `id` held.
    private func liveEditor(of id: ExchangeID) async throws -> PausedEditor {
        let details = window.details
        try await until("the live window's details to show the paused editor of #\(id.rawValue)") {
            details.shown == id && (details.pausedEditor as? PausedEditor)?.id == id
        }
        return try present(details.pausedEditor as? PausedEditor, "the paused editor isn't one")
    }

    /// The request or response `matches` takes, once a breakpoint holds it.
    private func held(_ what: String, _ matches: (AppModel.Paused) -> Bool = { _ in true }) async throws
        -> AppModel.Paused
    {
        try await until("a breakpoint to hold \(what)") { model.paused.contains(where: matches) }
        return try present(model.paused.last(where: matches), "nothing's held")
    }

    /// A request through Reqly, as an app sends it, which waits while a breakpoint holds it.
    private func sending(_ client: ProxyClient, _ url: String) -> Task<ProxyClient.Response, any Error> {
        Task { try await client.send(url) }
    }

    /// A composer on `draft`, which belongs to the live window, as New Request and Edit and
    /// Resend… open one, once it shows.
    private func openComposer(_ draft: RequestDraft) async throws -> ComposerWindow {
        let composer = ComposerWindow(app: app, draft: draft)
        app.addSecondary(composer)
        composer.present()
        try await until("the composer to show") { gtk_widget_get_mapped(composer.window) != 0 }
        await settle(composer.window)
        return composer
    }

    /// Closes `composer`, as Ctrl+W does, once it's done with.
    private func close(_ composer: ComposerWindow) async throws {
        guard !composer.isGone else { return }
        gtk_window_close(cast(composer.window))
        try await until("the composer to close") { composer.isGone }
    }

    /// Takes `composer` away, if a step that failed left it.
    private func destroy(_ composer: ComposerWindow) {
        if !composer.isGone {
            gtk_window_destroy(cast(composer.window))
        }
    }

    // MARK: - The breakpoints

    /// "Held", pausing requests to /held…, "Answers", pausing responses from /answer…, and "Both",
    /// pausing requests to /both… and their responses, each made in its editor.
    private func makeBreakpoints(_ traffic: Traffic) async throws {
        let port = traffic.server.port
        var (rules, editor) = try await newRuleEditor(.breakpoint)
        RulesCheckKit.type("Held", in: editor.nameRow)
        typeMatch(editor, port: port, path: "/held*")
        adw_combo_row_set_selected(cast(editor.kindRows["pause"]), 0)
        try await picturesInBothStyles("rule-editor-breakpoint", of: rules.window, settling: rules.window)
        let requests = try await save(editor, in: rules, kind: .breakpoint)
        (rules, editor) = try await newRuleEditor(.breakpoint)
        RulesCheckKit.type("Answers", in: editor.nameRow)
        typeMatch(editor, port: port, path: "/answer*")
        adw_combo_row_set_selected(cast(editor.kindRows["pause"]), 1)
        let responses = try await save(editor, in: rules, kind: .breakpoint)
        (rules, editor) = try await newRuleEditor(.breakpoint)
        RulesCheckKit.type("Both", in: editor.nameRow)
        typeMatch(editor, port: port, path: "/both*")
        adw_combo_row_set_selected(cast(editor.kindRows["pause"]), 2)
        let both = try await save(editor, in: rules, kind: .breakpoint)
        try require(
            requests.tag == "Request" && responses.tag == "Response" && both.tag == "Both",
            "the breakpoints pause \(requests.tag), \(responses.tag) and \(both.tag)")
        gtk_window_close(cast(rules.window))
        try await until("the Rules window to close") { self.app.rulesWindow == nil }
        try await emptyTheList()
        note(
            "breakpoints: “\(requests.name)” for requests to /held*, “\(responses.name)” for responses from "
                + "/answer*, “\(both.name)” for both to and from /both*")
    }

    // MARK: - A held request

    private func checkHeldRequest(_ traffic: Traffic) async throws {
        let session = try await session()
        let port = traffic.server.port
        // Sent from the composer, as Send sends it, through the live session.
        let draft = RequestDraft(
            url: "http://127.0.0.1:\(port)/held/composed", headers: [RequestDraft.Header(name: "X-Before", value: "1")])
        let composer = try await openComposer(draft)
        defer { destroy(composer) }
        emit(raw(composer.sendButton), "clicked")
        try await until("the composer to send") { composer.sent != nil }
        let id = try present(composer.sent, "the composer sent nothing")
        _ = try await held("the composed request") { $0.id == id }
        let live = try await liveEditor(of: id)
        await settle()
        try await until("the request's line") { live.requestLine.path == "/held/composed" }
        let line = live.requestLine
        try require(
            line.method == "GET" && line.origin.hasPrefix("127.0.0.1:\(port)"),
            "the request's line is \(line.method) \(line.path), \(line.origin)")
        let banners = live.banners
        try require(
            banners.title == "Request paused by breakpoint “Held”"
                && banners.waiting == "The request is waiting. Edit it, then continue.",
            "the editor's banner says \(banners.title ?? "nothing"), \(banners.waiting)")
        try require(
            RulesCheckKit.text(live.fieldWidgets.second) == "http://127.0.0.1:\(port)/held/composed",
            "the URL field says \(RulesCheckKit.text(live.fieldWidgets.second))")
        try require(live.barText == PausedWords.hint, "the bar says “\(live.barText)”")
        try require(!window.pausedBanner.isShowing, "the list's banner shows while the details show the request")
        try await picturesInBothStyles("paused-editor", of: window.window, settling: window.window)

        // The composer's response shows the same request, held, in an editor of its own.
        gtk_window_present(cast(composer.window))
        try await until("the composer's editor") {
            composer.details.shown == id && (composer.details.pausedEditor as? PausedEditor)?.id == id
        }
        let other = try present(composer.details.pausedEditor as? PausedEditor, "no editor in the composer")
        await settle(composer.window)
        try await until("the composer's editor's request line") {
            other.requestLine.method == "GET" && other.requestLine.path == "/held/composed"
        }
        let before = live.headerWidgets.count
        emit(raw(other.addHeaderButton), "clicked")
        let added = try present(other.headerWidgets.last, "Add Header added no row")
        RulesCheckKit.type("X-Added", in: added.name)
        RulesCheckKit.type("yes", in: added.value)
        try await until("the live window's editor to show the added header") {
            live.headerWidgets.count == before + 1
                && live.headerWidgets.last.map { RulesCheckKit.text($0.value) } == "yes"
        }
        let shown = try present(live.headerWidgets.last, "no added row")
        try require(
            gtk_widget_has_css_class(shown.value, "paused-changed") != 0, "the added header isn't marked as changed")
        // As screen readers have it: the value named by its header, and "Changed".
        _ = try await AccessibilityTree.read(depth: 70, children: 60)
        let tree = try await AccessibilityTree.read(depth: 70, children: 60)
        let changed = tree.nodes.filter { $0.name == "X-Added" && $0.description == PausedWords.changed }
        note("the added header, as screen readers have it: \(changed.map(\.line).joined(separator: " | "))")
        try require(!changed.isEmpty, "screen readers don't hear the added header as Changed")
        // A header removed there goes here too.
        let removed = try present(
            other.headerWidgets.firstIndex { RulesCheckKit.text($0.name) == "X-Before" }, "no X-Before row")
        emit(raw(other.headerWidgets[removed].remove), "clicked")
        try await until("the live window's editor to lose X-Before") {
            !live.headerWidgets.contains { RulesCheckKit.text($0.name) == "X-Before" }
        }
        try await picturesInBothStyles("paused-editor-composer", of: composer.window, settling: composer.window)

        // The body typed there shows here once the typing stops, not with each key.
        let otherBody = try present(other.body, "the composer's editor has no body")
        let typed = #"{"typed":"in the composer"}"#
        gtk_text_buffer_set_text(gtk_text_view_get_buffer(cast(otherBody)), typed, -1)
        try require(live.bodyText != typed, "the body went to the other editor with the key")
        try await until("the live window's editor to show the body typed in the composer", seconds: 3) {
            live.bodyText == typed
        }
        gtk_text_buffer_set_text(gtk_text_view_get_buffer(cast(otherBody)), "", -1)
        try await until("the body emptied there to empty here", seconds: 3) { live.bodyText == "" }
        try await checkAnEditorsFocusAsTabsMove(composer, live: live, other: other)

        // A URL that isn't one: both editors say so, and it stays held.
        RulesCheckKit.type("ftp://nowhere", in: live.fieldWidgets.second)
        emit(raw(live.continueButton), "clicked")
        let problem = "Enter a URL that starts with http:// or https://."
        try await until("the problem in both editors") { live.barText == problem && other.barText == problem }
        try require(model.paused.contains { $0.id == id }, "a bad URL let the request go")

        // Continue, with Ctrl+Return in the live window, and an edited URL.
        gtk_window_present(cast(window.window))
        RulesCheckKit.type("http://127.0.0.1:\(port)/text?from=breakpoint", in: live.fieldWidgets.second)
        await settle()
        gtk_widget_grab_focus(live.fieldWidgets.second)
        try FakeInput.press("Control_L", "Return", in: window.window)
        try await until("Ctrl+Return to let the request go, and both editors to go") {
            !self.model.paused.contains { $0.id == id } && !self.window.details.showsPausedEditor
                && !composer.details.showsPausedEditor
        }
        // The row keeps the request as the app sent it; the server answered the edited one, and
        // Overview's rules say what the breakpoint changed.
        let done = try await newestRequest(session) { $0.id == id && $0.state.isFinished }
        let exchange = try await session.exchange(id)
        let body = String(decoding: exchange.responseBody, as: UTF8.self)
        try require(
            done.status == 200 && body.hasPrefix("Clear skies over Tehran."),
            "the edited request was answered \(done.status ?? 0), “\(body.prefix(40))”")
        let edits = try await session.details(id).appliedRules.filter { $0.kind == .breakpoint }
        try require(!edits.isEmpty, "Overview doesn't say what the breakpoint changed")
        try await close(composer)
        note(
            "held: GET /held/composed in both editors; X-Added added in one, X-Before removed, both shown in the "
                + "other; ftp:// refused in both; Ctrl+Return sent it on to /text, which answered; Overview: "
                + edits.map { "\($0.name): \($0.detail)" }.joined(separator: "; "))
    }

    /// A focus on a header's value in the composer's editor stays there as the response's tabs go
    /// under its pages at 1000 pixels and back at 1180, though GTK and libadwaita take it out of
    /// the editor for a frame each time, and a header added in the live window's editor meanwhile,
    /// which takes the composer's header rows away as it shows, shows there once the focus leaves.
    private func checkAnEditorsFocusAsTabsMove(
        _ composer: ComposerWindow, live: PausedEditor, other: PausedEditor
    ) async throws {
        let details = composer.details
        let row = try present(other.headerWidgets.last, "the composer's editor has no headers")
        gtk_window_present(cast(composer.window))
        gtk_widget_grab_focus(row.value)
        await settle(composer.window)
        let focus = try present(gtk_root_get_focus(cast(composer.window)), "nothing has the composer's focus")
        g_object_ref(raw(focus))
        defer { g_object_unref(raw(focus)) }
        try require(
            focus == row.value || gtk_widget_is_ancestor(focus, row.value) != 0,
            "a header's value in the composer's editor doesn't take the focus: the \(typeName(raw(focus))) has it")
        let count = other.headerWidgets.count
        emit(raw(live.addHeaderButton), "clicked")
        await settle(composer.window)
        try require(
            live.headerWidgets.count == count + 1 && other.headerWidgets.count == count,
            "with Add Header in the live window's editor, it has \(live.headerWidgets.count) headers, and the "
                + "composer's, the focus in it, \(other.headerWidgets.count), not \(count + 1) and \(count)")
        for (width, way) in [(Int32(1000), "narrowed"), (1180, "widened")] {
            try await resizeWindow(composer.window, to: width)
            let isNarrow = adw_breakpoint_bin_get_current_breakpoint(cast(details.widget)) == details.narrow
            try require(
                isNarrow == (width == 1000),
                "at \(width) pixels, the response's tabs are \(isNarrow ? "under its pages" : "in its header bar")")
            let now = gtk_root_get_focus(cast(composer.window))
            try require(
                now == focus && other.headerWidgets.count == count,
                "as the composer \(way) to \(width) pixels, the focus on a header's value in its editor went to "
                    + "\(now.map { typeName(raw($0)) } ?? "nothing"), and the editor has \(other.headerWidgets.count) "
                    + "headers, not \(count)")
        }
        gtk_widget_grab_focus(composer.urlEntry)
        try await until("the composer's editor to show the added header once the focus left it", seconds: 3) {
            other.headerWidgets.count == count + 1
        }
        let added = try present(live.headerWidgets.last, "the live window's editor has no headers")
        emit(raw(added.remove), "clicked")
        try await until("the added header to go from both editors", seconds: 3) {
            live.headerWidgets.count == count && other.headerWidgets.count == count
        }
        note(
            "held: a focus on a header's value in the composer's editor stays there as its tabs go under its pages at "
                + "1000 pixels and back at 1180, a header added in the live window's meanwhile shown once it leaves")
    }

    // MARK: - A held response

    private func checkHeldResponse(_ traffic: Traffic) async throws {
        let pending = sending(traffic.client, "http://127.0.0.1:\(traffic.server.port)/answer")
        let paused = try await held("the response") { $0.edit.part == .response }
        let editor = try await liveEditor(of: paused.id)
        try require(
            editor.banners.title == "Response paused by breakpoint “Answers”",
            "the response's banner says \(editor.banners.title ?? "nothing")")
        try require(
            RulesCheckKit.text(editor.fieldWidgets.first) == "200"
                && RulesCheckKit.text(editor.fieldWidgets.second) == "OK",
            "the response's status says \(RulesCheckKit.text(editor.fieldWidgets.first))")
        let cancel = string(gtk_button_get_label(cast(editor.cancelButton))) ?? ""
        try require(cancel == "Cancel Response", "the response's cancel says \(cancel)")
        RulesCheckKit.type("203", in: editor.fieldWidgets.first)
        RulesCheckKit.type("Changed Here", in: editor.fieldWidgets.second)
        // A body typed just before Continue goes on with it, though the other editors would hear
        // of it only once the typing stopped.
        let body = try present(editor.body, "the response's editor has no body")
        gtk_text_buffer_set_text(gtk_text_view_get_buffer(cast(body)), "Typed just now.", -1)
        emit(raw(editor.continueButton), "clicked")
        let answer = try await pending.value
        try require(
            answer.status == 203 && answer.text == "Typed just now.",
            "the app got \(answer.status), “\(answer.text.prefix(40))”")
        try await until("the editor to go") { !self.window.details.showsPausedEditor }
        note(
            "a held response: 200 OK, changed to 203 Changed Here, its body typed just before Continue, which the "
                + "app got")
    }

    // MARK: - A request and its response held

    /// “Both” holds a request, then its response. Ctrl+Return in the request's editor lets it go,
    /// and the response's editor, which takes its place, has the keyboard's focus, rather than the
    /// window's first widget, the sidebar's Main Menu, as the page's tab had it between the two;
    /// Ctrl+Return there lets the response go, and the focus goes to the page's tab; then Tab from
    /// the heading's last button goes into the page, rather than passing it by. A request that
    /// pauses while the focus is in the page gives the focus to its editor. Another that pauses while
    /// the focus is on Main Menu leaves it there; a toast's Show, as the notification's does, gives
    /// it to that request's editor; and Continue there gives it to its response's editor, through
    /// the tab, again. Quickly, without settling, as the apps wait 5 s at most for their answers.
    private func checkBothHeld(_ traffic: Traffic) async throws {
        let port = traffic.server.port
        let details = window.details
        func liveFocusIsIn(_ widget: Widget) -> Bool {
            gtk_root_get_focus(cast(window.window)).map { window.isInside($0, widget) } ?? false
        }
        func focusName() -> String {
            gtk_root_get_focus(cast(window.window)).map { typeName(raw($0)) } ?? "nothing"
        }
        // GTK gives a focus whose widget hides to the window's first widget once a frame is drawn:
        // a few frames later, the focus is where it stays.
        func afterAFewFrames() async {
            try? await Task.sleep(for: .milliseconds(250))
        }
        // The response's editor, once it has taken the place of `requests`.
        func responsesEditor(after requests: PausedEditor, of id: ExchangeID) async throws -> PausedEditor {
            try await until("the response's editor in the request's place") {
                self.model.paused.contains { $0.id == id && $0.edit.part == .response }
                    && (details.pausedEditor as? PausedEditor).map { $0 !== requests && $0.id == id } ?? false
            }
            await afterAFewFrames()
            return try present(details.pausedEditor as? PausedEditor, "the response's editor isn't one")
        }

        gtk_window_present(cast(window.window))
        let first = sending(traffic.client, "http://127.0.0.1:\(port)/both/focus")
        let request = try await held("the request “Both” pauses") {
            $0.edit.part == .request && $0.edit.url.hasSuffix("/both/focus")
        }
        let requests = try await liveEditor(of: request.id)
        try await until("the request's editor to show") { gtk_widget_get_mapped(requests.widget) != 0 }
        gtk_widget_grab_focus(requests.fieldWidgets.second)
        try FakeInput.press("Control_L", "Return", in: window.window)
        let responses = try await responsesEditor(after: requests, of: request.id)
        try require(
            liveFocusIsIn(responses.widget),
            "after Ctrl+Return in the request's editor, the focus is on \(focusName()), not in the response's")
        try FakeInput.press("Control_L", "Return", in: window.window)
        let answer = try await first.value
        try require(answer.status == 200, "the app got \(answer.status)")
        try await until("the response's editor to go") { !details.showsPausedEditor }
        await afterAFewFrames()
        try require(
            liveFocusIsIn(details.switcher) || liveFocusIsIn(details.switcherBar),
            "once the response went on, the focus is on \(focusName()), not on the page's tab")
        // Tab from the heading's last button goes on into the page, rather than passing it by.
        try await until("the heading and the page to show the request") {
            gtk_widget_get_mapped(details.headingView.commentButton) != 0 && details.isBuilt(details.page)
        }
        gtk_widget_grab_focus(details.headingView.commentButton)
        try FakeInput.press("Tab", in: window.window)
        try await until("Tab to move the focus on from Add Comment", seconds: 3) {
            !liveFocusIsIn(details.headingView.commentButton)
        }
        try require(
            liveFocusIsIn(cast(details.stack)),
            "after Continue, Tab from Add Comment goes to \(focusName()), not into the page")

        // Paused while the focus is in the page: it goes to the paused editor.
        let inPage = sending(traffic.client, "http://127.0.0.1:\(port)/held/in-page")
        let pausedInPage = try await held("the request paused while the focus is in the page") {
            $0.edit.url.hasSuffix("/held/in-page")
        }
        let inPageEditor = try await liveEditor(of: pausedInPage.id)
        await afterAFewFrames()
        try require(
            liveFocusIsIn(inPageEditor.widget),
            "as a request paused while the focus was in the page, the focus went to \(focusName()), not its editor")
        try FakeInput.press("Control_L", "Return", in: window.window)
        _ = try await inPage.value
        try await until("its editor to go") { !details.showsPausedEditor }

        // Paused while the focus is elsewhere: it stays there, and a toast's Show gives it to the
        // editor. The sidebar's Main Menu, or the list's while the sidebar doesn't show.
        let elsewhere = gtk_widget_get_mapped(window.menuButton) != 0 ? window.menuButton : window.listMenuButton
        gtk_widget_grab_focus(elsewhere)
        try require(liveFocusIsIn(elsewhere), "Main Menu didn't take the focus")
        let second = sending(traffic.client, "http://127.0.0.1:\(port)/both/shown")
        let shown = try await held("the request to show") {
            $0.edit.part == .request && $0.edit.url.hasSuffix("/both/shown")
        }
        let shownEditor = try await liveEditor(of: shown.id)
        await afterAFewFrames()
        try require(liveFocusIsIn(elsewhere), "as a request paused, the focus left Main Menu for \(focusName())")
        app.show(Attention(paused: shown.id, shown.edit))
        try await until("Show to give the paused editor the focus") { liveFocusIsIn(shownEditor.widget) }
        emit(raw(shownEditor.continueButton), "clicked")
        let shownResponses = try await responsesEditor(after: shownEditor, of: shown.id)
        try require(
            liveFocusIsIn(shownResponses.widget),
            "after Continue, the focus is on \(focusName()), not in the response's editor")
        emit(raw(shownResponses.continueButton), "clicked")
        _ = try await second.value
        try await until("the editor to go") { !details.showsPausedEditor }
        note(
            "a request and its response held: the focus went from the request's editor to the response's, then "
                + "to the page's tab, and Tab from the heading went into the page; one paused with the focus there "
                + "took it to its editor; another paused left it on Main Menu; Show gave it to that one's editor")
    }

    // MARK: - Cancel Request

    private func checkCancelRequest(_ traffic: Traffic) async throws {
        let pending = sending(traffic.client, "http://127.0.0.1:\(traffic.server.port)/held/cancelled")
        let paused = try await held("the request to cancel") { $0.edit.part == .request }
        let editor = try await liveEditor(of: paused.id)
        emit(raw(editor.cancelButton), "clicked")
        try await until("Cancel Request to let it go, and its editor") {
            self.model.paused.isEmpty && !self.window.details.showsPausedEditor
        }
        let outcome: String
        do {
            outcome = "answered \(try await pending.value.status)"
        } catch {
            outcome = "had no answer"
        }
        note("Cancel Request: the editor went; the app \(outcome)")
    }

    // MARK: - Two held

    /// Two held: the first's editor stays as the second pauses, and the banner says two are held,
    /// with Show, which shows the second's. Each selected in turn shows its own editor, its line and
    /// URL; Continue in the second's lets it go, and the first stays held, the banner showing it.
    private func checkTwoHeld(_ traffic: Traffic) async throws {
        let port = traffic.server.port
        let first = sending(traffic.client, "http://127.0.0.1:\(port)/held/one")
        let held1 = try await held("the first request")
        _ = try await liveEditor(of: held1.id)
        let second = sending(traffic.client, "http://127.0.0.1:\(port)/held/two")
        try await until("a breakpoint to hold the second") { self.model.paused.count == 2 }
        let held2 = try present(model.paused.first { $0.id != held1.id }, "the second isn't held")
        try await until("the banner to say two are held, as the details show the first") {
            self.window.pausedBanner.title == "2 paused by breakpoints"
        }
        try require(window.details.shown == held1.id, "the second held request took the first's place")
        emit(raw(window.pausedBanner.widget), "button-clicked")
        func check(_ id: ExchangeID, _ path: String) async throws {
            let editor = try await liveEditor(of: id)
            try await until("\(path)'s line") { editor.requestLine.path == path }
            let url = RulesCheckKit.text(editor.fieldWidgets.second)
            try require(url == "http://127.0.0.1:\(port)\(path)", "\(path)'s editor has the URL \(url)")
        }
        try await check(held2.id, "/held/two")
        try await until("the banner to stay, for the first") {
            self.window.pausedBanner.title == "2 paused by breakpoints"
        }
        window.list.select(id: held1.id)
        try await check(held1.id, "/held/one")
        window.list.select(id: held2.id)
        try await check(held2.id, "/held/two")
        let editor = try await liveEditor(of: held2.id)
        emit(raw(editor.continueButton), "clicked")
        let secondStatus = try await second.value.status
        try require(secondStatus == 200, "the second's app got \(secondStatus)")
        try await until("the second to go on, and the first to stay held") {
            self.model.paused.map(\.id) == [held1.id] && !self.window.details.showsPausedEditor
        }
        try await until("the banner to show the first") { self.window.pausedBanner.title == "Request paused" }
        emit(raw(window.pausedBanner.widget), "button-clicked")
        let firstEditor = try await liveEditor(of: held1.id)
        try await until("the banner to go") { !self.window.pausedBanner.isShowing }
        emit(raw(firstEditor.continueButton), "clicked")
        let firstStatus = try await first.value.status
        try require(firstStatus == 200, "the first's app got \(firstStatus)")
        try await until("the editor to go") { !self.window.details.showsPausedEditor }
        note(
            "two held: the banner said “2 paused by breakpoints” beside the first's editor; Show, then each "
                + "selected, showed its own; Continue in the second's let it go, then the first's")
    }

    // MARK: - Hidden

    /// A search that hides what pauses: it's selected at once, with no row, and its editor shows,
    /// rather than after the wait for a row that won't come; so does a second's, with Show.
    private func checkHiddenWhileHeld(_ traffic: Traffic) async throws {
        let session = try await session()
        let port = traffic.server.port
        window.search.open()
        defer { window.search.close() }
        RulesCheckKit.type("forecast-nothing-matches", in: window.search.entry)
        try await until("the search to hide every row") { self.window.list.count == 0 }
        let started = monotonicMicroseconds()
        let first = sending(traffic.client, "http://127.0.0.1:\(port)/held/hidden")
        let held1 = try await held("the hidden request") { $0.edit.url.hasSuffix("/held/hidden") }
        _ = try await liveEditor(of: held1.id)
        let seconds = Double(monotonicMicroseconds() - started) / 1_000_000
        try require(seconds < 3, String(format: "the hidden request's editor took %.1f s", seconds))
        let second = sending(traffic.client, "http://127.0.0.1:\(port)/held/hidden-too")
        try await until("a breakpoint to hold the second") { self.model.paused.count == 2 }
        let held2 = try present(model.paused.first { $0.id != held1.id }, "the second isn't held")
        try await until("the banner") { self.window.pausedBanner.isShowing }
        let shown = monotonicMicroseconds()
        emit(raw(window.pausedBanner.widget), "button-clicked")
        let editor2 = try await liveEditor(of: held2.id)
        let showSeconds = Double(monotonicMicroseconds() - shown) / 1_000_000
        try require(showSeconds < 3, String(format: "Show took %.1f s to show the hidden request", showSeconds))
        emit(raw(editor2.continueButton), "clicked")
        _ = try await second.value
        window.list.select(id: held1.id)
        let editor = try await liveEditor(of: held1.id)
        emit(raw(editor.continueButton), "clicked")
        _ = try await first.value
        try await until("both to go") { self.model.paused.isEmpty }
        window.search.close()
        await session.setSearch("")
        note(
            String(
                format: "hidden by the search: the editor in %.2f s; a second's with Show in %.2f s", seconds,
                showSeconds))
    }

    // MARK: - Continue All

    /// Two held: the first selected, the second not, as the details show the first; Ctrl+Alt+Return,
    /// pressed in the composer's window, lets both go.
    private func checkContinueAll(_ traffic: Traffic) async throws {
        let port = traffic.server.port
        // Opened first, as the apps wait 5 s at most for their answers.
        let composer = try await openComposer(RequestDraft(url: "https://"))
        defer { destroy(composer) }
        let first = sending(traffic.client, "http://127.0.0.1:\(port)/held/one")
        let held1 = try await held("the first request")
        let editor = try await liveEditor(of: held1.id)
        let second = sending(traffic.client, "http://127.0.0.1:\(port)/held/two")
        try await until("a breakpoint to hold the second") { self.model.paused.count == 2 }
        try await until("the first's editor to say one more is held") {
            editor.banners.waiting.hasSuffix(" 1 more is paused.")
        }
        await settle()
        try require(window.details.shown == held1.id, "the second held request took the first's place")
        try FakeInput.press("Control_L", "Alt_L", "Return", in: composer.window)
        try await until("Ctrl+Alt+Return to let both go") { self.model.paused.isEmpty }
        let answers = [try await first.value.status, try await second.value.status]
        try require(answers == [200, 200], "the apps got \(answers)")
        try await close(composer)
        gtk_window_present(cast(window.window))
        await settle()
        note(
            "Continue All: two held, the first shown, “1 more is paused”; Ctrl+Alt+Return in another window let both go"
        )
    }

    // MARK: - Clear

    /// Clear while a request is held lets it go on as it was, and its editor goes, within 8 s.
    private func checkClearWhileHeld(_ traffic: Traffic) async throws {
        let pending = sending(traffic.client, "http://127.0.0.1:\(traffic.server.port)/held/cleared")
        let paused = try await held("the request to clear")
        _ = try await liveEditor(of: paused.id)
        let started = monotonicMicroseconds()
        g_action_group_activate_action(cast(window.window), "clear", nil)
        try await until("Clear to let it go, and its editor", seconds: 8) {
            self.model.paused.isEmpty && !self.window.details.showsPausedEditor
        }
        let seconds = Double(monotonicMicroseconds() - started) / 1_000_000
        let answer = try await pending.value
        try require(answer.status == 200, "the cleared request's app got \(answer.status)")
        note(String(format: "Clear while held: the editor went in %.2f s, and the app got 200", seconds))
    }

    // MARK: - Narrow

    /// In a narrow window the details stay under the list as a request pauses: its row is selected,
    /// and the banner says so, with Show, which shows the paused editor over the list.
    private func checkNarrowWhileHeld(_ traffic: Traffic) async throws {
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        defer { gtk_window_set_default_size(cast(window.window), width, height) }
        gtk_window_set_default_size(cast(window.window), 360, height)
        try await until("the details to fold under the list") {
            adw_navigation_split_view_get_collapsed(self.window.inner) != 0
        }
        adw_navigation_split_view_set_show_content(window.inner, 0)
        await settle()
        let pending = sending(traffic.client, "http://127.0.0.1:\(traffic.server.port)/held/narrow")
        let paused = try await held("the request in a narrow window")
        try await until("its row to be selected, and the banner to say so") {
            self.window.details.shown == paused.id && self.window.pausedBanner.isShowing
        }
        try require(
            adw_navigation_split_view_get_show_content(window.inner) == 0,
            "the details went over the list by themselves")
        let title = window.pausedBanner.title ?? ""
        try require(title == "Request paused", "the banner says “\(title)”")
        await settle()
        // Its Show beside its words, as the list's pane has no room for a taller banner.
        var bannerBounds = graphene_rect_t()
        var listBounds = graphene_rect_t()
        _ = gtk_widget_compute_bounds(window.pausedBanner.widget, window.listPane, &bannerBounds)
        _ = gtk_widget_compute_bounds(window.list.widget, window.listPane, &listBounds)
        try require(
            listBounds.origin.y >= bannerBounds.origin.y + bannerBounds.size.height,
            "the list starts at \(listBounds.origin.y), inside the banner, which ends at "
                + "\(bannerBounds.origin.y + bannerBounds.size.height)")
        try await picturesInBothStyles("paused-banner-360", of: window.window, settling: window.window)
        emit(raw(window.pausedBanner.widget), "button-clicked")
        try await until("Show to show the paused editor over the list, and the banner to go") {
            adw_navigation_split_view_get_show_content(self.window.inner) != 0
                && gtk_widget_get_mapped(self.window.details.pausedSlot) != 0 && !self.window.pausedBanner.isShowing
        }
        await settle()
        try await picturesInBothStyles("paused-editor-360", of: window.window, settling: window.window)
        let editor = try await liveEditor(of: paused.id)
        emit(raw(editor.continueButton), "clicked")
        _ = try await pending.value
        try await until("the editor to go") { !self.window.details.showsPausedEditor }
        adw_navigation_split_view_set_show_content(window.inner, 0)
        await settle()
        note(
            "narrow: the row selected, the details left under the list, “\(title)” with Show beside it, which showed the editor"
        )
    }

    // MARK: - Capturing stops

    /// Closing the live window stops capturing: a request held then goes, and its editor with it.
    private func checkStopWhileHeld(_ traffic: Traffic) async throws {
        let pending = sending(traffic.client, "http://127.0.0.1:\(traffic.server.port)/held/stopped")
        let paused = try await held("the request as capturing stops")
        _ = try await liveEditor(of: paused.id)
        // A file's window shows meanwhile, so closing the live window doesn't quit.
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window") { self.app.fileWindows.first?.list.total ?? 0 > 0 }
        let started = monotonicMicroseconds()
        app.closeWindow(window)
        try await until("the live window to hide and capturing to stop") {
            !self.window.isShowing && self.model.capture == .stopped
        }
        try await until("the held request to go, as capturing stopped", seconds: 10) { self.model.paused.isEmpty }
        let seconds = Double(monotonicMicroseconds() - started) / 1_000_000
        let outcome: String
        do {
            outcome = "answered \(try await pending.value.status)"
        } catch {
            outcome = "had no answer"
        }
        app.presentLive()
        try await until("the live window to show again") { self.window.isShowing }
        try await until("its details to show no editor") { !self.window.details.showsPausedEditor }
        if let file = app.fileWindows.first {
            app.closeWindow(file)
        }
        try await until("the file's window to close") { self.app.fileWindows.isEmpty }
        await settle()
        note(
            String(format: "capturing stopped with a request held: it went in %.2f s, and its app \(outcome)", seconds))
    }
}
