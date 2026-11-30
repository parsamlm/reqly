import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

extension SelfCheck {
    /// Protobuf: `.proto` files, a body read by its type from the menu, the hint and Settings' page.
    static let protobufParts: [Part] = [
        Part(name: "protobuf", seconds: 120) { try await $0.checkProtobuf() }
    ]

    /// A protobuf body from the test server, read by field number, with the message type menu
    /// saying "No Schema" and the hint offering Add .proto Files…; then a folder of `.proto` files
    /// the part writes, added as the menu's Add Folder… adds it, and every window's body read again,
    /// the live window's and a second window's details; the type chosen from the menu, and the
    /// body read as it; Protobuf Settings… opening Settings on the Protobuf page, with the folder,
    /// its count, the summary, and a file with a mistake under Problems once reloaded; then the
    /// folder removed, and both bodies by number again. Pictures of the body and the page in light
    /// and dark. Every step fails on any warning from GTK, libadwaita or GLib but the ones it gives
    /// for choosing a folder, or opening one, with no portal.
    func checkProtobuf() async throws {
        let session = try await session()
        try await until("the .proto files to be read", seconds: 10) { model.protobuf != nil }
        for source in model.protobuf?.sources ?? [] {
            await model.removeProtobufSource(source.path)
        }
        let folder = try scratchFolder("protos")
        let file = folder.appending(path: "weatherly/v1/forecast.proto")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(TestServer.protoSource.utf8).write(to: file)

        let traffic = try await startTraffic()
        defer { traffic.server.stop() }
        // A target of its own, as other parts may ask for /protobuf too.
        let answer = try await traffic.client.send(traffic.server.url(.protobuf, "part=protobuf"))
        try await stopTraffic()
        try require(answer.status == 200, "the test server answered \(answer.status)")
        let id = try await newestExchange(session) { $0.target == "/protobuf?part=protobuf" }

        let other = try await OtherDetails.open(over: window.window, model: model.live)
        defer {
            other.close()
            // The list back, if the details went over it.
            _ = window.goBack()
        }
        let opening = Opening()
        try await withoutWarnings(during: { opening.times }) {
            let view = try await showResponse(id)
            let second = try await other.showResponse(id, in: self)
            try checkByNumber(view, hasTypes: false)
            try checkByNumber(second, hasTypes: false)
            let entries = SelfCheck.entries(of: view.typeMenu.menu)
            try require(
                entries == ["Automatic", "Add .proto Files…", "Add Folder…", "Protobuf Settings…"],
                "the menu has \(entries)")
            try requireActions(view)
            let tree = try await AccessibilityTree.read()
            let button = try present(
                tree.nodes.first { $0.name == "Message Type: No Schema" },
                "the accessibility tree has no “Message Type: No Schema”")
            try require(
                button.description == "Fields show by number. Choose a message type.",
                "the menu's button is described as “\(button.description)”")
            note("read by number: “No Schema”, read as “Message Type: No Schema”, the hint with Add .proto Files…")
            note("its menu: \(entries.joined(separator: ", "))")
            try await bodyPictures(view, "protobuf-by-number")

            // The hint's Add .proto Files…: GTK's file dialog, for several .proto files; cancelled.
            let files = try await ProtoFileDialog.opened(in: self) {
                emit(raw(view.typeMenu.hintButton), "clicked")
            }
            let (filesTitle, filters) = (files.title, try files.filters())
            try require(
                filesTitle == "Add .proto Files" && (try files.selectsSeveral()) && filters == [".proto Files"],
                "Add .proto Files… opened “\(filesTitle)”, filters \(filters)")
            try await files.cancel(in: self)
            try require(model.protobuf?.sources.isEmpty == true, "a cancelled file dialog added a file")
            note("the hint's Add .proto Files…: GTK's “\(filesTitle)”, several, “.proto Files”; cancelled, none added")

            // Add Folder…, from the menu: GTK's folder dialog, and the folder chosen in it.
            let reads = (view.typeMenu.readCount, second.typeMenu.readCount)
            let folders = try await ProtoFileDialog.opened(in: self) {
                g_action_group_activate_action(cast(view.typeMenu.actions), "add-proto-folder", nil)
            }
            let foldersTitle = folders.title
            try require(
                foldersTitle == "Add a Folder of .proto Files" && (try folders.choosesFolders()),
                "Add Folder… opened “\(foldersTitle)”, which doesn't choose folders")
            try await folders.choose(folder, in: self)
            try await until("the folder to be on the list", seconds: 10) {
                model.protobuf?.sources.map { URL(filePath: $0.path).resolvingSymlinksInPath().path }
                    == [folder.resolvingSymlinksInPath().path]
            }
            let folderPath = try present(model.protobuf?.sources.first?.path, "the list has no folder")
            note("the menu's Add Folder…: GTK's “\(foldersTitle)”, the folder chosen in it, and on the list")
            try await until("both bodies to be read again with the files", seconds: 10) {
                view.typeMenu.readCount > reads.0 && second.typeMenu.readCount > reads.1
                    && view.body?.hasMessageTypes == true && second.body?.hasMessageTypes == true
            }
            try checkByNumber(view, hasTypes: true)
            try checkByNumber(second, hasTypes: true)
            let types = SelfCheck.entries(of: view.typeMenu.menu)
            try require(
                types == [
                    "Automatic", "weatherly.v1.Day", "weatherly.v1.Forecast", "Add .proto Files…", "Add Folder…",
                    "Protobuf Settings…",
                ], "the menu has \(types)")
            note("the folder added: both windows' bodies read again, the hint now says to choose the type")

            // The type chosen from the menu, for bodies like this one, in both windows.
            g_action_group_activate_action(
                cast(view.typeMenu.actions), "message-type", g_variant_new_string("weatherly.v1.Forecast"))
            for shown in [view, second] {
                try await until("the body to be read as Forecast", seconds: 10) {
                    shown.body?.body.protobufType == "weatherly.v1.Forecast"
                        && shown.body?.chosenType == "weatherly.v1.Forecast"
                        && gtk_widget_get_visible(shown.typeMenu.hint) == 0
                }
                let label = string(gtk_label_get_text(cast(shown.typeMenu.buttonLabel))) ?? ""
                try require(label == "Forecast", "the menu's button says \(label)")
                let text =
                    shown.body?.body.copyableText(in: .formatted) ?? shown.body?.body.copyableText(in: .tree) ?? ""
                try require(
                    text.contains("city") && text.contains("Tehran"),
                    "the body read as Forecast says \(text.prefix(200))")
            }
            let state = g_action_group_get_action_state(cast(view.typeMenu.actions), "message-type")
            let chosen = state.flatMap { string(g_variant_get_string($0, nil)) }
            state.map { g_variant_unref($0) }
            try require(chosen == "weatherly.v1.Forecast", "the menu's choice is \(chosen ?? "none")")
            note("Forecast chosen from the menu: both bodies read as weatherly.v1.Forecast, city Tehran, no hint")
            try await bodyPictures(view, "protobuf-forecast")

            opening.times = try await checkProtobufPage(folder: folder, path: folderPath, view: view)

            // The folder removed, by its Remove: by number again, in both windows.
            try require(model.protobuf?.sources.isEmpty == true, "the folder is still on the list")
            for shown in [view, second] {
                try await until("the body to be read by number again", seconds: 10) {
                    shown.body?.body.protobufType == nil && shown.body?.hasMessageTypes == false
                        && gtk_widget_get_visible(shown.typeMenu.hintButton) != 0
                }
            }
            g_action_group_activate_action(cast(view.typeMenu.actions), "message-type", g_variant_new_string(""))
            try await until("the choice to be Automatic again", seconds: 10) { view.body?.chosenType == nil }
            note("the folder removed: both by number again; then Automatic chosen again")
        }
    }

