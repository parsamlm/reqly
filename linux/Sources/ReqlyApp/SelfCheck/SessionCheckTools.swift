import CGtk
import Foundation
import GtkBinding

// What the files, composer, resend and protobuf parts share: GTK's own file dialog driven as you would,
// SQLite reached as Reqly's core reaches it, the windows and widgets that show, the clipboard,
// and pictures in light and dark.

extension SelfCheck {
    /// The windows that show now.
    func shownWindows() -> [Widget] {
        let windows = gtk_window_get_toplevels()
        return (0..<g_list_model_get_n_items(windows)).compactMap { index in
            guard let window = g_list_model_get_item(windows, index) else { return nil }
            g_object_unref(window)
            let widget: Widget = cast(window)
            return gtk_widget_get_mapped(widget) != 0 ? widget : nil
        }
    }

    /// Every widget under `root`, `root` first, depth first.
    func allWidgets(under root: Widget) -> [Widget] {
        var found = [root]
        var child = gtk_widget_get_first_child(root)
        while let widget = child {
            found += allWidgets(under: widget)
            child = gtk_widget_get_next_sibling(widget)
        }
        return found
    }

    /// The button under `root` whose words are `label`, as GtkButton or libadwaita's alert has it.
    func button(saying label: String, under root: Widget) -> Widget? {
        allWidgets(under: root).first { widget in
            g_type_check_instance_is_a(cast(widget), gtk_button_get_type()) != 0
                && (string(gtk_button_get_label(cast(widget))) == label
                    || allWidgets(under: widget).contains {
                        g_type_check_instance_is_a(cast($0), gtk_label_get_type()) != 0
                            && string(gtk_label_get_text(cast($0))) == label
                    })
        }
    }

    /// The words of every label under `root` that shows.
    func shownLabels(under root: Widget) -> [String] {
        allWidgets(under: root).filter {
            g_type_check_instance_is_a(cast($0), gtk_label_get_type()) != 0 && gtk_widget_is_visible($0) != 0
        }.compactMap { string(gtk_label_get_text(cast($0))) }
    }

    /// The words of the toasts that show in `window`.
    func toastWords(in window: Widget) -> [String] {
        allWidgets(under: window).filter { typeName(raw($0)) == "AdwToastWidget" }
            .flatMap { allWidgets(under: $0) }.filter { typeName(raw($0)) == "GtkLabel" }
            .compactMap { string(gtk_label_get_text(cast($0))) }
    }

    /// The text Reqly last put on the clipboard.
    func copiedWords() -> String? {
        guard let display = gdk_display_get_default(),
            let content = gdk_clipboard_get_content(gdk_display_get_clipboard(display))
        else { return nil }
        var value = GValue()
        g_value_init(&value, g_type_from_name("gchararray"))
        defer { g_value_unset(&value) }
        guard gdk_content_provider_get_value(content, &value, nil) != 0 else { return nil }
        return string(g_value_get_string(&value))
    }

    /// The picture Reqly last put on the clipboard: its width and height.
    func copiedPictureSize() -> (width: Int, height: Int)? {
        guard let display = gdk_display_get_default(),
            let content = gdk_clipboard_get_content(gdk_display_get_clipboard(display))
        else { return nil }
        var value = GValue()
        g_value_init(&value, gdk_texture_get_type())
        defer { g_value_unset(&value) }
        guard gdk_content_provider_get_value(content, &value, nil) != 0, let texture = g_value_get_object(&value)
        else { return nil }
        return (Int(gdk_texture_get_width(cast(texture))), Int(gdk_texture_get_height(cast(texture))))
    }

