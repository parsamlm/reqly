import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

/// Export as HAR…, over a window: the selected request, or every request the list shows that a HAR
/// file can hold, with the note that encrypted connections are left out, whether to include the
/// responses' bodies and to hide Authorization headers and cookies, both remembered, and the
/// warning that follows the hide switch, as the Mac's sheet has them. Export… asks where to save,
/// with GTK's file dialog, then the dialog stays open with a bar and "120 of 400 requests" as the
/// session says how far it's got, and closes once the file is whole. Cancel stops it.
///
/// The file is written beside the one you chose, under a short hidden name, from the start with
/// the old file's permissions, as far as the umask lets them and yours to write, and its group
/// when it's one of yours, then renamed over it, with the old file's permissions whole: the old
/// file stays whole until the new one is, and a failure or Cancel leaves it as it was. See
/// ``BesideTheFile``.
///
/// Each window keeps its own, made the first time and shown again each time: see ``KeptDialogs``.
@MainActor
final class HARExportDialog {
    /// What the dialog exports.
    enum Choice {
        case selected, list
    }

    let dialog: Widget
    /// The window it's over, while it lives.
    private weak var window: MainWindow?
    /// The window's session, which it doesn't keep after the window has gone.
    private weak var session: SessionHost?
    /// The rows the list shows that a HAR file can hold, in order, and how many encrypted
    /// connections it shows besides.
    private var readable: [ExchangeID] = []
    private var encrypted = 0
    /// The request the dialog was opened on, when a HAR file can hold it, and its host.
    private var selected: (id: ExchangeID, host: String)?
    private let selectedRow: Widget
    let selectedCheck: Widget
    private let listRow: Widget
    let listCheck: Widget
    let bodiesRow: Widget
    let hidesRow: Widget
    let encryptedNote: Widget
    let warning: Widget
    let progressBox: Widget
    let progressBar: Widget
    let progressLabel: Widget
    let problem: Widget
    /// Under the page, where it always shows: the bar, while it exports.
    private let below: Widget
    /// What went wrong, at the page's top, which wraps, hidden while nothing did.
    private let problemGroup: Widget
    private let page: Widget
    let cancelButton: Widget
    let exportButton: Widget
    /// While the file dialog is open, and while the export runs.
    private var isChoosing = false
    private var export: Task<Void, Never>?
    private var total = 0
    private var listener: Int?
    /// Whether the dialog has closed, until it shows again: what its tasks finish meanwhile
    /// changes nothing in it, nor does an export that ends once it has shown again.
    private(set) var isClosed = true
    private var shownTimes = 0

    /// The dialog shown last, and how many times one has shown, for the self-check.
    private(set) static weak var current: HARExportDialog?
    private(set) static var presentations = 0

    /// Shows `window`'s Export as HAR…, made the first time, on `rows`, with `selected` chosen
    /// when a HAR file can hold it.
    static func show(
        over window: MainWindow, session: SessionHost, rows: (readable: [ExchangeID], encrypted: Int),
        selected: (id: ExchangeID, host: String)?
    ) {
        let kept = KeptDialogs.dialog(of: window) { HARExportDialog(window: window, session: session) }
        kept.prepare(session: session, rows: rows, selected: selected)
        kept.present()
    }