    /// What GTK says, before it shows its own dialog, when it's asked to choose a folder where
    /// there's no file portal, or one older than version 3, as in the self-check's container. On a
    /// desktop the portal asks.
    static let noFolderPortal = "GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER is not supported by GtkFileChooserNativePortal"
    /// What GTK says as Open Containing Folder finds no portal to open folders with, as in the
    /// self-check's container, before it fails.
    static let noOpenURIPortal = "Not a supported version of the OpenURI portal"
    /// What GTK 4.14 says, once for each of a few widgets, as Settings, which Reqly keeps, opens
    /// again after another window was active and a screen reader read Reqly's windows while it was
    /// closed: 6 times with Step 4's General and HTTPS pages alone, 8 with all four.
    static let settingsOpenedAgain = "gtk_at_context_set_accessible_role: assertion '!self->realized' failed"

    /// Runs `body`, and fails if GTK, libadwaita or GLib warned meanwhile, apart from GTK's for
    /// choosing a folder, or opening one, with no portal, and GTK 4.14's as Settings opened again,
    /// while `opening` was, by the times GLib's messages give.
    private func withoutWarnings(
        during opening: () -> ClosedRange<String>?, _ body: () async throws -> Void
    ) async throws {
        let lines = try await standardError(during: body).lines
        let warnings = lines.filter { $0.contains("-WARNING") || $0.contains("-CRITICAL") }
        let noPortal = [Self.noFolderPortal, Self.noOpenURIPortal]
        let portal = warnings.filter { line in noPortal.contains { line.contains($0) } }
        let reopened = warnings.filter { line in
            guard line.contains(Self.settingsOpenedAgain), let opening = opening() else { return false }
            return Self.time(of: line).map(opening.contains) ?? false
        }
        let others = warnings.filter { !portal.contains($0) && !reopened.contains($0) }
        for words in noPortal where portal.contains(where: { $0.contains(words) }) {
            note("GTK said, with no portal here: “\(words)…”")
        }
        if !reopened.isEmpty {
            note("GTK said \(reopened.count) times as Settings opened again: “\(Self.settingsOpenedAgain)”")
        }
        note("GTK's other warnings meanwhile: \(others.isEmpty ? "none" : others.joined(separator: " | "))")
        try require(others.isEmpty, "GTK warned \(others.count) times: \(others.prefix(3).joined(separator: " | "))")
    }