    /// Pictures of `widget` in light and dark, as `name`-light.png and `name`-dark.png, once
    /// `window` settles in each, and the style as it was after.
    func picturesInBothStyles(of widget: Widget, settling window: Widget, _ name: String) async throws -> String {
        let manager = adw_style_manager_get_default()
        let scheme = adw_style_manager_get_color_scheme(manager)
        defer { adw_style_manager_set_color_scheme(manager, scheme) }
        var taken: [String] = []
        for (style, forced) in [("light", ADW_COLOR_SCHEME_FORCE_LIGHT), ("dark", ADW_COLOR_SCHEME_FORCE_DARK)] {
            adw_style_manager_set_color_scheme(manager, forced)
            await settle(window)
            let file = try picture("\(name)-\(style).png")
            let size = try await ownPicture(widget, to: file)
            taken.append("\(file.lastPathComponent) (\(size))")
        }
        await settle(window)
        return taken.joined(separator: ", ")
    }

    /// Runs `step`, and fails if GTK, libadwaita or GLib warned meanwhile, but for one critical of
    /// GTK 4.14's for each of its file dialogs that `step` closed (see ``FileChooser/closings``).
    func withoutComplaints(_ name: String, _ step: () async throws -> Void) async throws {
        let closed = FileChooser.closings
        let (_, lines) = try await standardError { try await step() }
        var complaints = lines.filter { $0.contains("-WARNING **") || $0.contains("-CRITICAL **") }
        if gtk_get_major_version() == 4, gtk_get_minor_version() == 14 {
            for _ in closed..<FileChooser.closings {
                guard let left = complaints.firstIndex(where: FileChooser.isWhatClosingLeaves) else { break }
                complaints.remove(at: left)
            }
        }
        try require(complaints.isEmpty, "with \(name), GTK said \(complaints.prefix(3).joined(separator: " | "))")
    }

    /// Makes `window` the one you're in, as GTK tells screen readers of a focus only in that one,
    /// and GTK's file dialog, closing, may leave none so here, with no window manager to choose:
    /// X then refuses the focus GTK asks for with the time of the last key or click.
    func bringToTheFront(_ window: MainWindow) async throws {
        gtk_window_present(cast(window.window))
        try FakeInput.focus(window.window)
        try await until("the live window to be the one you're in") { gtk_window_is_active(cast(window.window)) != 0 }
    }

    /// The window at `width` pixels, with the text at `text` times its size, once it has settled.
    func resizeWindow(_ window: Widget, to width: Int32, text: Double = 1) async throws {
        let settings = gtk_settings_get_default()
        if text == 1 {
            gtk_settings_reset_property(settings, "gtk-xft-dpi")
        } else {
            set(raw(settings), "gtk-xft-dpi", .int(Int32(96 * 1024 * text)))
        }
        gtk_window_set_default_size(cast(window), width, 700)
        // GTK keeps the window on the screen, inside the shadow's margin.
        try await until("the window to be \(width) pixels wide", seconds: 5) {
            let shown = gtk_widget_get_width(window)
            return shown <= width && shown > width - 20
        }
        await settle(window)
    }

    /// Closes what an earlier part that failed may have left open: GTK's file dialogs, the dialogs
    /// over the live window, and its composers.
    func closeLeftovers() async throws {
        for window in shownWindows() where typeName(raw(window)).hasPrefix("GtkFileChooser") {
            gtk_window_destroy(cast(window))
        }
        while let dialog = visibleDialog(over: self.window.window) {
            adw_dialog_force_close(cast(dialog))
            await settle()
        }
        for composer in secondaries(ComposerWindow.self) {
            gtk_window_destroy(cast(composer.window))
        }
        try await until("what was left open to close") {
            self.secondaries(ComposerWindow.self).isEmpty && visibleDialog(over: self.window.window) == nil
        }
    }

    /// Whether `window`'s content fits its width: what it needs, and what the window has. Content
    /// that needs more is given more than the window has, and cut off, so it's measured against
    /// the window.
    func contentFits(_ window: Widget) -> (fits: Bool, needs: Int32, has: Int32) {
        guard let content = adw_application_window_get_content(cast(window)) else { return (false, 0, 0) }
        var minimum: Int32 = 0
        gtk_widget_measure(content, GTK_ORIENTATION_HORIZONTAL, -1, &minimum, nil, nil, nil)
        let width = min(gtk_widget_get_width(content), gtk_widget_get_width(window))
        return (minimum <= width, minimum, width)
    }
}