    private init(window: MainWindow, session: SessionHost) {
        self.window = window
        self.session = session

        // Screen readers hear what it's for as it opens, as they hear an alert's body. libadwaita
        // 1.5 names a dialog for them only by the title in its header bar, which Orca 46 says in
        // place of a description, and says its group's description only as Tab comes to it; so
        // there, as nameAlert has an alert, it's a dialog to them, which GTK sets only as it's
        // made, named by its title and described by what it's for, its header bar's title left
        // to its name.
        let namesItself = !LibraryVersion.adwaita(atLeast: 6)
        dialog =
            namesItself ? makeWidget(adw_dialog_get_type(), role: GTK_ACCESSIBLE_ROLE_DIALOG) : cast(adw_dialog_new())
        // Kept for as long as its window is: see KeptDialogs.
        g_object_ref_sink(raw(dialog))
        adw_dialog_set_title(cast(dialog), SessionWords.exportTitle)
        adw_dialog_set_content_width(cast(dialog), 500)
        let header = adw_header_bar_new()!
        adw_header_bar_set_show_start_title_buttons(cast(header), 0)
        adw_header_bar_set_show_end_title_buttons(cast(header), 0)
        if namesItself {
            setAccessibleLabel(dialog, SessionWords.exportTitle)
            setAccessibleDescription(dialog, SessionWords.exportIntro)
            let title = adw_window_title_new(SessionWords.exportTitle, nil)!
            setAccessibleHidden(title, true)
            adw_header_bar_set_title_widget(cast(header), title)
        }
        cancelButton = gtk_button_new_with_label("Cancel")
        exportButton = gtk_button_new_with_label("Export…")
        gtk_widget_add_css_class(exportButton, "suggested-action")
        adw_header_bar_pack_start(cast(header), cancelButton)
        adw_header_bar_pack_end(cast(header), exportButton)

        // What to export.
        page = adw_preferences_page_new()
        let what = adw_preferences_group_new()!
        adw_preferences_group_set_description(cast(what), SessionWords.exportIntro)
        let choices = ChoiceRows.add([SessionWords.selectedRequest, SessionWords.allRequests(0)], to: what)
        (selectedRow, selectedCheck) = choices[0]
        (listRow, listCheck) = choices[1]
        for (_, check) in choices {
            gtk_widget_set_valign(check, GTK_ALIGN_CENTER)
        }
        encryptedNote = DetailsBlocks.note(SessionWords.encryptedNote)
        gtk_widget_set_margin_top(encryptedNote, 12)
        adw_preferences_group_add(cast(what), encryptedNote)

        // How.
        let how = adw_preferences_group_new()!
        bodiesRow = adw_switch_row_new()
        adw_preferences_row_set_title(cast(bodiesRow), SessionWords.includeBodies)
        hidesRow = adw_switch_row_new()
        adw_preferences_row_set_title(cast(hidesRow), SessionWords.hideSecrets)
        adw_preferences_group_add(cast(how), bodiesRow)
        adw_preferences_group_add(cast(how), hidesRow)
        let note = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 10)!
        gtk_widget_add_css_class(note, "card")
        gtk_widget_set_margin_top(note, 12)
        let icon = DetailsBlocks.icon("dialog-information-symbolic")
        gtk_widget_set_margin_start(icon, 12)
        gtk_widget_set_margin_top(icon, 12)
        warning = DetailsBlocks.label("")
        gtk_widget_set_hexpand(warning, 1)
        gtk_widget_set_margin_top(warning, 12)
        gtk_widget_set_margin_bottom(warning, 12)
        gtk_widget_set_margin_end(warning, 12)
        gtk_box_append(cast(note), icon)
        gtk_box_append(cast(note), warning)
        adw_preferences_group_add(cast(how), note)

