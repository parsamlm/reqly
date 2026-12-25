import CGtk
import CGtkSource
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

/// The paused editor, in the details pane's slot while a breakpoint holds the request or the
/// response it shows, as the Mac's (gnome-design §4.6): a banner, "Request paused by breakpoint
/// “API”", with what to do and how many more wait; the request's line, its method and path, and its
/// host and app; Method and URL for a request, or Status and Reason for a response; the headers,
/// each with Remove Header, a changed one marked by color and, for screen readers, "Changed", then
/// Add Header; the body, editable, or the note that it isn't text; and a bar with the problem, or
/// "Ctrl+Return to continue", Cancel Request and Continue. Ctrl+Return continues; Escape never
/// cancels.
///
/// It edits the app's one edit of the request (``PausedEdits``), which the live window's editor and
/// the composer's share: as the other changes it, this one shows the change, but not while one of
/// its own fields has the keyboard's focus, which would lose what you're typing; it shows it once
/// the focus leaves. A pane makes its editor as it shows the request held, and lets it go once the
/// request goes on, as the core's `resumed` says.
@MainActor
final class PausedEditor: PausedEditing {
    let widget: Widget
    let id: ExchangeID
    private let model: SessionModel
    private var draft: PausedEdits.Draft
    private let banner = Banner()
    private let waiting: Widget
    private let method: Widget
    private let path: Widget
    private let origin: Widget
    /// Method and URL, or Status and Reason.
    private var methodChoices: [String] = []
    private let firstField: Widget
    private let secondField: Widget
    private let headersHeading: Widget
    private let headersCount: Widget
    private let headersBox: Widget
    private var headerRows: [HeaderRow] = []
    private let addHeader: Widget
    private let bodyView: Widget?
    private let bodyBuffer: UnsafeMutablePointer<GtkTextBuffer>?
    private let bar: Widget
    private let problem: Widget
    let cancelButton: Widget
    let continueButton: Widget
    /// Whether the fields are being set from the edit, rather than by you.
    private var isShowing = false
    /// Whether another editor changed the edit while one of this one's fields had the focus.
    private var redrawsOnLeaving = false
    private var hasFocus = false
    /// Whether the focus that leaves the editor comes back to a widget in it, as the pane gives it
    /// back once its tabs have moved, or a breakpoint of its window's has changed.
    private let focusComesBack: (Widget) -> Bool
    /// Whether the focus left the editor only as the pane's tabs moved, or a breakpoint of its
    /// window's changed, to come back.
    private var leftAsTabsMoved = false
    private var editsObserver: Int?
    private var appObserver: Int?
    /// What hears the session's rows till the request's line is read, as a request sent from the
    /// composer may be held before the session has its row.
    private var rowsListener: Int?
    /// Whether a Continue or a Cancel is on its way.
    private var isDeciding = false
    /// The body you type goes to the app's edit, and to the other editors, once you stop for a
    /// moment, so a key doesn't copy a large body, nor lay it out again in every other editor. It
    /// goes at once as anything else changes, as the focus leaves the editor, or as you continue.
    private var bodyWaits = false
    private var bodyTimer: UInt32?
    /// The body as the editor last had it from the edit, or gave it.
    private var shownBody = ""

    /// One header's row: its name, its value, and Remove Header.
    private struct HeaderRow {
        var box: Widget
        var name: Widget
        var value: Widget
        var remove: Widget
    }

    /// The editor of `id`, held in `model`, the live session, or none once it isn't held. The pane
    /// says whether a focus that leaves a widget comes back to it, as its tabs move, or a
    /// breakpoint of its window's changes.
    init?(id: ExchangeID, model: SessionModel, focusComesBack: @escaping (Widget) -> Bool = { _ in false }) {
        guard model.isLive, let draft = model.app.pausedEdits.draft(id, in: model.app) else { return nil }
        self.id = id
        self.model = model
        self.draft = draft
        self.focusComesBack = focusComesBack
        PausedStyles.install()
        let part = draft.edit.part

        widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        g_object_ref_sink(raw(widget))
        gtk_widget_set_vexpand(widget, 1)
        gtk_box_append(cast(widget), banner.widget)

        let content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 18)!
        gtk_widget_set_margin_top(content, 18)
        gtk_widget_set_margin_bottom(content, 18)
        gtk_widget_set_margin_start(content, 12)
        gtk_widget_set_margin_end(content, 12)
        waiting = DetailsBlocks.note("")
        gtk_box_append(cast(content), waiting)