/// GTK's own file dialog, which GtkFileDialog shows where there's no file portal, as in the
/// self-check's container: found as it opens, read, and answered as you would, choosing a folder
/// and a name, or a file. Its calls are deprecated since GTK 4.10, though every GTK 4 has them,
/// so they're found as the self-check runs, rather than named, which the build would warn of.
@MainActor
struct FileChooser {
    let window: Widget

    /// How many of its dialogs the self-check has answered, with Cancel or as their accept button
    /// does. GTK 4.14's dialog may still be checking the file it was given as it goes, on a busy
    /// computer, as in CI's container beside other builds, and then logs a gtk_box_remove critical
    /// as it closes, which the self-check can't wait out for certain.
    static var closings = 0

    /// Whether `line` is that critical.
    static func isWhatClosingLeaves(_ line: String) -> Bool {
        line.contains("Gtk-CRITICAL **") && line.contains("gtk_box_remove: assertion")
    }

    private typealias GetString = @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutablePointer<CChar>?
    private typealias GetBool = @convention(c) (UnsafeMutableRawPointer?) -> gboolean
    private typealias GetInt = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias GetModel = @convention(c) (UnsafeMutableRawPointer?) -> OpaquePointer?
    private typealias GetFilter = @convention(c) (UnsafeMutableRawPointer?) -> OpaquePointer?
    private typealias SetFile =
        @convention(c) (UnsafeMutableRawPointer?, OpaquePointer?, UnsafeMutablePointer<UnsafeMutablePointer<GError>?>?)
        -> gboolean
    private typealias SetString = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void
    private typealias Respond = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void
    private typealias GetFile = @convention(c) (UnsafeMutableRawPointer?) -> OpaquePointer?

    private static func call<Function>(_ name: String, as type: Function.Type) throws -> Function {
        guard let function = Newer.lookup(name, as: type) else { throw SelfCheck.Failure("GTK has no \(name)") }
        return function
    }

    /// The dialog that opened since `before`, once it shows.
    static func opened(since before: [Widget], in check: SelfCheck) async throws -> FileChooser {
        var found: Widget?
        try await check.until("GTK's file dialog to open", seconds: 10) {
            found = check.shownWindows().first {
                !before.contains($0) && typeName(raw($0)).hasPrefix("GtkFileChooser")
            }
            return found != nil
        }
        return FileChooser(window: try check.present(found, "no file dialog opened"))
    }

    /// The dialog `open` opens, once it shows.
    static func opened(in check: SelfCheck, by open: () -> Void) async throws -> FileChooser {
        let before = check.shownWindows()
        open()
        return try await opened(since: before, in: check)
    }

    var title: String { string(gtk_window_get_title(cast(window))) ?? "" }

    /// The name it starts from, when it saves.
    func currentName() throws -> String {
        takeString(try Self.call("gtk_file_chooser_get_current_name", as: GetString.self)(raw(window))) ?? ""
    }

    func selectsSeveral() throws -> Bool {
        try Self.call("gtk_file_chooser_get_select_multiple", as: GetBool.self)(raw(window)) != 0
    }

    /// Whether it chooses a folder, rather than files.
    func choosesFolders() throws -> Bool {
        try Self.call("gtk_file_chooser_get_action", as: GetInt.self)(raw(window))
            == Int32(GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER.rawValue)
    }