    /// The time on a GLib message, such as "08:13:18.499", or now, as it would be.
    static func time(of line: String? = nil) -> String? {
        guard let line else {
            var now = timeval()
            gettimeofday(&now, nil)
            var parts = tm()
            var seconds = now.tv_sec
            localtime_r(&seconds, &parts)
            return String(
                format: "%02d:%02d:%02d.%03d", parts.tm_hour, parts.tm_min, parts.tm_sec, Int(now.tv_usec / 1000))
        }
        return line.range(of: #"\d\d:\d\d:\d\d\.\d\d\d"#, options: .regularExpression).map { String(line[$0]) }
    }

    /// The body, read by field number: "No Schema" and its tooltip, and the hint, with Add .proto
    /// Files… while the files have no types.
    private func checkByNumber(_ view: BodyView, hasTypes: Bool) throws {
        let body = try present(view.body, "the view has no body")
        try require(body.body.readsAsProtobuf && body.body.protobufType == nil, "the body isn't read by number")
        let menu = view.typeMenu
        let label = string(gtk_label_get_text(cast(menu.buttonLabel))) ?? ""
        try require(
            gtk_widget_get_visible(menu.button) != 0 && label == "No Schema",
            "the menu's button says \(label)")
        let tooltip = stringProperty(raw(menu.button), "tooltip-text")
        try require(
            tooltip == "Fields show by number. Choose a message type.", "the button's tooltip is \(tooltip ?? "none")")
        let hint = shownText(menu.hintLabel)
        try require(
            gtk_widget_get_visible(menu.hint) != 0 && hint == ProtobufWords.hint(hasMessageTypes: hasTypes),
            "the hint says \(hint ?? "nothing")")
        try require(
            (gtk_widget_get_visible(menu.hintButton) != 0) == !hasTypes, "the hint's Add .proto Files… is wrong")
    }

    /// The menu's commands' actions: Add .proto Files… and Add Folder… on the body, Protobuf
    /// Settings… the app's.
    private func requireActions(_ view: BodyView) throws {
        for name in ["message-type", "add-proto-files", "add-proto-folder"] {
            try require(
                g_action_group_has_action(cast(view.typeMenu.actions), name) != 0, "the menu has no body.\(name)")
        }
        try require(
            g_action_map_lookup_action(cast(app.application), "protobuf-settings") != nil,
            "there's no app.protobuf-settings")
        try require(
            string(gtk_actionable_get_action_name(cast(view.typeMenu.hintButton))) == "body.add-proto-files",
            "the hint's button doesn't add files")
    }

    /// Settings › Protobuf, opened by the menu's Protobuf Settings…: the folder, with its path and
    /// count, Open Containing Folder and Remove named, the summary; a file with a mistake under
    /// Problems once reloaded.
    /// When Settings opened, by the clock GLib's messages give.
    private func checkProtobufPage(folder: URL, path: String, view: BodyView) async throws -> ClosedRange<String>? {
        let start = Self.time()
        activate("protobuf-settings")
        try await until("Settings › Protobuf to open", seconds: 5) {
            window.settings?.protobufPage.map { gtk_widget_get_mapped($0.page) != 0 } ?? false
        }
        await settle()
        let opening = start.flatMap { start in Self.time().map { start...$0 } }
        let page = try present(window.settings?.protobufPage, "Settings has no Protobuf page")
        try require(page.sourceRows.count == 1, "the page lists \(page.sourceRows.count) sources")
        let source = page.sourceRows[0]
        try require(
            string(adw_preferences_row_get_title(cast(source.row))) == folder.lastPathComponent
                && rowSubtitle(source.row) == ProtobufWords.shortPath(path)
                && shownText(source.count) == "1 file",
            "the folder's row says \(rowSubtitle(source.row)), \(shownText(source.count) ?? "")")
        try require(shownText(page.summary) == "2 message types.", "the summary says \(shownText(page.summary) ?? "")")
        try require(gtk_widget_get_visible(page.problemsGroup) == 0, "Problems shows with none")
        let tree = try await AccessibilityTree.read()
        for name in [
            "Open Containing Folder of \(folder.lastPathComponent)", "Remove \(folder.lastPathComponent)", "Add Files…",
            "Add Folder…", "Reload",
        ] {
            try require(tree.nodes.contains { $0.name == name }, "the accessibility tree has no “\(name)”")
        }
        note("Protobuf Settings…: the page, \(folder.lastPathComponent), 1 file, “2 message types.”, its buttons named")
        try await settingsPictures("protobuf-page")
        try await atNarrowWidth { try await settingsPictures("protobuf-page-narrow") }

        // Open Containing Folder, with no portal or file manager here: a toast says why it
        // couldn't, and Reqly goes on.
        emit(raw(source.open), "clicked")
        let couldnt = "Reqly couldn't open the folder: "
        try await until("Open Containing Folder's toast", seconds: 10) {
            DetailsBlocks.lastToastWords?.hasPrefix(couldnt) == true
        }
        note("Open Containing Folder with nothing here to open folders: “\(DetailsBlocks.lastToastWords ?? "")”")

        try Data("syntax = \"proto3\";\nmessage Broken {\n  string name = ;\n}\n".utf8)
            .write(to: folder.appending(path: "broken.proto"))
        emit(raw(page.reloadButton), "clicked")
        try await until("the mistake under Problems", seconds: 10) {
            gtk_widget_get_visible(page.problemsGroup) != 0 && !page.problemRows.isEmpty
                && shownText(source.count) == "2 files"
        }
        let problem = string(adw_preferences_row_get_title(cast(page.problemRows[0]))) ?? ""
        try require(problem.hasPrefix("broken.proto") && problem.contains(", line 3"), "the problem is at \(problem)")
        note("a file with a mistake, reloaded: “\(problem)”, \(rowSubtitle(page.problemRows[0]))")
        try await settingsPictures("protobuf-problems")
        try FileManager.default.removeItem(at: folder.appending(path: "broken.proto"))

        // More than 24 types: the menu's types in a submenu for each package, No Package last.
        let bulk = (1...24).map { "message M\($0) {\n  string name = 1;\n}\n" }.joined()
        let extra = [folder.appending(path: "bulk.proto"), folder.appending(path: "loose.proto")]
        try Data("syntax = \"proto3\";\npackage bulk.v1;\n\(bulk)".utf8).write(to: extra[0])
        try Data("syntax = \"proto3\";\nmessage Loose {\n  string name = 1;\n}\n".utf8).write(to: extra[1])
        emit(raw(page.reloadButton), "clicked")
        var entries: [String] = []
        try await until("the menu's types in submenus", seconds: 10) {
            entries = SelfCheck.entries(of: view.typeMenu.menu)
            return entries.contains("No Package › Loose")
        }
        let top = entries.filter { !$0.contains(" › ") }
        let packages = ["bulk.v1", "weatherly.v1", "No Package"]
        let inPackages = ["bulk.v1 › bulk.v1.M24", "weatherly.v1 › weatherly.v1.Forecast"]
        try require(
            top == ["Automatic"] + packages + ["Add .proto Files…", "Add Folder…", "Protobuf Settings…"]
                && inPackages.allSatisfy(entries.contains), "with 27 types, the menu has \(top)")
        note("27 types: the menu has \(top.joined(separator: ", ")), each package's types in its submenu")
        for file in extra {
            try FileManager.default.removeItem(at: file)
        }
        emit(raw(page.reloadButton), "clicked")
        try await until("the menu's two types again", seconds: 10) {
            SelfCheck.entries(of: view.typeMenu.menu).contains("weatherly.v1.Forecast")
        }
        try await checkProtobufSettingsOverAnEditor(page)

        // The folder removed by its Remove, which had the keyboard's focus: Add Files… has it now.
        let remove = try present(page.sourceRows.first?.remove, "the folder's row has gone")
        gtk_widget_grab_focus(remove)
        try require(focusIsIn(remove), "Remove didn't take the focus")
        emit(raw(remove), "clicked")
        do {
            try await until("the folder to go, and the focus to go to Add Files…", seconds: 10) {
                page.sourceRows.isEmpty && model.protobuf?.sources.isEmpty == true && focusIsIn(page.addFilesButton)
            }
        } catch {
            let focus = gtk_widget_get_root(page.page).flatMap { gtk_root_get_focus($0) }
            let focused = focus.map { "\(typeName(raw($0))) “\(string(gtk_widget_get_tooltip_text($0)) ?? "")”" }
            throw Failure(
                "the folder didn't go, or the focus didn't go to Add Files…: \(page.sourceRows.count) rows, "
                    + "\(model.protobuf?.sources.count ?? -1) sources, the focus on \(focused ?? "nothing")")
        }
        note("the folder removed by its Remove, which had the focus: Add Files… has it now")
        try await closeSettingsDialog()
        return opening
    }

    /// Protobuf Settings… while Settings shows a Connections editor, as from another window's
    /// message type menu: the editor goes, Settings shows its Protobuf page, and the keyboard's
    /// focus stays off the Connections page.
    private func checkProtobufSettingsOverAnEditor(_ protobuf: ProtobufPage) async throws {
        let settings = try present(window.settings, "Settings isn't open")
        let connections = try present(settings.connectionsPage, "Settings has no Connections page")
        adw_preferences_dialog_set_visible_page_name(cast(settings.dialog), ConnectionsPage.name)
        try await until("Connections to show", seconds: 5) { gtk_widget_get_mapped(connections.page) != 0 }
        connections.addCertificate()
        let adder = try await shownEditor(connections, ClientCertificateAdder.self)
        // What the action does, from a window with no dialog over it.
        window.showProtobufSettings()
        try await until("the editor to go, and Protobuf to show", seconds: 5) {
            connections.editor == nil && gtk_widget_get_mapped(adder.subpage.page) == 0
                && gtk_widget_get_mapped(protobuf.page) != 0
        }
        await settle()
        let hidden = [connections.addCertificateButton, connections.addReverseButton, connections.upstreamRow]
        try require(!hidden.contains(where: focusIsIn), "the focus went to the hidden Connections page")
        note("Protobuf Settings… over New Client Certificate: the editor went, and the Protobuf page shows")
    }

    /// The live window's details, showing `id`'s Response page, once its body shows.
    private func showResponse(_ id: ExchangeID) async throws -> BodyView {
        let details = window.details
        window.list.select(id: id)
        try await until("the details to show request #\(id.rawValue)", seconds: 5) {
            details.shown == id && details.details?.exchange.id == id
        }
        _ = window.openDetails()
        details.show(page: .response)
        try await until("the response's body", seconds: 10) {
            details.isBuilt(.response) && details.bodies[.response]?.body != nil
        }
        await settle()
        return try present(details.bodies[.response], "the Response page has no body")
    }

    /// Pictures of the live window, showing the details, light and dark: the details alone have no
    /// background of their own, which the window draws.
    private func bodyPictures(_ view: BodyView, _ name: String) async throws {
        let manager = adw_style_manager_get_default()
        let scheme = adw_style_manager_get_color_scheme(manager)
        defer { adw_style_manager_set_color_scheme(manager, scheme) }
        var files: [String] = []
        for (style, forced) in [("light", ADW_COLOR_SCHEME_FORCE_LIGHT), ("dark", ADW_COLOR_SCHEME_FORCE_DARK)] {
            adw_style_manager_set_color_scheme(manager, forced)
            await settle()
            let file = try picture("\(name)-\(style).png")
            let size = try await ownPicture(window.window, to: file)
            files.append("\(file.lastPathComponent) (\(size))")
        }
        note("pictures: \(files.joined(separator: ", "))")
    }
}

/// When Settings opened, as the part goes.
@MainActor
private final class Opening {
    var times: ClosedRange<String>?
}

/// A second window's details, as a file window's or a composer's, which hears the app's Protobuf
/// model too.
@MainActor
private final class OtherDetails {
    let window: Widget
    let details: DetailsPane