        // How far it's got, under the page, where it always shows, and what went wrong, at its top.
        below = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6)
        gtk_widget_set_margin_start(below, 12)
        gtk_widget_set_margin_end(below, 12)
        gtk_widget_set_margin_top(below, 12)
        gtk_widget_set_margin_bottom(below, 12)
        progressBox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12)
        progressBar = gtk_progress_bar_new()
        gtk_widget_set_valign(progressBar, GTK_ALIGN_CENTER)
        gtk_widget_set_hexpand(progressBar, 1)
        setAccessibleLabel(progressBar, "Exporting")
        progressLabel = gtk_label_new(nil)
        gtk_widget_add_css_class(progressLabel, "dim-label")
        gtk_widget_add_css_class(progressLabel, "numeric")
        gtk_box_append(cast(progressBox), progressBar)
        gtk_box_append(cast(progressBox), progressLabel)
        problem = HTTPSWidgets.message("error")
        gtk_box_append(cast(below), progressBox)
        problemGroup = adw_preferences_group_new()
        adw_preferences_group_add(cast(problemGroup), problem)
        for group in [problemGroup, what, how] {
            adw_preferences_page_add(cast(page), cast(group))
        }

        let toolbar = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(toolbar), header)
        adw_toolbar_view_set_content(cast(toolbar), page)
        adw_toolbar_view_add_bottom_bar(cast(toolbar), below)
        adw_dialog_set_child(cast(dialog), toolbar)
        adw_dialog_set_default_widget(cast(dialog), exportButton)

        connect(cancelButton, "clicked") { [weak self] in self?.close() }
        connect(exportButton, "clicked") { [weak self] in self?.chooseFile() }
        for check in [selectedCheck, listCheck] {
            connect(check, "toggled") { [weak self] in self?.showChoice() }
        }
        connect(hidesRow, "notify::active") { [weak self] in self?.showWarning() }
        connect(dialog, "closed") { [weak self] in self?.closed() }
    }

    isolated deinit {
        g_object_unref(raw(dialog))
    }

    /// Ready to show again, on `rows` and `selected`: its switches as you left them, nothing
    /// exporting, and nothing said of the last time.
    private func prepare(
        session: SessionHost, rows: (readable: [ExchangeID], encrypted: Int), selected: (id: ExchangeID, host: String)?
    ) {
        self.session = session
        readable = rows.readable
        encrypted = rows.encrypted
        self.selected = selected
        ChoiceRows.setTitle(SessionWords.allRequests(readable.count), of: listRow)
        gtk_widget_set_visible(selectedRow, cBool(selected != nil))
        // The request it was opened on, as on the Mac, or else the list.
        gtk_check_button_set_active(cast(selected != nil ? selectedCheck : listCheck), 1)
        if let settings = window?.model.settings {
            adw_switch_row_set_active(cast(bodiesRow), cBool(settings.harIncludesResponseBodies))
            adw_switch_row_set_active(cast(hidesRow), cBool(settings.hidesSecretsInHar))
        }
        for widget in [selectedRow, listRow, bodiesRow, hidesRow] {
            gtk_widget_set_sensitive(widget, 1)
        }
        total = 0
        isChoosing = false
        HTTPSWidgets.say(problem, nil)
        gtk_widget_set_visible(problemGroup, 0)
        gtk_widget_set_visible(progressBox, 0)
        gtk_widget_set_visible(below, 0)
        adw_preferences_page_scroll_to_top(cast(page))
        showChoice()
        showWarning()
    }

    /// Shows the dialog over its window, with the keyboard's focus on Export….
    private func present() {
        guard let window else { return }
        isClosed = false
        shownTimes += 1
        Self.current = self
        Self.presentations += 1
        presentKept(dialog, over: window.window)
        adw_dialog_set_focus(cast(dialog), exportButton)
    }

    /// What's chosen now.
    var choice: Choice {
        selected != nil && gtk_check_button_get_active(cast(selectedCheck)) != 0 ? .selected : .list
    }

    /// The requests the choice exports.
    var chosen: [ExchangeID] {
        if choice == .selected, let selected {
            return [selected.id]
        }
        return readable
    }

    /// The encrypted connections' note shows while the list holds some and is chosen; Export… is
    /// on while there's something to export, and the dialog isn't exporting already.
    private func showChoice() {
        gtk_widget_set_visible(encryptedNote, cBool(encrypted > 0 && choice == .list))
        gtk_widget_set_sensitive(exportButton, cBool(!chosen.isEmpty && export == nil && !isChoosing))
    }

    private func showWarning() {
        let hides = adw_switch_row_get_active(cast(hidesRow)) != 0
        gtk_label_set_text(cast(warning), SessionWords.warning(hidesSecrets: hides))
    }

    /// Export…: the switches are remembered, then GTK's file dialog asks where, starting from the
    /// request's host or Reqly, and the time. Closed without choosing, this dialog stays.
    private func chooseFile() {
        guard let window, !isChoosing, export == nil, !chosen.isEmpty else { return }
        let includesBodies = adw_switch_row_get_active(cast(bodiesRow)) != 0
        let hides = adw_switch_row_get_active(cast(hidesRow)) != 0
        do {
            try window.model.changeSettings {
                $0.harIncludesResponseBodies = includesBodies
                $0.hidesSecretsInHar = hides
            }
        } catch {
            AppLog.write("couldn't keep Export as HAR's choices: \(error)")
        }
        let ids = chosen
        let name = SessionWords.harName(host: choice == .selected ? selected?.host : nil, at: Date())
        isChoosing = true
        showChoice()
        Task {
            var target = await SaveTarget.ask(
                title: SessionWords.exportTitle, over: window.window, name: name, filters: SessionWords.harFilters)
            if let chosen = target {
                let named = SessionWords.named(chosen, endingIn: ".har") {
                    FileManager.default.fileExists(atPath: $0.path)
                }
                target = named.file
                if named.isTaken, !isClosed {
                    let replaces = await ReplaceQuestion.ask(named.file, over: window.window)
                    // The question gives the focus back to what had it before, outside this dialog,
                    // as Export… had turned insensitive.
                    if !isClosed, visibleDialog(over: window.window) == dialog {
                        gtk_widget_grab_focus(cancelButton)
                    }
                    if !replaces {
                        target = nil
                    }
                }
            }
            isChoosing = false
            guard !isClosed else { return }
            showChoice()
            guard let target else {
                // Export… went insensitive while GTK's dialog asked, which left the focus on nothing.
                refocus(exportButton, in: dialog)
                return
            }
            start(ids, to: target, includesBodies: includesBodies, hidesSecrets: hides)
        }
    }

    /// Exports `ids` to `target`, through a hidden file beside it, and shows how far it's got.
    func start(_ ids: [ExchangeID], to target: URL, includesBodies: Bool, hidesSecrets: Bool) {
        guard let window, let session, export == nil, !isClosed else { return }
        total = ids.count
        HTTPSWidgets.say(problem, nil)
        gtk_widget_set_visible(problemGroup, 0)
        showProgress(done: 0)
        gtk_widget_set_visible(progressBox, 1)
        gtk_widget_set_visible(below, 1)
        // The rows, which screen readers and Tab reach, rather than their checks.
        for widget in [selectedRow, listRow, bodiesRow, hidesRow] {
            gtk_widget_set_sensitive(widget, 0)
        }
        let model = window.model
        listener = model.listen { [weak self] event in
            guard let self, export != nil, case .exportProgress(let done, _) = event else { return }
            showProgress(done: done)
        }
        let copy = BesideTheFile.copy(for: target)
        let shown = shownTimes
        export = Task { [weak self] in
            var failure: String?
            do {
                try BesideTheFile.make(copy, for: target)
                _ = try await session.exportHAR(
                    to: copy, ids: ids, includesResponseBodies: includesBodies, hidesSecrets: hidesSecrets,
                    creatorVersion: App.version, intoExistingFile: true)
                // Cancelled as it finished, or the dialog, its window or Reqly closed meanwhile, the
                // old file stays.
                if Task.isCancelled || self?.mayReplace != true {
                    throw CancellationError()
                }
                try BesideTheFile.replace(target, with: copy)
            } catch let problem as Problem {
                failure = problem.message
            } catch is CancellationError {
                failure = ""
            } catch {
                failure = error.localizedDescription
            }
            if failure != nil {
                try? FileManager.default.removeItem(at: copy)
            }
            // The file's own name, rather than the hidden copy's, in what went wrong.
            self?.finished(
                failure: failure.map {
                    $0.replacingOccurrences(of: copy.lastPathComponent, with: target.lastPathComponent)
                },
                cancelled: Task.isCancelled, listenedTo: model, shown: shown)
        }
        showChoice()
        // Export… is off while it writes, so Cancel takes the focus, and Escape still stops it.
        refocus(cancelButton, in: dialog)
    }

    /// The export ended: written, so the bar fills, then the dialog closes; or stopped, which says
    /// why, unless you cancelled it. Once the dialog has shown again, only Export… comes back on.
    private func finished(failure: String?, cancelled: Bool, listenedTo model: SessionModel, shown: Int) {
        if let listener {
            model.stopListening(listener)
            self.listener = nil
        }
        export = nil
        guard !isClosed else { return }
        guard shown == shownTimes else {
            showChoice()
            return
        }
        if let failure {
            gtk_widget_set_visible(progressBox, 0)
            for widget in [selectedRow, listRow, bodiesRow, hidesRow] {
                gtk_widget_set_sensitive(widget, 1)
            }
            showChoice()
            gtk_widget_set_visible(below, 0)
            if !cancelled, !failure.isEmpty {
                HTTPSWidgets.say(problem, failure)
                gtk_widget_set_visible(problemGroup, 1)
                adw_preferences_page_scroll_to_top(cast(page))
                announce(dialog, failure)
            }
            return
        }
        showProgress(done: total)
        timeout(350) { [weak self] in
            guard let self, !isClosed else { return false }
            window?.toast(SessionWords.exported)
            close()
            return false
        }
    }

    private func showProgress(done: Int) {
        guard !isClosed else { return }
        gtk_progress_bar_set_fraction(cast(progressBar), SessionWords.fraction(done: done, total: total))
        gtk_label_set_text(cast(progressLabel), SessionWords.progress(done: done, total: total))
    }

    /// Whether it's exporting now.
    var isExporting: Bool { export != nil }

    /// Whether an export that has just ended may put its file in place: not once the dialog has
    /// closed, nor its window, nor while Reqly quits, as each stops the export, and the window's
    /// session closes with the last two, maybe before the export has read every request.
    private var mayReplace: Bool {
        guard !isClosed, let window else { return false }
        return !window.isClosed && !window.app.isQuitting
    }

    /// Its window has closed, or Reqly quits, neither of which closes the dialog: an export still
    /// running stops, before the window's session closes, as it would go on without what it can't
    /// read from a closed session, and put a file without those requests in place of the old one.
    /// Nothing changes in the dialog after.
    func stop() {
        isClosed = true
        export?.cancel()
    }

    /// Cancel, Escape or the export's end: the dialog closes, and an export still running stops.
    func close() {
        guard !isClosed else { return }
        adw_dialog_close(cast(dialog))
    }

    /// The dialog has closed: an export still running stops.
    private func closed() {
        isClosed = true
        export?.cancel()
        window?.keepFocusAfterDialog()
    }
}