    /// Its filters' names, in order, and the one chosen.
    func filters() throws -> (names: [String], chosen: String?) {
        guard let list = try Self.call("gtk_file_chooser_get_filters", as: GetModel.self)(raw(window)) else {
            return ([], nil)
        }
        defer { g_object_unref(raw(list)) }
        let names = (0..<g_list_model_get_n_items(list)).compactMap { index -> String? in
            guard let filter = g_list_model_get_item(list, index) else { return nil }
            defer { g_object_unref(filter) }
            return string(gtk_file_filter_get_name(cast(filter)))
        }
        let chosen = try Self.call("gtk_file_chooser_get_filter", as: GetFilter.self)(raw(window)).flatMap {
            string(gtk_file_filter_get_name($0))
        }
        return (names, chosen)
    }

    /// Saves as `name` in `folder`: chooses them, then Save, again until the dialog goes, as it may
    /// still read the folder.
    ///
    /// GTK 4.18 and later may keep the folder they started in for a moment after they're told
    /// another, and save there, so the folder is chosen again until the dialog says it would save
    /// to `folder`, for 3 s at the most.
    func save(as name: String, in folder: URL, check: SelfCheck) async throws {
        let setFolder = try Self.call("gtk_file_chooser_set_current_folder", as: SetFile.self)
        let setName = try Self.call("gtk_file_chooser_set_current_name", as: SetString.self)
        let wanted = folder.appending(path: name).resolvingSymlinksInPath().path
        let file = g_file_new_for_path(folder.path)
        defer { g_object_unref(raw(file)) }
        let deadline = monotonicMicroseconds() + 3_000_000
        var chosen: String?
        repeat {
            _ = setFolder(raw(window), file, nil)
            setName(raw(window), name)
            try? await Task.sleep(for: .milliseconds(100))
            chosen = try chosenFile()
        } while chosen != wanted && monotonicMicroseconds() < deadline
        let shown = try currentFolder() ?? "no folder"
        try check.require(
            chosen == wanted, "GTK's file dialog would save to \(chosen ?? "nothing"), in \(shown), not \(wanted)")
        try await accept(check)
    }

    /// The folder it shows.
    func currentFolder() throws -> String? {
        guard let folder = try Self.call("gtk_file_chooser_get_current_folder", as: GetFile.self)(raw(window)) else {
            return nil
        }
        defer { g_object_unref(raw(folder)) }
        return takeString(g_file_get_path(folder)).map { URL(filePath: $0).resolvingSymlinksInPath().path }
    }

    /// The file it would save to, or open, now.
    func chosenFile() throws -> String? {
        guard let file = try Self.call("gtk_file_chooser_get_file", as: GetFile.self)(raw(window)) else {
            return nil
        }
        defer { g_object_unref(raw(file)) }
        return takeString(g_file_get_path(file)).map { URL(filePath: $0).resolvingSymlinksInPath().path }
    }

    /// Opens `file`: chooses it, then Open, again until the dialog goes, as it reads its folder
    /// first.
    func open(_ file: URL, check: SelfCheck) async throws {
        let setFile = try Self.call("gtk_file_chooser_set_file", as: SetFile.self)
        let wanted = file.resolvingSymlinksInPath().path
        let chosen = g_file_new_for_path(file.path)
        defer { g_object_unref(raw(chosen)) }
        let deadline = monotonicMicroseconds() + 3_000_000
        var picked: String?
        repeat {
            _ = setFile(raw(window), chosen, nil)
            try? await Task.sleep(for: .milliseconds(200))
            picked = try chosenFile()
        } while picked != wanted && monotonicMicroseconds() < deadline
        try check.require(picked == wanted, "GTK's file dialog would open \(picked ?? "nothing"), not \(wanted)")
        try await accept(check)
    }