    private init(over parent: Widget, model: SessionModel) {
        window = adw_window_new()
        gtk_window_set_title(cast(window), "Self-check Details")
        gtk_window_set_transient_for(cast(window), cast(parent))
        gtk_window_set_default_size(cast(window), 700, 600)
        details = DetailsPane(model: model)
        let toasts = adw_toast_overlay_new()!
        adw_toast_overlay_set_child(cast(toasts), details.widget)
        adw_window_set_content(cast(window), toasts)
    }

    static func open(over parent: Widget, model: SessionModel) async throws -> OtherDetails {
        let other = OtherDetails(over: parent, model: model)
        gtk_window_present(cast(other.window))
        let deadline = monotonicMicroseconds() + 5_000_000
        while gtk_widget_get_mapped(other.window) == 0 {
            guard monotonicMicroseconds() < deadline else { throw SelfCheck.Failure("the second window didn't show") }
            try await Task.sleep(for: .milliseconds(10))
        }
        return other
    }

    func showResponse(_ id: ExchangeID, in check: SelfCheck) async throws -> BodyView {
        details.show(id)
        details.show(page: .response)
        try await check.until("the second window's body", seconds: 10) {
            details.isBuilt(.response) && details.bodies[.response]?.body != nil
        }
        return try check.present(details.bodies[.response], "the second window has no body")
    }

