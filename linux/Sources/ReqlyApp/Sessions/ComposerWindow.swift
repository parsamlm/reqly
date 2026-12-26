import CGtk
import CGtkSource
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

/// New Request, and Edit and Resend…: a window for one draft, which belongs to the live window, as
/// the Mac's composer windows are. Beside each other, or one over the other up to 760 sp:
///
/// - "Request": the method, the URL, monospace, starting as "https://", and Send, linked, with
///   what's wrong with the URL under them, in red; the headers, each with a check that sends it,
///   its name and value, and Remove Header, then Add Header; and the body, editable, or for one
///   that isn't text or is too big to edit, what it is, with Remove Body.
/// - "Response": "Nothing Sent Yet", then the details of the request sent, which follow it as its
///   row changes in the live session, as the live window's do, with the paused editor while a
///   breakpoint holds it.
///
/// Enter in the URL sends, and so does Ctrl+Return anywhere but in the paused editor, which takes
/// it to continue. Narrow, the response's page comes over the request's once it's sent, and Show
/// Response, in the request's header bar, brings it back once you've gone back. The window's title
/// follows the request, but not while you type in the URL: see ``ComposerTitles``. Screen
/// readers hear what's wrong, and the response's status once it's in. Every request goes through
/// the live session, which records it in the list too, sent by Reqly. The body's line ends stay
/// as they came, unless you edit it: then the original's line ends go throughout.
@MainActor
final class ComposerWindow: SecondaryWindow, ShowsAttention {
    unowned let app: App
    let window: Widget
    /// The request's page and the response's, side by side, or the response's over the request's.
    let split: OpaquePointer
    let windowTitle: Widget
    /// The header bar's title and the window's own, as they read now.
    private var titles = ComposerTitles()
    /// Show Response, in the request's header bar while the response's page goes over it, once a
    /// request has been sent.
    let responseButton: Widget
    let methodChoice: Widget
    private(set) var methods: [String]
    let urlEntry: Widget
    let sendButton: Widget
    /// What's wrong with the request, under the URL, hidden while nothing is.
    let problemLabel: Widget
    let headersHeading: Widget
    let headersCount: Widget
    let headersList: Widget
    let addHeaderButton: Widget
    private(set) var headerRows: [HeaderRow] = []
    let bodyView: Widget
    let bodyBuffer: UnsafeMutablePointer<GtkTextBuffer>
    /// The body's editor, or the words for a body that isn't text, and Remove Body.
    let bodyStack: Widget
    let binaryNote: Widget
    let removeBodyButton: Widget
    /// A body kept as it came, as it isn't text or is too big to edit, sent as it was, unless you
    /// remove it, and what it is.
    private(set) var binaryBody: Data?
    private var keptWords = ""
    /// The body as it came, text, and its bytes, sent as they are while the text is unchanged.
    private var originalText: String
    private var originalBody: Data
    /// "Nothing Sent Yet", or the details.
    let responseStack: Widget
    let details: DetailsPane
    /// The request the latest Send recorded, in the live session.
    private(set) var sent: ExchangeID?
    /// The request whose status screen readers have heard.
    private var said: ExchangeID?
    /// Whether the header rows are one over the other, as the request's page is narrow.
    private var rowsAreNarrow = false
    /// Gives the focus back to the widget in the request's page that had it as its rows narrow or
    /// widen, which takes it away for a frame.
    private let requestFocus: BreakpointFocus
    private var listener: Int?
    let toasts: Widget
    /// Whether the window has gone: its tasks that finish later do nothing.
    private(set) var isGone = false

