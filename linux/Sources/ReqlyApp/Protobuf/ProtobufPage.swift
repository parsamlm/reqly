import BodyKit
import CGtk
import CoreInterface
import Foundation
import GtkBinding

/// Settings › Protobuf: the `.proto` files and folders Reqly reads protobuf and gRPC bodies with,
/// as the Mac's pane lists them, with Add Files… and Add Folder…, each one's path and how many
/// files it holds, Open Containing Folder and Remove; Reload, with what the files hold; and what
/// Reqly couldn't use in them. It follows the app's Protobuf model, which every window's bodies
/// follow too.
@MainActor
final class ProtobufPage {
    static let name = "protobuf"
    let page: Widget
    let filesGroup: Widget
    let addFilesButton: Widget
    let addFolderButton: Widget
    let noFiles: Widget
    /// Each source's row, with its count and its buttons, by its path, in the list's order.
    private(set) var sourceRows: [(path: String, row: Widget, count: Widget, open: Widget, remove: Widget)] = []
    /// What the files hold, such as "2 message types.", with Reload and a spinner while reading.
    let summary: Widget
    let spinner: Widget
    /// What shows and hides the spinner, which itself always shows. A GTK 4.14 spinner hidden
    /// itself, spinning, in a closed Settings, which Reqly keeps, had screen readers that read
    /// Reqly's windows meanwhile reach into Settings, and GTK complained 8 times as it opened
    /// again ("gtk_at_context_set_accessible_role: assertion '!self->realized' failed").
    private let spinnerBox: Widget
    let reloadButton: Widget
    let problemsGroup: Widget
    private(set) var problemRows: [Widget] = []

    private weak var settings: SettingsDialog?
    private let model: AppModel
    /// The problems as last shown, so the rows are made again only when they change.
    private var shownProblems: [String]?
    /// Whether the files were being read as the page last showed them.
    private var wasReading = false

    init(settings: SettingsDialog) {
        self.settings = settings
        model = settings.model
        page = adw_preferences_page_new()
        adw_preferences_page_set_title(cast(page), "Protobuf")
        adw_preferences_page_set_name(cast(page), Self.name)
        adw_preferences_page_set_icon_name(cast(page), Icons.protobuf)

        filesGroup = SettingsSubpage.group(".proto Files")
        // Icons, named and with tooltips, as Connections' Add buttons are, so the group's title
        // fits beside them in a narrow Settings with large text.
        addFilesButton = SettingsLists.headerButton("Add Files…")
        addFolderButton = SettingsLists.headerButton("Add Folder…", icon: Icons.newFolder)
        let buttons = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_box_append(cast(buttons), addFilesButton)
        gtk_box_append(cast(buttons), addFolderButton)
        adw_preferences_group_set_header_suffix(cast(filesGroup), buttons)
        noFiles = SettingsLists.emptyRow(ProtobufWords.noFiles)
        adw_preferences_group_add(cast(filesGroup), noFiles)

        // Under the list, as the Mac's footer: what the files hold, a spinner while they're read,
        // and Reload; then what the files are for.
        let line = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        gtk_widget_set_margin_top(line, 12)
        summary = gtk_label_new(nil)
        gtk_label_set_xalign(cast(summary), 0)
        gtk_label_set_wrap(cast(summary), 1)
        gtk_widget_set_hexpand(summary, 1)
        gtk_widget_add_css_class(summary, "dim-label")
        spinner = HTTPSWidgets.spinner()
        gtk_widget_set_valign(spinner, GTK_ALIGN_CENTER)
        setAccessibleLabel(spinner, "Reading the files")
        spinnerBox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)
        gtk_box_append(cast(spinnerBox), spinner)
        gtk_widget_set_visible(spinnerBox, 0)
        reloadButton = HTTPSWidgets.suffixButton("Reload")
        gtk_widget_set_tooltip_text(reloadButton, ProtobufWords.reloadTooltip)
        setAccessibleDescription(reloadButton, ProtobufWords.reloadTooltip)
        for child in [summary, spinnerBox, reloadButton] {
            gtk_box_append(cast(line), child)
        }
        adw_preferences_group_add(cast(filesGroup), line)
        let footer = gtk_label_new(ProtobufWords.footer)!
        gtk_label_set_xalign(cast(footer), 0)
        gtk_label_set_wrap(cast(footer), 1)
        gtk_widget_set_margin_top(footer, 6)
        gtk_widget_add_css_class(footer, "dim-label")
        adw_preferences_group_add(cast(filesGroup), footer)

