import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

extension SelfCheck {
    /// Resend, Edit and Resend…, Copy as cURL and Copy Response Body, from the live window and a file's.
    static let resendParts: [Part] = [
        Part(name: "resend", seconds: 120) { try await $0.checkResend() }
    ]

    /// Resend, from a row's menu, sends the request again, as Reqly's, and selects its new row once
    /// it shows; Edit and Resend…, from the details' menu, fills a composer; Ctrl+Alt+C copies the
    /// core's curl command and Shift+Ctrl+C the URL; Copy Response Body copies text, a picture, or
    /// hex; from a file's window, with the live window hidden, Resend sends the file's request
    /// through the live session, and shows the live window, its new row selected, and Edit and
    /// Resend… opens a composer over it; an encrypted connection copies its URL, and offers no
    /// Resend. GTK warns of nothing meanwhile.
    func checkResend() async throws {
        let window = window
        try await closeLeftovers()
        _ = try await emptyTheList()
        let traffic = try await startTraffic()
        defer { traffic.server.stop() }
        for path in [TestServer.Path.json, .image, .protobuf] {
            _ = try await traffic.client.send(traffic.server.url(path, "resend=1"))
        }
        try await until("the three requests' rows", seconds: 10) { window.list.total == 3 }
        try await stopTraffic()
        let session = try await session()
        let summaries = await session.rows(await session.rowIDs().ids)
        func summary(_ path: TestServer.Path) throws -> ExchangeSummary {
            try present(summaries.first { $0.path == path.rawValue }, "there's no \(path.rawValue)")
        }
        let (forecast, image, protobuf) = (try summary(.json), try summary(.image), try summary(.protobuf))
        let steps: [(String, () async throws -> Void)] = [
            ("Resend", { try await self.checkResendingARow(forecast, in: window) }),
            ("Edit and Resend…", { try await self.checkEditAndResend(forecast, in: window) }),
            ("the copies", { try await self.checkCopies(forecast, image, protobuf, in: window) }),
            ("from a file's window", { try await self.checkResendingFromAFile(forecast, in: window) }),
            ("an encrypted connection", { try await self.checkAnEncryptedConnection() }),
        ]
        for (name, step) in steps {
            try await withoutComplaints(name, step)
        }
        _ = try await emptyTheList()
    }

    /// The live session's requests that weren't in `before`, once there's one more.
    private func newRequest(after before: Set<ExchangeID>, in window: MainWindow) async throws -> ExchangeSummary {
        let session = try await session()
        try await until("the request sent again to show", seconds: 10) { window.list.total == before.count + 1 }
        let summaries = await session.rows(await session.rowIDs().ids)
        return try present(summaries.first { !before.contains($0.id) }, "no new request")
    }

    /// Resend from the request's row menu: a new request to the same URL, Reqly's, selected once its
    /// row shows, and in the details.
    private func checkResendingARow(_ forecast: ExchangeSummary, in window: MainWindow) async throws {
        let session = try await session()
        let before = Set(await session.rowIDs().ids)
        window.list.menu.open(for: forecast, at: GdkRectangle(x: 10, y: 10, width: 1, height: 1))
        await settle()
        let isOn = g_action_group_get_action_enabled(cast(window.list.menu.actions), "resend") != 0
        try require(isOn, "the row's Resend is off")
        g_action_group_activate_action(cast(window.list.menu.actions), "resend", nil)
        window.list.menu.close()
        let sent = try await newRequest(after: before, in: window)
        try await until("the new request to be selected, and shown") {
            window.list.selected == sent.id && window.details.shown == sent.id
        }
        try require(
            sent.url == forecast.url && sent.source?.name == "Reqly",
            "Resend sent \(sent.url?.absoluteString ?? "nothing"), from \(sent.source?.name ?? "no app")")
        let pictures = try await picturesInBothStyles(of: window.window, settling: window.window, "resend")
        note("Resend: \(sent.method) \(sent.path) again, from Reqly, its row selected as it came; \(pictures)")
    }

