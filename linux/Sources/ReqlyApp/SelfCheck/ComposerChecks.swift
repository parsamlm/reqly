import CGtk
import CoreInterface
import Foundation
import GtkBinding
import LinuxApps
import ReqlyModel

extension SelfCheck {
    /// New Request's composer: its problems, sending, headers switched off, a body that isn't text,
    /// and the response as details.
    static let composerParts: [Part] = [
        Part(name: "composer", seconds: 150) { try await $0.checkComposer() }
    ]

    /// New Request opens a composer of the live window's, "New Request", at "https://"; an ftp://
    /// URL's problem shows under it, and screen readers hear it; a POST with a header sent and one
    /// switched off, and a body, goes to the test server through the live session, recorded there
    /// as Reqly's, and its details show in the response's page, with its status said; a body that
    /// isn't text goes as it was, and Remove Body takes it away; a body's \r\n line ends stay,
    /// edited or not; every control has its name; the window's title waits while you type in the
    /// URL; narrowed to 1000 pixels, where the response's tabs go under its pages, and widened back
    /// to 1180, a focus on its chosen page's tab goes with them, and one on a widget in its Overview
    /// or Response page stays there, the tab's and Overview's also with the frame in which the tabs
    /// move 700 ms slow, and one in the URL stays there as the request's header rows go one over
    /// the other and back; narrow, the response's page comes over the request's as it's sent, and
    /// Show Response brings it back, its tab focused, also the first time since the composer
    /// narrowed from 1000 pixels, and at 360 pixels, with the text at 1.25 too, everything fits;
    /// Ctrl+W closes it. GTK warns of nothing meanwhile.
    func checkComposer() async throws {
        let window = window
        _ = try await emptyTheList()
        let server = try TestServer()
        defer { server.stop() }
        let composer = try await openNewRequest(window)
        let steps: [(String, () async throws -> Void)] = [
            ("what's wrong with a URL", { try await self.checkComposerProblem(composer) }),
            ("sending", { try await self.checkSending(composer, to: server) }),
            ("the title as you type", { try await self.checkTitleWhileTyping(composer, to: server) }),
            ("a body that isn't text", { try await self.checkBinaryBody(to: server) }),
            ("a body's line ends", { try await self.checkLineEnds(to: server) }),
            ("a narrow composer", { try await self.checkNarrowComposer(composer, to: server) }),
        ]
        for (name, step) in steps {
            try await withoutComplaints(name, step)
        }
        try FakeInput.press("Control_L", "w", in: composer.window)
        try await until("Ctrl+W to close the composer") { self.secondaries(ComposerWindow.self).isEmpty }
        note("Ctrl+W closes the composer")
        _ = try await emptyTheList()
    }

    /// The composer New Request opens, the live window's, with the keyboard's focus in its URL.
    private func openNewRequest(_ window: MainWindow) async throws -> ComposerWindow {
        try await closeLeftovers()
        activate("new-request")
        try await until("New Request's composer") {
            self.secondaries(ComposerWindow.self).first.map { gtk_widget_get_mapped($0.window) != 0 } ?? false
        }
        let composer = try present(secondaries(ComposerWindow.self).first, "New Request opened no composer")
        await settle(composer.window)
        let title = string(gtk_window_get_title(cast(composer.window))) ?? ""
        let url = string(gtk_editable_get_text(cast(composer.urlEntry))) ?? ""
        let focus = gtk_root_get_focus(cast(composer.window))
        let entry = composer.urlEntry
        let isInURL = focus.map { $0 == entry || gtk_widget_is_ancestor($0, entry) != 0 } ?? false
        let response = string(gtk_stack_get_visible_child_name(cast(composer.responseStack))) ?? ""
        try require(belongs(composer.window, to: window.window), "the composer doesn't belong to the live window")
        try require(
            title == "New Request" && url == "https://" && composer.method == "GET" && isInURL,
            "the composer is “\(title)”, \(composer.method) \(url), \(isInURL ? "" : "not ")focused in its URL")
        try require(
            response == "nothing" && shownLabels(under: composer.window).contains(ComposerWords.nothingSent),
            "the composer's response says something before anything's sent")
        // An empty boxed list would draw as a bar under "Headers".
        try require(gtk_widget_get_visible(composer.headersList) == 0, "with no headers, their list shows")
        let pictures = try await picturesInBothStyles(of: composer.window, settling: composer.window, "composer-new")
        note(
            "New Request: “\(title)”, GET \(url), focused in the URL, no headers' list, “\(ComposerWords.nothingSent)”; "
                + pictures)
        return composer
    }