    /// Chooses `folder`, when it chooses folders: in its own folder, again until the dialog says
    /// it would give it, as it reads its folders first, or, failing that after 1.5 s, shown with
    /// nothing chosen; then its Select button.
    func choose(_ folder: URL, check: SelfCheck) async throws {
        let setFile = try Self.call("gtk_file_chooser_set_file", as: SetFile.self)
        let setFolder = try Self.call("gtk_file_chooser_set_current_folder", as: SetFile.self)
        let wanted = folder.resolvingSymlinksInPath().path
        let file = g_file_new_for_path(folder.path)
        defer { g_object_unref(raw(file)) }
        let start = monotonicMicroseconds()
        var picked: String?
        repeat {
            if monotonicMicroseconds() - start < 1_500_000 {
                _ = setFile(raw(window), file, nil)
            } else {
                _ = setFolder(raw(window), file, nil)
            }
            try? await Task.sleep(for: .milliseconds(200))
            picked = try chosenFile()
        } while picked != wanted && monotonicMicroseconds() - start < 3_000_000
        try check.require(picked == wanted, "GTK's file dialog would give \(picked ?? "nothing"), not \(wanted)")
        try await accept(check)
        try await settle()
    }

    /// Closes it as Cancel does, and waits for it to go.
    func cancel(check: SelfCheck) async throws {
        try Self.call("gtk_dialog_response", as: Respond.self)(raw(window), GTK_RESPONSE_CANCEL.rawValue)
        Self.closings += 1
        let window = window
        try await check.until("GTK's file dialog to close", seconds: 10) { !check.shownWindows().contains(window) }
        try await settle()
    }

    /// Waits for what GTK 4.14 may leave as its dialog closes, which goes within a second (see
    /// `FileDialogs.closeWhatTheDialogLeft()`), for a part that checks GTK's warnings next.
    private func settle() async throws {
        try? await Task.sleep(for: .milliseconds(1100))
    }

    /// Answers as its accept button does, once it has read its folder, and again 3 s later while
    /// it still shows, up to ten times. GTK 4.14 may still be checking the file it was given a
    /// second later on a busy computer, as in CI's container beside other builds, and a second
    /// answer then makes it log a gtk_box_remove critical as the dialog goes.
    private func accept(_ check: SelfCheck) async throws {
        let respond = try Self.call("gtk_dialog_response", as: Respond.self)
        let window = window
        Self.closings += 1
        for _ in 0..<10 {
            guard check.shownWindows().contains(window) else { return }
            respond(raw(window), GTK_RESPONSE_ACCEPT.rawValue)
            let answered = monotonicMicroseconds() + 3_000_000
            while monotonicMicroseconds() < answered, check.shownWindows().contains(window) {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try check.require(!check.shownWindows().contains(window), "the file dialog didn't take the file")
    }
}

/// SQLite, as the core's sessions are written with it, through the library Reqly runs with, for a
/// part that changes a session file as a newer Reqly would.
enum SQLiteFile {
    private typealias Open = @convention(c) (UnsafePointer<CChar>?, UnsafeMutablePointer<OpaquePointer?>?) -> Int32
    private typealias Run =
        @convention(c) (
            OpaquePointer?, UnsafePointer<CChar>?, OpaquePointer?, UnsafeMutableRawPointer?,
            UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
        ) -> Int32
    private typealias Close = @convention(c) (OpaquePointer?) -> Int32

    /// Runs `sql` on the database at `file`.
    static func run(_ sql: String, on file: URL) throws {
        guard let open = Newer.lookup("sqlite3_open", as: Open.self),
            let run = Newer.lookup("sqlite3_exec", as: Run.self),
            let close = Newer.lookup("sqlite3_close", as: Close.self)
        else { throw SelfCheck.Failure("Reqly runs with no SQLite to change \(file.lastPathComponent) with") }
        var database: OpaquePointer?
        guard open(file.path, &database) == 0 else {
            _ = close(database)
            throw SelfCheck.Failure("SQLite couldn't open \(file.lastPathComponent)")
        }
        defer { _ = close(database) }
        guard run(database, sql, nil, nil, nil) == 0 else {
            throw SelfCheck.Failure("SQLite couldn't run \(sql) on \(file.lastPathComponent)")
        }
    }
}