/// Save Session…'s question, over a window: whether to hide Authorization headers and cookies,
/// remembered, off at first, then Save…, which asks where with GTK's file dialog. Each window keeps
/// its own, made the first time and shown again each time: see ``KeptDialogs``.
@MainActor
final class SaveSessionQuestion {
    let alert: Widget
    let hides: Widget
    private weak var window: MainWindow?

    /// Shows `window`'s question, made the first time, its switch as you last left it.
    static func show(over window: MainWindow) {
        let kept = KeptDialogs.dialog(of: window) { SaveSessionQuestion(window: window) }
        adw_switch_row_set_active(cast(kept.hides), cBool(window.model.settings.hidesSecretsInSessions))
        presentKept(kept.alert, over: window.window)
    }

    private init(window: MainWindow) {
        self.window = window
        alert = cast(adw_alert_dialog_new(SessionWords.saveTitle, SessionWords.saveBody))
        // Kept for as long as its window is: see KeptDialogs.
        g_object_ref_sink(raw(alert))
        nameAlert(alert)
        let rows = gtk_list_box_new()!
        gtk_widget_add_css_class(rows, "boxed-list")
        gtk_list_box_set_selection_mode(cast(rows), GTK_SELECTION_NONE)
        hides = adw_switch_row_new()
        adw_preferences_row_set_title(cast(hides), SessionWords.hideSecrets)
        gtk_list_box_append(cast(rows), hides)
        adw_alert_dialog_set_extra_child(cast(alert), rows)
        adw_alert_dialog_add_response(cast(alert), "cancel", "Cancel")
        adw_alert_dialog_add_response(cast(alert), "save", "Save…")
        adw_alert_dialog_set_response_appearance(cast(alert), "save", ADW_RESPONSE_SUGGESTED)
        adw_alert_dialog_set_default_response(cast(alert), "save")
        adw_alert_dialog_set_close_response(cast(alert), "cancel")
        connect(alert, "response") { [weak self] (arguments: Arguments) in
            guard arguments.string(1) == "save", let self, let window = self.window else { return }
            window.saveSessionChosen(hidingSecrets: adw_switch_row_get_active(cast(hides)) != 0)
        }
        connect(alert, "closed") { [weak self] in self?.window?.keepFocusAfterDialog() }
    }