    func close() {
        gtk_window_destroy(cast(window))
    }
}

/// GTK's own file dialog, which GtkFileDialog shows where there's no file portal, as in the
/// self-check's container, found as it opens and answered as you would. Its calls are deprecated
/// since GTK 4.10, though every GTK 4 has them, so they're looked up as the part runs.
@MainActor
private struct ProtoFileDialog {
    let window: Widget

    private typealias GetBool = @convention(c) (UnsafeMutableRawPointer?) -> gboolean
    private typealias GetInt = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias GetModel = @convention(c) (UnsafeMutableRawPointer?) -> OpaquePointer?
    private typealias GetFile = @convention(c) (UnsafeMutableRawPointer?) -> OpaquePointer?
    private typealias SetFile =
        @convention(c) (UnsafeMutableRawPointer?, OpaquePointer?, UnsafeMutablePointer<UnsafeMutablePointer<GError>?>?)
        -> gboolean
    private typealias Respond = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void

    private static func call<Function>(_ name: String, as type: Function.Type) throws -> Function {
        guard let function = Newer.lookup(name, as: type) else { throw SelfCheck.Failure("GTK has no \(name)") }
        return function
    }

    /// The windows that show now.
    static func shown() -> [Widget] {
        let windows = gtk_window_get_toplevels()
        return (0..<g_list_model_get_n_items(windows)).compactMap { index in
            guard let window = g_list_model_get_item(windows, index) else { return nil }
            g_object_unref(window)
            let widget: Widget = cast(window)
            return gtk_widget_get_mapped(widget) != 0 ? widget : nil
        }
    }