    /// An ftp:// URL: what's wrong shows under the URL, in red, and screen readers hear it.
    private func checkComposerProblem(_ composer: ComposerWindow) async throws {
        gtk_editable_set_text(cast(composer.urlEntry), "ftp://files.weatherly.dev/forecast.csv")
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 5) {
            try? await Task.sleep(for: .milliseconds(1500))
            emit(raw(composer.sendButton), "clicked")
            try? await Task.sleep(for: .milliseconds(1000))
        }
        let problem = "Enter a URL that starts with http:// or https://."
        let shown = string(gtk_label_get_text(cast(composer.problemLabel))) ?? ""
        try require(
            gtk_widget_get_visible(composer.problemLabel) != 0 && shown == problem
                && gtk_widget_has_css_class(composer.problemLabel, "error") != 0,
            "an ftp:// URL shows “\(shown)”")
        let said = heard.compactMap(\.detail)
        try require(said.contains(problem), "screen readers heard \(said), not \(problem)")
        try require(composer.sent == nil, "an ftp:// URL was sent")
        note("ftp://: “\(problem)” under the URL, in red, heard")
    }

    /// A POST to the test server, with X-Weather sent and X-Left-Out switched off, and a body: it
    /// goes through the live session as Reqly's request, with exactly those, in one row of the
    /// sidebar's Apps with Reqly's icon, its details show, the title follows the URL, and screen
    /// readers hear its status. Every control has its name.
    private func checkSending(_ composer: ComposerWindow, to server: TestServer) async throws {
        let post = try present(composer.methods.firstIndex(of: "POST"), "the composer offers no POST")
        gtk_drop_down_set_selected(cast(composer.methodChoice), UInt32(post))
        gtk_editable_set_text(cast(composer.urlEntry), server.url(.json, "compose=1"))
        emit(raw(composer.addHeaderButton), "clicked")
        emit(raw(composer.addHeaderButton), "clicked")
        try require(composer.headerRows.count == 2, "Add Header made \(composer.headerRows.count) rows")
        try require(gtk_widget_get_visible(composer.headersList) != 0, "with two headers, their list is hidden")
        let (sent, left) = (composer.headerRows[0], composer.headerRows[1])
        gtk_editable_set_text(cast(sent.nameEntry), "X-Weather")
        gtk_editable_set_text(cast(sent.valueEntry), "Rain")
        gtk_editable_set_text(cast(left.nameEntry), "X-Left-Out")
        gtk_editable_set_text(cast(left.valueEntry), "1")
        gtk_check_button_set_active(cast(left.check), 0)
        let count = string(gtk_label_get_text(cast(composer.headersCount))) ?? ""
        try require(count == "1", "the headers' count says \(count), with one of two sent")
        let body = #"{"city":"Tehran","days":3}"#
        gtk_text_buffer_set_text(composer.bodyBuffer, body, -1)
        // The header bar's title follows at once; the window's may wait, as the URL has the focus.
        let title = string(adw_window_title_get_title(cast(composer.windowTitle))) ?? ""
        try require(title == "POST /json", "the composer's header bar is titled \(title)")
        await settle(composer.window)

        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 6) {
            try? await Task.sleep(for: .milliseconds(1500))
            try? FakeInput.press("Control_L", "Return", in: composer.window)
            try? await until("the request to be sent and answered", seconds: 4) {
                composer.details.summary?.state.isFinished == true
            }
            try? await Task.sleep(for: .milliseconds(800))
        }
        let id = try present(composer.sent, "Ctrl+Return sent nothing")
        try require(
            composer.details.shown == id
                && string(gtk_stack_get_visible_child_name(cast(composer.responseStack))) == "details",
            "the composer's response doesn't show the request sent")
        let windowTitle = string(gtk_window_get_title(cast(composer.window))) ?? ""
        try require(windowTitle == "POST /json", "once sent, the composer's window is titled \(windowTitle)")
        let session = try await session()
        let details = try await session.details(id)
        let request = details.exchange.request
        let summary = try present(await session.rows([id]).first, "the live session has no request sent")
        try require(
            request.method == "POST" && request.headers["X-Weather"] == "Rain" && request.headers["X-Left-Out"] == nil,
            "the request went as \(request.method), with \(request.headers.fields.map(\.name))")
        try require(
            details.exchange.requestBody == Data(body.utf8),
            "its body went as \(String(decoding: details.exchange.requestBody, as: UTF8.self))")
        try require(
            summary.status == 200 && summary.source?.name == "Reqly",
            "it's \(summary.status.map(String.init) ?? "unanswered"), from \(summary.source?.name ?? "no app")")
        try await until("the live window's row for it") { self.window.list.total == 1 }
        let said = heard.compactMap(\.detail)
        try require(said.contains("200 OK"), "screen readers heard \(said), not its status")
        // Reqly is the app, by its desktop ID and program, in one row of the sidebar's Apps, with
        // Reqly's icon, as on the Mac.
        let program = try FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")
        let reqly = Source(name: "Reqly", bundleID: Crediting.reqlyID, path: program)
        try await until("the sidebar's Apps to show it") { self.window.sidebar.rows.sections[1].count == 2 }
        let apps = window.sidebar.rows.sections[1].dropFirst()
        try require(
            summary.source == reqly && apps.map(\.source) == [reqly],
            "it's from \(summary.source.map { "\($0.name) \($0.bundleID ?? "with no ID")" } ?? "no app"), and the "
                + "sidebar's Apps are \(apps.map { "\($0.name) \($0.source?.bundleID ?? "with no ID")" })")
        let icon = try await icon(for: reqly, in: window.list.icons)
        try require(themedNames(icon).first == Crediting.reqlyID, "Reqly's row's icon names \(themedNames(icon))")

        let tree = try await AccessibilityTree.read()
        let nodes = tree.subtree { $0.role == "frame" && $0.name == "POST /json" }
        let names = Set(nodes.map(\.name))
        for name in [
            "Method", "URL", "Send", "Send This Header", "Header Name", "Header Value", "Remove Header", "Add Header",
            "Body",
        ] {
            try require(names.contains(name), "the composer has nothing named \(name): \(names.sorted().prefix(40))")
        }
        // Each header's check and Remove Header are described by its name.
        for name in ["Send This Header", "Remove Header"] {
            let described = Set(nodes.filter { $0.name == name }.map(\.description))
            try require(described.contains("X-Weather"), "no \(name) is described by X-Weather: \(described.sorted())")
        }
        let pictures = try await picturesInBothStyles(of: composer.window, settling: composer.window, "composer-sent")

        // The copies say so here, where you are, rather than in the live window behind.
        let url = try present(summary.url?.absoluteString, "the request sent has no URL")
        try FakeInput.press("Control_L", "Shift_L", "c", in: composer.window)
        try await until("Shift+Ctrl+C to copy the URL, and say so in the composer") {
            self.copiedWords() == url && self.toastWords(in: composer.window).contains("Copied")
        }
        guard case .text(let answer) = try await session.copyableBody(id) else {
            throw Failure("the answer isn't text")
        }
        g_action_group_activate_action(cast(composer.details.actions), "copy-response-body", nil)
        try await until("the details' Copy Response Body to copy the answer") { self.copiedWords() == answer }
        try require(!toastWords(in: window.window).contains("Copied"), "the live window said “Copied” too")
        note(
            "Ctrl+Return: POST /json, X-Weather sent and X-Left-Out not, the body as written, 200 from Reqly, "
                + "in its own Apps row with its icon, its details beside, “200 OK” heard; every control named; "
                + pictures)
        note("    Shift+Ctrl+C and the details' Copy Response Body copy, and say “Copied” in the composer")

        // Remove Header: the row goes, and the focus goes to the one before's name.
        emit(raw(left.removeButton), "clicked")
        let focus = gtk_root_get_focus(cast(composer.window))
        let focusInName = focus.map { $0 == sent.nameEntry || gtk_widget_is_ancestor($0, sent.nameEntry) != 0 } ?? false
        try require(
            composer.headerRows.count == 1 && composer.headerRows.first === sent && focusInName,
            "Remove Header left \(composer.headerRows.count) rows, \(focusInName ? "" : "not ")focused on X-Weather")
        note("Remove Header: X-Left-Out's row goes, the focus on X-Weather's name")
    }

    /// Typing in the URL: the header bar's title follows each key, and the window's own, which the
    /// desktop's window switcher lists and Orca says each time it changes, waits while the URL has
    /// the focus, then follows once, as the focus leaves it. A URL set while the focus is elsewhere
    /// shows in both at once.
    private func checkTitleWhileTyping(_ composer: ComposerWindow, to server: TestServer) async throws {
        func titles() -> (header: String, window: String) {
            (
                string(adw_window_title_get_title(cast(composer.windowTitle))) ?? "",
                string(gtk_window_get_title(cast(composer.window))) ?? ""
            )
        }
        let url = server.url(.text)
        let sent = string(gtk_editable_get_text(cast(composer.urlEntry))) ?? ""
        // The URL the next steps send to, set back with the focus out of it.
        defer {
            gtk_widget_grab_focus(composer.sendButton)
            gtk_editable_set_text(cast(composer.urlEntry), sent)
        }
        gtk_widget_grab_focus(composer.sendButton)
        gtk_editable_set_text(cast(composer.urlEntry), url)
        let before = ComposerWords.title(method: composer.method, url: url)
        let elsewhere = titles()
        try require(
            elsewhere.header == before && elsewhere.window == before,
            "with the focus out of the URL, the header bar says \(elsewhere.header) and the window \(elsewhere.window)")
        gtk_window_present(cast(composer.window))
        try FakeInput.focus(composer.window)
        try await until("the composer to be active") { gtk_window_is_active(cast(composer.window)) != 0 }
        gtk_widget_grab_focus(composer.urlEntry)
        gtk_editable_set_position(cast(composer.urlEntry), -1)
        await settle(composer.window)
        try FakeInput.press("x", in: composer.window)
        try FakeInput.press("y", in: composer.window)
        let typed = url + "xy"
        try await until("the keys to reach the URL") { string(gtk_editable_get_text(cast(composer.urlEntry))) == typed }
        let after = ComposerWords.title(method: composer.method, url: typed)
        let typing = titles()
        try require(
            typing.header == after && typing.window == before,
            "while typing in the URL, the header bar says \(typing.header) and the window \(typing.window)")
        try FakeInput.press("Tab", in: composer.window)
        try await until("the window's title to follow as the focus leaves the URL") { titles().window == after }
        note("typing in the URL: the header bar said “\(after)” at once, the window “\(before)” till the focus left")
    }

    /// Whether the keyboard's focus is on the composer's details' tab, in their header bar or under
    /// their pages.
    private func tabHasFocus(_ composer: ComposerWindow) -> Bool {
        guard let focus = gtk_root_get_focus(cast(composer.window)) else { return false }
        return [composer.details.switcher, composer.details.switcherBar].contains {
            focus == $0 || gtk_widget_is_ancestor(focus, $0) != 0
        }
    }

    /// Whether the keyboard's focus is on the composer's details' tab among `tabs` for the page
    /// that shows: a tab there that shows, and is checked.
    private func chosenTabHasFocus(_ composer: ComposerWindow, in tabs: Widget) -> Bool {
        guard let focus = gtk_root_get_focus(cast(composer.window)) else { return false }
        return gtk_widget_is_ancestor(focus, tabs) != 0 && gtk_widget_get_mapped(focus) != 0
            && gtk_widget_get_state_flags(focus).rawValue & GTK_STATE_FLAG_CHECKED.rawValue != 0
    }

    /// What has the composer's keyboard focus, for a step that failed: a tab of its details, which
    /// page's and where, or the widget's type.
    private func focusWords(_ composer: ComposerWindow) -> String {
        guard let focus = gtk_root_get_focus(cast(composer.window)) else { return "nothing" }
        let place =
            gtk_widget_is_ancestor(focus, composer.details.switcher) != 0
            ? "in the header bar"
            : gtk_widget_is_ancestor(focus, composer.details.switcherBar) != 0 ? "under the pages" : nil
        guard let place else { return typeName(raw(focus)) }
        let isChecked = gtk_widget_get_state_flags(focus).rawValue & GTK_STATE_FLAG_CHECKED.rawValue != 0
        let shows = gtk_widget_get_mapped(focus) != 0 ? "" : ", hidden"
        return (isChecked ? "the tab \(place)" : "another page's tab \(place)") + shows
    }

    /// What has the composer's keyboard focus, for a step that failed as it should have stayed on a
    /// widget: as ``focusWords(_:)`` has it, and for a widget that isn't a tab, where, in the
    /// response or the request.
    private func otherFocusWords(_ composer: ComposerWindow) -> String {
        guard let focus = gtk_root_get_focus(cast(composer.window)), !tabHasFocus(composer) else {
            return focusWords(composer)
        }
        let request = gtk_widget_get_ancestor(composer.urlEntry, adw_breakpoint_bin_get_type())
        let place =
            gtk_widget_is_ancestor(focus, composer.details.widget) != 0
            ? "in the response"
            : request.map { gtk_widget_is_ancestor(focus, $0) != 0 } == true
                ? "in the request" : "outside the request and the response"
        return "a \(typeName(raw(focus))) \(place)"
    }

    /// The composer at `width` pixels, as ``resizeWindow(_:to:text:)`` has it, but with the frame in
    /// which the response's breakpoint changes 700 ms slow, as on a slow computer: the next frame
    /// comes that much later than the change.
    private func resizeHeldUp(_ composer: ComposerWindow, to width: Int32) async throws {
        let bin = composer.details.widget
        let hold = HoldUp()
        // After the pane's own handlers, which note the change.
        hold.handler = connect(bin, "notify::current-breakpoint") {
            g_signal_handler_disconnect(raw(bin), hold.handler)
            hold.isHeld = true
            g_usleep(700_000)
        }
        defer {
            if !hold.isHeld {
                g_signal_handler_disconnect(raw(bin), hold.handler)
            }
        }
        try await resizeWindow(composer.window, to: width)
        try require(hold.isHeld, "at \(width) pixels, the response's breakpoint didn't change")
    }

    /// The live session's request `id`, once it's answered or failed.
    private func finishedRequest(_ id: ExchangeID) async throws -> Exchange {
        let session = try await session()
        let deadline = monotonicMicroseconds() + 5_000_000
        while monotonicMicroseconds() < deadline {
            if let summary = await session.rows([id]).first, summary.state.isFinished {
                return try await session.details(id).exchange
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        throw Failure("request #\(id.rawValue) wasn't answered within 5 s")
    }

    /// A composer on `draft`, as Edit and Resend… opens one, the live window's.
    private func openComposer(_ draft: RequestDraft) async throws -> ComposerWindow {
        let composer = ComposerWindow(app: app, draft: draft)
        app.addSecondary(composer)
        composer.present()
        try await until("the composer to show") { gtk_widget_get_mapped(composer.window) != 0 }
        await settle(composer.window)
        return composer
    }

    /// Closes `composer` with Ctrl+W.
    private func close(_ composer: ComposerWindow) async throws {
        try FakeInput.press("Control_L", "w", in: composer.window)
        try await until("Ctrl+W to close the composer") {
            !self.secondaries(ComposerWindow.self).contains { $0 === composer }
        }
    }

    /// A body that isn't text: what it is, sent as it was; Remove Body leaves an empty one to write.
    /// A gRPC frame, UTF-8 but with NULs, and JSON on one line, too big to edit, are kept as they
    /// came too, and sent byte for byte.
    private func checkBinaryBody(to server: TestServer) async throws {
        let bytes = Data([0x00, 0x01, 0xFE, 0xFF])
        let composer = try await openComposer(RequestDraft(method: "PUT", url: server.url(.ok), body: bytes))
        let note = string(gtk_label_get_text(cast(composer.binaryNote))) ?? ""
        try require(
            note == ComposerWords.binaryBody(4)
                && string(gtk_stack_get_visible_child_name(cast(composer.bodyStack))) == "binary",
            "a body that isn't text shows “\(note)”")
        try require(composer.method == "PUT", "the composer's method is \(composer.method)")
        emit(raw(composer.sendButton), "clicked")
        try await until("the body to be sent") { composer.sent != nil }
        let exchange = try await finishedRequest(try present(composer.sent, "nothing was sent"))
        try require(exchange.requestBody == bytes, "the body went as \(Array(exchange.requestBody))")
        emit(raw(composer.removeBodyButton), "clicked")
        try require(
            string(gtk_stack_get_visible_child_name(cast(composer.bodyStack))) == "text" && composer.bodyText.isEmpty
                && composer.draft.body.isEmpty,
            "Remove Body left \(composer.draft.body.count) bytes")
        try await close(composer)
        self.note("a body that isn't text: “\(note)”, sent as it was; Remove Body leaves it empty")

        // A gRPC frame: UTF-8, but its NULs would end the text in a text buffer, so it's kept.
        let frame = Data([0x00, 0x00, 0x00, 0x00, 0x05, 0x0A, 0x03, 0x61, 0x62, 0x63])
        let said = try await checkKeptBody(frame, ComposerWords.binaryBody(frame.count), "a gRPC frame", to: server)
        self.note("a gRPC frame, UTF-8 with NULs: “\(said)”, sent byte for byte")
        // JSON on one line, 1 MB: more than a text view lays out without keeping the window waiting.
        let json = Data(("{\"days\":[" + (1...80_000).map { #"{"n":\#($0)}"# }.joined(separator: ",") + "]}").utf8)
        let big = try await checkKeptBody(json, ComposerWords.bigBody(json.count), "JSON on one line", to: server)
        self.note("JSON on one line, \(BodyWords.bytes(json.count)): “\(big)”, sent byte for byte")
    }

    /// A composer on `body`, which keeps it as it came, saying `words`, and sends it byte for byte.
    /// What it says.
    private func checkKeptBody(_ body: Data, _ words: String, _ what: String, to server: TestServer) async throws
        -> String
    {
        let composer = try await openComposer(RequestDraft(method: "POST", url: server.url(.ok), body: body))
        let said = string(gtk_label_get_text(cast(composer.binaryNote))) ?? ""
        try require(
            said == words && string(gtk_stack_get_visible_child_name(cast(composer.bodyStack))) == "binary"
                && composer.bodyText.isEmpty,
            "\(what) shows “\(said)”")
        emit(raw(composer.sendButton), "clicked")
        try await until("\(what) to be sent") { composer.sent != nil }
        let sent = try await finishedRequest(try present(composer.sent, "nothing was sent"))
        try require(sent.requestBody == body, "\(what) went as \(sent.requestBody.count) other bytes")
        try await close(composer)
        return said
    }

    /// A body with \r\n line ends goes as it came, and edited, with \r\n throughout, though Enter
    /// types \n; a method the composer doesn't offer, the draft's own, comes first.
    private func checkLineEnds(to server: TestServer) async throws {
        let body = "line one\r\nline two\r\n"
        let draft = RequestDraft(method: "PROPFIND", url: server.url(.ok), body: Data(body.utf8))
        let composer = try await openComposer(draft)
        try require(
            composer.methods.first == "PROPFIND" && composer.method == "PROPFIND",
            "the composer offers \(composer.methods), \(composer.method) chosen")
        emit(raw(composer.sendButton), "clicked")
        try await until("the body to be sent") { composer.sent != nil }
        let first = try await finishedRequest(try present(composer.sent, "nothing was sent"))
        try require(first.requestBody == Data(body.utf8), "untouched, it went as \(Array(first.requestBody))")
        var end = GtkTextIter()
        gtk_text_buffer_get_end_iter(composer.bodyBuffer, &end)
        gtk_text_buffer_insert(composer.bodyBuffer, &end, "line three\n", -1)
        let before = composer.sent
        emit(raw(composer.sendButton), "clicked")
        try await until("the edited body to be sent") { composer.sent != nil && composer.sent != before }
        let second = try await finishedRequest(try present(composer.sent, "nothing was sent"))
        let expected = "line one\r\nline two\r\nline three\r\n"
        try require(
            second.requestBody == Data(expected.utf8) && second.request.method == "PROPFIND",
            "edited, it went as \(second.request.method) \(Array(second.requestBody))")
        try await close(composer)
        note("\\r\\n line ends: untouched, the body went as it came; edited, with \\r\\n throughout; PROPFIND first")
    }

    /// Narrowed until the response's tabs go under its pages, and widened again, a focus on its
    /// chosen page's tab goes with them, and one on a widget in its Overview page, or in its
    /// Response page, stays there, the tab's and Overview's also with the frame in which the tabs
    /// move 700 ms slow; and one in the request's URL stays there as its header rows go one over
    /// the other in the same frame, and back; narrow, the response's page comes over the request's as
    /// it's sent, and once you've gone back, Show Response, which shows only then, brings it again,
    /// its page's tab focused, also the first time since the composer narrowed from where the
    /// response's tabs were under its pages; at 360 pixels, with the text at 1 and 1.25, everything
    /// fits, each header's value under its name.
    private func checkNarrowComposer(_ composer: ComposerWindow, to server: TestServer) async throws {
        defer {
            gtk_settings_reset_property(gtk_settings_get_default(), "gtk-xft-dpi")
            gtk_window_set_default_size(cast(composer.window), 1180, 760)
        }
        try require(
            gtk_widget_get_visible(composer.responseButton) == 0,
            "with the response beside the request, Show Response shows")
        // At 1180 pixels the response's tabs are in its header bar. At 1000 the response is beside
        // the request, its tabs under its pages, and a focus on its tab goes with them, and back
        // again as it widens; over the request, at 700, they're back in its header bar. With Timing
        // chosen, a focus GTK or libadwaita leaves on another page's tab fails the step.
        let details = composer.details
        details.show(page: .timing)
        await settle(composer.window)
        try require(
            adw_breakpoint_bin_get_current_breakpoint(cast(details.widget)) == nil && details.focusTab()
                && chosenTabHasFocus(composer, in: details.switcher),
            "at 1180 pixels, the response's tab in its header bar doesn't take the focus")
        try await resizeWindow(composer.window, to: 1000)
        try require(
            adw_navigation_split_view_get_collapsed(composer.split) == 0
                && adw_breakpoint_bin_get_current_breakpoint(cast(details.widget)) == details.narrow,
            "at 1000 pixels, the response isn't beside the request with its tabs under its pages")
        try require(
            chosenTabHasFocus(composer, in: details.switcherBar),
            "as the composer narrowed, the focus on the response's Timing tab went to \(focusWords(composer)), "
                + "not its tab under the pages")
        try await resizeWindow(composer.window, to: 1180)
        try require(
            adw_breakpoint_bin_get_current_breakpoint(cast(details.widget)) == nil,
            "at 1180 pixels again, the response's tabs aren't in its header bar")
        try require(
            chosenTabHasFocus(composer, in: details.switcher),
            "as the composer widened, the focus on the response's Timing tab went to \(focusWords(composer)), "
                + "not its tab in the header bar")
        // And so once more with the frame in which the tabs move 700 ms slow.
        try await resizeHeldUp(composer, to: 1000)
        try require(
            chosenTabHasFocus(composer, in: details.switcherBar),
            "as the composer narrowed, that frame slow, the focus on the response's Timing tab went to "
                + "\(focusWords(composer)), not its tab under the pages")
        try await resizeHeldUp(composer, to: 1180)
        try require(
            chosenTabHasFocus(composer, in: details.switcher),
            "as the composer widened, that frame slow, the focus on the response's Timing tab went to "
                + "\(focusWords(composer)), not its tab in the header bar")
        // A focus in a page, rather than on a tab, stays on its widget as the tabs move either way:
        // Overview's first widget that takes it, also with the frame in which the tabs move 700 ms
        // slow, and Response's.
        var kept: [String] = []
        for page in [DetailsPane.Page.overview, .response] {
            details.show(page: page)
            try await until("the response's \(page.title) page") { details.isBuilt(page) }
            await settle(composer.window)
            let box = try present(details.contents[page], "the response's \(page.title) page has no box")
            let first = try present(
                DetailsPane.focusables(in: box).first { gtk_widget_get_mapped($0) != 0 },
                "the response's \(page.title) page has nothing that takes the focus")
            gtk_widget_grab_focus(first)
            await settle(composer.window)
            let focus = try present(gtk_root_get_focus(cast(composer.window)), "nothing has the composer's focus")
            try require(
                gtk_widget_is_ancestor(focus, box) != 0,
                "the response's \(page.title) page's \(typeName(raw(first))) doesn't take the focus")
            let name = "the \(typeName(raw(focus))) in the response's \(page.title) page"
            var ways: [(Int32, String, Bool)] = [(1000, "narrowed", false), (1180, "widened", false)]
            if page == .overview {
                ways += [(1000, "narrowed, that frame slow,", true), (1180, "widened, that frame slow,", true)]
            }
            for (width, way, isLate) in ways {
                if isLate {
                    try await resizeHeldUp(composer, to: width)
                } else {
                    try await resizeWindow(composer.window, to: width)
                }
                let isNarrow = adw_breakpoint_bin_get_current_breakpoint(cast(details.widget)) == details.narrow
                try require(
                    isNarrow == (width == 1000),
                    "at \(width) pixels, the response's tabs are \(isNarrow ? "under its pages" : "in its header bar")")
                try require(
                    gtk_root_get_focus(cast(composer.window)) == focus,
                    "as the composer \(way) to \(width) pixels, the focus on \(name) went to "
                        + otherFocusWords(composer))
            }
            kept.append(name)
        }
        // And one in the request's URL as its header rows go one over the other at 1000 pixels and
        // back at 1180, in the frame in which the response's tabs move.
        gtk_widget_grab_focus(composer.urlEntry)
        await settle(composer.window)
        let url = try present(gtk_root_get_focus(cast(composer.window)), "nothing has the composer's focus")
        try require(
            gtk_widget_is_ancestor(url, composer.urlEntry) != 0,
            "the URL doesn't take the focus: the \(typeName(raw(url))) has it")
        let row = try present(composer.headerRows.first, "the composer has no headers")
        for (width, way) in [(Int32(1000), "narrowed"), (1180, "widened")] {
            try await resizeWindow(composer.window, to: width)
            let isNarrow = gtk_orientable_get_orientation(cast(row.box)) == GTK_ORIENTATION_VERTICAL
            try require(
                isNarrow == (width == 1000),
                "at \(width) pixels, a header's value is \(isNarrow ? "under" : "beside") its name")
            try require(
                gtk_root_get_focus(cast(composer.window)) == url,
                "as the composer \(way) to \(width) pixels, the focus on the \(typeName(raw(url))) in the URL went to "
                    + otherFocusWords(composer))
        }
        details.show(page: .overview)
        await settle(composer.window)
        details.focusTab()
        try await resizeWindow(composer.window, to: 1000)
        try await resizeWindow(composer.window, to: 700)
        try require(adw_navigation_split_view_get_collapsed(composer.split) != 0, "at 700 pixels, the pages are beside")
        adw_navigation_split_view_set_show_content(composer.split, 0)
        await settle(composer.window)
        // The first Show Response since gives the focus to the tab that shows there.
        gtk_widget_grab_focus(composer.responseButton)
        try FakeInput.press("space", in: composer.window)
        try await until("Show Response to bring the response's page") {
            adw_navigation_split_view_get_show_content(composer.split) != 0
        }
        await settle(composer.window)
        let firstFocus = gtk_root_get_focus(cast(composer.window))
        try require(
            tabHasFocus(composer) && firstFocus.map { gtk_widget_get_mapped($0) != 0 } == true,
            "the first Show Response since the composer narrowed gives the focus to "
                + (firstFocus.map { typeName(raw($0)) } ?? "nothing") + ", not the page's tab")
        adw_navigation_split_view_set_show_content(composer.split, 0)
        await settle(composer.window)
        let before = composer.sent
        emit(raw(composer.sendButton), "clicked")
        try await until("the response's page to come over the request's") {
            composer.sent != before && adw_navigation_split_view_get_show_content(composer.split) != 0
        }
        await settle(composer.window)
        var pictures = [try await picturesInBothStyles(of: composer.window, settling: composer.window, "composer-700")]
        // Back on the request's page, the last response is a button away.
        adw_navigation_split_view_set_show_content(composer.split, 0)
        await settle(composer.window)
        try require(
            gtk_widget_get_mapped(composer.responseButton) != 0,
            "back on the request's page, Show Response doesn't show")
        emit(raw(composer.responseButton), "clicked")
        try await until("Show Response to bring the response's page back, its tab focused") {
            adw_navigation_split_view_get_show_content(composer.split) != 0 && self.tabHasFocus(composer)
        }
        adw_navigation_split_view_set_show_content(composer.split, 0)
        await settle(composer.window)
        for text in [1.0, 1.25] {
            try await resizeWindow(composer.window, to: 360, text: text)
            let fit = contentFits(composer.window)
            try require(
                fit.fits, "at 360 pixels, with the text at \(text), the composer needs \(fit.needs) of \(fit.has)")
            let row = try present(composer.headerRows.first, "the composer has no headers")
            try require(
                gtk_orientable_get_orientation(cast(row.box)) == GTK_ORIENTATION_VERTICAL,
                "at 360 pixels, a header's value is beside its name")
            let name = text == 1 ? "composer-360" : "composer-360-text-1.25"
            pictures.append(try await picturesInBothStyles(of: composer.window, settling: composer.window, name))
        }
        note(
            "narrow: from 1180 pixels to 1000 and back, a focus on the response's Timing tab goes with the tabs, "
                + "under its pages and back in its header bar, also with the frame in which they move 700 ms "
                + "slow, and one on \(kept.joined(separator: " and on ")) stays there, the first also with that "
                + "frame slow, and one on the \(typeName(raw(url))) in the URL, as the header rows narrow and widen; "
                + "from 1000 to 700, the first Show Response gives the focus to the tab in the header bar; "
                + "at 700, Send brings the response over the request, and Show Response brings it back; "
                + "at 360 it fits; "
                + pictures.joined(separator: ", "))
    }
}

/// A frame slowed as a breakpoint changes: its handler's ID, and whether it was.
@MainActor
private final class HoldUp {
    var handler: UInt = 0
    var isHeld = false
}