    isolated deinit {
        g_object_unref(raw(alert))
    }
}

/// Reqly's question before it saves over a file that GTK's file dialog didn't ask about, as the
/// name you typed there gained its suffix: "Replace “Weatherly.reqly”?", with Cancel and Replace,
/// as GTK's own question has them.
@MainActor
enum ReplaceQuestion {
    /// Asks over `window` whether to replace `file`: whether you chose Replace, once the question
    /// has closed and given the keyboard's focus back, so what comes next can take it.
    static func ask(_ file: URL, over window: Widget) async -> Bool {
        let alert: Widget = cast(
            adw_alert_dialog_new(SessionWords.replaceHeading(file), SessionWords.replaceBody(file)))
        adw_alert_dialog_add_response(cast(alert), "cancel", "Cancel")
        adw_alert_dialog_add_response(cast(alert), "replace", "Replace")
        adw_alert_dialog_set_response_appearance(cast(alert), "replace", ADW_RESPONSE_DESTRUCTIVE)
        adw_alert_dialog_set_default_response(cast(alert), "replace")
        adw_alert_dialog_set_close_response(cast(alert), "cancel")
        nameAlert(alert)
        let answer = Answer()
        return await withCheckedContinuation { done in
            answer.done = done
            connect(alert, "response") { (arguments: Arguments) in
                answer.replaces = arguments.string(1) == "replace"
            }
            // libadwaita 1.5 says "closed" just before "response", and later ones after it.
            connect(alert, "closed") {
                idle {
                    answer.give()
                    return false
                }
            }
            presentHeard(alert, over: window)
        }
    }

