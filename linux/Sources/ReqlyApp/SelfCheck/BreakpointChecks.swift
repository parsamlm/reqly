import CGio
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

    /// Toasts that slide past one another, in a copy of Reqly that the breakpoints part starts
    /// with the memory it frees poisoned: see ``checkToastSlides()``.
    static let toastSlidesParts: [Part] = [
        Part(name: "toast-slides", seconds: 30) { try await $0.checkToastSlides() }
    ]

    /// Breakpoints made in their editor hold requests and responses through Reqly. A request sent
    /// from the composer, held: its row selected and the paused editor in the live window's
    /// details, with its banner, its line, its fields and its headers; the same edit in the
    /// composer's response: a header added there shows here, marked "Changed" for screen readers too,
    /// a header removed there goes here, a body typed there shows here once the typing stops, and a
    /// focus on a header's value there stays as its tabs go under its pages at 1000 pixels and back
    /// at 1180, a header added here meanwhile shown there once the focus leaves, and one here as the
    /// live window's own breakpoints change, beside the list and over it; a bad URL's problem in
    /// both; Continue with Ctrl+Return and an edited URL, and both editors go.
    /// A held response, its status and body changed; a request and then its response held, the
    /// keyboard's focus going from the request's editor to the response's and on to the page's tab,
    /// and Tab from the heading's last button then reaching the page, going to the editor of one
    /// that pauses while it's in the page, staying where it was as another pauses, and going to its
    /// editor with a toast's Show; Cancel Request; two held, each shown in turn, the banner saying
    /// two are held; one hidden by the search, shown at once; Continue All, with Ctrl+Alt+Return
    /// from the composer's window; Clear while held, the editor gone within 8 s, as Windows checks;
    /// a narrow window's banner and Show; a pause said once in the live window, under About too;
    /// Show in a toast in About over the live window, which closes About and gives the editor the
    /// focus; in Settings with Add Reverse Proxy's editor open, which leaves Settings and what you
    /// typed alone, in Settings showing what a removal of the certificate left, which stays too,
    /// and in About over Settings, which closes About only, the editor having the focus once
    /// Settings closes; a notification's click while Rename… asks for a device's name, the editor
    /// having the focus once the question closes; a toast in Rules, Devices, a composer and the
    /// script editor, kept up while a screen reader runs, and gone as its request goes on; and
    /// capturing stopped with a request held, as the live window hides. GTK warns of nothing
    /// meanwhile, but for its known complaint as Settings, which Reqly keeps, opens again after
    /// another window was the one you're in and a screen reader read Reqly's windows, as before
    /// About over Settings. First, toasts that slide past one another, in a copy of Reqly whose
    /// freed memory is poisoned, which says why it crashed, if it does, where the same toasts later
    /// in this run
    /// would end it.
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
        // When the step that opens Settings opened it, by the clock GLib's messages give: GTK
        // complains as Settings, which Reqly keeps, opens again after another window was the one
        // you're in and a screen reader read Reqly's windows, as parts before this one have it in
        // the whole self-check, and as About over Settings' step has it.
        var settingsOpened: ClosedRange<String>?
        do {
            let steps: [(String, () async throws -> Void)] = [
                ("toasts that slide, in a copy", { try await self.checkToastSlidesInACopy() }),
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
                ("said once in the live window", { try await self.checkSaidOnce(traffic) }),
                ("Show in a toast in About", { try await self.checkShowInADialog(traffic) }),
                (
                    "Show in a toast in Settings",
                    { settingsOpened = try await self.checkShowUnderSettings(traffic, holding: .editor) }
                ),
                (
                    "Show in a toast in Settings, with what a removal left",
                    { settingsOpened = try await self.checkShowUnderSettings(traffic, holding: .whatsLeft) }
                ),
                (
                    "Show in a toast in About over Settings",
                    { settingsOpened = try await self.checkShowUnderSettings(traffic, holding: .aboutOver) }
                ),
                ("a notification's click under Rename…", { try await self.checkClickUnderRename(traffic) }),
                ("held while another window is in front", { try await self.checkHeldBehind(traffic) }),
                ("capturing stopped while held", { try await self.checkStopWhileHeld(traffic) }),
            ]
            for (name, step) in steps {
                settingsOpened = nil
                try await withoutGTKWarnings(name, settingsOpened: { settingsOpened }, step)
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

    /// The live window's paused editor, once its details show `id` held. Fails at once once `id`
    /// is held no more, as when its app gave up waiting for an answer, rather than wait out the
    /// part for an editor that won't show.
    private func liveEditor(of id: ExchangeID) async throws -> PausedEditor {
        let details = window.details
        var isHeld = true
        try await until("the live window's details to show the paused editor of #\(id.rawValue)") {
            isHeld = self.model.paused.contains { $0.id == id }
            return !isHeld || details.shown == id && (details.pausedEditor as? PausedEditor)?.id == id
        }
        try require(
            isHeld,
            "#\(id.rawValue) went on before the live window's details showed its paused editor: its app may have "
                + "given up waiting for it")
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
        try await checkAnEditorsFocusAsTheWindowChanges(live: live, other: other)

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

    /// A focus on a header's value in the live window's editor stays there as the window's own
    /// breakpoints change while the details' doesn't, though GTK and libadwaita take it out of the
    /// editor for a frame each time: beside the list, with the text at 0.8, its 1400 sp one at
    /// 1080 pixels and back at 1180; and over the list, its 640 sp one at 620 and back at 700, and
    /// its 760 sp one at 800 and back. A header added in the composer's editor meanwhile, which
    /// takes the live window's header rows away as it shows, shows there once the focus leaves.
    private func checkAnEditorsFocusAsTheWindowChanges(live: PausedEditor, other: PausedEditor) async throws {
        let window = window
        let details = window.details
        let settings = gtk_settings_get_default()
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        let showsContent = adw_navigation_split_view_get_show_content(window.inner)
        defer {
            gtk_settings_reset_property(settings, "gtk-xft-dpi")
            adw_navigation_split_view_set_show_content(window.inner, showsContent)
            gtk_window_set_default_size(cast(window.window), width, height)
        }
        let names = [
            (window.listNarrows, "1400 sp"), (window.detailsOver, "1100 sp"), (window.sidebarFolds, "760 sp"),
            (window.columnsGo, "640 sp"), (window.headerNarrows, "520 sp"), (window.sizeGoes, "400 sp"),
        ]
        let name = { (breakpoint: OpaquePointer?) in names.first { $0.0 == breakpoint }?.1 ?? "none" }
        // Each width after the first changes the window's breakpoint, and only the window's.
        typealias Width = (pixels: Int32, breakpoint: OpaquePointer?)
        let layouts: [(text: Double, isOver: Bool, widths: [Width])] = [
            (0.8, false, [(1180, nil), (1080, window.listNarrows), (1180, nil)]),
            (
                1, true,
                [
                    (700, window.sidebarFolds), (620, window.columnsGo), (700, window.sidebarFolds),
                    (800, window.detailsOver), (700, window.sidebarFolds),
                ]
            ),
        ]
        gtk_window_present(cast(window.window))
        for layout in layouts {
            let place = layout.isOver ? "over the list" : "beside the list, the text at \(layout.text)"
            try await resizeWindow(window.window, to: layout.widths[0].pixels, text: layout.text)
            if layout.isOver {
                window.openDetails()
            }
            try await until("the live window's editor to show \(place)", seconds: 5) {
                gtk_widget_get_mapped(live.widget) != 0 && window.detailsAreOver == layout.isOver
            }
            await settle()
            let current = { adw_application_window_get_current_breakpoint(cast(window.window)) }
            let tabsUnder = { adw_breakpoint_bin_get_current_breakpoint(cast(details.widget)) == details.narrow }
            try require(
                current() == layout.widths[0].breakpoint,
                "at \(layout.widths[0].pixels) px, \(place), the window's breakpoint is \(name(current()))")
            let wereUnder = tabsUnder()
            let row = try present(live.headerWidgets.last, "the live window's editor has no headers")
            gtk_widget_grab_focus(row.value)
            await settle()
            let focus = try present(gtk_root_get_focus(cast(window.window)), "nothing has the live window's focus")
            g_object_ref(raw(focus))
            defer { g_object_unref(raw(focus)) }
            try require(
                focus == row.value || gtk_widget_is_ancestor(focus, row.value) != 0,
                "a header's value in the live window's editor doesn't take the focus: the \(typeName(raw(focus))) "
                    + "has it")
            let count = live.headerWidgets.count
            emit(raw(other.addHeaderButton), "clicked")
            await settle()
            try require(
                other.headerWidgets.count == count + 1 && live.headerWidgets.count == count,
                "with Add Header in the composer's editor, it has \(other.headerWidgets.count) headers, and the live "
                    + "window's, the focus in it, \(live.headerWidgets.count), not \(count + 1) and \(count)")
            for shown in layout.widths.dropFirst() {
                try await resizeWindow(window.window, to: shown.pixels, text: layout.text)
                try require(
                    current() == shown.breakpoint && tabsUnder() == wereUnder && window.detailsAreOver == layout.isOver,
                    "at \(shown.pixels) px, the window's breakpoint is \(name(current())), not \(name(shown.breakpoint)), "
                        + "the details' tabs are \(tabsUnder() ? "under" : "above") the pages, and the details are "
                        + "\(window.detailsAreOver ? "over" : "beside") the list")
                let now = gtk_root_get_focus(cast(window.window))
                try require(
                    now == focus && live.headerWidgets.count == count,
                    "at \(shown.pixels) px, \(place), the focus on a header's value in the live window's editor went to "
                        + "\(now.map { typeName(raw($0)) } ?? "nothing"), and the editor has \(live.headerWidgets.count) "
                        + "headers, not \(count)")
            }
            gtk_widget_grab_focus(details.menuButton)
            try await until("the live window's editor to show the added header once the focus left it", seconds: 3) {
                live.headerWidgets.count == count + 1
            }
            let added = try present(other.headerWidgets.last, "the composer's editor has no headers")
            emit(raw(added.remove), "clicked")
            try await until("the added header to go from both editors", seconds: 3) {
                live.headerWidgets.count == count && other.headerWidgets.count == count
            }
        }
        note(
            "held: a focus on a header's value in the live window's editor stays there as the window's 1400 sp "
                + "breakpoint changes beside the list, the text at 0.8, and its 640 sp and 760 sp ones over the list, "
                + "a header added in the composer's meanwhile shown once it leaves")
        // Back under the list first: libadwaita warns of a shadow it draws as they go, with no size,
        // as the window widens meanwhile.
        adw_navigation_split_view_set_show_content(window.inner, showsContent)
        await settle()
        gtk_settings_reset_property(settings, "gtk-xft-dpi")
        gtk_window_set_default_size(cast(window.window), width, height)
        try await until("the details to show beside the list again", seconds: 5) {
            gtk_widget_get_width(window.window) > width - 20
                && adw_navigation_split_view_get_collapsed(window.inner) == 0
        }
        await settle()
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

    // MARK: - Said once

    /// A request that pauses while the live window is the one you're in is said once by Reqly,
    /// by its paused editor as its row is selected: not by the list's banner a moment before; nor,
    /// in a window whose details show another request over the list, by a toast there too, as the
    /// paused editor takes that request's place. Under a dialog, such as About, it's said once by
    /// its editor, which shows behind it, as the Mac's window shows it under a sheet, with no toast
    /// and no notification. While the details over the list show another held request's editor, a
    /// toast says it, with Show, and the list's banner, out of view, says nothing. Two that pause
    /// together over the list are each said once: the second by its editor, as its row takes the
    /// first's place, and the first by a toast; or, when the first's row showed before the second
    /// paused, the first by its editor and the second by a toast, which the note says. What's
    /// counted is what Reqly says: a screen reader may also read the held row as it's selected, as
    /// Orca 48 and 50 do, which says where it is in the list.
    private func checkSaidOnce(_ traffic: Traffic) async throws {
        let session = try await session()
        let port = traffic.server.port
        let title = "Request paused by breakpoint “Held”"
        var toasted = false
        var notified = false
        // Whether the editor showed the latest to pause, as they paused together.
        var editorShowsTheLatest = false
        // What screen readers hear as each of `paths` pauses in turn, each shown by its editor or
        // said by a toast, and whether a toast showed in the live window, or a notification went;
        // or, `together`, as they're sent at once, one shown by its editor, and the others said by
        // a toast.
        func heardAsTheyPause(_ paths: [String], together: Bool = false) async throws -> [String] {
            var failure: (any Error)?
            let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 5) {
                do {
                    var pending: [Task<ProxyClient.Response, any Error>] = []
                    for path in paths {
                        pending.append(self.sending(traffic.client, "http://127.0.0.1:\(port)\(path)"))
                        guard !together else { continue }
                        let paused = try await self.held(path) { $0.edit.url.hasSuffix(path) }
                        try await self.until("\(path)'s editor to show, or a toast") {
                            let shown = (self.window.details.pausedEditor as? PausedEditor).map {
                                $0.id == paused.id && gtk_widget_get_mapped($0.widget) != 0
                            }
                            return shown == true || self.toastWords(in: self.window.window).contains(title)
                        }
                    }
                    if together {
                        try await self.until("\(paths.joined(separator: " and ")) to pause, one in its editor") {
                            let held = Set(self.model.paused.map(\.id))
                            let shown = (self.window.details.pausedEditor as? PausedEditor).map {
                                held.contains($0.id) && gtk_widget_get_mapped($0.widget) != 0
                            }
                            return self.model.paused.count == paths.count && shown == true
                        }
                        editorShowsTheLatest =
                            (self.window.details.pausedEditor as? PausedEditor)?.id == self.model.paused.last?.id
                    }
                    // What it says as it shows comes a moment after.
                    try? await Task.sleep(for: .milliseconds(600))
                    toasted = self.toastWords(in: self.window.window).contains(title)
                    notified = self.app.notified.contains { $0.title == title }
                    await session.continueAllPaused()
                    for request in pending {
                        _ = try await request.value
                    }
                } catch {
                    failure = error
                }
            }
            if let failure {
                throw failure
            }
            return heard.compactMap(\.detail).filter { $0.localizedCaseInsensitiveContains("paused") }
        }
        gtk_window_present(cast(window.window))
        try FakeInput.focus(window.window)
        try await until("the live window in front") { gtk_window_is_active(cast(self.window.window)) != 0 }
        await settle()
        let beside = try await heardAsTheyPause(["/held/said"])
        try require(
            beside == [title] && !toasted, "as a request paused, the live window said \(beside), toasted: \(toasted)")
        window.showAbout()
        try await until("About to open over the live window") {
            self.window.about.map { visibleDialog(over: self.window.window) == $0 && gtk_widget_get_mapped($0) != 0 }
                ?? false
        }
        await settle()
        let underAbout = try await heardAsTheyPause(["/held/said-under-about"])
        adw_dialog_close(cast(window.about))
        try await until("About to close") { self.window.about == nil }
        await settle()
        try require(
            underAbout == [title] && !toasted && !notified,
            "as a request paused under About, the live window said \(underAbout), toasted: \(toasted), notified: "
                + "\(notified)")

        // The details over the list, showing a request that isn't held.
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        defer { gtk_window_set_default_size(cast(window.window), width, height) }
        gtk_window_set_default_size(cast(window.window), 900, height)
        try await until("the details to fold under the list") {
            adw_navigation_split_view_get_collapsed(self.window.inner) != 0
        }
        func showOverTheList() async throws {
            let other = try await newestRequest(session) { $0.state.isFinished }
            window.list.select(id: other.id)
            adw_navigation_split_view_set_show_content(window.inner, 1)
            try await until("the details to show another request over the list") {
                self.window.details.shown == other.id && gtk_widget_get_mapped(self.window.listPane) == 0
            }
            await settle()
        }
        try await showOverTheList()
        let over = try await heardAsTheyPause(["/held/said-over"])
        try require(
            over == [title] && !toasted,
            "as a request paused with another's details over the list, the live window said \(over), toasted: "
                + "\(toasted)")
        // And over another held request's editor.
        try await showOverTheList()
        let overHeld = try await heardAsTheyPause(["/held/said-first", "/held/said-second"])
        adw_navigation_split_view_set_show_content(window.inner, 0)
        await settle()
        try require(
            overHeld.count == 2 && overHeld[0] == title && overHeld[1] != title && overHeld[1].contains(title)
                && toasted,
            "as a request paused over another held request's editor, the live window said \(overHeld), toasted: "
                + "\(toasted)")
        // Two together over the list, the second taking the first's place as the row to select.
        try await showOverTheList()
        let together = try await heardAsTheyPause(["/held/said-burst-a", "/held/said-burst-b"], together: true)
        adw_navigation_split_view_set_show_content(window.inner, 0)
        await settle()
        let byToast = together.filter { $0 != title && $0.contains(title) }
        try require(
            together.count == 2 && together.filter { $0 == title }.count == 1 && byToast.count == 1 && toasted,
            "as two requests paused together with another's details over the list, the live window said \(together), "
                + "toasted: \(toasted)")
        note(
            "a pause in the live window, beside the list, under About too, and over it: said once by Reqly, "
                + "“\(title)”, by its editor, with no toast or notification under About; over another's editor, by a "
                + "toast: “\(overHeld[1])”; two together over the list, one by "
                + "its editor, one by a toast: "
                + (editorShowsTheLatest
                    ? "the second by its editor, as it took the first's place as the row to select"
                    : "the first by its editor, as its row showed before the second paused"))
    }

    // MARK: - Show in a dialog

    /// Show, in a toast in About over the live window, as a request pauses while the details over
    /// the list show another held request's editor: About closes, and the details show the paused
    /// editor, with the keyboard's focus, rather than select the request behind About, out of the
    /// keyboard's reach; and nothing says it again as About closes.
    private func checkShowInADialog(_ traffic: Traffic) async throws {
        let session = try await session()
        let port = traffic.server.port
        let details = window.details
        func liveFocusIsIn(_ widget: Widget) -> Bool {
            gtk_root_get_focus(cast(window.window)).map { window.isInside($0, widget) } ?? false
        }
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        defer { gtk_window_set_default_size(cast(window.window), width, height) }
        gtk_window_set_default_size(cast(window.window), 900, height)
        try await until("the details to fold under the list") {
            adw_navigation_split_view_get_collapsed(self.window.inner) != 0
        }
        gtk_window_present(cast(window.window))
        try FakeInput.focus(window.window)
        try await until("the live window in front") { gtk_window_is_active(cast(self.window.window)) != 0 }
        // Another request's details over the list, and About over them, before anything pauses, as
        // the apps wait 5 s at most for their answers.
        let other = try await newestRequest(session) { $0.state.isFinished }
        window.list.select(id: other.id)
        adw_navigation_split_view_set_show_content(window.inner, 1)
        try await until("the details to show another request over the list") {
            details.shown == other.id && gtk_widget_get_mapped(self.window.listPane) == 0
        }
        await settle()
        window.showAbout()
        try await until("About to open over the live window") {
            self.window.about.map { visibleDialog(over: self.window.window) == $0 && gtk_widget_get_mapped($0) != 0 }
                ?? false
        }
        await settle()
        let about = try present(window.about, "About didn't open")
        // The first shows in its editor, behind About, and the second, which pauses over it, in a
        // toast in About.
        let first = sending(traffic.client, "http://127.0.0.1:\(port)/held/show-first")
        let held1 = try await held("the first request") { $0.edit.url.hasSuffix("/held/show-first") }
        _ = try await liveEditor(of: held1.id)
        let second = sending(traffic.client, "http://127.0.0.1:\(port)/held/show-second")
        let held2 = try await held("the second request") { $0.edit.url.hasSuffix("/held/show-second") }
        let attention = Attention(paused: held2.id, held2.edit)
        try await until("the toast in About, with Show", seconds: 2) {
            self.toastWords(in: about).contains(attention.title)
                && RulesCheckKit.toastButton("Show", in: about) != nil
        }
        let show = try present(RulesCheckKit.toastButton("Show", in: about), "About's toast has no Show")
        emit(raw(show), "clicked")
        try await until("Show to close About, and give the second's editor the keyboard's focus", seconds: 3) {
            self.window.about == nil
                && (details.pausedEditor as? PausedEditor).map { $0.id == held2.id && liveFocusIsIn($0.widget) }
                    ?? false
        }
        // Where it stays, once the window is done with About's close.
        try? await Task.sleep(for: .milliseconds(400))
        let editor = try await liveEditor(of: held2.id)
        let focus = gtk_root_get_focus(cast(window.window)).map { typeName(raw($0)) } ?? "nothing"
        let staysInEditor = liveFocusIsIn(editor.widget)
        let saidAgain =
            toastWords(in: window.toasts).contains(attention.title) || app.notified.contains { $0.id == attention.id }
        await session.continueAllPaused()
        _ = try await first.value
        _ = try await second.value
        adw_navigation_split_view_set_show_content(window.inner, 0)
        await settle()
        try require(staysInEditor, "once Show closed About, the focus went on to \(focus), out of the editor")
        try require(!saidAgain, "as Show closed About, a toast or a notification said the request again")
        note(
            "Show in a toast in About, as a request paused over another's editor over the list: About closed, and "
                + "the request's editor had the focus, with nothing said again")
    }

    /// What Settings holds as Show is clicked in a toast over it: see
    /// ``checkShowUnderSettings(_:holding:)``.
    private enum SettingsHolds {
        /// Add Reverse Proxy's editor, open, with a server typed.
        case editor
        /// What a removal of the certificate left, on the HTTPS page, with the button that copies
        /// the commands that finish it.
        case whatsLeft
        /// About, over Settings, which holds nothing of yours.
        case aboutOver
    }

    /// Show, clicked, in a toast in a dialog whose closing would drop something of yours, as
    /// Settings with Add Reverse Proxy's editor open and a server typed, `.editor`, or showing on
    /// its HTTPS page what a removal of the certificate left, `.whatsLeft`, which goes as Settings
    /// opens again: Settings and what it holds stay, with the keyboard's focus, the request shows
    /// behind it, and once you close Settings, the request's editor has the focus. With About over
    /// Settings, `.aboutOver`, Show closes About, which drops nothing, and Settings under it stays
    /// the same way, Settings opening again after a composer was the window you're in and a screen
    /// reader read Reqly's windows, as under Orca. The editor is held for the whole step, with its
    /// rows, which a Show that closed Settings would free as it took the editor away. Gives when
    /// Settings opened, by the clock GLib's messages give.
    private func checkShowUnderSettings(_ traffic: Traffic, holding: SettingsHolds) async throws
        -> ClosedRange<String>?
    {
        let session = try await session()
        let port = traffic.server.port
        let details = window.details
        func liveFocusIsIn(_ widget: Widget) -> Bool {
            gtk_root_get_focus(cast(window.window)).map { window.isInside($0, widget) } ?? false
        }
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        defer { gtk_window_set_default_size(cast(window.window), width, height) }
        gtk_window_set_default_size(cast(window.window), 900, height)
        try await until("the details to fold under the list") {
            adw_navigation_split_view_get_collapsed(self.window.inner) != 0
        }
        if holding == .aboutOver {
            // Another of Reqly's windows the one you're in, and a screen reader reading Reqly's
            // windows once you're back, as parts before this one do in the whole self-check, and
            // as Orca does: then GTK complains as Settings opens again, which the step lets pass.
            let composer = try await openComposer(RequestDraft(url: "https://"))
            defer { destroy(composer) }
            try FakeInput.focus(composer.window)
            try await until("the composer in front") { gtk_window_is_active(cast(composer.window)) != 0 }
            try await close(composer)
        }
        gtk_window_present(cast(window.window))
        try FakeInput.focus(window.window)
        try await until("the live window in front") { gtk_window_is_active(cast(self.window.window)) != 0 }
        // Another request's details over the list, and the dialogs over them, before anything
        // pauses, as the apps wait 5 s at most for their answers.
        let other = try await newestRequest(session) { $0.state.isFinished }
        window.list.select(id: other.id)
        adw_navigation_split_view_set_show_content(window.inner, 1)
        try await until("the details to show another request over the list") {
            details.shown == other.id && gtk_widget_get_mapped(self.window.listPane) == 0
        }
        await settle()
        if holding == .aboutOver {
            _ = try await AccessibilityTree.read()
        }
        let start = Self.time()
        _ = try await openSettingsPage(holding == .whatsLeft ? "https" : ConnectionsPage.name)
        // None if it went past midnight, where the times start again.
        let opening = start.flatMap { start in Self.time().flatMap { start <= $0 ? start...$0 : nil } }
        let settings = try present(window.settings, "Settings didn't open")
        let connections = try present(settings.connectionsPage, "Settings has no Connections page")
        let httpsPage = try present(settings.httpsPage, "Settings has no HTTPS page")
        let proxies = connections.reverseRows.count
        let typed = "http://127.0.0.1:\(port)/typed"
        let left =
            "You closed the password dialog, so these still trust Reqly's certificate: this computer's list of "
            + "certificates."
        var proxyEditor: ReverseProxyEditor?
        let dialog: Widget
        let tag: String
        let name: String
        switch holding {
        case .aboutOver:
            window.showAbout()
            let window = window
            try await until("About to open over Settings") {
                window.about.map { visibleDialog(over: window.window) == $0 && gtk_widget_get_mapped($0) != 0 } ?? false
            }
            await settle()
            dialog = try present(window.about, "About didn't open")
            (tag, name) = ("about-over-settings", "About over Settings")
        case .editor:
            connections.addReverseProxy()
            let editor = try await shownEditor(connections, ReverseProxyEditor.self)
            gtk_editable_set_text(cast(editor.serverRow), typed)
            proxyEditor = editor
            await settle()
            dialog = settings.dialog
            (tag, name) = ("settings-editor", "Settings")
        case .whatsLeft:
            httpsPage.showLeft(left, withCommands: true)
            try await until("what the removal left to show") { gtk_widget_get_mapped(httpsPage.removeLeft) != 0 }
            await settle()
            dialog = settings.dialog
            (tag, name) = ("settings-left", "Settings")
        }
        let first = sending(traffic.client, "http://127.0.0.1:\(port)/held/\(tag)-first")
        let held1 = try await held("the first request") { $0.edit.url.hasSuffix("/held/\(tag)-first") }
        _ = try await liveEditor(of: held1.id)
        let second = sending(traffic.client, "http://127.0.0.1:\(port)/held/\(tag)-second")
        let held2 = try await held("the second request") { $0.edit.url.hasSuffix("/held/\(tag)-second") }
        let attention = Attention(paused: held2.id, held2.edit)
        try await until("the toast in \(name), with Show", seconds: 2) {
            self.toastWords(in: dialog).contains(attention.title)
                && RulesCheckKit.toastButton("Show", in: dialog) != nil
        }
        let show = try present(RulesCheckKit.toastButton("Show", in: dialog), "the toast in \(name) has no Show")
        // Clicked as you would, once the toast has settled, rather than as its button's signal: the
        // click counts as yours, and a button you click may take the keyboard's focus.
        try? await Task.sleep(for: .milliseconds(750))
        try FakeInput.click(show)
        if holding == .aboutOver {
            try await until("Show to close About", seconds: 3) { self.window.about == nil }
        }
        // Long enough for Show to have closed Settings too, if it did.
        try? await Task.sleep(for: .milliseconds(400))
        let staysUp = settings.isShowing && visibleDialog(over: window.window) == settings.dialog
        let keepsEditor = holding != .editor || connections.editor === proxyEditor
        let keepsText = proxyEditor.map { SettingsSubpage.text($0.serverRow) == typed } ?? true
        let keepsWhatsLeft =
            holding != .whatsLeft
            || httpsPage.showsWhatsLeft && string(gtk_label_get_text(cast(httpsPage.removeNote))) == left
        let shownBehind = details.shown == held2.id && (details.pausedEditor as? PausedEditor)?.id == held2.id
        let focusInSettings = hasFocus(inside: settings.dialog)
        // As you close Settings, which drops the editor.
        if settings.isShowing {
            adw_dialog_close(cast(settings.dialog))
        }
        var focused = false
        do {
            try await until("the second's editor to have the keyboard's focus once Settings closed", seconds: 3) {
                focused =
                    !settings.isShowing
                    && (details.pausedEditor as? PausedEditor).map { $0.id == held2.id && liveFocusIsIn($0.widget) }
                        ?? false
                return focused
            }
        } catch {
            focused = false
        }
        // Where it stays, once the window is done with Settings' close.
        try? await Task.sleep(for: .milliseconds(400))
        let focus = gtk_root_get_focus(cast(window.window)).map { typeName(raw($0)) } ?? "nothing"
        let staysInEditor =
            (details.pausedEditor as? PausedEditor).map { $0.id == held2.id && liveFocusIsIn($0.widget) } ?? false
        let saidAgain =
            toastWords(in: window.toasts).contains(attention.title)
            || toastWords(in: settings.dialog).contains(attention.title)
            || app.notified.contains { $0.id == attention.id }
        let added = connections.reverseRows.count - proxies
        await session.continueAllPaused()
        _ = try await first.value
        _ = try await second.value
        adw_navigation_split_view_set_show_content(window.inner, 0)
        await settle()
        try require(staysUp, "Show in \(name) closed Settings, or left another dialog over the window")
        try require(keepsEditor, "Show in Settings closed Add Reverse Proxy's editor")
        try require(keepsText, "Show in Settings changed the server typed in Add Reverse Proxy's editor")
        try require(keepsWhatsLeft, "Show in Settings took away what the removal left")
        try require(added == 0, "Show in Settings added \(added) reverse proxies")
        try require(focusInSettings, "Show in \(name) took the keyboard's focus out of Settings, which stayed")
        try require(shownBehind, "Show in \(name) didn't show the second request's editor behind Settings")
        try require(focused, "once Settings closed, the focus went to \(focus), not the second request's editor")
        try require(staysInEditor, "once Settings closed, the focus went on to \(focus), out of the editor")
        try require(!saidAgain, "Show in \(name), or Settings' close, said the request again")
        let summary =
            switch holding {
            case .editor:
                "Show in a toast in Settings, with Add Reverse Proxy's editor open and a server typed: Settings, "
                    + "the editor and the server stayed, with the request behind them, and once Settings closed, the "
                    + "request's editor had the focus"
            case .whatsLeft:
                "Show in a toast in Settings, with what a removal left and Copy the commands on its HTTPS page: "
                    + "Settings and what the removal left stayed, with the request behind them, and once Settings "
                    + "closed, the request's editor had the focus"
            case .aboutOver:
                "Show in a toast in About over Settings: About closed, Settings stayed, with the request behind it, "
                    + "and once Settings closed, the request's editor had the focus"
            }
        note(summary)
        return opening
    }

    /// A notification's click while Rename… asks for a device's name over the live window, as a
    /// request pauses over another's editor over the list, which gets a notification, as the
    /// question has no toasts: the request shows behind the question, which stays, and once you
    /// close it, the request's editor has the keyboard's focus, rather than the sidebar, which the
    /// question gives it to as it closes only when nothing has taken it since.
    private func checkClickUnderRename(_ traffic: Traffic) async throws {
        let session = try await session()
        let port = traffic.server.port
        let details = window.details
        let sidebar = window.sidebar
        func editorHasFocus(_ id: ExchangeID) -> Bool {
            guard let editor = details.pausedEditor as? PausedEditor, editor.id == id else { return false }
            return gtk_root_get_focus(cast(window.window)).map { window.isInside($0, editor.widget) } ?? false
        }
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        defer { gtk_window_set_default_size(cast(window.window), width, height) }
        gtk_window_set_default_size(cast(window.window), 900, height)
        try await until("the details to fold under the list") {
            adw_navigation_split_view_get_collapsed(self.window.inner) != 0
        }
        gtk_window_present(cast(window.window))
        try FakeInput.focus(window.window)
        try await until("the live window in front") { gtk_window_is_active(cast(self.window.window)) != 0 }
        // Another request's details over the list, and the question over them, before anything
        // pauses, as the apps wait 5 s at most for their answers.
        let other = try await newestRequest(session) { $0.state.isFinished }
        window.list.select(id: other.id)
        adw_navigation_split_view_set_show_content(window.inner, 1)
        try await until("the details to show another request over the list") {
            details.shown == other.id && gtk_widget_get_mapped(self.window.listPane) == 0
        }
        await settle()
        // A device of a made-up sidebar event, which the session's next one takes away.
        let deviceID = "ip:192.0.2.31"
        let device = CoreInterface.Sidebar.DeviceRow(
            key: "device\u{1F}\(deviceID)", device: .device(deviceID), name: "Pixel Test", kind: .network, count: 1,
            apps: [], otherHosts: [])
        let computer = CoreInterface.Sidebar.DeviceRow(
            key: "device\u{1F}", device: .thisMac, count: 0, apps: [], otherHosts: [])
        window.model.receive(
            .sidebar(
                CoreInterface.Sidebar(
                    total: 1, pinned: 0, apps: [], hosts: [], devices: [computer, device], methods: [], sources: [])))
        await settle()
        sidebar.rename(device.key)
        let alert = try present(sidebar.renameAlert, "Rename… asked nothing")
        try await until("the Rename question over the live window") {
            visibleDialog(over: self.window.window) == alert && gtk_widget_get_mapped(alert) != 0
        }
        await settle()
        // The first shows in its editor, behind the question, and the second, which pauses over it,
        // in a notification.
        let first = sending(traffic.client, "http://127.0.0.1:\(port)/held/rename-first")
        let held1 = try await held("the first request") { $0.edit.url.hasSuffix("/held/rename-first") }
        _ = try await liveEditor(of: held1.id)
        let second = sending(traffic.client, "http://127.0.0.1:\(port)/held/rename-second")
        let held2 = try await held("the second request") { $0.edit.url.hasSuffix("/held/rename-second") }
        let attention = Attention(paused: held2.id, held2.edit)
        try await until("a notification for the second", seconds: 2) {
            self.app.notified.contains { $0.id == attention.id }
        }
        // Its click, as the desktop says it.
        app.show(attention, fromDesktop: true)
        try await until("the second's editor to show behind the question", seconds: 3) {
            details.shown == held2.id && (details.pausedEditor as? PausedEditor)?.id == held2.id
        }
        await settle()
        let staysUp = visibleDialog(over: window.window) == alert
        // As you close the question.
        adw_dialog_close(cast(alert))
        var focused = false
        do {
            try await until("the second's editor to have the keyboard's focus once the question closed", seconds: 3) {
                focused = sidebar.renameAlert == nil && editorHasFocus(held2.id)
                return focused
            }
        } catch {
            focused = false
        }
        // Where it stays, once the window is done with the question's close.
        try? await Task.sleep(for: .milliseconds(400))
        let current = gtk_root_get_focus(cast(window.window))
        let focus = current.map { typeName(raw($0)) } ?? "nothing"
        let place = (current.map { window.isInside($0, sidebar.widget) } ?? false) ? " in the sidebar" : ""
        let staysInEditor = editorHasFocus(held2.id)
        await session.continueAllPaused()
        _ = try await first.value
        _ = try await second.value
        adw_navigation_split_view_set_show_content(window.inner, 0)
        await settle()
        try require(staysUp, "the notification's click closed Rename…'s question, or put another dialog over it")
        try require(
            focused, "once the question closed, the focus went to \(focus)\(place), not the second request's editor")
        try require(staysInEditor, "once the question closed, the focus went on to \(focus)\(place), out of the editor")
        note(
            "a notification's click under Rename…, as a request paused over another's editor over the list: the "
                + "question stayed, with the request behind it, and once it closed, the request's editor had the focus")
    }
    // MARK: - Behind another window

    /// A request that pauses while another of Reqly's windows is the one you're in says so in a
    /// toast there, with Show: in Rules, Devices, a composer and the script editor. The toast goes
    /// as its request goes on, rather than after libadwaita's 5 s. While a screen reader runs, as
    /// the accessibility bus says, or as Orca run by a command does, a toast with a button stays
    /// until it's used or closed, or its request goes on, and one without, such as "Copied", still
    /// goes after 5 s; and a toast that comes meanwhile shows and is heard at once, over the one
    /// that stays, which shows again after it, while one without a button doesn't. While a dialog
    /// shows over the window, the toast is in the dialog, which has the keyboard, as Your Android
    /// App… over Devices, a rule's editor over Rules and Keyboard Shortcuts over the script editor
    /// before libadwaita 1.8 have toasts of their own, and once the dialog closes while the
    /// request is held, in the window, with none left in the dialog; and a notification says it
    /// over one that has none, as a body shown whole over a composer, with no toast under it.
    private func checkHeldBehind(_ traffic: Traffic) async throws {
        let port = traffic.server.port
        let rules = try await openRules(on: .script)
        let devices = try await openDevicesWindow()
        let composer = try await openComposer(RequestDraft(url: "https://"))
        defer { destroy(composer) }
        let before = Set(app.scriptEditors.map { ObjectIdentifier($0) })
        emit(raw(rules.addButton), "clicked")
        var found: ScriptEditor?
        try await until("the script editor to open") {
            found = self.app.scriptEditors.first { !before.contains(ObjectIdentifier($0)) }
            return found.map { gtk_widget_get_mapped($0.window) != 0 } ?? false
        }
        let editor = try present(found, "no script editor")
        await settle(editor.window)
        // Over each window you're in, the dialog that shows as its request pauses, if any, with
        // whether it has toasts of its own, how it closes, and the dialog once it has, if it's
        // kept.
        typealias Over = (
            open: () async throws -> (Widget, hasToasts: Bool), close: () async throws -> Void, kept: () -> Widget?
        )
        var whole: WholeBody?
        let overWindow: [String: Over] = [
            "Devices under Your Android App…": (
                open: {
                    devices.showAndroidApp()
                    try await self.until("Your Android App to open", seconds: 5) {
                        devices.androidApp?.isShowing == true
                    }
                    return (try self.present(devices.androidApp, "no Your Android App").dialog, true)
                },
                close: {
                    if let dialog = devices.androidApp?.dialog {
                        adw_dialog_close(cast(dialog))
                    }
                    try await self.until("Your Android App to close") { !showsDialog(devices.window) }
                },
                kept: { devices.androidApp?.dialog }
            ),
            "Rules under a rule's editor": (
                open: {
                    rules.choose(.breakpoint, showingPage: true)
                    rules.addRule()
                    try await self.until("a rule's editor to open", seconds: 5) {
                        rules.editor.map { visibleDialog(over: rules.window) == $0.dialog } ?? false
                    }
                    return (try self.present(rules.editor, "no rule's editor").dialog, true)
                },
                close: {
                    if let dialog = rules.editor?.dialog {
                        adw_dialog_close(cast(dialog))
                    }
                    try await self.until("the rule's editor to close") { rules.editor == nil }
                },
                kept: { nil }
            ),
            "a composer under a body shown whole": (
                open: {
                    // As Show Whole Body opens it.
                    let text = CodeText(text: "{\"held\": true}", tokens: [], isCode: true)
                    let shown = WholeBody(text, title: "Response Body", summary: "JSON") {}
                    whole = shown
                    shown.present(over: composer.window)
                    try await self.until("the body shown whole to open", seconds: 5) {
                        visibleDialog(over: composer.window) == shown.dialog
                    }
                    return (shown.dialog, false)
                },
                close: {
                    whole?.close()
                    try await self.until("the body shown whole to close") { !showsDialog(composer.window) }
                    whole = nil
                },
                kept: { nil }
            ),
            "the script editor under Keyboard Shortcuts": (
                open: {
                    ShortcutsDialog.present(over: editor.window)
                    try await self.until("Keyboard Shortcuts to open", seconds: 5) {
                        ShortcutsDialog.showing.map { visibleDialog(over: editor.window) == $0 } ?? false
                    }
                    let dialog = try self.present(ShortcutsDialog.showing, "no Keyboard Shortcuts")
                    // Reqly's own before libadwaita 1.8, and libadwaita's from then, which has none.
                    return (dialog, g_type_check_instance_is_a(cast(dialog), adw_preferences_dialog_get_type()) != 0)
                },
                close: {
                    if let dialog = ShortcutsDialog.showing {
                        adw_dialog_close(cast(dialog))
                    }
                    try await self.until("Keyboard Shortcuts to close") { !ShortcutsDialog.isShowing }
                },
                kept: { nil }
            ),
        ]
        let windows: [(String, Widget)] = [
            ("Rules", rules.window), ("Devices", devices.window), ("a composer", composer.window),
            ("the script editor", editor.window), ("Devices under Your Android App…", devices.window),
            ("Rules under a rule's editor", rules.window), ("a composer under a body shown whole", composer.window),
            ("the script editor under Keyboard Shortcuts", editor.window),
        ]
        var seen: [String] = []
        var byCommand = ""
        do {
            for (index, (name, shown)) in windows.enumerated() {
                if index == 1 {
                    byCommand = try await checkOrcaByCommand(rules)
                    try await setScreenReader(true)
                    let undo = try present(
                        DetailsBlocks.toast(RuleWords.deleted, from: rules.toasts, button: "Undo"), "no Undo toast")
                    let undoTimeout = DetailsBlocks.lastToastTimeout
                    DetailsBlocks.dismiss(undo)
                    DetailsBlocks.toast("Copied", from: rules.toasts)
                    let copiedTimeout = DetailsBlocks.lastToastTimeout
                    try require(
                        undoTimeout == 0 && copiedTimeout == 5,
                        "with a screen reader, Undo's toast shows for \(undoTimeout ?? 1), and Copied's for "
                            + "\(copiedTimeout ?? 0) s")
                }
                gtk_window_present(cast(shown))
                try FakeInput.focus(shown)
                try await until("\(name) in front") { gtk_window_is_active(cast(shown)) != 0 }
                await settle(shown)
                let over = try await overWindow[name]?.open()
                if over != nil {
                    await settle(shown)
                }
                // Where its toast shows: in the dialog over the window, which has the keyboard.
                let place = over?.0 ?? shown
                let path = "/held/behind-\(index)"
                let pending = sending(traffic.client, "http://127.0.0.1:\(port)\(path)")
                let paused = try await held(path) { $0.edit.url.hasSuffix(path) }
                let attention = Attention(paused: paused.id, paused.edit)
                let title = attention.title
                if over?.hasToasts ?? true {
                    try await until("the toast in \(name)", seconds: 2) { self.toastWords(in: place).contains(title) }
                    let timeout = DetailsBlocks.lastToastTimeout
                    let expected: UInt32 = ScreenReader.isRunning ? 0 : 5
                    try require(
                        DetailsBlocks.lastToastWords == title && timeout == expected,
                        "\(name)'s toast says \(DetailsBlocks.lastToastWords ?? "nothing"), for \(timeout ?? 1) s, "
                            + "not \(expected)")
                    try require(RulesCheckKit.toastButton("Show", in: place) != nil, "\(name)'s toast has no Show")
                    seen.append("\(name) \(timeout ?? 1) s")
                } else {
                    try await until("a notification, as \(name) has no toasts", seconds: 2) {
                        self.app.notified.contains { $0.id == attention.id }
                    }
                    try require(!toastWords(in: shown).contains(title), "\(name) has a toast under its dialog")
                    seen.append("\(name): a notification")
                }
                // Its toast goes with the dialog, and the window says it again, while it's held.
                if let over, over.hasToasts {
                    let toasts = try present(
                        app.secondaries.first { $0.window == shown }?.toasts, "\(name) has no toast overlay")
                    try await overWindow[name]?.close()
                    try await until("the toast in \(name)'s window once its dialog closed", seconds: 2) {
                        self.toastWords(in: toasts).contains(title)
                            && RulesCheckKit.toastButton("Show", in: toasts) != nil
                            && self.toastWords(in: shown).filter { $0 == title }.count == 1
                            && !(overWindow[name]?.kept().map { self.toastWords(in: $0).contains(title) } ?? false)
                    }
                    seen[seen.count - 1] += ", then in the window"
                }
                let live = try await liveEditor(of: paused.id)
                emit(raw(live.continueButton), "clicked")
                _ = try await pending.value
                try await until("\(name)'s toast or notification to go as its request went on", seconds: 2) {
                    !self.toastWords(in: shown).contains(title) && !self.app.notified.contains { $0.id == attention.id }
                }
                if !(over?.hasToasts ?? true) {
                    try await overWindow[name]?.close()
                }
                // Once its request has gone on, as its app waits only so long for an answer.
                if index == 1 {
                    try await checkToastOverAKeptOne(in: devices, beside: rules)
                }
            }
        } catch {
            try? await setScreenReader(false)
            throw error
        }
        try await setScreenReader(false)
        gtk_window_close(cast(rules.window))
        try await until("the Rules window to close, and the script editor with it") {
            self.app.rulesWindow == nil && self.app.scriptEditors.isEmpty
        }
        try await closeDevicesWindow()
        try await close(composer)
        gtk_window_present(cast(window.window))
        try FakeInput.focus(window.window)
        await settle()
        note(
            "held behind another window: a toast with Show, or a notification, gone as its request went on, in "
                + "\(seen.joined(separator: ", "))"
                + " (0 s: until it's used or closed, with a screen reader); Undo's 0 s and Copied's 5 s with one; "
                + "Copied shown and heard at once over Undo's kept toast in Devices, which came back after it, and "
                + "Copied not, once a device's toast over it was closed, with a toast in Rules between; \(byCommand)")
    }

    /// Orca run by a command, as `orca --replace`, leaves the accessibility bus's word as it was,
    /// yet counts as a screen reader, as its process shows: a toast with a button stays while it
    /// runs, and goes after 5 s again once it has ended. A stand-in named orca takes its place,
    /// unless a screen reader runs already.
    private func checkOrcaByCommand(_ rules: RulesWindow) async throws -> String {
        guard !ScreenReader.isRunning else { return "Orca by a command not checked, as a screen reader runs" }
        let folder = try scratchFolder("orca")
        let orca = folder.appending(path: "orca")
        let running = folder.appending(path: "running")
        try Data("#!/bin/sh\nwhile [ -e \"$1\" ]; do sleep 0.1; done\n".utf8).write(to: orca)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: orca.path)
        try Data().write(to: running)
        let ending = Task { try await Program.run([orca.path, running.path], seconds: 60) }
        var undoTimeouts: [UInt32?] = []
        do {
            try await until("Reqly to find the stand-in Orca", seconds: 5) { ScreenReader.isRunning }
            for isRunning in [true, false] {
                if !isRunning {
                    try FileManager.default.removeItem(at: running)
                    let ended = try await ending.value
                    try require(ended.problem == nil, "the stand-in Orca didn't end well: \(ended.problem ?? "")")
                }
                let undo = try present(
                    DetailsBlocks.toast(RuleWords.deleted, from: rules.toasts, button: "Undo"), "no Undo toast")
                undoTimeouts.append(DetailsBlocks.lastToastTimeout)
                DetailsBlocks.dismiss(undo)
            }
        } catch {
            try? FileManager.default.removeItem(at: running)
            throw error
        }
        try require(
            !ScreenReader.isTurnedOn && undoTimeouts == [0, 5],
            "with Orca run by a command, and once it ended, Undo's toast showed for \(undoTimeouts) s, the bus saying "
                + "\(ScreenReader.isTurnedOn ? "one runs" : "none does")")
        return "with Orca run by a command, Undo's toast 0 s, and 5 s once it ended"
    }

    /// With a screen reader, a toast that comes while one that stays shows in Devices, Undo's,
    /// shows and is heard at once, rather than wait behind it unseen, and Undo's shows again after
    /// it. A toast without a button that one takes the place of doesn't come back: Copied over
    /// another Copied takes its place with Undo's not showing between them, and once a toast that
    /// stays, a device's with Review…, comes over Copied and is closed, Undo's shows again, not
    /// Copied, though a toast showed in `rules` between Copied and the device's.
    private func checkToastOverAKeptOne(in devices: DevicesWindow, beside rules: RulesWindow) async throws {
        let kept = RuleWords.deleted
        let undo = try present(DetailsBlocks.toast(kept, from: devices.toasts, button: "Undo"), "no Undo toast")
        g_object_ref(raw(undo))
        defer {
            DetailsBlocks.dismiss(undo)
            g_object_unref(raw(undo))
        }
        try await until("Undo's toast to show in Devices", seconds: 2) {
            self.toastWords(in: devices.window).contains(kept)
        }
        var shownOver = false
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 2) {
            guard let copied = DetailsBlocks.toast("Copied", from: devices.toasts) else { return }
            do {
                try await self.until("Copied to show over Undo's toast", seconds: 2) {
                    self.toastWords(in: devices.window).contains("Copied")
                }
                shownOver = true
            } catch {}
            DetailsBlocks.dismiss(copied)
        }
        let said = heard.contains { $0.saysToast("Copied") }
        try require(shownOver && said, "over Devices' kept toast, Copied showed: \(shownOver), heard: \(said)")
        try await until("Undo's toast to show again in Devices", seconds: 2) {
            let words = self.toastWords(in: devices.window)
            return words.contains(kept) && !words.contains("Copied")
        }

        // Copied, and again once the one that showed at once is past libadwaita's slide.
        DetailsBlocks.toast("Copied", from: devices.toasts)
        try await until("Undo's toast to slide away under Copied", seconds: 2) {
            !self.toastWords(in: devices.window).contains(kept)
        }
        try? await Task.sleep(for: .milliseconds(600))
        DetailsBlocks.toast("Copied", from: devices.toasts)
        let showedBetween = toastWords(in: devices.window).contains(kept)
        // A toast in another window meanwhile, which changes nothing of the toasts in Devices.
        let elsewhere = try present(
            DetailsBlocks.toast(kept, from: rules.toasts, button: "Undo"), "no Undo toast in Rules")
        g_object_ref(raw(elsewhere))
        defer {
            DetailsBlocks.dismiss(elsewhere)
            g_object_unref(raw(elsewhere))
        }
        // A device's toast over Copied, closed once Copied has slid away under it.
        let device = Attention(deviceWaiting: "self-check", address: "192.0.2.1")
        let review = try present(
            DetailsBlocks.toast(device.title, from: devices.toasts, button: device.button), "no device's toast")
        try await until("Copied to slide away under the device's toast", seconds: 2) {
            !self.toastWords(in: devices.window).contains("Copied")
        }
        DetailsBlocks.dismiss(review)
        var cameBack: [String] = []
        try await until("a toast to show again as the device's went", seconds: 2) {
            let words = self.toastWords(in: devices.window)
            cameBack = words.filter { $0 == kept || $0 == "Copied" }
            return !words.contains(device.title) && !cameBack.isEmpty
        }
        try require(
            !showedBetween && cameBack == [kept],
            "in Devices, Undo's toast showed between two Copied: \(showedBetween); as the device's toast went, "
                + "\(cameBack) showed again")
        DetailsBlocks.dismiss(undo)
        try await until("Undo's toast to go", seconds: 2) { !self.toastWords(in: devices.window).contains(kept) }
    }

    /// Says on the accessibility bus whether a screen reader runs, as the desktop does as you turn
    /// one on or off, and waits for Reqly to hear it.
    private func setScreenReader(_ isRunning: Bool) async throws {
        let bus = try present(app.sessionBus, "Reqly has no session bus")
        let children: [OpaquePointer?] = [
            g_variant_new_string(ScreenReader.interface), g_variant_new_string(ScreenReader.property),
            g_variant_new_variant(g_variant_new_boolean(isRunning ? 1 : 0)),
        ]
        let parameters = children.withUnsafeBufferPointer { g_variant_new_tuple($0.baseAddress, gsize($0.count)) }
        var error: UnsafeMutablePointer<GError>?
        let reply = g_dbus_connection_call_sync(
            bus, ScreenReader.bus, ScreenReader.path, "org.freedesktop.DBus.Properties", "Set", parameters, nil,
            G_DBUS_CALL_FLAGS_NONE, 5000, nil, &error)
        guard let reply else {
            throw Failure("the accessibility bus didn't take \(ScreenReader.property): \(message(error))")
        }
        g_variant_unref(reply)
        try await until("Reqly to hear that a screen reader \(isRunning ? "runs" : "doesn't")", seconds: 5) {
            ScreenReader.isTurnedOn == isRunning
        }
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

    /// The toasts the held-behind step starts with, Undo dismissed at once and Copied over it, in
    /// a copy of Reqly in which glibc fills all the memory Reqly frees, including what its
    /// per-thread cache would have kept as it was, as app.sh's --poison-freed-memory does, so a
    /// toast dismissed while libadwaita can still write to it crashes the copy nearly every time,
    /// rather than this run now and then.
    private func checkToastSlidesInACopy() async throws {
        let lines = try await runInCopy(
            ["toast-slides"], options: [], seconds: 45,
            environment: ["MALLOC_PERTURB_": "165", "GLIBC_TUNABLES": "glibc.malloc.tcache_count=0"])
        for line in lines where !line.hasSuffix("parts passed") {
            note("in a copy with freed memory poisoned: \(line.trimmingCharacters(in: .whitespaces))")
        }
    }

    /// libadwaita 1.5 to 1.9 lose track of a toast's slide in when a toast that shows at once moves
    /// it aside: a toast that shows as another slides away slides in for 500 ms, and slides away
    /// in 300, so moved aside within 200 ms, it's out of view before its slide in ends. Dismissed
    /// then, it goes, and as the slide in ends, libadwaita writes to what it freed. Four times in
    /// the live window: Undo, shown at once over Copied, dismissed at once, then Copied, shown at
    /// once over it, as the held-behind step does in Rules. Undo slides away each time; once the
    /// last Copied is closed, it doesn't show again, as it has gone.
    func checkToastSlides() async throws {
        let window = window
        let ours = [RuleWords.deleted, "Copied"]
        func shown() -> [String] { toastWords(in: window.window).filter { ours.contains($0) } }
        try await until("the live window to show") { gtk_widget_get_mapped(window.window) != 0 }
        await settle()
        var copied = try present(window.toast("Copied", isUrgent: true), "no Copied toast")
        try await until("Copied to show", seconds: 2) { shown() == ["Copied"] }
        try? await Task.sleep(for: .milliseconds(400))
        for round in 1...4 {
            let undo = try present(window.toast(RuleWords.deleted, button: "Undo", isUrgent: true), "no Undo toast")
            DetailsBlocks.dismiss(undo)
            copied = try present(window.toast("Copied", isUrgent: true), "no Copied toast")
            try require(shown().contains(RuleWords.deleted), "round \(round): Undo's toast didn't show")
            try? await Task.sleep(for: .milliseconds(1200))
            try require(shown() == ["Copied"], "round \(round): 1.2 s on, the toasts were \(shown())")
        }
        DetailsBlocks.dismiss(copied)
        try await until("Copied to go", seconds: 2) { shown().isEmpty }
        try? await Task.sleep(for: .milliseconds(600))
        try require(shown().isEmpty, "once Copied went, \(shown()) showed")
        note("four times, Undo shown at once, dismissed, and moved aside by Copied, which went, with Undo gone")
    }
}