    init(app: App, draft: RequestDraft) {
        self.app = app
        window = adw_application_window_new(cast(app.application))
        gtk_window_set_icon_name(cast(window), App.id)
        gtk_window_set_default_size(cast(window), 1180, 760)
        gtk_widget_set_size_request(window, 360, 294)

        // The request's page: the request line, what's wrong, then the headers and the body.
        windowTitle = adw_window_title_new("New Request", nil)
        let header = adw_header_bar_new()!
        adw_header_bar_set_title_widget(cast(header), windowTitle)
        // The way forward to the response's page, as the Back button on it is the way back.
        responseButton = DetailsBlocks.iconButton("go-next-symbolic", "Show Response")
        gtk_widget_set_visible(responseButton, 0)
        adw_header_bar_pack_end(cast(header), responseButton)

        methods = ComposerWords.methods(including: draft.method)
        methodChoice = withCStrings(methods) { gtk_drop_down_new_from_strings($0) }
        gtk_drop_down_set_selected(cast(methodChoice), UInt32(methods.firstIndex(of: draft.method) ?? 0))
        setAccessibleLabel(methodChoice, "Method")
        gtk_widget_set_tooltip_text(methodChoice, "Method")
        urlEntry = gtk_entry_new()
        gtk_editable_set_text(cast(urlEntry), draft.url)
        gtk_entry_set_placeholder_text(cast(urlEntry), ComposerWords.urlPlaceholder)
        gtk_widget_add_css_class(urlEntry, "monospace")
        gtk_widget_set_hexpand(urlEntry, 1)
        // Narrow enough for GNOME's narrowest window, beside the method and Send.
        gtk_editable_set_width_chars(cast(urlEntry), 4)
        setAccessibleLabel(urlEntry, "URL")
        sendButton = gtk_button_new_with_label("Send")
        gtk_widget_add_css_class(sendButton, "suggested-action")
        gtk_widget_set_tooltip_text(sendButton, "Send (Ctrl+Return)")
        let line = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_add_css_class(line, "linked")
        for widget in [methodChoice, urlEntry, sendButton] {
            gtk_box_append(cast(line), widget)
        }
        gtk_widget_set_margin_start(line, 12)
        gtk_widget_set_margin_end(line, 12)
        gtk_widget_set_margin_top(line, 6)
        gtk_widget_set_margin_bottom(line, 6)
        problemLabel = HTTPSWidgets.message("error")
        gtk_widget_set_margin_start(problemLabel, 12)
        gtk_widget_set_margin_end(problemLabel, 12)
        gtk_widget_set_margin_bottom(problemLabel, 6)
        let top = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_box_append(cast(top), line)
        gtk_box_append(cast(top), problemLabel)

        // The headers.
        headersHeading = DetailsBlocks.label("Headers")
        gtk_widget_add_css_class(headersHeading, "heading")
        headersCount = gtk_label_new(nil)
        gtk_widget_add_css_class(headersCount, "dim-label")
        gtk_widget_add_css_class(headersCount, "numeric")
        setAccessibleHidden(headersCount, true)
        let headersTop = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_box_append(cast(headersTop), headersHeading)
        gtk_box_append(cast(headersTop), headersCount)
        headersList = gtk_list_box_new()
        gtk_widget_add_css_class(headersList, "boxed-list")
        gtk_list_box_set_selection_mode(cast(headersList), GTK_SELECTION_NONE)
        setAccessibleLabel(headersList, "Headers")
        // Hidden while there are none, as an empty boxed list draws as a bar.
        gtk_widget_set_visible(headersList, 0)
        addHeaderButton = gtk_button_new()
        let addContent = adw_button_content_new()!
        adw_button_content_set_icon_name(cast(addContent), "list-add-symbolic")
        adw_button_content_set_label(cast(addContent), "Add Header")
        gtk_button_set_child(cast(addHeaderButton), addContent)
        gtk_widget_add_css_class(addHeaderButton, "flat")
        gtk_widget_set_halign(addHeaderButton, GTK_ALIGN_START)
        let headersNote = DetailsBlocks.note(ComposerWords.headersNote)
        gtk_widget_add_css_class(headersNote, "caption")
        let headers = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)!
        for widget in [headersTop, headersList, addHeaderButton, headersNote] {
            gtk_box_append(cast(headers), widget)
        }

