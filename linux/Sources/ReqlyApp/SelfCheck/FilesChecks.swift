import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

extension SelfCheck {
    /// Saving and exporting sessions, and opening them and HAR files in windows of their own.
    static let filesParts: [Part] = [
        Part(name: "files", seconds: 240) { try await $0.checkFiles() }
    ]

    /// Save Session…, its question and GTK's file dialog, a save over a file, and one that fails;
    /// Export as HAR… of the selected request through the file dialog, of the list over a file,
    /// with its progress and its end, and cancelled, as it starts and while it writes, leaving the
    /// old file whole; an empty HAR file's window, where saving and exporting are off; Mac
    /// 1.0.reqly, Windows.reqly and Linux.reqly, each in a window of its own, once; a HAR file of
    /// 421 requests and the session saved from it, each showing its newest rows; a damaged file,
    /// a newer one and a bad HAR, each saying why; Open… with its filters; and, in a copy of Reqly
    /// whose `TMPDIR` is on another file system, a save and an export over files in the scratch
    /// folder, which leave nothing beside them. GTK warns of nothing meanwhile.
    ///
    /// In that copy, as its `TMPDIR` in /dev/shm says, the part is only that save and export.
    func checkFiles() async throws {
        let environment = ProcessInfo.processInfo.environment
        if environment["TMPDIR"]?.hasPrefix("/dev/shm/") == true {
            try await checkSavingOnAnotherFileSystem()
            return
        }
        if let file = environment[Self.savesAsItQuits] {
            try await startSavingAsItQuits(to: URL(filePath: file))
            return
        }
        let window = window
        try await closeLeftovers()
        _ = try await emptyTheList()
        try requireSavingIs(on: false, in: window, "the live window, empty")
        let folder = try scratchFolder("files")
        let steps: [(String, () async throws -> Void)] = [
            ("requests to save", { try await self.makeRequestsToSave() }),
            ("Save Session…", { try await self.checkSaveSession(window, in: folder) }),
            ("a name that's taken", { try await self.checkATakenName(window, in: folder) }),
            ("saving over a file", { try await self.checkSavingOverAFile(window) }),
            ("a save that fails", { try await self.checkASaveThatFails(window) }),
            ("Export as HAR… of a request", { try await self.checkExportingARequest(window) }),
            ("Export as HAR… of the list", { try await self.checkExportingTheList(window) }),
            ("cancelling an export", { try await self.checkCancellingAnExport(window) }),
            ("closing a window as it exports", { try await self.checkClosingAWindowAsItExports(window) }),
            ("an export that fails", { try await self.checkAnExportThatFails(window) }),
            ("the dialogs at 360 pixels", { try await self.checkNarrowDialogs(window) }),
            ("an empty file's window", { try await self.checkAnEmptyFile() }),
            ("the three systems' sessions", { try await self.checkTheSamples() }),
            ("a file of 421 requests", { try await self.checkABigFile() }),
            ("files that don't open", { try await self.checkFilesThatDontOpenSay() }),
            ("Open…", { try await self.checkOpenDialog() }),
        ]
        for (name, step) in steps {
            try await withoutComplaints(name, step)
        }
        try model.changeSettings { $0.hidesSecretsInSessions = false }
        _ = try await emptyTheList()

        let elsewhere = try otherFileSystemFolder()
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        for line in try await runInCopy(["files"], options: [], environment: ["TMPDIR": elsewhere.path])
        where !line.hasSuffix("parts passed") {
            note("in a copy: \(line.trimmingCharacters(in: .whitespaces))")
        }
        try await withoutComplaints("quitting as it saves") { try await self.checkQuittingAsItSaves() }
    }

    /// Names the file a copy's files part starts saving its live session to, as the copy quits.
    static let savesAsItQuits = "REQLY_SELF_CHECK_SAVES_AS_IT_QUITS"