        // The request's line, as the Mac's header: its method and path, then its host and app.
        let heading = gtk_box_new(GTK_ORIENTATION_VERTICAL, 4)!
        let line = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        method = gtk_label_new(nil)
        gtk_widget_add_css_class(method, "dim-label")
        gtk_widget_add_css_class(method, "monospace")
        gtk_widget_set_valign(method, GTK_ALIGN_BASELINE_FILL)
        path = gtk_label_new(nil)
        gtk_label_set_xalign(cast(path), 0)
        gtk_label_set_ellipsize(cast(path), PANGO_ELLIPSIZE_MIDDLE)
        gtk_label_set_selectable(cast(path), 1)
        gtk_widget_add_css_class(path, "title-3")
        gtk_widget_set_hexpand(path, 1)
        gtk_widget_set_valign(path, GTK_ALIGN_BASELINE_FILL)
        gtk_box_append(cast(line), method)
        gtk_box_append(cast(line), path)
        origin = DetailsBlocks.note("")
        gtk_box_append(cast(heading), line)
        gtk_box_append(cast(heading), origin)
        gtk_box_append(cast(content), heading)

        // Method and URL, or Status and Reason, side by side.
        let fields = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_add_css_class(fields, "linked")
        switch part {
        case .request:
            firstField = gtk_drop_down_new(nil, nil)
            setAccessibleLabel(firstField, "Method")
            gtk_widget_set_tooltip_text(firstField, "Method")
            secondField = gtk_entry_new()
            gtk_widget_add_css_class(secondField, "monospace")
            gtk_entry_set_input_purpose(cast(secondField), GTK_INPUT_PURPOSE_URL)
            setAccessibleLabel(secondField, "URL")
        case .response:
            firstField = gtk_entry_new()
            gtk_editable_set_width_chars(cast(firstField), 5)
            gtk_editable_set_max_width_chars(cast(firstField), 5)
            gtk_entry_set_input_purpose(cast(firstField), GTK_INPUT_PURPOSE_DIGITS)
            gtk_widget_add_css_class(firstField, "monospace")
            gtk_entry_set_placeholder_text(cast(firstField), "Status")
            setAccessibleLabel(firstField, "Status")
            secondField = gtk_entry_new()
            gtk_entry_set_placeholder_text(cast(secondField), "Reason")
            setAccessibleLabel(secondField, "Reason")
        }
        gtk_editable_set_width_chars(cast(secondField), 8)
        gtk_widget_set_hexpand(secondField, 1)
        gtk_box_append(cast(fields), firstField)
        gtk_box_append(cast(fields), secondField)
        gtk_box_append(cast(content), Self.section(part == .request ? "Request" : "Status", [fields]).box)