        // The body.
        let source = gtk_source_buffer_new(nil)!
        bodyBuffer = cast(source)
        gtk_source_buffer_set_highlight_syntax(source, 0)
        bodyView = gtk_source_view_new_with_buffer(source)
        g_object_unref(raw(source))
        gtk_text_view_set_monospace(cast(bodyView), 1)
        gtk_text_view_set_wrap_mode(cast(bodyView), GTK_WRAP_WORD_CHAR)
        // Tab goes on to the next control, as in the rest of the window.
        gtk_text_view_set_accepts_tab(cast(bodyView), 0)
        gtk_text_view_set_top_margin(cast(bodyView), 8)
        gtk_text_view_set_bottom_margin(cast(bodyView), 8)
        gtk_text_view_set_left_margin(cast(bodyView), 8)
        gtk_text_view_set_right_margin(cast(bodyView), 8)
        setAccessibleLabel(bodyView, "Body")
        let bodyScroller = namedScroller("Body")
        gtk_scrolled_window_set_child(cast(bodyScroller), bodyView)
        gtk_scrolled_window_set_policy(cast(bodyScroller), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_min_content_height(cast(bodyScroller), 200)
        gtk_scrolled_window_set_max_content_height(cast(bodyScroller), 480)
        gtk_scrolled_window_set_propagate_natural_height(cast(bodyScroller), 1)
        gtk_widget_add_css_class(bodyScroller, "card")
        gtk_widget_set_overflow(bodyScroller, GTK_OVERFLOW_HIDDEN)
        binaryNote = DetailsBlocks.note("")
        gtk_widget_set_hexpand(binaryNote, 1)
        removeBodyButton = gtk_button_new_with_label("Remove Body")
        gtk_widget_set_valign(removeBodyButton, GTK_ALIGN_CENTER)
        let binary = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12)!
        gtk_box_append(cast(binary), binaryNote)
        gtk_box_append(cast(binary), removeBodyButton)
        bodyStack = gtk_stack_new()
        gtk_stack_add_named(cast(bodyStack), bodyScroller, "text")
        gtk_stack_add_named(cast(bodyStack), binary, "binary")
        gtk_stack_set_vhomogeneous(cast(bodyStack), 0)
        let bodyHeading = DetailsBlocks.label("Body")
        gtk_widget_add_css_class(bodyHeading, "heading")
        let body = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)!
        gtk_box_append(cast(body), bodyHeading)
        gtk_box_append(cast(body), bodyStack)

        let content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 24)!
        gtk_widget_set_margin_start(content, 12)
        gtk_widget_set_margin_end(content, 12)
        gtk_widget_set_margin_top(content, 12)
        gtk_widget_set_margin_bottom(content, 18)
        gtk_box_append(cast(content), headers)
        gtk_box_append(cast(content), body)
        let clamp = adw_clamp_new()!
        adw_clamp_set_maximum_size(cast(clamp), 900)
        adw_clamp_set_child(cast(clamp), content)
        let scroller = namedScroller("Request")
        gtk_scrolled_window_set_policy(cast(scroller), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(cast(scroller), clamp)
        gtk_widget_set_vexpand(scroller, 1)
        let requestView = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(requestView), header)
        adw_toolbar_view_add_top_bar(cast(requestView), top)
        adw_toolbar_view_set_content(cast(requestView), scroller)
        // Narrow, each header's name and check go over its value and Remove Header.
        let requestBin = adw_breakpoint_bin_new()!
        gtk_widget_set_size_request(requestBin, 300, 200)
        adw_breakpoint_bin_set_child(cast(requestBin), requestView)
        let rowsNarrow = adw_breakpoint_new(adw_breakpoint_condition_parse("max-width: 500sp"))!
        adw_breakpoint_bin_add_breakpoint(cast(requestBin), rowsNarrow)
        requestFocus = BreakpointFocus(requestBin)

        // The response's page.
        let nothing = namedStatusPage("Response")
        adw_status_page_set_icon_name(cast(nothing), "mail-send-symbolic")
        adw_status_page_set_title(cast(nothing), ComposerWords.nothingSent)
        adw_status_page_set_description(cast(nothing), ComposerWords.nothingSentBody)
        gtk_widget_add_css_class(nothing, "compact")
        let nothingView = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(nothingView), adw_header_bar_new())
        adw_toolbar_view_set_content(cast(nothingView), nothing)
        details = DetailsPane(model: app.model.live)
        responseStack = gtk_stack_new()
        gtk_stack_add_named(cast(responseStack), nothingView, "nothing")
        gtk_stack_add_named(cast(responseStack), details.widget, "details")

        let requestPage = adw_navigation_page_new(requestBin, "Request")!
        adw_navigation_page_set_tag(requestPage, "request")
        let responsePage = adw_navigation_page_new(responseStack, "Response")!
        adw_navigation_page_set_tag(responsePage, "response")
        split = cast(adw_navigation_split_view_new())
        adw_navigation_split_view_set_sidebar(split, requestPage)
        adw_navigation_split_view_set_content(split, responsePage)
        adw_navigation_split_view_set_sidebar_width_unit(split, ADW_LENGTH_UNIT_SP)
        adw_navigation_split_view_set_min_sidebar_width(split, 420)
        adw_navigation_split_view_set_max_sidebar_width(split, 10_000)
        adw_navigation_split_view_set_sidebar_width_fraction(split, 0.5)
        toasts = adw_toast_overlay_new()
        adw_toast_overlay_set_child(cast(toasts), cast(split))
        adw_application_window_set_content(cast(window), toasts)
        // The request's page needs 420 sp beside the details' 320.
        let collapses = adw_breakpoint_new(adw_breakpoint_condition_parse("max-width: 760sp"))!
        let splitView = split
        Value.bool(true).with { adw_breakpoint_add_setter(collapses, cast(splitView), "collapsed", $0) }
        adw_application_window_add_breakpoint(cast(window), collapses)
        // As it changes, libadwaita hides all the window holds for a frame, as it hides the
        // details as their tabs move.
        details.keepFocus(in: window)

        let text = ComposerWords.editableText(draft.body)
        let isTooBig = text != nil && ComposerWords.isTooBigToEdit(draft.body)
        originalText = isTooBig ? "" : text ?? ""
        originalBody = draft.body
        binaryBody = text == nil || isTooBig ? draft.body : nil
        keptWords = isTooBig ? ComposerWords.bigBody(draft.body.count) : ComposerWords.binaryBody(draft.body.count)
        gtk_text_buffer_set_text(bodyBuffer, originalText, -1)
        // What came isn't an edit to undo.
        gtk_text_buffer_set_enable_undo(bodyBuffer, 0)
        gtk_text_buffer_set_enable_undo(bodyBuffer, 1)
        restyle()
        for header in draft.headers {
            addRow(header)
        }

        connect(urlEntry, "activate") { [weak self] in self?.send() }
        connect(urlEntry, "changed") { [weak self] in self?.showTitle() }
        connect(methodChoice, "notify::selected") { [weak self] in self?.showTitle() }
        // The window's title follows once you've stopped typing in the URL.
        let urlFocus = gtk_event_controller_focus_new()!
        connect(urlFocus, "leave") { [weak self] in self?.settleTitle() }
        gtk_widget_add_controller(urlEntry, urlFocus)
        connect(window, "notify::is-active") { [weak self] in
            if let self, gtk_window_is_active(cast(window)) == 0 {
                settleTitle()
            }
        }
        connect(sendButton, "clicked") { [weak self] in self?.send() }
        connect(responseButton, "clicked") { [weak self] in self?.showResponse() }
        connect(split, "notify::collapsed") { [weak self] in self?.showResponseButton() }
        connect(addHeaderButton, "clicked") { [weak self] in self?.addHeader() }
        connect(removeBodyButton, "clicked") { [weak self] in self?.removeBody() }
        connect(rowsNarrow, "apply") { [weak self] in self?.narrowRows(true) }
        connect(rowsNarrow, "unapply") { [weak self] in self?.narrowRows(false) }
        let manager = adw_style_manager_get_default()
        connect(raw(manager), "notify::dark", whileAlive: raw(bodyBuffer)) { [weak self] in self?.restyle() }
        connect(window, "notify::focus-widget") { [weak self] in self?.details.focusMoved() }
        connect(window, "destroy") { [weak self] in self?.gone() }
        details.onCommand = { [weak self] command, summary in self?.run(command, on: summary) }
        addKeys()
        addActions()
        listener = app.model.live.listen { [weak self] event in
            if case .rows = event {
                self?.sayStatusOnceItsIn()
            }
        }
        showBody()
        showCount()
        showTitle()
    }

    /// Shows the window, with the keyboard's focus at the URL's end, as typing goes on from
    /// "https://".
    func present() {
        gtk_window_set_focus(cast(window), urlEntry)
        gtk_window_present(cast(window))
        idle { [weak self] in
            if let self, !isGone, gtk_widget_has_focus(urlEntry) != 0 || isFocusInURL {
                gtk_editable_select_region(cast(urlEntry), -1, -1)
            }
            return false
        }
    }

    private var isFocusInURL: Bool {
        gtk_root_get_focus(cast(window)).map { $0 == urlEntry || gtk_widget_is_ancestor($0, urlEntry) != 0 } ?? false
    }

    /// The window went: its details hear the live session no more, nor does it.
    private func gone() {
        isGone = true
        if let listener {
            app.model.live.stopListening(listener)
            self.listener = nil
        }
    }

    // MARK: - The request

    /// The method chosen now.
    var method: String {
        let index = Int(gtk_drop_down_get_selected(cast(methodChoice)))
        return methods.indices.contains(index) ? methods[index] : "GET"
    }

    /// The request as it's written now, its body's line ends as the original's when it's edited.
    var draft: RequestDraft {
        let url = string(gtk_editable_get_text(cast(urlEntry))) ?? ""
        let headers = headerRows.map { RequestDraft.Header(name: $0.name, value: $0.value, isOn: $0.isOn) }
        let body: Data
        if let binaryBody {
            body = binaryBody
        } else {
            let text = bodyText
            body = text == originalText ? originalBody : Data(LineEnds.asIn(text, original: originalText).utf8)
        }
        return RequestDraft(method: method, url: url, headers: headers, body: body)
    }

    /// The body's text as it is now.
    var bodyText: String {
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_bounds(bodyBuffer, &start, &end)
        return takeString(gtk_text_buffer_get_text(bodyBuffer, &start, &end, 1)) ?? ""
    }

    /// The request's title, in the header bar at once, and as the window's own title too, but not
    /// while you type in the URL of the window that's active: see ``ComposerTitles``.
    private func showTitle() {
        let title = ComposerWords.title(method: method, url: string(gtk_editable_get_text(cast(urlEntry))) ?? "")
        let changed = titles.show(title, typing: isFocusInURL && gtk_window_is_active(cast(window)) != 0)
        if changed.header {
            adw_window_title_set_title(cast(windowTitle), title)
        }
        if changed.window {
            gtk_window_set_title(cast(window), title)
        }
    }

    /// You've stopped typing in the URL, as the focus leaves it, the window stops being active, or
    /// you send: the window's title follows the header bar's.
    private func settleTitle() {
        if titles.settle() {
            gtk_window_set_title(cast(window), titles.window)
        }
    }

    /// The headers' count, of those it sends, as the Mac's does.
    func showCount() {
        let count = headerRows.filter(\.isOn).count
        gtk_label_set_text(cast(headersCount), Format.count(count))
        setAccessibleLabel(headersHeading, "Headers, \(Format.count(count))")
    }

    private func showBody() {
        if binaryBody != nil {
            gtk_label_set_text(cast(binaryNote), keptWords)
            gtk_stack_set_visible_child_name(cast(bodyStack), "binary")
        } else {
            gtk_stack_set_visible_child_name(cast(bodyStack), "text")
        }
    }

    /// Remove Body: a body kept as it came goes, and an empty one can be written in its place.
    private func removeBody() {
        binaryBody = nil
        originalText = ""
        originalBody = Data()
        gtk_text_buffer_set_text(bodyBuffer, "", -1)
        showBody()
        gtk_widget_grab_focus(bodyView)
    }

    /// The body's colors as the style is, as the details' code views have them.
    private func restyle() {
        let manager = gtk_source_style_scheme_manager_get_default()
        let isDark = adw_style_manager_get_dark(adw_style_manager_get_default()) != 0
        if let scheme = gtk_source_style_scheme_manager_get_scheme(manager, isDark ? "Adwaita-dark" : "Adwaita") {
            gtk_source_buffer_set_style_scheme(cast(bodyBuffer), scheme)
        }
    }

    // MARK: - Headers

    /// Add Header: a new header, sent, with the keyboard's focus in its name.
    private func addHeader() {
        let row = addRow(RequestDraft.Header(name: "", value: ""))
        showCount()
        gtk_widget_grab_focus(row.nameEntry)
    }

    @discardableResult
    private func addRow(_ header: RequestDraft.Header) -> HeaderRow {
        let row = HeaderRow(header, isNarrow: rowsAreNarrow)
        row.onChange = { [weak self] in self?.showCount() }
        row.onRemove = { [weak self, weak row] in
            guard let self, let row else { return }
            remove(row)
        }
        headerRows.append(row)
        gtk_list_box_append(cast(headersList), row.widget)
        gtk_widget_set_visible(headersList, 1)
        return row
    }

    /// Remove Header: its row goes, and the keyboard's focus goes to the next one's name, or the
    /// one before's, or Add Header.
    private func remove(_ row: HeaderRow) {
        guard let index = headerRows.firstIndex(where: { $0 === row }) else { return }
        headerRows.remove(at: index)
        gtk_list_box_remove(cast(headersList), row.widget)
        gtk_widget_set_visible(headersList, cBool(!headerRows.isEmpty))
        showCount()
        let next = headerRows.indices.contains(index) ? headerRows[index] : headerRows.last
        gtk_widget_grab_focus(next?.nameEntry ?? addHeaderButton)
    }

    private func narrowRows(_ isNarrow: Bool) {
        rowsAreNarrow = isNarrow
        for row in headerRows {
            row.narrow(isNarrow)
        }
    }

    // MARK: - Sending

    /// Send: what's wrong shows under the URL, and screen readers hear it; otherwise the request
    /// goes through the live session, once its connections are open, and its details show in the
    /// response's page, which comes over the request's when the window is narrow.
    func send() {
        settleTitle()
        let draft = draft
        do {
            _ = try draft.request()
        } catch {
            show(problem: error.message)
            return
        }
        show(problem: nil)
        Task {
            // A live session that couldn't open says why here, as the window that says so is behind.
            guard let session = await app.liveSessionReady() else {
                show(problem: app.model.problem)
                return
            }
            guard !isGone else { return }
            do {
                let id = try await session.send(draft)
                guard !isGone else { return }
                sent(id)
            } catch {
                show(problem: MainWindow.words(error))
            }
        }
    }

    private func show(problem: String?) {
        guard !isGone else { return }
        let said = gtk_widget_get_visible(problemLabel) != 0 ? string(gtk_label_get_text(cast(problemLabel))) : nil
        HTTPSWidgets.say(problemLabel, problem)
        if let problem, problem != said {
            announce(window, problem, priority: GTK_ACCESSIBLE_ANNOUNCEMENT_PRIORITY_HIGH)
        }
    }

    /// The request is recorded: its details show, over the request's page when they don't fit
    /// beside it, with their tab's focus, and screen readers hear its status once it's in.
    private func sent(_ id: ExchangeID) {
        sent = id
        details.show(id)
        gtk_stack_set_visible_child_name(cast(responseStack), "details")
        showResponseButton()
        showResponse()
        sayStatusOnceItsIn()
    }

    /// The response's page over the request's, while they don't fit beside each other, as Send and
    /// Show Response bring it: screen readers hear "Response", and the keyboard's focus goes to its
    /// page's tab, or to the paused editor while a breakpoint holds the request.
    private func showResponse() {
        guard adw_navigation_split_view_get_collapsed(split) != 0 else { return }
        adw_navigation_split_view_set_show_content(split, 1)
        announce(window, "Response")
        idle { [weak self] in
            if let self, !isGone, !details.focusTab(), let sent {
                details.focusPausedEditor(sent)
            }
            return false
        }
    }

    /// Show Response shows while the response's page goes over the request's, once a request has
    /// been sent, so the last response can be reached again without sending again.
    private func showResponseButton() {
        let shows = adw_navigation_split_view_get_collapsed(split) != 0 && sent != nil
        gtk_widget_set_visible(responseButton, cBool(shows))
    }

    /// Once the request sent has its response, or failed, screen readers hear its status, once.
    private func sayStatusOnceItsIn() {
        guard let sent, said != sent, let session = app.model.session else { return }
        Task {
            guard let summary = await session.rows([sent]).first, summary.state.isFinished, !isGone,
                self.sent == sent, said != sent
            else { return }
            said = sent
            announce(window, RowText(summary).statusDescription)
        }
    }

    // MARK: - Keys and actions

    /// Ctrl+Return sends, anywhere in the window but the details, where the paused editor takes
    /// it to continue, and not while a dialog shows over it. Ctrl+L goes to the URL.
    private func addKeys() {
        let keys = gtk_event_controller_key_new()!
        gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
        connect(keys, "key-pressed") { [weak self] (arguments: Arguments) in
            guard let self, !showsDialog(window) else { return }
            let key = Int32(arguments.uint(1))
            let held =
                arguments.flags(3) & (GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue | GDK_ALT_MASK.rawValue)
            guard held == GDK_CONTROL_MASK.rawValue else { return }
            if key == GDK_KEY_Return || key == GDK_KEY_KP_Enter || key == GDK_KEY_ISO_Enter {
                let focus = gtk_root_get_focus(cast(window))
                if let focus, focus == details.widget || gtk_widget_is_ancestor(focus, details.widget) != 0 {
                    return
                }
                send()
                arguments.returns(true)
            } else if key == GDK_KEY_l || key == GDK_KEY_L {
                adw_navigation_split_view_set_show_content(split, 0)
                gtk_widget_grab_focus(urlEntry)
                arguments.returns(true)
            }
        }
        gtk_widget_add_controller(window, keys)
    }

    /// The window's own actions, which the app's shortcuts reach as the live window's: Ctrl+1 to
    /// Ctrl+6 choose the details' pages, and Shift+Ctrl+C and Ctrl+Alt+C copy the sent request's
    /// URL and a cURL command.
    private func addActions() {
        let type = g_variant_type_new("s")
        let page = g_simple_action_new("page", type)!
        g_variant_type_free(type)
        connect(page, "activate") { [weak self] (arguments: Arguments) in
            guard let self, !showsDialog(window), details.shown != nil,
                let name = arguments.variant(1).flatMap({ string(g_variant_get_string($0, nil)) }),
                let chosen = DetailsPane.Page(rawValue: name), details.has(chosen)
            else { return }
            details.show(page: chosen)
            announce(window, chosen.title)
        }
        g_action_map_add_action(cast(window), cast(page))
        g_object_unref(raw(page))
        for (name, command) in [("copy-url", RequestCommand.copyURL), ("copy-curl", .copyCurl)] {
            let action = g_simple_action_new(name, nil)!
            connect(action, "activate") { [weak self] in
                guard let self, !showsDialog(window), let summary = details.summary, summary.id == sent else { return }
                run(command, on: summary)
            }
            g_action_map_add_action(cast(window), cast(action))
            g_object_unref(raw(action))
        }
    }

    /// A command from the details' menu, or a shortcut, on the request sent: the copies here, from
    /// the live session, saying "Copied", or what went wrong, in this window, where you are; the
    /// others through the live window.
    private func run(_ command: RequestCommand, on summary: ExchangeSummary) {
        guard command.isAvailable(for: summary) else { return }
        switch command {
        case .copyURL: copies.url(of: summary)
        case .copyCurl: copies.curl(of: summary.id)
        case .copyResponseBody: copies.responseBody(of: summary.id)
        default: app.liveWindow?.run(command, on: summary)
        }
    }

    private var copies: Copies {
        Copies(window: window, session: app.model.session, isGone: { [weak self] in self?.isGone ?? true }) {
            [weak self] words in
            guard let self, !isGone else { return }
            DetailsBlocks.toast(words, from: toasts)
        }
    }

    // MARK: - Getting your attention

    /// Whether it shows `attention` itself: the paused editor in its details does, for the
    /// request it sent, while they show.
    func shows(_ attention: Attention) -> Bool {
        if case .paused(let id, _, _) = attention.subject {
            return details.shown == id && gtk_widget_get_mapped(details.widget) != 0
        }
        return false
    }
}