    /// Reqly quits as Save Session… writes the live session's 40 MB of bodies, as Ctrl+Q right
    /// after Save… would, in a copy: the session closes once the save has ended, so the file has
    /// every body, rather than a file whose bodies went with the session's folder as it was
    /// written. A file's window can't lose them so: its session keeps its bodies in its database.
    private func checkQuittingAsItSaves() async throws {
        let file = try scratchFolder("quitting").appending(path: "Quitting.reqly")
        for line in try await runInCopy(["files"], options: [], environment: [Self.savesAsItQuits: file.path])
        where !line.hasSuffix("parts passed") {
            note("in a copy: \(line.trimmingCharacters(in: .whitespaces))")
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        try require(size > 40_000_000, "Reqly quit as it saved, and the file is \(size) bytes, not over 40 MB")
        let left = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        try require(left == ["Quitting.reqly"], "beside the saved file: \(left.sorted())")
        note("Reqly quit as it saved 40 MB of bodies: the save ended first, and the file has every body")
    }

    /// In a copy: 40 MB of bodies captured, which the session keeps in files, then Save Session… of
    /// the live session to `file`, which the part doesn't wait for, so the copy quits as it saves.
    private func startSavingAsItQuits(to file: URL) async throws {
        let traffic = try await startTraffic()
        defer { traffic.server.stop() }
        let burst = await traffic.client.burst(
            (1...40).map { traffic.server.url(.big, "bytes=1000000&n=\($0)") }, connections: 4)
        try require(burst.answered == 40, "the big bodies went: \(burst)")
        try await until("the big bodies' rows", seconds: 20) { self.window.list.total == 40 }
        try await stopTraffic()
        let window = window
        Task { await window.saveSession(to: file, hidingSecrets: false) }
        // Only as far as the save's start, with no wait the save could end in.
        for _ in 0..<1000 where !window.model.isSaving {
            await Task.yield()
        }
        try require(window.model.isSaving, "the save didn't start")
    }

    /// Save Session… and Export as HAR… are on exactly while `window`'s session has requests.
    private func requireSavingIs(on isOn: Bool, in window: MainWindow, _ which: String) throws {
        for action in ["save-session", "export-har"] {
            let enabled = g_action_group_get_action_enabled(cast(window.window), action) != 0
            try require(enabled == isOn, "in \(which), \(action) is \(enabled ? "on" : "off")")
        }
    }

    /// 60 forecasts, a request with a secret Authorization header, and a picture, through Reqly.
    private func makeRequestsToSave() async throws {
        let traffic = try await startTraffic()
        defer { traffic.server.stop() }
        let burst = await traffic.client.burst((1...60).map { traffic.server.url(.json, "n=\($0)") }, connections: 4)
        try require(burst.answered == 60, "the forecasts went: \(burst)")
        _ = try await traffic.client.send(
            traffic.server.url(.me), headers: [("Authorization", "Bearer weather-secret-42")])
        _ = try await traffic.client.send(traffic.server.url(.image))
        try await until("the 62 requests' rows", seconds: 10) { self.window.list.total == 62 }
        try await stopTraffic()
        try requireSavingIs(on: true, in: window, "the live window, with requests")
        note("62 requests through Reqly: Save Session… and Export as HAR… are on, as they were off while it was empty")
    }

    /// The dialog that shows over `window`, once it does, of the type `type` names, such as
    /// AdwAlertDialog.
    func shownDialog(over window: Widget, _ type: String) async throws -> Widget {
        var found: Widget?
        try await until("a dialog over the window") {
            found = visibleDialog(over: window).flatMap { typeName(raw($0)) == type ? $0 : nil }
            return found != nil
        }
        await settle(window)
        return try present(found, "no \(type) shows")
    }

    /// The words of the button with the keyboard's focus in `dialog`, which screen readers heard
    /// take it, in `heard`, as the dialog opened: GTK tells them of the focus only on a widget it
    /// has realized, and a dialog's button takes the focus before.
    func requireFocusHeard(_ heard: [AccessibilityTree.Event], in dialog: Widget) throws -> String {
        let focus = gtk_widget_get_root(dialog).flatMap { gtk_root_get_focus($0) }
        let words = focus.flatMap {
            gtk_widget_is_ancestor($0, dialog) != 0 && typeName(raw($0)) == "GtkButton"
                ? string(gtk_button_get_label(cast($0))) : nil
        }
        let focused = heard.filter { $0.type == "object:state-changed:focused" && $0.detail1 == 1 }
        let name = try present(
            words, "the dialog opened with the focus on \(focus.map { typeName(raw($0)) } ?? "nothing")")
        // AT-SPI names a button's role "push button" or "button", as its version has it.
        try require(
            focused.contains { ["button", "push button"].contains($0.role) && $0.name == name },
            "as the dialog opened with the focus on “\(name)”, screen readers heard the focus go to "
                + "\(focused.map { "\($0.role) “\($0.name)”" })")
        return name
    }

    /// Save Session… asks first, with "Hide Authorization Headers and Cookies" off and Save… with
    /// the focus, which screen readers hear as it opens, then GTK's file dialog suggests "Reqly
    /// Session <stamp>.reqly"; a name chosen without the suffix gets it; the session is saved
    /// there, hiding the secret, which the switch, remembered, asked for.
    private func checkSaveSession(_ window: MainWindow, in folder: URL) async throws {
        try await bringToTheFront(window)
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 60, children: 60)
        let heard = try await AccessibilityTree.events(["object:state-changed:focused"], seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            g_action_group_activate_action(cast(window.window), "save-session", nil)
            try? await Task.sleep(for: .milliseconds(1500))
        }
        let alert = try await shownDialog(over: window.window, "AdwAlertDialog")
        let focus = try requireFocusHeard(heard, in: alert)
        try require(focus == "Save…", "Save Session… opened with the focus on “\(focus)”")
        let heading = string(adw_alert_dialog_get_heading(cast(alert))) ?? ""
        let body = string(adw_alert_dialog_get_body(cast(alert))) ?? ""
        try require(
            heading == SessionWords.saveTitle && body == SessionWords.saveBody,
            "Save Session… asks “\(heading)”, “\(body)”")
        if !LibraryVersion.adwaita(atLeast: 6) {
            // Named by its heading and described by its body, which libadwaita 1.5 doesn't do.
            let dialogs = try await AccessibilityTree.read(depth: 60, children: 60).nodes.filter { $0.role == "dialog" }
            try require(
                dialogs.contains { $0.name == heading && $0.description == body },
                "screen readers have the dialogs as \(dialogs.map { $0.line.trimmingCharacters(in: .whitespaces) })")
        }
        let hides = try present(
            allWidgets(under: alert).first { typeName(raw($0)) == "AdwSwitchRow" }, "Save Session… has no switch")
        let title = string(adw_preferences_row_get_title(cast(hides))) ?? ""
        let isOn = adw_switch_row_get_active(cast(hides)) != 0
        try require(title == SessionWords.hideSecrets && !isOn, "its switch is “\(title)”, \(isOn ? "on" : "off")")
        let pictures = try await picturesInBothStyles(of: window.window, settling: window.window, "files-save")
        adw_switch_row_set_active(cast(hides), 1)
        let before = shownWindows()
        emit(raw(try present(button(saying: "Save…", under: alert), "Save Session… has no Save…")), "clicked")
        let chooser = try await FileChooser.opened(since: before, in: self)
        let name = try chooser.currentName()
        let chooserTitle = chooser.title
        let suggested = name.range(of: Self.stampedName("Reqly Session", "reqly"), options: .regularExpression)
        try require(
            chooserTitle == SessionWords.saveTitle && suggested != nil,
            "the file dialog is “\(chooserTitle)”, starting from \(name)")
        let saved = folder.appending(path: "Saved")
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
        try await chooser.save(as: "Weatherly", in: saved, check: self)
        let file = saved.appending(path: "Weatherly.reqly")
        try await until("the session to save, and say so", seconds: 10) {
            FileManager.default.fileExists(atPath: file.path) && DetailsBlocks.lastToastWords == SessionWords.saved
        }
        try require(model.settings.hidesSecretsInSessions, "the switch wasn't remembered")
        note("Save Session…: “\(heading)”, “\(body)”, with “\(title)” off, Save… heard with the focus; \(pictures)")
        note(
            "    then GTK's “\(chooserTitle)” from “\(name)”: Weatherly saved as Weatherly.reqly, “\(SessionWords.saved)”"
        )

        let opened = try await openInItsWindow(file, rows: 62)
        let session = try present(opened.model.session, "the saved file's session isn't open")
        let summaries = await session.rows(await session.rowIDs().ids)
        let me = try present(summaries.first { $0.path == "/me" }, "the saved file has no /me")
        let details = try await session.details(me.id)
        let secret = details.exchange.request.headers["Authorization"]
        try require(secret == Headers.hiddenValue, "the saved file's Authorization header is \(secret ?? "missing")")
        app.closeWindow(opened)
        try await until("the saved file's window to close") { self.app.fileWindows.isEmpty }
        note("    it opens with its 62 requests, the Authorization header \(Headers.hiddenValue)")
    }