    /// Edit and Resend… from the details' menu: a composer with the request's method, URL and
    /// headers, but those Reqly sets, and its body.
    private func checkEditAndResend(_ forecast: ExchangeSummary, in window: MainWindow) async throws {
        window.list.select(id: forecast.id)
        try await until("the forecast's details") { window.details.details?.exchange.id == forecast.id }
        g_action_group_activate_action(cast(window.details.actions), "edit-and-resend", nil)
        try await until("Edit and Resend…'s composer") {
            self.secondaries(ComposerWindow.self).first.map { gtk_widget_get_mapped($0.window) != 0 } ?? false
        }
        let composer = try present(secondaries(ComposerWindow.self).first, "Edit and Resend… opened no composer")
        await settle(composer.window)
        let expected = try await session().draft(forecast.id)
        let draft = composer.draft
        try require(
            draft.method == "GET" && draft.url == forecast.url?.absoluteString && draft.headers == expected.headers
                && draft.body.isEmpty,
            "the composer has \(draft.method) \(draft.url), \(draft.headers.map(\.name))")
        try require(
            !draft.headers.contains { ["host", "content-length"].contains($0.name.lowercased()) },
            "the composer has the headers Reqly sets")
        let title = string(gtk_window_get_title(cast(composer.window))) ?? ""
        try require(title == "GET /json", "the composer is titled \(title)")
        let pictures = try await picturesInBothStyles(of: composer.window, settling: composer.window, "resend-edit")
        try FakeInput.press("Control_L", "w", in: composer.window)
        try await until("the composer to close") { self.secondaries(ComposerWindow.self).isEmpty }
        note("Edit and Resend…: “\(title)”, with \(draft.headers.map(\.name).joined(separator: ", ")); \(pictures)")
    }