        problemsGroup = SettingsSubpage.group("Problems")
        gtk_widget_set_visible(problemsGroup, 0)
        adw_preferences_page_add(cast(page), cast(filesGroup))
        adw_preferences_page_add(cast(page), cast(problemsGroup))

        connect(addFilesButton, "clicked") { [weak self] in self?.add(folder: false) }
        connect(addFolderButton, "clicked") { [weak self] in self?.add(folder: true) }
        connect(reloadButton, "clicked") { [weak self] in
            guard let model = self?.model else { return }
            Task { await model.reloadProtobuf() }
        }
        model.observe { [weak self] in self?.show() }
        connect(page, "map") { [weak self] in self?.show() }
    }

    // MARK: - Showing

    /// Shows the files as the app's model has them: once they've been read at startup, the list,
    /// what they hold and their problems, while the page shows, and again each time it shows, as
    /// the Connections page does.
    func show() {
        guard gtk_widget_get_mapped(page) != 0 else { return }
        let state = model.protobuf
        let isReading = model.isReadingProtobuf || state == nil
        gtk_widget_set_visible(spinnerBox, cBool(isReading))
        let sources = state?.sources ?? []
        gtk_widget_set_sensitive(reloadButton, cBool(!sources.isEmpty && !isReading))
        let text = state?.summary ?? ""
        gtk_label_set_text(cast(summary), text)
        // Once a reading ends while the page shows, as after Reload, screen readers say what the
        // files hold now.
        if wasReading, !isReading, !text.isEmpty, gtk_widget_get_mapped(page) != 0 {
            announce(summary, text)
        }
        wasReading = isReading
        showSources(sources)
        showProblems(state)
    }

    /// The sources' rows, made again only when the list changes, and their counts each time. A
    /// row's button that had the keyboard's focus has it again in its new row, or once its row
    /// has gone, as with Remove, the same button in the next row, or the row before, or else Add
    /// Files….
    private func showSources(_ sources: [ProtobufState.Source]) {
        if sources.map(\.path) != sourceRows.map(\.path) {
            let focus = settings.flatMap { gtk_widget_get_root($0.dialog) }.flatMap { gtk_root_get_focus($0) }
            let focused = sourceRows.enumerated().lazy.compactMap { index, entry in
                [entry.remove, entry.open].contains(focus) ? (index, entry.path, focus == entry.remove) : nil
            }.first
            let old = sourceRows
            sourceRows = sources.map(sourceRow)
            // In the group's list, above the summary's line.
            for entry in sourceRows {
                adw_preferences_group_add(cast(filesGroup), entry.row)
            }
            // The focus moves before its row goes: GTK would move it on by itself a frame later,
            // and to nothing in a dialog.
            if let (index, path, isRemove) = focused, let settings {
                let row =
                    sourceRows.first { $0.path == path }
                    ?? (sourceRows.isEmpty ? nil : sourceRows[min(index, sourceRows.count - 1)])
                refocus(row.map { isRemove ? $0.remove : $0.open } ?? addFilesButton, in: settings.dialog)
            }
            for entry in old {
                adw_preferences_group_remove(cast(filesGroup), entry.row)
            }
        }
        for (source, entry) in zip(sources, sourceRows) {
            let count = ProtobufWords.count(source)
            gtk_label_set_text(cast(entry.count), count)
            setAccessibleDescription(entry.row, "\(ProtobufWords.shortPath(source.path)). \(count)")
        }
        gtk_widget_set_visible(noFiles, cBool(sources.isEmpty))
    }

    /// A source's row: a folder's or a file's icon, its name, its path with ~, how many files it
    /// holds, Open Containing Folder and Remove.
    private func sourceRow(_ source: ProtobufState.Source) -> (
        path: String, row: Widget, count: Widget, open: Widget, remove: Widget
    ) {
        let row = HTTPSWidgets.row(source.name, ProtobufWords.shortPath(source.path))
        adw_action_row_set_title_lines(cast(row), 1)
        adw_action_row_set_subtitle_lines(cast(row), 1)
        let icon = gtk_image_new_from_icon_name(source.isFolder ? Icons.folder : Icons.document)!
        setAccessibleHidden(icon, true)
        adw_action_row_add_prefix(cast(row), icon)
        let count = HTTPSWidgets.suffixLabel()
        let open = SettingsLists.headerButton("Open Containing Folder", icon: Icons.openFolder)
        setAccessibleLabel(open, "Open Containing Folder of \(source.name)")
        let remove = SettingsLists.headerButton("Remove", icon: "user-trash-symbolic")
        setAccessibleLabel(remove, "Remove \(source.name)")
        for suffix in [count, open, remove] {
            adw_action_row_add_suffix(cast(row), suffix)
        }
        let path = source.path
        connect(open, "clicked") { [weak self] in self?.openContainingFolder(path) }
        connect(remove, "clicked") { [weak self] in
            guard let model = self?.model else { return }
            Task { await model.removeProtobufSource(path) }
        }
        return (path, row, count, open, remove)
    }

    /// The problems: the list's save problem, then up to 200 of the files', each "file, line N"
    /// with its message, which you can select and copy.
    private func showProblems(_ state: ProtobufState?) {
        let problems =
            (state?.saveProblem.map { [($0, "")] } ?? [])
            + (state?.problems ?? []).prefix(ProtobufWords.problemLimit).map {
                (ProtobufWords.place(of: $0), $0.message)
            }
        let key = problems.map { "\($0.0)\n\($0.1)" }
        guard key != shownProblems else { return }
        shownProblems = key
        for row in problemRows {
            adw_preferences_group_remove(cast(problemsGroup), row)
        }
        problemRows = problems.map { place, message in
            let row = HTTPSWidgets.row(place, message.isEmpty ? nil : message)
            adw_action_row_set_subtitle_selectable(cast(row), 1)
            if message.isEmpty {
                gtk_widget_add_css_class(row, "error")
            }
            adw_preferences_group_add(cast(problemsGroup), row)
            return row
        }
        gtk_widget_set_visible(problemsGroup, cBool(!problems.isEmpty))
    }

    // MARK: - Changes

    private func add(folder: Bool) {
        guard let window = ProtobufCommands.window(of: page) else { return }
        let model = model
        Task {
            if folder {
                await ProtobufCommands.addFolder(over: window, app: model)
            } else {
                await ProtobufCommands.addFiles(over: window, app: model)
            }
        }
    }

    /// Opens the folder that holds a source, with it chosen, in your file manager, as the Mac's
    /// Show in Finder does.
    private func openContainingFolder(_ path: String) {
        guard let window = ProtobufCommands.window(of: page) else { return }
        let file = g_file_new_for_path(path)
        let launcher = gtk_file_launcher_new(file)!
        g_object_unref(raw(file))
        let (callback, context) = whenReady { [weak self] source, result in
            var error: UnsafeMutablePointer<GError>?
            if gtk_file_launcher_open_containing_folder_finish(cast(source), result, &error) == 0, let error {
                // message() frees the error.
                self?.settings?.toast("Reqly couldn't open the folder: \(message(error))")
            }
            g_object_unref(raw(source))
        }
        gtk_file_launcher_open_containing_folder(launcher, cast(window), nil, callback, context)
    }
}