    /// "Weatherly" typed again, with Weatherly.reqly there: GTK's dialog asks nothing, as no file
    /// has the name typed, so Reqly asks, "Replace “Weatherly.reqly”?", in GTK's words, Replace by
    /// default; Cancel saves nothing, and Replace, after GTK's own file dialog, saves over
    /// Weatherly.reqly, leaving no file named Weatherly beside it.
    private func checkATakenName(_ window: MainWindow, in folder: URL) async throws {
        let saved = folder.appending(path: "Saved")
        let file = saved.appending(path: "Weatherly.reqly")
        let older = Data("an older file".utf8)
        try older.write(to: file)
        SaveTarget.standIn = { _, _ in saved.appending(path: "Weatherly") }
        window.saveSessionChosen(hidingSecrets: model.settings.hidesSecretsInSessions)
        let alert = try await replaceQuestion(over: window.window, for: file)
        let pictures = try await picturesInBothStyles(of: window.window, settling: window.window, "files-replace")
        emit(raw(try present(button(saying: "Cancel", under: alert), "the question has no Cancel")), "clicked")
        try await until("the question to close") { visibleDialog(over: window.window) == nil }
        SaveTarget.standIn = nil
        try require(try Data(contentsOf: file) == older, "cancelled, the save changed Weatherly.reqly")
        var left = try FileManager.default.contentsOfDirectory(atPath: saved.path)
        try require(left == ["Weatherly.reqly"], "cancelled, beside Weatherly.reqly: \(left)")

        g_action_group_activate_action(cast(window.window), "save-session", nil)
        let question = try await shownDialog(over: window.window, "AdwAlertDialog")
        let before = shownWindows()
        emit(raw(try present(button(saying: "Save…", under: question), "Save Session… has no Save…")), "clicked")
        let chooser = try await FileChooser.opened(since: before, in: self)
        try await chooser.save(as: "Weatherly", in: saved, check: self)
        let replace = try await replaceQuestion(over: window.window, for: file)
        emit(raw(try present(button(saying: "Replace", under: replace), "the question has no Replace")), "clicked")
        try await until("the session to save over Weatherly.reqly, and say so", seconds: 10) {
            (try? FileHandle(forReadingFrom: file).read(upToCount: 6)) == Data("SQLite".utf8)
                && DetailsBlocks.lastToastWords == SessionWords.saved
        }
        left = try FileManager.default.contentsOfDirectory(atPath: saved.path)
        try require(left == ["Weatherly.reqly"], "replaced, beside Weatherly.reqly: \(left)")
        note(
            "Weatherly again, with Weatherly.reqly there: “\(SessionWords.replaceHeading(file))”, "
                + "“\(SessionWords.replaceBody(file))”; Cancel saved nothing, and Replace, after GTK's dialog, saved "
                + "over it, nothing else beside it; \(pictures)")
    }

    /// Reqly's question over `window` whether to replace `file`, once it shows, with Replace its
    /// default and Cancel its close.
    private func replaceQuestion(over window: Widget, for file: URL) async throws -> Widget {
        var found: Widget?
        try await until("Reqly to ask whether to replace \(file.lastPathComponent)") {
            found = visibleDialog(over: window).flatMap {
                typeName(raw($0)) == "AdwAlertDialog"
                    && string(adw_alert_dialog_get_heading(cast($0))) == SessionWords.replaceHeading(file) ? $0 : nil
            }
            return found != nil
        }
        let alert = try present(found, "no question")
        await settle(window)
        let body = string(adw_alert_dialog_get_body(cast(alert))) ?? ""
        let byDefault = string(adw_alert_dialog_get_default_response(cast(alert))) ?? ""
        let onClose = string(adw_alert_dialog_get_close_response(cast(alert))) ?? ""
        try require(
            body == SessionWords.replaceBody(file) && byDefault == "replace" && onClose == "cancel",
            "the question says “\(body)”, \(byDefault) by default, \(onClose) as it closes")
        return alert
    }

    /// A regular expression for a name with the time, as the Mac names files: "<start> 2026-11-14
    /// at 09.41.<suffix>".
    static func stampedName(_ start: String, _ suffix: String) -> String {
        "^" + NSRegularExpression.escapedPattern(for: start) + #" \d{4}-\d{2}-\d{2} at \d{2}\.\d{2}\."# + suffix + "$"
    }

    /// Opens `file` in a window of its own, and gives it once it shows `rows` requests.
    func openInItsWindow(_ file: URL, rows: Int) async throws -> MainWindow {
        app.open([file])
        let name = file.lastPathComponent
        var opened: MainWindow?
        try await until("\(name)'s window with its \(rows) requests", seconds: 10) {
            opened = self.app.fileWindows.first { $0.model.fileName == name }
            return opened.map { $0.list.total == rows && $0.list.isSettled } ?? false
        }
        let window = try present(opened, "\(name) has no window")
        await settle(window.window)
        return window
    }

    /// Saving over a file leaves nothing else beside it, and keeps the file's permissions. Saved
    /// over a file that's read-only to you, the file stays read-only, and opens, in a window of
    /// its own, with its requests. Root may write any file, so as root that opens either way.
    private func checkSavingOverAFile(_ window: MainWindow) async throws {
        let folder = try scratchFolder("over")
        let file = folder.appending(path: "Weatherly.reqly")
        try Data("an older file".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let saved = await window.saveSession(to: file, hidingSecrets: false)
        try require(saved, "saving over the file failed")
        try requireAlone(file, mode: 0o640, startingWith: Data("SQLite format 3\0".utf8))
        note("saved over a file: nothing else beside it, its mode 640 kept")

        let readOnly = try scratchFolder("over-read-only").appending(path: "Read-only.reqly")
        try Data("an older file".utf8).write(to: readOnly)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnly.path)
        let savedOverReadOnly = await window.saveSession(to: readOnly, hidingSecrets: false)
        try require(savedOverReadOnly, "saving over the read-only file failed")
        try requireAlone(readOnly, mode: 0o444, startingWith: Data("SQLite format 3\0".utf8))
        let rows = window.list.total
        let opened = try await openInItsWindow(readOnly, rows: rows)
        app.closeWindow(opened)
        try await until("Read-only.reqly's window to close") { self.app.fileWindows.isEmpty }
        note("saved over a read-only file: its mode 444 kept, and it opens with its \(rows) requests")
    }