    /// The file dialog `open` opens, once it shows.
    static func opened(in check: SelfCheck, by open: () -> Void) async throws -> ProtoFileDialog {
        let before = shown()
        open()
        var found: Widget?
        try await check.until("GTK's file dialog to open", seconds: 10) {
            found = shown().first { !before.contains($0) && typeName(raw($0)).hasPrefix("GtkFileChooser") }
            return found != nil
        }
        return ProtoFileDialog(window: try check.present(found, "no file dialog opened"))
    }

    var title: String { string(gtk_window_get_title(cast(window))) ?? "" }

    func selectsSeveral() throws -> Bool {
        try Self.call("gtk_file_chooser_get_select_multiple", as: GetBool.self)(raw(window)) != 0
    }

    /// Whether it chooses a folder, rather than files.
    func choosesFolders() throws -> Bool {
        try Self.call("gtk_file_chooser_get_action", as: GetInt.self)(raw(window))
            == Int32(GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER.rawValue)
    }

    /// Its filters' names, in order.
    func filters() throws -> [String] {
        guard let list = try Self.call("gtk_file_chooser_get_filters", as: GetModel.self)(raw(window)) else {
            return []
        }
        defer { g_object_unref(raw(list)) }
        return (0..<g_list_model_get_n_items(list)).compactMap { index -> String? in
            guard let filter = g_list_model_get_item(list, index) else { return nil }
            defer { g_object_unref(filter) }
            return string(gtk_file_filter_get_name(cast(filter)))
        }
    }