/// A header in the composer: a check that sends it, its name, its value, and Remove Header, side
/// by side, or the check and name over the value and Remove Header in a narrow window. A header
/// that isn't sent shows dimmed, and stays for later.
@MainActor
final class HeaderRow {
    let widget: Widget
    let check: Widget
    let nameEntry: Widget
    let valueEntry: Widget
    let removeButton: Widget
    /// The check and name, and the value and Remove Header, side by side or one over the other.
    let box: Widget
    var onChange: (() -> Void)?
    var onRemove: (() -> Void)?

    init(_ header: RequestDraft.Header, isNarrow: Bool) {
        check = gtk_check_button_new()
        gtk_check_button_set_active(cast(check), cBool(header.isOn))
        gtk_widget_set_tooltip_text(check, "Send This Header")
        setAccessibleLabel(check, "Send This Header")
        gtk_widget_set_valign(check, GTK_ALIGN_CENTER)
        nameEntry = gtk_entry_new()
        gtk_editable_set_text(cast(nameEntry), header.name)
        gtk_entry_set_placeholder_text(cast(nameEntry), "Name")
        gtk_widget_add_css_class(nameEntry, "monospace")
        gtk_editable_set_width_chars(cast(nameEntry), 14)
        setAccessibleLabel(nameEntry, "Header Name")
        valueEntry = gtk_entry_new()
        gtk_editable_set_text(cast(valueEntry), header.value)
        gtk_entry_set_placeholder_text(cast(valueEntry), "Value")
        gtk_widget_add_css_class(valueEntry, "monospace")
        gtk_editable_set_width_chars(cast(valueEntry), 4)
        gtk_widget_set_hexpand(valueEntry, 1)
        setAccessibleLabel(valueEntry, "Header Value")
        removeButton = DetailsBlocks.iconButton("list-remove-symbolic", "Remove Header")
        gtk_widget_set_valign(removeButton, GTK_ALIGN_CENTER)
        let first = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_box_append(cast(first), check)
        gtk_box_append(cast(first), nameEntry)
        let second = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_box_append(cast(second), valueEntry)
        gtk_box_append(cast(second), removeButton)
        gtk_widget_set_hexpand(second, 1)
        box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)
        gtk_box_append(cast(box), first)
        gtk_box_append(cast(box), second)
        gtk_widget_set_margin_start(box, 8)
        gtk_widget_set_margin_end(box, 8)
        gtk_widget_set_margin_top(box, 6)
        gtk_widget_set_margin_bottom(box, 6)
        widget = gtk_list_box_row_new()
        gtk_list_box_row_set_child(cast(widget), box)
        // Tab goes from the check to the name, the value and Remove Header, not to the row.
        gtk_widget_set_focusable(widget, 0)
        gtk_list_box_row_set_activatable(cast(widget), 0)
        narrow(isNarrow)
        showIsOn()
        connect(check, "toggled") { [weak self] in
            self?.showIsOn()
            self?.onChange?()
        }
        connect(removeButton, "clicked") { [weak self] in self?.onRemove?() }
        describe()
        connect(nameEntry, "changed") { [weak self] in self?.describe() }
    }

    /// The check and Remove Header described by the header's name, as screen readers on either
    /// hear nothing of the name beside it, Tab reaching the check first.
    private func describe() {
        let name = name.trimmingCharacters(in: .whitespaces)
        setAccessibleDescription(check, name)
        setAccessibleDescription(removeButton, name)
    }

    var isOn: Bool { gtk_check_button_get_active(cast(check)) != 0 }
    var name: String { string(gtk_editable_get_text(cast(nameEntry))) ?? "" }
    var value: String { string(gtk_editable_get_text(cast(valueEntry))) ?? "" }

    /// One over the other while the page is narrow, the name then taking the width.
    func narrow(_ isNarrow: Bool) {
        gtk_orientable_set_orientation(cast(box), isNarrow ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL)
        gtk_widget_set_hexpand(nameEntry, cBool(isNarrow))
    }

    /// A header that isn't sent shows dimmed, but for its check.
    private func showIsOn() {
        let opacity = isOn ? 1.0 : 0.6
        for widget in [nameEntry, valueEntry] {
            gtk_widget_set_opacity(widget, opacity)
        }
    }
}