    /// Ctrl+Alt+C copies the curl command the core writes, Shift+Ctrl+C the URL, and Copy Response
    /// Body the forecast's text, the picture, and the protobuf body's hex, each saying "Copied".
    private func checkCopies(
        _ forecast: ExchangeSummary, _ image: ExchangeSummary, _ protobuf: ExchangeSummary, in window: MainWindow
    ) async throws {
        let session = try await session()
        window.list.select(id: forecast.id)
        try await until("the forecast's details") { window.details.shown == forecast.id }
        let curl = try await session.curl(forecast.id)
        try FakeInput.press("Control_L", "Alt_L", "c", in: window.window)
        try await until("Ctrl+Alt+C to copy the curl command") { self.copiedWords() == curl }
        try require(DetailsBlocks.lastToastWords == "Copied", "Copy as cURL didn't say so")
        let url = try present(forecast.url?.absoluteString, "the forecast has no URL")
        try FakeInput.press("Control_L", "Shift_L", "c", in: window.window)
        try await until("Shift+Ctrl+C to copy the URL") { self.copiedWords() == url }

        g_action_group_activate_action(cast(window.details.actions), "copy-response-body", nil)
        guard case .text(let text) = try await session.copyableBody(forecast.id) else {
            throw Failure("the forecast's body isn't text")
        }
        try await until("the forecast's body to be copied") { self.copiedWords() == text }
        window.run(.copyResponseBody, on: image)
        try await until("the picture to be copied") { self.copiedPictureSize().map { $0 == (16, 12) } ?? false }
        // A picture GTK can't read: its first megabyte as hex, so the command copies something.
        let unreadable = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01, 0x02])
        await window.copies.copy(.image(unreadable))
        try require(
            copiedWords() == SessionWords.hex(unreadable) && DetailsBlocks.lastToastWords == "Copied",
            "a picture GTK can't read copied \(copiedWords() ?? "nothing"), "
                + "saying \(DetailsBlocks.lastToastWords ?? "nothing")")
        // Protobuf's bytes may read as text; either way, what the core gives is what's copied.
        let copyable = try await session.copyableBody(protobuf.id)
        let (words, kind): (String, String)
        switch copyable {
        case .hex(let hex): (words, kind) = (hex, "hex")
        case .text(let text): (words, kind) = (text, "text")
        case .image: throw Failure("the protobuf body is copied as a picture")
        }
        window.run(.copyResponseBody, on: protobuf)
        try await until("the protobuf body to be copied") { self.copiedWords() == words }
        note(
            "Ctrl+Alt+C: the core's curl command; Shift+Ctrl+C: \(url); Copy Response Body: the JSON as text, "
                + "the picture, 16 × 12, one GTK can't read as hex, and the protobuf body as \(kind), "
                + "as the core gives it")
    }

    /// From a file's window, with the live window hidden: Resend sends the file's request through
    /// the live session, shows the live window, and selects its new row there; Edit and Resend…
    /// opens a composer over the live window.
    private func checkResendingFromAFile(_ forecast: ExchangeSummary, in window: MainWindow) async throws {
        let session = try await session()
        let file = try scratchFolder("resend").appending(path: "Resend.reqly")
        let saved = await window.saveSession(to: file, hidingSecrets: false)
        try require(saved, "the session wasn't saved")
        let total = window.list.total
        let opened = try await openInItsWindow(file, rows: total)
        app.closeWindow(window)
        try await until("the live window to hide") { !window.isShowing }
        try require(!app.isQuitting, "hiding the live window quit Reqly")
        let fileSession = try present(opened.model.session, "the file's session isn't open")
        let inFile = try present(
            await fileSession.rows(await fileSession.rowIDs().ids).first { $0.target == forecast.target },
            "the file has no forecast")
        let before = Set(await session.rowIDs().ids)
        opened.list.menu.open(for: inFile, at: GdkRectangle(x: 10, y: 10, width: 1, height: 1))
        await settle(opened.window)
        g_action_group_activate_action(cast(opened.list.menu.actions), "resend", nil)
        opened.list.menu.close()
        try await until("the live window to show") { window.isShowing }
        let sent = try await newRequest(after: before, in: window)
        try await until("the new request to be selected in the live window") { window.list.selected == sent.id }
        try require(sent.url == forecast.url, "Resend sent \(sent.url?.absoluteString ?? "nothing")")
        try require(opened.list.total == total, "the file's window has \(opened.list.total) requests, not \(total)")

        opened.run(.editAndResend, on: inFile)
        try await until("Edit and Resend…'s composer") {
            self.secondaries(ComposerWindow.self).first.map { gtk_widget_get_mapped($0.window) != 0 } ?? false
        }
        let composer = try present(secondaries(ComposerWindow.self).first, "Edit and Resend… opened no composer")
        try require(
            gtk_window_get_transient_for(cast(composer.window)) == window.window
                && composer.draft.url == forecast.url?.absoluteString,
            "the file's Edit and Resend… composer isn't over the live window, at its URL")
        try FakeInput.press("Control_L", "w", in: composer.window)
        try await until("the composer to close") { self.secondaries(ComposerWindow.self).isEmpty }
        app.closeWindow(opened)
        try await until("the file's window to close") { self.app.fileWindows.isEmpty }
        note("from a file's window: Resend shows the live window, its new row selected; Edit and Resend… over it")
    }

    /// An encrypted connection, in Mac 1.0.reqly's window: Copy URL copies its address, and its row's
    /// menu has no Resend, Edit and Resend…, or Copy as cURL.
    private func checkAnEncryptedConnection() async throws {
        let opened = try await openInItsWindow(try Self.macSession(), rows: 16)
        let session = try present(opened.model.session, "Mac 1.0.reqly's session isn't open")
        let tunnel = try present(
            await session.rows(await session.rowIDs().ids).first { $0.kind == .tunnel },
            "Mac 1.0.reqly has no encrypted connection")
        let url = try present(tunnel.url?.absoluteString, "the encrypted connection has no URL")
        opened.list.menu.open(for: tunnel, at: GdkRectangle(x: 10, y: 10, width: 1, height: 1))
        await settle(opened.window)
        let actions = opened.list.menu.actions
        let names: [String] = [
            "copy-url", "copy-curl", "copy-response-body", "resend", "edit-and-resend", "export-har",
        ]
        let offered = names.filter { name in g_action_group_get_action_enabled(cast(actions), name) != 0 }
        g_action_group_activate_action(cast(actions), "copy-url", nil)
        opened.list.menu.close()
        try await until("the encrypted connection's address to be copied") { self.copiedWords() == url }
        try require(offered == ["copy-url"], "an encrypted connection's menu offers \(offered)")
        app.closeWindow(opened)
        try await until("Mac 1.0.reqly's window to close") { self.app.fileWindows.isEmpty }
        note("an encrypted connection: Copy URL copies \(url); no other copy, nor Resend")
    }
}