    /// What it would give now.
    private func chosen() throws -> String? {
        guard let file = try Self.call("gtk_file_chooser_get_file", as: GetFile.self)(raw(window)) else { return nil }
        defer { g_object_unref(raw(file)) }
        return takeString(g_file_get_path(file)).map { URL(filePath: $0).resolvingSymlinksInPath().path }
    }

    /// Chooses `folder`, again until the dialog says it would give it, as it reads its folders
    /// first, then answers as its Select button does.
    func choose(_ folder: URL, in check: SelfCheck) async throws {
        let setFile = try Self.call("gtk_file_chooser_set_file", as: SetFile.self)
        let setFolder = try Self.call("gtk_file_chooser_set_current_folder", as: SetFile.self)
        let wanted = folder.resolvingSymlinksInPath().path
        let file = g_file_new_for_path(folder.path)
        defer { g_object_unref(raw(file)) }
        let start = monotonicMicroseconds()
        var picked: String?
        repeat {
            // The folder chosen in its own folder, or, failing that, shown with nothing chosen.
            if monotonicMicroseconds() - start < 1_500_000 {
                _ = setFile(raw(window), file, nil)
            } else {
                _ = setFolder(raw(window), file, nil)
            }
            try? await Task.sleep(for: .milliseconds(200))
            picked = try chosen()
        } while picked != wanted && monotonicMicroseconds() - start < 3_000_000
        try check.require(picked == wanted, "GTK's file dialog would give \(picked ?? "nothing"), not \(wanted)")
        try await respond(GTK_RESPONSE_ACCEPT.rawValue, in: check)
    }

    func cancel(in check: SelfCheck) async throws {
        try await respond(GTK_RESPONSE_CANCEL.rawValue, in: check)
    }

    /// Answers, once, and again a second later while it still shows, up to ten times.
    private func respond(_ response: Int32, in check: SelfCheck) async throws {
        let respond = try Self.call("gtk_dialog_response", as: Respond.self)
        for _ in 0..<10 {
            guard Self.shown().contains(window) else { break }
            respond(raw(window), response)
            let answered = monotonicMicroseconds() + 1_000_000
            while monotonicMicroseconds() < answered, Self.shown().contains(window) {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try check.require(!Self.shown().contains(window), "GTK's file dialog didn't close")
        // What GTK 4.14 may leave as it closes goes within a second (FileDialogs).
        try? await Task.sleep(for: .milliseconds(1100))
    }
}