        // The headers, each a row, then Add Header and the note.
        headersBox = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6)
        addHeader = gtk_button_new()
        let addContent = adw_button_content_new()!
        adw_button_content_set_icon_name(cast(addContent), "list-add-symbolic")
        adw_button_content_set_label(cast(addContent), "Add Header")
        gtk_button_set_child(cast(addHeader), addContent)
        gtk_widget_add_css_class(addHeader, "flat")
        gtk_widget_set_halign(addHeader, GTK_ALIGN_START)
        let headers = Self.section("Headers", [headersBox, addHeader, DetailsBlocks.note(PausedWords.headersNote)])
        headersHeading = headers.heading
        headersCount = headers.count
        gtk_box_append(cast(content), headers.box)

        // The body, laid out as JSON when it's JSON, or the note that it isn't text.
        if let binary = draft.edit.binaryBody {
            bodyView = nil
            bodyBuffer = nil
            gtk_box_append(
                cast(content), Self.section("Body", [DetailsBlocks.note(PausedWords.binary(binary.count))]).box)
        } else {
            let source = gtk_source_buffer_new(nil)!
            gtk_source_buffer_set_highlight_syntax(source, 0)
            let view = gtk_source_view_new_with_buffer(source)!
            g_object_unref(raw(source))
            bodyBuffer = cast(source)
            gtk_text_view_set_monospace(cast(view), 1)
            gtk_text_view_set_wrap_mode(cast(view), GTK_WRAP_WORD_CHAR)
            gtk_text_view_set_accepts_tab(cast(view), 0)
            for margin in [gtk_text_view_set_top_margin, gtk_text_view_set_bottom_margin] {
                margin(cast(view), 8)
            }
            gtk_text_view_set_left_margin(cast(view), 8)
            gtk_text_view_set_right_margin(cast(view), 8)
            gtk_widget_add_css_class(view, "paused-body")
            setAccessibleLabel(view, "Body")
            bodyView = view
            // In a scroller of its own, as tall as the text and at least 220 px, so the page scrolls
            // it: a text view outside a scroller has nothing to scroll with, which GTK 4.18 says
            // as it keeps the caret in view.
            let scroller = namedScroller("Body")
            gtk_scrolled_window_set_policy(cast(scroller), GTK_POLICY_NEVER, GTK_POLICY_NEVER)
            gtk_scrolled_window_set_propagate_natural_height(cast(scroller), 1)
            gtk_widget_set_size_request(view, -1, 220)
            gtk_scrolled_window_set_child(cast(scroller), view)
            gtk_widget_add_css_class(scroller, "card")
            gtk_widget_set_overflow(scroller, GTK_OVERFLOW_HIDDEN)
            gtk_box_append(cast(content), Self.section("Body", [scroller]).box)
        }

        let clamp = adw_clamp_new()!
        adw_clamp_set_maximum_size(cast(clamp), 900)
        adw_clamp_set_child(cast(clamp), content)
        let scroller = DetailsBlocks.scroller(named: "Paused")
        gtk_scrolled_window_set_policy(cast(scroller), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(cast(scroller), clamp)
        gtk_widget_set_vexpand(scroller, 1)
        gtk_box_append(cast(widget), scroller)

        // The bar: the problem, or the hint, beside Cancel and Continue, which go under it when
        // the pane is too narrow for both.
        problem = gtk_label_new(nil)
        gtk_label_set_xalign(cast(problem), 0)
        gtk_label_set_wrap(cast(problem), 1)
        gtk_label_set_wrap_mode(cast(problem), PANGO_WRAP_WORD_CHAR)
        gtk_label_set_max_width_chars(cast(problem), 32)
        gtk_widget_set_hexpand(problem, 1)
        gtk_widget_set_valign(problem, GTK_ALIGN_CENTER)
        cancelButton = gtk_button_new_with_label(PausedWords.cancel(part))
        continueButton = gtk_button_new_with_label("Continue")
        gtk_widget_add_css_class(continueButton, "suggested-action")
        let buttons = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_widget_set_halign(buttons, GTK_ALIGN_END)
        gtk_widget_set_hexpand(buttons, 1)
        gtk_box_append(cast(buttons), cancelButton)
        gtk_box_append(cast(buttons), continueButton)
        bar = gtk_flow_box_new()
        gtk_flow_box_set_selection_mode(cast(bar), GTK_SELECTION_NONE)
        gtk_flow_box_set_min_children_per_line(cast(bar), 1)
        gtk_flow_box_set_max_children_per_line(cast(bar), 2)
        gtk_flow_box_set_column_spacing(cast(bar), 12)
        gtk_flow_box_set_row_spacing(cast(bar), 6)
        gtk_widget_add_css_class(bar, "paused-bar")
        for child in [problem, buttons] {
            gtk_flow_box_append(cast(bar), child)
            // Its own child, which would take a Tab stop of its own.
            if let holder = gtk_widget_get_parent(child) {
                gtk_widget_set_focusable(holder, 0)
                gtk_widget_set_hexpand(holder, 1)
            }
        }
        gtk_box_append(cast(widget), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
        gtk_box_append(cast(widget), bar)

        connectFields()
        show(draft)
        showWaiting()
        rowsListener = model.listen { [weak self] event in
            if case .rows = event {
                self?.readSummary()
            }
        }
        readSummary()
    }

    isolated deinit {
        stopHearing()
        g_object_unref(raw(widget))
    }

    // MARK: - Showing the edit

    /// Shows `draft` in every field, the headers made again when there are more or fewer.
    private func show(_ draft: PausedEdits.Draft) {
        isShowing = true
        defer { isShowing = false }
        self.draft = draft
        let edit = draft.edit
        switch edit.part {
        case .request:
            let choices =
                RuleWords.methods.contains(edit.method) ? RuleWords.methods : [edit.method] + RuleWords.methods
            if choices != methodChoices {
                methodChoices = choices
                let list = withCStrings(choices) { gtk_string_list_new($0) }!
                gtk_drop_down_set_model(cast(firstField), cast(list))
                g_object_unref(raw(list))
            }
            gtk_drop_down_set_selected(cast(firstField), UInt32(choices.firstIndex(of: edit.method) ?? 0))
            setText(secondField, edit.url)
        case .response:
            setText(firstField, edit.status)
            setText(secondField, edit.reason)
        }
        if headerRows.count != edit.headers.count {
            for row in headerRows {
                gtk_box_remove(cast(headersBox), row.box)
            }
            headerRows = edit.headers.indices.map(makeHeaderRow)
        }
        for (index, header) in edit.headers.enumerated() {
            setText(headerRows[index].name, header.name)
            setText(headerRows[index].value, header.value)
        }
        showChanges()
        // Compared with what it had, rather than read from the buffer each time.
        if let bodyBuffer, edit.body != shownBody {
            shownBody = edit.body
            gtk_text_buffer_set_text(bodyBuffer, edit.body, -1)
        }
        showProblem()
    }

    /// Marks the changed headers, by color and, for screen readers, by "Changed", and says how
    /// many there are.
    private func showChanges() {
        let edit = draft.edit
        let count = Format.count(edit.headers.count)
        gtk_label_set_text(cast(headersCount), count)
        setAccessibleLabel(headersHeading, "Headers, \(count)")
        for (index, row) in headerRows.enumerated() where edit.headers.indices.contains(index) {
            let header = edit.headers[index]
            let isChanged = draft.isChanged(index)
            for entry in [row.name, row.value] {
                if isChanged {
                    gtk_widget_add_css_class(entry, "paused-changed")
                } else {
                    gtk_widget_remove_css_class(entry, "paused-changed")
                }
            }
            let name = header.name.trimmingCharacters(in: .whitespaces)
            setAccessibleLabel(row.value, name.isEmpty ? "Value" : name)
            setAccessibleDescription(row.value, isChanged ? PausedWords.changed : "")
            setAccessibleDescription(row.name, isChanged ? PausedWords.changed : "")
            setAccessibleLabel(row.remove, name.isEmpty ? "Remove Header" : "Remove Header \(name)")
        }
    }

    /// The problem in red, or the hint.
    private func showProblem() {
        if let message = draft.problem {
            gtk_label_set_text(cast(problem), message)
            gtk_widget_remove_css_class(problem, "dim-label")
            gtk_widget_add_css_class(problem, "error")
        } else {
            gtk_label_set_text(cast(problem), PausedWords.hint)
            gtk_widget_remove_css_class(problem, "error")
            gtk_widget_add_css_class(problem, "dim-label")
        }
    }

    /// The banner, and how many more are held.
    private func showWaiting() {
        let others = model.app.paused.filter { $0.id != id }.count
        gtk_label_set_text(cast(waiting), PausedWords.waiting(draft.edit.part, others: others))
    }

    /// The request's line, from its row, once the session has it.
    private func readSummary() {
        guard let session = model.session else { return }
        let id = id
        Task { [weak self] in
            guard let summary = await session.rows([id]).first, let self else { return }
            if let rowsListener {
                model.stopListening(rowsListener)
                self.rowsListener = nil
            }
            let row = RowText(summary)
            gtk_label_set_text(cast(method), summary.method)
            gtk_label_set_text(cast(path), summary.path)
            gtk_widget_set_tooltip_text(path, summary.path)
            gtk_label_set_text(cast(origin), PausedWords.origin(host: row.host, app: row.app.isEmpty ? nil : row.app))
        }
    }

    // MARK: - Your changes

    private func connectFields() {
        switch draft.edit.part {
        case .request:
            connect(firstField, "notify::selected") { [weak self] in
                guard let self, !isShowing else { return }
                let index = Int(gtk_drop_down_get_selected(cast(firstField)))
                guard methodChoices.indices.contains(index) else { return }
                change { $0.edit.method = self.methodChoices[index] }
            }
            connect(secondField, "changed") { [weak self] in
                guard let self, !isShowing else { return }
                let text = text(of: secondField)
                change { $0.edit.url = text }
            }
        case .response:
            connect(firstField, "changed") { [weak self] in
                guard let self, !isShowing else { return }
                let text = text(of: firstField)
                change { $0.edit.status = text }
            }
            connect(secondField, "changed") { [weak self] in
                guard let self, !isShowing else { return }
                let text = text(of: secondField)
                change { $0.edit.reason = text }
            }
        }
        connect(addHeader, "clicked") { [weak self] in self?.addHeaderRow() }
        if let bodyBuffer {
            connect(raw(bodyBuffer), "changed") { [weak self] in
                guard let self, !isShowing else { return }
                bodyChanged()
            }
        }
        connect(cancelButton, "clicked") { [weak self] in self?.cancel() }
        connect(continueButton, "clicked") { [weak self] in self?.continueOn() }

        // Ctrl+Return continues, before a field, such as the body's, takes the Return.
        let keys = gtk_event_controller_key_new()!
        gtk_event_controller_set_propagation_phase(cast(keys), GTK_PHASE_CAPTURE)
        connect(keys, "key-pressed") { [weak self] (arguments: Arguments) in
            let key = arguments.uint(1)
            let modifiers =
                arguments.flags(3) & (GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue | GDK_ALT_MASK.rawValue)
            let isReturn = key == UInt32(GDK_KEY_Return) || key == UInt32(GDK_KEY_KP_Enter)
            guard let self, isReturn, modifiers == GDK_CONTROL_MASK.rawValue else { return }
            continueOn()
            arguments.returns(true)
        }
        gtk_widget_add_controller(widget, keys)

        // While the focus is in it, what another editor changes waits. As the pane's tabs move, or
        // a breakpoint of its window's changes, GTK and libadwaita take the focus out of the editor
        // for a frame, and the pane gives it back, so it waits on, as showing it could take away
        // the row the focus goes back to.
        let focus = gtk_event_controller_focus_new()!
        connect(focus, "enter") { [weak self] in self?.hasFocus = true }
        connect(focus, "leave") { [weak self] in
            guard let self else { return }
            if focusComesBack(widget) {
                leftAsTabsMoved = true
                return
            }
            left()
        }
        gtk_widget_add_controller(widget, focus)

        editsObserver = model.app.pausedEdits.observe { [weak self] changed, editor in
            guard let self, changed == id, editor !== self else { return }
            if hasFocus {
                // The fields wait for the focus to leave; the problem shows at once.
                redrawsOnLeaving = true
                draft.problem = model.app.pausedEdits.draft(id, in: model.app)?.problem
                showProblem()
            } else {
                showTheEdit()
            }
        }
        appObserver = model.app.observe { [weak self] in self?.showWaiting() }
        // The banner, said as the editor comes into view, from its window, once.
        connect(widget, "map") { [weak self] in
            guard let self else { return }
            banner.show(PausedWords.title(draft.edit.part, breakpoint: draft.edit.breakpoint))
        }
        connect(widget, "destroy") { [weak self] in self?.stopHearing() }
    }

    /// The focus has left the editor: the body you typed goes to the other editors, and what they
    /// changed meanwhile shows.
    private func left() {
        hasFocus = false
        keepBody()
        // Not from inside show(), as removing the row with the focus leaves the editor: show()
        // has the latest edit already, and would remove the rows it's removing.
        guard redrawsOnLeaving, !isShowing else {
            redrawsOnLeaving = false
            return
        }
        redrawsOnLeaving = false
        // Nor while GTK moves the focus, as it is as you leave: it goes up from the widget that had
        // the focus to the one it shares with the widget that has it now, and never stops once
        // that widget's row has gone (gtkwindow.c, synthesize_focus_change_events). So the edit
        // shows as soon as the focus has moved, before the next frame, or waits on if the focus is
        // back in the editor by then.
        idle(priority: G_PRIORITY_DEFAULT) { [weak self] in
            guard let self else { return false }
            if hasFocus {
                redrawsOnLeaving = true
            } else {
                showTheEdit()
            }
            return false
        }
    }

    /// One of the pane's waits to give the focus back, as its tabs moved or a breakpoint of its
    /// window's changed, is over: unless the focus came back to the editor, or another wait is
    /// still to give it back, it has left it.
    func focusWaitEnded() {
        guard leftAsTabsMoved, !focusComesBack(widget) else { return }
        leftAsTabsMoved = false
        let focus = gtk_widget_get_root(widget).flatMap { gtk_root_get_focus($0) }
        if let focus, focus == widget || gtk_widget_is_ancestor(focus, widget) != 0 {
            return
        }
        left()
    }

    /// Shows the app's edit, as another editor left it, with the body typed here kept first.
    private func showTheEdit() {
        keepBody()
        guard let latest = model.app.pausedEdits.draft(id, in: model.app) else { return }
        show(latest)
    }

    /// You typed in the body: it goes to the app's edit once you stop for a moment.
    private func bodyChanged() {
        bodyWaits = true
        if let bodyTimer {
            g_source_remove(bodyTimer)
        }
        bodyTimer = timeout(300) { [weak self] in
            self?.bodyTimer = nil
            self?.keepBody()
            return false
        }
    }

    /// The body you typed, when it waits to, in the app's edit, for the other editors.
    private func keepBody() {
        if let bodyTimer {
            g_source_remove(bodyTimer)
            self.bodyTimer = nil
        }
        guard bodyWaits, let bodyBuffer else { return }
        bodyWaits = false
        let text = text(of: bodyBuffer)
        shownBody = text
        change { $0.edit.body = text }
    }

    /// Changes the edit, as you did in a field, and keeps it for the other editors.
    /// The change goes on the app's edit as it is, so what another editor changed meanwhile, which
    /// this one may not show yet, stays, and so does the body typed here.
    private func change(_ body: (inout PausedEdits.Draft) -> Void) {
        keepBody()
        var latest = model.app.pausedEdits.draft(id, in: model.app) ?? draft
        body(&latest)
        latest.problem = nil
        draft = latest
        model.app.pausedEdits.change(id, to: draft, by: self, in: model.app)
        showChanges()
        showProblem()
    }

    private func makeHeaderRow(_ index: Int) -> HeaderRow {
        let box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        let name = gtk_entry_new()!
        gtk_entry_set_placeholder_text(cast(name), "Name")
        gtk_editable_set_width_chars(cast(name), 8)
        gtk_editable_set_max_width_chars(cast(name), 14)
        setAccessibleLabel(name, "Name")
        let value = gtk_entry_new()!
        gtk_entry_set_placeholder_text(cast(value), "Value")
        gtk_editable_set_width_chars(cast(value), 8)
        gtk_widget_add_css_class(value, "monospace")
        gtk_widget_set_hexpand(value, 1)
        let remove = DetailsBlocks.iconButton("list-remove-symbolic", "Remove Header")
        gtk_widget_set_valign(remove, GTK_ALIGN_CENTER)
        gtk_box_append(cast(box), name)
        gtk_box_append(cast(box), value)
        gtk_box_append(cast(box), remove)
        gtk_box_append(cast(headersBox), box)
        connect(name, "changed") { [weak self] in
            guard let self, !isShowing else { return }
            let text = text(of: name)
            change { draft in
                if draft.edit.headers.indices.contains(index) {
                    draft.edit.headers[index].name = text
                }
            }
        }
        connect(value, "changed") { [weak self] in
            guard let self, !isShowing else { return }
            let text = text(of: value)
            change { draft in
                if draft.edit.headers.indices.contains(index) {
                    draft.edit.headers[index].value = text
                }
            }
        }
        connect(remove, "clicked") { [weak self] in self?.removeHeader(at: index) }
        return HeaderRow(box: box, name: name, value: value, remove: remove)
    }

    private func addHeaderRow() {
        change { draft in
            draft.edit.headers.append(PausedEdit.Header(name: "", value: ""))
            draft.origins.append(nil)
        }
        show(draft)
        if let row = headerRows.last {
            gtk_widget_grab_focus(row.name)
        }
    }

    private func removeHeader(at index: Int) {
        guard draft.edit.headers.indices.contains(index) else { return }
        change { draft in
            draft.edit.headers.remove(at: index)
            if draft.origins.indices.contains(index) {
                draft.origins.remove(at: index)
            }
        }
        show(draft)
        // The focus goes to the row now in its place, or the one before, or Add Header.
        let next = headerRows.indices.contains(index) ? headerRows[index].remove : headerRows.last?.remove
        gtk_widget_grab_focus(next ?? addHeader)
    }

    // MARK: - Going on

    /// Continue: the request goes on as you edited it, or the bar says what to fix. The core's
    /// `resumed` lets the editors go.
    func continueOn() {
        guard let session = model.session, !isDeciding else { return }
        keepBody()
        // The app's edit, with what the other editor changed, though this one may not show it yet.
        let edit = model.app.pausedEdits.draft(id, in: model.app)?.edit ?? draft.edit
        let id = id
        isDeciding = true
        Task { [weak self] in
            do throws(Problem) {
                try await session.resumePaused(id, as: edit)
            } catch {
                self?.failed(error.message)
            }
            self?.isDeciding = false
        }
    }

    /// Cancel Request: it goes no further, and its app gets no answer from it.
    func cancel() {
        guard let session = model.session, !isDeciding else { return }
        let id = id
        isDeciding = true
        Task { [weak self] in
            do throws(Problem) {
                try await session.stopPaused(id)
            } catch {
                self?.failed(error.message)
            }
            self?.isDeciding = false
        }
    }

    private func failed(_ message: String) {
        guard let latest = model.app.pausedEdits.draft(id, in: model.app) else { return }
        draft = latest
        draft.problem = message
        model.app.pausedEdits.change(id, to: draft, by: self, in: model.app)
        showProblem()
        announce(gtk_widget_get_root(widget).map { cast($0) as Widget } ?? widget, message)
    }

    // MARK: - Helpers

    private func stopHearing() {
        if let bodyTimer {
            g_source_remove(bodyTimer)
            self.bodyTimer = nil
        }
        if let editsObserver {
            model.app.pausedEdits.stopObserving(editsObserver)
        }
        if let appObserver {
            model.app.stopObserving(appObserver)
        }
        if let rowsListener {
            model.stopListening(rowsListener)
        }
        (editsObserver, appObserver, rowsListener) = (nil, nil, nil)
    }

    private func setText(_ entry: Widget, _ text: String) {
        if self.text(of: entry) != text {
            gtk_editable_set_text(cast(entry), text)
        }
    }

    private func text(of entry: Widget) -> String {
        string(gtk_editable_get_text(cast(entry))) ?? ""
    }

    private func text(of buffer: UnsafeMutablePointer<GtkTextBuffer>) -> String {
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_bounds(buffer, &start, &end)
        return takeString(gtk_text_buffer_get_text(buffer, &start, &end, 1)) ?? ""
    }

    /// A section: its heading, with a count when it has one, over `content`.
    private static func section(_ title: String, _ content: [Widget]) -> (box: Widget, heading: Widget, count: Widget) {
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)!
        let top = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        let heading = DetailsBlocks.label(title)
        gtk_widget_add_css_class(heading, "heading")
        let count = gtk_label_new(nil)!
        gtk_widget_add_css_class(count, "dim-label")
        gtk_widget_add_css_class(count, "numeric")
        setAccessibleHidden(count, true)
        gtk_box_append(cast(top), heading)
        gtk_box_append(cast(top), count)
        gtk_box_append(cast(box), top)
        for widget in content {
            gtk_box_append(cast(box), widget)
        }
        return (box, heading, count)
    }

    // MARK: - For the self-check

    /// What the editor shows: its banner, the waiting line, the request's line, each field's text,
    /// each header's, which are changed, the body and the bar.
    var banners: (title: String?, waiting: String) {
        (banner.title, string(gtk_label_get_text(cast(waiting))) ?? "")
    }
    var requestLine: (method: String, path: String, origin: String) {
        (
            string(gtk_label_get_text(cast(method))) ?? "", string(gtk_label_get_text(cast(path))) ?? "",
            string(gtk_label_get_text(cast(origin))) ?? ""
        )
    }
    var fieldWidgets: (first: Widget, second: Widget) { (firstField, secondField) }
    var headerWidgets: [(name: Widget, value: Widget, remove: Widget)] {
        headerRows.map { ($0.name, $0.value, $0.remove) }
    }
    var addHeaderButton: Widget { addHeader }
    var body: Widget? { bodyView }
    var barText: String { string(gtk_label_get_text(cast(problem))) ?? "" }
    var currentDraft: PausedEdits.Draft { draft }
    var bodyText: String? { bodyBuffer.map(text(of:)) }
}

/// The paused editor's styles on top of libadwaita's: a changed header in the accent color, the
/// body's room, and the bar.
@MainActor
enum PausedStyles {
    private static var isInstalled = false

    static func install() {
        guard !isInstalled, let display = gdk_display_get_default() else { return }
        isInstalled = true
        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(
            provider,
            """
            entry.paused-changed { background-color: alpha(@accent_bg_color, 0.18); }
            textview.paused-body, textview.paused-body > text { background-color: transparent; }
            .paused-bar { padding: 8px 12px; }
            """)
        gtk_style_context_add_provider_for_display(
            display, cast(provider), UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    }
}