    /// The answer: no, unless you chose Replace before the question closed.
    @MainActor
    private final class Answer {
        var replaces = false
        var done: CheckedContinuation<Bool, Never>?

        func give() {
            done?.resume(returning: replaces)
            done = nil
        }
    }
}

/// The dialogs a window keeps, made the first time they show and shown again each time, rather
/// than freed as they close: Export as HAR… and Save Session…'s question. Each opens GTK's file
/// dialog while it shows, or as it closes, and once GTK's file dialog has been answered over such
/// a dialog, freeing that dialog leaves GTK or libadwaita with something of it, which the window's
/// next change of width that crosses a breakpoint reaches, and Reqly crashes: found with GTK
/// 4.14, 4.18 and 4.22. A window's dialogs go once it has closed.
@MainActor
enum KeptDialogs {
    /// A window's dialog, which doesn't keep the window.
    private final class Entry {
        weak var window: MainWindow?
        let dialog: AnyObject

        init(window: MainWindow, dialog: AnyObject) {
            self.window = window
            self.dialog = dialog
        }
    }

    private static var kept: [Entry] = []

    /// `window` has closed, or with none, Reqly quits: each export it runs, or any runs, stops. See
    /// ``HARExportDialog/stop()``.
    static func stopExports(of window: MainWindow? = nil) {
        for entry in kept where window == nil || entry.window === window {
            (entry.dialog as? HARExportDialog)?.stop()
        }
    }

    /// `window`'s dialog of type `Dialog`, made with `make` the first time.
    static func dialog<Dialog: AnyObject>(of window: MainWindow, _ make: () -> Dialog) -> Dialog {
        kept.removeAll { $0.window?.isClosed ?? true }
        if let found = kept.first(where: { $0.window === window && $0.dialog is Dialog })?.dialog as? Dialog {
            return found
        }
        let made = make()
        kept.append(Entry(window: window, dialog: made))
        return made
    }
}

/// Where Save Session… and Export as HAR… save: the file you choose in GTK's file dialog, or in a
/// self-check, the stand-in's answer.
@MainActor
enum SaveTarget {
    /// A self-check's stand-in for the file dialog: given the dialog's title and the name it starts
    /// from, the file to save to, or `nil` as when the dialog is closed.
    static var standIn: ((_ title: String, _ name: String) -> URL?)?

    static func ask(title: String, over window: Widget, name: String, filters: [FileDialogs.Filter]) async -> URL? {
        if let standIn {
            return standIn(title, name)
        }
        return await FileDialogs.save(title: title, over: window, name: name, filters: filters)
    }
}