    /// `file` is alone in its folder, but for `others`, with `mode`, and starts with `start`.
    private func requireAlone(_ file: URL, others: [String] = [], mode: Int, startingWith start: Data) throws {
        let left = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).sorted()
        try require(left == ([file.lastPathComponent] + others).sorted(), "beside \(file.lastPathComponent): \(left)")
        let kept = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0
        try require(
            kept == mode, "\(file.lastPathComponent)'s mode is \(String(kept, radix: 8)), not \(String(mode, radix: 8))"
        )
        let header = try FileHandle(forReadingFrom: file).read(upToCount: start.count) ?? Data()
        try require(header == start, "\(file.lastPathComponent) starts with \(String(decoding: header, as: UTF8.self))")
    }

    /// A save into a folder that isn't there says why, in an alert, without the core's opening
    /// words, which its heading says.
    private func checkASaveThatFails(_ window: MainWindow) async throws {
        let file = scratch.appending(path: "Missing-\(UUID().uuidString)").appending(path: "Weatherly.reqly")
        let saved = await window.saveSession(to: file, hidingSecrets: false)
        try require(!saved, "a session saved into a folder that isn't there")
        let alert = try await shownDialog(over: window.window, "AdwAlertDialog")
        let heading = string(adw_alert_dialog_get_heading(cast(alert))) ?? ""
        let body = string(adw_alert_dialog_get_body(cast(alert))) ?? ""
        try require(
            heading == SessionWords.saveFailed && !body.isEmpty && !body.hasPrefix("Reqly couldn't save"),
            "the failed save says “\(heading)”, “\(body)”")
        let pictures = try await picturesInBothStyles(of: window.window, settling: window.window, "files-save-failed")
        emit(raw(try present(button(saying: "Close", under: alert), "the alert has no Close")), "clicked")
        try await until("the alert to close") { visibleDialog(over: window.window) == nil }
        note("a save into a missing folder: “\(heading)”, “\(body)”; \(pictures)")
    }

    /// The export dialog that shows over `window`, once Export as HAR… opens it.
    func openExportDialog(_ window: MainWindow) async throws -> HARExportDialog {
        let before = HARExportDialog.presentations
        g_action_group_activate_action(cast(window.window), "export-har", nil)
        try await until("Export as HAR… to open") { HARExportDialog.presentations > before }
        let dialog = try present(HARExportDialog.current, "Export as HAR… didn't open")
        try await until("the export dialog to show") { gtk_widget_get_mapped(dialog.dialog) != 0 }
        await settle(window.window)
        return dialog
    }

    /// Export as HAR… on the request the details show: "Selected request", chosen, and "All
    /// requests in this list (62)", the switches on, the warning following the hide switch, and
    /// Export… with the focus, which screen readers hear as it opens; GTK's file dialog suggests
    /// "127.0.0.1 <stamp>.har"; the HAR file has the one request, and Reqly's version as its
    /// creator's.
    private func checkExportingARequest(_ window: MainWindow) async throws {
        let session = try await session()
        let summaries = await session.rows(await session.rowIDs().ids)
        let forecast = try present(summaries.first { $0.target == "/json?n=1" }, "there's no first forecast")
        window.list.select(id: forecast.id)
        try await until("the forecast's details") { window.details.shown == forecast.id }
        try await bringToTheFront(window)
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 60, children: 60)
        var opened: HARExportDialog?
        let heard = try await AccessibilityTree.events(["object:state-changed:focused"], seconds: 6) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            opened = try? await self.openExportDialog(window)
            try? await Task.sleep(for: .milliseconds(500))
        }
        let dialog = try present(opened, "Export as HAR… didn't open")
        let focus = try requireFocusHeard(heard, in: dialog.dialog)
        try require(focus == "Export…", "Export as HAR… opened with the focus on “\(focus)”")
        let title = string(adw_dialog_get_title(cast(dialog.dialog))) ?? ""
        let labels = shownLabels(under: dialog.dialog)
        let isA = { (widget: Widget, type: GType) in g_type_check_instance_is_a(cast(widget), type) != 0 }
        let rows = allWidgets(under: dialog.dialog)
            .filter { isA($0, adw_action_row_get_type()) && !isA($0, adw_switch_row_get_type()) }
            .compactMap { string(adw_preferences_row_get_title(cast($0))) }
        try require(title == SessionWords.exportTitle, "the dialog is titled \(title)")
        try require(labels.contains(SessionWords.exportIntro), "the dialog doesn't say what HAR files are: \(labels)")
        // On libadwaita 1.5, screen readers hear what it's for as it opens, as they hear an
        // alert's body: a dialog named by its title and described by it, which says its title
        // only so, as Orca says a dialog's labels in place of its description.
        if !LibraryVersion.adwaita(atLeast: 6) {
            // GTK tells screen readers of an element only once they've read it, as Orca has.
            _ = try await AccessibilityTree.read(depth: 60, children: 60)
            let tree = try await AccessibilityTree.read(depth: 60, children: 60)
            let dialogs = tree.nodes.filter { $0.role == "dialog" }
            let titles = tree.nodes.filter { $0.role == "label" && $0.name == SessionWords.exportTitle }
            try require(
                dialogs.contains { $0.name == SessionWords.exportTitle && $0.description == SessionWords.exportIntro }
                    && titles.isEmpty,
                "screen readers have the dialogs as \(dialogs.map { $0.line.trimmingCharacters(in: .whitespaces) }), "
                    + "with \(titles.count) labels “\(SessionWords.exportTitle)”")
        }
        try require(
            rows.prefix(2) == [SessionWords.selectedRequest, SessionWords.allRequests(62)], "the dialog offers \(rows)")
        try require(dialog.choice == .selected, "the selected request isn't chosen")
        let checks = [dialog.selectedCheck, dialog.listCheck]
        let choices = try await requireChoiceRows(
            [SessionWords.selectedRequest, SessionWords.allRequests(62)], chosen: SessionWords.selectedRequest,
            checks: checks)
        // One Tab stop, from Export… to Include Response Bodies, and the arrows choose.
        let bodies = dialog.bodiesRow
        let keys = try await requireChoiceKeys(
            checks.compactMap { gtk_widget_get_ancestor($0, gtk_list_box_row_get_type()) }, checks: checks,
            before: dialog.exportButton, after: { _ in bodies }, in: window.window)
        try require(dialog.choice == .selected, "the selected request isn't chosen after the keys")
        try require(!labels.contains(SessionWords.encryptedNote), "the dialog notes encrypted connections there aren't")
        let switches = [dialog.bodiesRow, dialog.hidesRow].map { adw_switch_row_get_active(cast($0)) != 0 }
        try require(switches == [true, true], "the switches are \(switches)")
        let warning = { string(gtk_label_get_text(cast(dialog.warning))) ?? "" }
        try require(warning() == SessionWords.warning(hidesSecrets: true), "the warning says \(warning())")
        adw_switch_row_set_active(cast(dialog.hidesRow), 0)
        try require(warning() == SessionWords.warning(hidesSecrets: false), "with secrets shown, it says \(warning())")
        adw_switch_row_set_active(cast(dialog.hidesRow), 1)
        let pictures = try await picturesInBothStyles(of: window.window, settling: window.window, "files-export")
        let before = shownWindows()
        emit(raw(dialog.exportButton), "clicked")
        let chooser = try await FileChooser.opened(since: before, in: self)
        let name = try chooser.currentName()
        let chooserTitle = chooser.title
        let suggested = name.range(of: Self.stampedName("127.0.0.1", "har"), options: .regularExpression)
        try require(
            chooserTitle == SessionWords.exportTitle && suggested != nil,
            "the file dialog is “\(chooserTitle)”, starting from \(name)")
        let folder = try scratchFolder("export")
        try await chooser.save(as: "Forecast.har", in: folder, check: self)
        try await until("the export to end, and the dialog to close", seconds: 10) { dialog.isClosed }
        let file = folder.appending(path: "Forecast.har")
        let entries = try harEntries(file)
        try require(entries.count == 1, "the HAR file has \(entries.count) requests")
        let url = (entries.first?["request"] as? [String: Any])?["url"] as? String
        try require(url == forecast.url?.absoluteString, "the HAR file's request is \(url ?? "missing")")
        try require(DetailsBlocks.lastToastWords == SessionWords.exported, "no “\(SessionWords.exported)”")
        note(
            "Export as HAR… of a request: “\(rows.joined(separator: "”, “"))”, the selected one chosen, Export… heard "
                + "with the focus; \(pictures)")
        note("    as screen readers have them: \(choices); by keys: \(keys)")
        note("    then GTK's “\(chooserTitle)” from “\(name)”: one request, “\(SessionWords.exported)”")
    }

    /// The entries of the HAR file at `file`, which names Reqly's version as its creator's.
    func harEntries(_ file: URL) throws -> [[String: Any]] {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        let log = try present(json?["log"] as? [String: Any], "\(file.lastPathComponent) isn't a HAR file")
        let version = (log["creator"] as? [String: Any])?["version"] as? String
        try require(version == App.version, "\(file.lastPathComponent) was made by version \(version ?? "none")")
        return try present(log["entries"] as? [[String: Any]], "\(file.lastPathComponent) has no entries")
    }

    /// The list, exported over a file, typed without its suffix, after Reqly's question whether to
    /// replace it, cancelled first: the bar says how far, "25 of 62 requests" and "50 of 62
    /// requests", then "62 of 62 requests" as it ends, and the dialog closes; the file has every
    /// request, its mode kept, and nothing else beside it.
    private func checkExportingTheList(_ window: MainWindow) async throws {
        let folder = try scratchFolder("list")
        let file = folder.appending(path: "All.har")
        try Data("an older HAR file".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        // GTK's file dialog closed without a file first: the dialog stays, Export… with the focus.
        SaveTarget.standIn = { _, _ in nil }
        defer { SaveTarget.standIn = nil }
        let dialog = try await openExportDialog(window)
        let root: Widget = cast(window.window)
        let focused = { (widget: Widget) in gtk_root_get_focus(cast(root)) == widget }
        emit(raw(dialog.exportButton), "clicked")
        try await until("Export… to come back on, with the focus, once no file was chosen") {
            gtk_widget_get_sensitive(dialog.exportButton) != 0 && focused(dialog.exportButton)
        }
        try require(!dialog.isClosed && !dialog.isExporting, "with no file chosen, the dialog closed or exported")
        // "All" typed, with All.har there, which GTK's dialog didn't ask about: Reqly asks, and
        // Cancel leaves the dialog, Export… with the focus, and the old file as it was.
        let older = try Data(contentsOf: file)
        SaveTarget.standIn = { _, _ in folder.appending(path: "All") }
        emit(raw(dialog.exportButton), "clicked")
        let question = try await replaceQuestion(over: window.window, for: file)
        emit(raw(try present(button(saying: "Cancel", under: question), "the question has no Cancel")), "clicked")
        try await until("Export… to come back on, with the focus, once Replace was cancelled") {
            gtk_widget_get_sensitive(dialog.exportButton) != 0 && focused(dialog.exportButton)
        }
        let kept = try Data(contentsOf: file)
        try require(
            !dialog.isClosed && !dialog.isExporting && kept == older, "with Replace cancelled, the dialog exported")
        gtk_check_button_set_active(cast(dialog.listCheck), 1)
        try require(dialog.choice == .list && dialog.chosen.count == 62, "the list isn't chosen, with its 62 requests")
        // Heard as the label changes, with the bar's place then, and where the focus is.
        let said = SaidInOrder()
        let fractions = SaidInOrder()
        let focus = SaidInOrder()
        let (label, bar, cancel) = (dialog.progressLabel, dialog.progressBar, dialog.cancelButton)
        let handler = connect(raw(label), "notify::label") {
            said.all.append(string(gtk_label_get_text(cast(label))) ?? "")
            fractions.all.append(String(gtk_progress_bar_get_fraction(cast(bar))))
            let other = gtk_root_get_focus(cast(root)).map { typeName(raw($0)) } ?? "nothing"
            focus.all.append(focused(cancel) ? "Cancel" : other)
        }
        defer { g_signal_handler_disconnect(raw(label), handler) }
        emit(raw(dialog.exportButton), "clicked")
        let replace = try await replaceQuestion(over: window.window, for: file)
        emit(raw(try present(button(saying: "Replace", under: replace), "the question has no Replace")), "clicked")
        try await until("the export to end, and the dialog to close", seconds: 10) { dialog.isClosed }
        let expected = ["0 of 62 requests", "25 of 62 requests", "50 of 62 requests", "62 of 62 requests"]
        try require(said.all.filter { expected.contains($0) } == expected, "the bar said \(said.all)")
        try require(fractions.all.last == "1.0", "the bar ended at \(fractions.all.last ?? "nothing")")
        try require(focus.all.last == "Cancel", "while it wrote, the focus was on \(focus.all)")
        try require(try harEntries(file).count == 62, "the HAR file doesn't have the 62 requests")
        try requireAlone(file, mode: 0o640, startingWith: Data("{".utf8))
        note(
            "Export as HAR… of the list over a file, once no file was chosen and Export… had the focus again, "
                + "and once Replace was cancelled, then chosen, for “All” typed: "
                + "“\(said.all.joined(separator: "”, “"))”, Cancel with the focus; its 62 requests, mode 640, "
                + "nothing beside it")
    }

    /// Cancel, as the export starts, and while it writes 20 MB of bodies: the old file stays whole,
    /// and the hidden copy goes. The old file is private (0640), and so is the copy while it's
    /// written, rather than readable by others with the umask's, as it was.
    private func checkCancellingAnExport(_ window: MainWindow) async throws {
        let folder = try scratchFolder("cancel")
        let file = folder.appending(path: "All.har")
        let old = Data("an older HAR file, which stays".utf8)
        try old.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        SaveTarget.standIn = { _, _ in file }
        defer { SaveTarget.standIn = nil }
        let first = try await openExportDialog(window)
        gtk_check_button_set_active(cast(first.listCheck), 1)
        first.start(first.chosen, to: file, includesBodies: true, hidesSecrets: true)
        first.close()
        try await until("the cancelled export to stop") { first.isClosed && !first.isExporting }
        try require(try Data(contentsOf: file) == old, "cancelled as it started, the export changed the old file")
        try requireAlone(file, mode: 0o640, startingWith: old.prefix(8))
        note("cancelled as it started: the old file whole, nothing beside it")

        // Bodies big enough that writing them takes a while.
        let traffic = try await startTraffic()
        defer { traffic.server.stop() }
        let burst = await traffic.client.burst(
            (1...20).map { traffic.server.url(.big, "bytes=1000000&n=\($0)") }, connections: 4)
        try require(burst.answered == 20, "the big bodies went: \(burst)")
        try await until("the big bodies' rows", seconds: 20) { self.window.list.total == 82 }
        try await stopTraffic()
        let second = try await openExportDialog(window)
        gtk_check_button_set_active(cast(second.listCheck), 1)
        let progress = SaidInOrder()
        let copies = SaidInOrder()
        let cancel = second.cancelButton
        let listener = window.model.listen { event in
            guard case .exportProgress(let done, _) = event else { return }
            progress.all.append(String(done))
            if progress.all.count == 1 {
                copies.all = Self.hiddenCopies(in: folder)
                emit(raw(cancel), "clicked")
            }
        }
        defer { window.model.stopListening(listener) }
        emit(raw(second.exportButton), "clicked")
        try await until("the export to start, then stop as it's cancelled", seconds: 20) {
            !progress.all.isEmpty && second.isClosed && !second.isExporting
        }
        // The umask may take more bits off, but never your own.
        let modes = copies.all.compactMap { Int($0, radix: 8) }
        try require(
            modes.count == 1 && modes.allSatisfy { $0 & ~0o640 == 0 && $0 & 0o600 == 0o600 },
            "as it wrote, the hidden copies' modes were \(copies.all), not the old file's 640")
        try require(try Data(contentsOf: file) == old, "cancelled while it wrote, the export changed the old file")
        try requireAlone(file, mode: 0o640, startingWith: old.prefix(8))
        note(
            "cancelled at its first progress, writing 20 MB of bodies, its hidden copy \(copies.all[0]) beside the "
                + "old file's 640: the old file whole, nothing beside it")
    }

    /// The modes of the hidden copies an export or a save writes in `folder`, such as "640".
    private static func hiddenCopies(in folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix(".reqly-save-") }.sorted().map { name in
            let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appending(path: name).path)
            return (attributes?[.posixPermissions] as? Int).map { String($0, radix: 8) } ?? "gone"
        }
    }

    /// A file's window closed as it exports 20 MB of bodies, as its window manager closes it, which
    /// doesn't close the dialog: the export stops before the window's session closes, rather than
    /// going on without the requests it can no longer read, and the old file stays whole, with
    /// nothing beside it. Quitting stops an export the same way.
    private func checkClosingAWindowAsItExports(_ window: MainWindow) async throws {
        let big = try scratchFolder("closing").appending(path: "Big.reqly")
        let saved = await window.saveSession(to: big, hidingSecrets: false)
        try require(saved, "the big bodies' session wasn't saved")
        let opened = try await openInItsWindow(big, rows: window.list.total)
        let file = try scratchFolder("closing-over").appending(path: "All.har")
        let old = Data("an older HAR file, which stays".utf8)
        try old.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        SaveTarget.standIn = { _, _ in file }
        defer { SaveTarget.standIn = nil }
        let dialog = try await openExportDialog(opened)
        gtk_check_button_set_active(cast(dialog.listCheck), 1)
        let progress = SaidInOrder()
        let app = app
        let model = opened.model
        let listener = model.listen { event in
            guard case .exportProgress(let done, _) = event else { return }
            progress.all.append(String(done))
            if progress.all.count == 1 {
                // As the window's close-request does, before the export's end reaches the dialog,
                // as the session writes on away from the window.
                app.closeWindow(opened)
            }
        }
        defer { model.stopListening(listener) }
        emit(raw(dialog.exportButton), "clicked")
        try await until("the export to start, then stop as its window closes", seconds: 20) {
            !progress.all.isEmpty && app.fileWindows.isEmpty && !dialog.isExporting
        }
        try require(try Data(contentsOf: file) == old, "its window closed as it wrote, the export changed the old file")
        try requireAlone(file, mode: 0o644, startingWith: old.prefix(8))
        note(
            "a file's window closed as it exported 20 MB of bodies, at its first progress: the export stopped, "
                + "the old file whole, nothing beside it")
    }

    /// An export over a file in a folder Reqly can't write in says why, in the dialog, naming the
    /// file, not the hidden copy, and the old file stays whole.
    private func checkAnExportThatFails(_ window: MainWindow) async throws {
        let folder = try scratchFolder("locked")
        let file = folder.appending(path: "Locked.har")
        let old = Data("an older HAR file, which stays".utf8)
        try old.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let dialog = try await openExportDialog(window)
        dialog.start(dialog.chosen, to: file, includesBodies: true, hidesSecrets: true)
        try await until("the export to fail") { !dialog.isExporting }
        let problem = string(gtk_label_get_text(cast(dialog.problem))) ?? ""
        try require(
            gtk_widget_get_visible(dialog.problem) != 0 && problem.hasPrefix("Reqly couldn't export")
                && !problem.contains(".reqly-save-") && !dialog.isClosed,
            "the failed export says “\(problem)”")
        try require(
            gtk_widget_get_visible(dialog.progressBox) == 0
                && gtk_widget_get_sensitive(dialog.exportButton) != 0,
            "after the failure, the bar shows, or Export… is off")
        try require(try Data(contentsOf: file) == old, "the failed export changed the old file")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        try require(left == ["Locked.har"], "beside the file: \(left)")
        let pictures = try await picturesInBothStyles(of: window.window, settling: window.window, "files-export-failed")
        dialog.close()
        try await until("the dialog to close") { dialog.isClosed && visibleDialog(over: window.window) == nil }
        note("an export into a folder Reqly can't write in: “\(problem)”, the old file whole; \(pictures)")
    }

    /// Save Session…'s question and Export as HAR… in GNOME's narrowest window, 360 pixels wide,
    /// with the text at 1.25: they fit, and GTK warns of nothing; then the window as it was.
    private func checkNarrowDialogs(_ window: MainWindow) async throws {
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        defer {
            gtk_settings_reset_property(gtk_settings_get_default(), "gtk-xft-dpi")
            gtk_window_set_default_size(cast(window.window), width, height)
        }
        try await resizeWindow(window.window, to: 360, text: 1.25)
        g_action_group_activate_action(cast(window.window), "save-session", nil)
        let alert = try await shownDialog(over: window.window, "AdwAlertDialog")
        let alertPictures = try await picturesInBothStyles(
            of: window.window, settling: window.window, "files-save-360-text-1.25")
        emit(raw(try present(button(saying: "Cancel", under: alert), "Save Session… has no Cancel")), "clicked")
        try await until("the question to close") { visibleDialog(over: window.window) == nil }
        let dialog = try await openExportDialog(window)
        let fit = contentFits(window.window)
        try require(fit.fits, "at 360 pixels, with Export as HAR…, the window needs \(fit.needs) of \(fit.has)")
        let exportPictures = try await picturesInBothStyles(
            of: window.window, settling: window.window, "files-export-360-text-1.25")
        dialog.close()
        try await until("the export dialog to close") { dialog.isClosed && visibleDialog(over: window.window) == nil }
        gtk_settings_reset_property(gtk_settings_get_default(), "gtk-xft-dpi")
        adw_navigation_split_view_set_show_content(window.inner, 0)
        gtk_window_set_default_size(cast(window.window), width, height)
        await settle()
        adw_overlay_split_view_set_show_sidebar(
            window.outer, cBool(adw_overlay_split_view_get_collapsed(window.outer) == 0))
        await settle()
        note(
            "at 360 pixels, with the text at 1.25: Save Session…'s question, \(alertPictures); Export as HAR…, "
                + exportPictures)
    }

    /// An empty HAR file's window: its name as its title, "“Empty.har” has no requests in it.",
    /// and Save Session… and Export as HAR… off.
    private func checkAnEmptyFile() async throws {
        let file = try scratchFolder("empty").appending(path: "Empty.har")
        try Data(#"{"log":{"version":"1.2","creator":{"name":"Reqly","version":"1"},"entries":[]}}"#.utf8).write(
            to: file)
        app.open([file])
        var opened: MainWindow?
        try await until("Empty.har's window") {
            opened = self.app.fileWindows.first { $0.model.fileName == "Empty.har" }
            return opened.map { $0.model.session != nil && !$0.model.isOpening } ?? false
        }
        let empty = try present(opened, "Empty.har has no window")
        await settle(empty.window)
        let title = string(gtk_window_get_title(cast(empty.window))) ?? ""
        let words = "“Empty.har” has no requests in it."
        try require(title == "Empty.har", "the empty file's window is titled \(title)")
        try require(shownLabels(under: empty.window).contains(words), "the empty file's window doesn't say \(words)")
        try requireSavingIs(on: false, in: empty, "the empty file's window")
        g_action_group_activate_action(cast(empty.window), "save-session", nil)
        g_action_group_activate_action(cast(empty.window), "export-har", nil)
        await settle(empty.window)
        try require(visibleDialog(over: empty.window) == nil, "saving or exporting an empty session opened a dialog")
        let pictures = try await picturesInBothStyles(of: empty.window, settling: empty.window, "files-empty")
        app.closeWindow(empty)
        try await until("the empty file's window to close") { self.app.fileWindows.isEmpty }
        note("Empty.har: “\(words)”, saving and exporting off; \(pictures)")
    }

    /// Mac 1.0.reqly, Windows.reqly and Linux.reqly, each in a window of its own, with its name as
    /// its title and, beside a document, in its status line, and its 16 requests, the first one's
    /// details read; Mac 1.0.reqly again brings its window forward, rather than a second one.
    private func checkTheSamples() async throws {
        let mac = try Self.macSession()
        let folder = mac.deletingLastPathComponent()
        let files = [mac, folder.appending(path: "Windows.reqly"), folder.appending(path: "Linux.reqly")]
        app.open(files)
        var shown: [String] = []
        for file in files {
            let opened = try await openInItsWindow(file, rows: 16)
            let name = file.lastPathComponent
            let title = string(gtk_window_get_title(cast(opened.window))) ?? ""
            let status = string(gtk_label_get_text(cast(opened.statusLabel))) ?? ""
            let document = allWidgets(under: opened.statusLine).contains {
                g_type_check_instance_is_a(cast($0), gtk_image_get_type()) != 0
                    && string(gtk_image_get_icon_name(cast($0))) == "text-x-generic-symbolic"
            }
            try require(
                title == name && status == name && document,
                "\(name)'s window: “\(title)”, “\(status)”, \(document ? "a" : "no") document")
            // All Traffic's title is the file's name, as on the Mac, and no capture dot shows.
            let heading = string(adw_window_title_get_title(cast(opened.listTitle))) ?? ""
            let dot = allWidgets(under: opened.statusLine).first { gtk_widget_has_css_class($0, "status-dot") != 0 }
            try require(
                heading == name && dot.map { gtk_widget_get_visible($0) == 0 } == true,
                "\(name)'s list is titled “\(heading)”, its status line's dot \(dot == nil ? "missing" : "shown")")
            let session = try present(opened.model.session, "\(name)'s session isn't open")
            let first = try present(await session.rowIDs().ids.first, "\(name) has no requests")
            opened.list.select(id: first)
            try await until("\(name)'s first request's details") { opened.details.details?.exchange.id == first }
            shown.append(name)
        }
        try require(app.fileWindows.count == 3, "\(app.fileWindows.count) windows show the three files")
        app.open([mac])
        await settle()
        try require(app.fileWindows.count == 3, "Mac 1.0.reqly again made a window of its own")
        let linux = try present(
            app.fileWindows.first { $0.model.fileName == "Linux.reqly" }, "Linux.reqly has no window")
        let pictures = try await picturesInBothStyles(of: linux.window, settling: linux.window, "files-linux")
        for window in app.fileWindows {
            app.closeWindow(window)
        }
        try await until("the files' windows to close") { self.app.fileWindows.isEmpty }
        note(
            "\(shown.joined(separator: ", ")): a window each, 16 requests, the name in the title, the list's "
                + "title and the status line, by a document, with no dot; again, the same window; \(pictures)")
    }

    /// A HAR file of 421 requests, then the session saved from its window, each opened in a window
    /// of its own, shows its newest rows, as on the Mac, without scrolling, and screen readers find
    /// them. The rows come into the list while the window says the file is opening, before GTK has
    /// laid the list out: asked for the newest row then, GTK made rows only where none showed.
    private func checkABigFile() async throws {
        let folder = try scratchFolder("big")
        let har = folder.appending(path: "Big.har")
        try Self.harFile(requests: 421).write(to: har)
        let reqly = folder.appending(path: "Big.reqly")
        var found: [String] = []
        for file in [har, reqly] {
            let opened = try await openInItsWindow(file, rows: 421)
            found.append(try await newestRows(in: opened))
            if file == har {
                let saved = await opened.saveSession(to: reqly, hidingSecrets: false)
                try require(saved, "Big.har's session wasn't saved")
            }
            app.closeWindow(opened)
            try await until("\(file.lastPathComponent)'s window to close") { self.app.fileWindows.isEmpty }
        }
        note(
            "a file of 421 requests opens at its newest rows: Big.har, \(found[0]); Big.reqly, saved from it, "
                + found[1])
    }

    /// The rows a file's window of many requests shows whole, without scrolling, which are its
    /// newest, the newest with the keyboard's focus, as screen readers find them too.
    private func newestRows(in window: MainWindow) async throws -> String {
        let list = window.list
        let name = window.model.fileName ?? ""
        let newest = try present(list.exchange(at: list.count - 1), "\(name) has no rows")
        let whole = (0..<list.count).compactMap { list.exchange(at: $0) }.filter { list.rowIsInView($0) }
        try require(
            whole.count >= 10 && whole.contains(newest),
            "\(name)'s window shows \(whole.count) rows whole, \(whole.contains(newest) ? "" : "not ")its newest")
        // The list has the keyboard's focus as the window opens, on its newest row, where it is,
        // rather than on its first, out of view, which GTK gives a list's first focus to.
        try await until("\(name)'s newest row to have the keyboard's focus", seconds: 3) {
            list.focusedExchange == newest && list.rowIsInView(newest)
        }
        let last = RowText.position(list.count - 1, of: list.count)
        let heard = try await AccessibilityTree.read(depth: 40, children: 200).subtree {
            $0.role == "frame" && $0.name == name
        }
        .filter { $0.role == "table row" && $0.has("showing") && $0.description.hasPrefix("Request ") }
        let first = heard.first?.description ?? "none"
        try require(
            heard.count >= 10 && heard.contains { $0.description == last },
            "screen readers find \(heard.count) rows in \(name)'s window, \(first) first")
        return "\(whole.count) rows whole, to “\(last)”, which has the focus; screen readers find \(heard.count) rows"
    }

    /// A HAR file of `requests` requests to the same server, each answered with a little JSON.
    private static func harFile(requests: Int) throws -> Data {
        let start = Date(timeIntervalSince1970: 1_766_000_000)
        let entries = (1...requests).map { n -> [String: Any] in
            [
                "startedDateTime": start.addingTimeInterval(Double(n)).formatted(.iso8601),
                "time": 5,
                "request": [
                    "method": "GET", "url": "http://127.0.0.1:8765/data.json?i=\(n)", "httpVersion": "HTTP/1.1",
                ],
                "response": [
                    "status": 200, "statusText": "OK", "httpVersion": "HTTP/1.1",
                    "headers": [["name": "Content-Type", "value": "application/json"]],
                    "content": ["size": 9, "mimeType": "application/json", "text": "{\"n\":\(n)}"],
                ],
            ]
        }
        let creator = ["name": "Reqly", "version": "1"]
        let log: [String: Any] = ["log": ["version": "1.2", "creator": creator, "entries": entries]]
        return try JSONSerialization.data(withJSONObject: log)
    }

    /// A damaged file, a session a newer Reqly saved, and a HAR file that isn't one, each in its
    /// window, saying why it didn't open, in the core's words.
    private func checkFilesThatDontOpenSay() async throws {
        let folder = try scratchFolder("unopened")
        let damaged = folder.appending(path: "Damaged.reqly")
        try Data("this isn't a session".utf8).write(to: damaged)
        let newer = folder.appending(path: "Newer.reqly")
        let linux = try Self.macSession().deletingLastPathComponent().appending(path: "Linux.reqly")
        try FileManager.default.copyItem(at: linux, to: newer)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: newer.path)
        try SQLiteFile.run("INSERT INTO grdb_migrations (identifier) VALUES ('v99: from the future')", on: newer)
        let bad = folder.appending(path: "Bad.har")
        try Data("{ not a HAR file".utf8).write(to: bad)
        let expected = [
            ("Damaged.reqly", "This file isn't a session that Reqly saved."),
            ("Newer.reqly", "A newer version of Reqly saved this session. Update Reqly to open it."),
            ("Bad.har", "Reqly couldn't read this file as HAR."),
        ]
        app.open([damaged, newer, bad])
        try await until("the three files' windows to say why they didn't open", seconds: 10) {
            self.app.fileWindows.count == 3 && self.app.fileWindows.allSatisfy(\.showsProblem)
        }
        for (name, problem) in expected {
            let window = try present(app.fileWindows.first { $0.model.fileName == name }, "\(name) has no window")
            let said = window.model.problem ?? ""
            let title = "Reqly Couldn't Open “\(name)”"
            try require(
                said == problem && shownLabels(under: window.window).contains(title), "\(name)'s window says “\(said)”")
        }
        let newerWindow = try present(app.fileWindows.first { $0.model.fileName == "Newer.reqly" }, "no Newer.reqly")
        let pictures = try await picturesInBothStyles(
            of: newerWindow.window, settling: newerWindow.window, "files-newer")
        for window in app.fileWindows {
            app.closeWindow(window)
        }
        try await until("their windows to close") { self.app.fileWindows.isEmpty }
        note("\(expected.map { "\($0.0): “\($0.1)”" }.joined(separator: "; ")); \(pictures)")
    }

    /// Open… asks with GTK's file dialog, "Open", for several files, with "Sessions and HAR Files",
    /// "Reqly Sessions" and "HAR Files", the first chosen; the file chosen opens in its window.
    private func checkOpenDialog() async throws {
        let before = shownWindows()
        activate("open")
        let chooser = try await FileChooser.opened(since: before, in: self)
        let filters = try chooser.filters()
        let several = try chooser.selectsSeveral()
        let chooserTitle = chooser.title
        try require(
            chooserTitle == "Open" && several && filters.names == SessionWords.openFilters.map(\.name)
                && filters.chosen == SessionWords.openFilters.first?.name,
            "Open… is “\(chooserTitle)”, \(several ? "several" : "one"), \(filters)")
        let linux = try Self.macSession().deletingLastPathComponent().appending(path: "Linux.reqly")
        try await chooser.open(linux, check: self)
        let opened = try await openInItsWindow(linux, rows: 16)
        app.closeWindow(opened)
        try await until("Linux.reqly's window to close") { self.app.fileWindows.isEmpty }
        note(
            "Open…: GTK's “\(chooserTitle)”, for several files, \(filters.names.joined(separator: ", ")); "
                + "Linux.reqly, chosen, opens")
    }

    /// In a copy of Reqly whose `TMPDIR` is on another file system than the scratch folder, as a
    /// tmpfs `/tmp` is on Debian 13 and Ubuntu 26.04: the window's session saved over a file in the
    /// scratch folder, and its list exported over another, each keep the file's permissions and
    /// leave nothing beside it, such as the folder named after the file the old code left.
    private func checkSavingOnAnotherFileSystem() async throws {
        let window = window
        let session = try await session()
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"] ?? ""
        // Nothing listens on port 9, so the request fails at once, without leaving the computer.
        _ = try await session.send(RequestDraft(url: "http://127.0.0.1:9/elsewhere"))
        try await until("the request's row") { window.list.total == 1 }
        let folder = try scratchFolder("elsewhere")
        let file = folder.appending(path: "Weatherly.reqly")
        try Data("an older file".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let saved = await window.saveSession(to: file, hidingSecrets: false)
        try require(saved, "saving over the file failed")
        try requireAlone(file, mode: 0o640, startingWith: Data("SQLite format 3\0".utf8))
        let har = folder.appending(path: "Weatherly.har")
        try Data("an older HAR file".utf8).write(to: har)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: har.path)
        let dialog = try await openExportDialog(window)
        dialog.start(dialog.chosen, to: har, includesBodies: true, hidesSecrets: true)
        try await until("the export to end") { dialog.isClosed }
        try requireAlone(har, others: ["Weatherly.reqly"], mode: 0o600, startingWith: Data("{".utf8))
        note(
            "TMPDIR \(temporary), on another file system: a session saved and a HAR file exported over files "
                + "in the scratch folder, nothing else beside them, their modes 640 and 600 kept")
    }
}

/// Words a part hears, in order.
@MainActor
final class SaidInOrder {
    var all: [String] = []
}
