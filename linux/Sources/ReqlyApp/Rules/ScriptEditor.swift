import CGtk
import CGtkSource
import Capture
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

/// The script editor (gnome-design §4.4): a window of its own, "New Script" or "Edit Script", that
/// belongs to the Rules window and goes with it, but never blocks it, so the live window's requests
/// stay in reach. It opens at 860×720, as the Mac's sheet, or smaller than the screen, and goes
/// down to 360×294. One per rule: Edit… brings it forward, and deleting the rule closes it.
///
/// The header bar has Cancel and Save, an Examples menu with the Mac's six, and the Script
/// Reference in a popover. Under it, the requests the script matches: Name, whose placeholder is
/// the name it gets, Method, Host ("Any host") and Path ("Any path"), side by side, or one over the
/// other up to 600 sp. Then the code, in GtkSourceView: line numbers, auto-indent, two spaces for
/// Tab, the current line and matching brackets, colored from the core's tokens as bodies are, with
/// GtkSourceView's own highlighter off, and GtkTextBuffer's own undo, which the colors never enter.
/// Under it, "Checking…" 350 ms after typing stops, "No problems", or the problem, with Show the
/// Line and a mark in the margin by its line. Then Try It On, the matching requests newest first,
/// with Try It and each part's result; last, the match count.
///
/// Ctrl+F finds, with Ctrl+G and Shift+Ctrl+G; Escape closes the find bar, never the window.
/// Behind a dialog, such as Keyboard Shortcuts, neither finding nor saving keys do anything.
/// Cancel, the close button and Ctrl+W close it, dropping what you changed, as on the Mac. Enter in
/// a match field, or Ctrl+Return anywhere, saves.
@MainActor
final class ScriptEditor: SecondaryWindow {
    unowned let app: App
    let window: Widget
    let toasts: Widget
    private(set) var draft: RuleDraft
    let cancelButton: Widget
    let saveButton: Widget
    let examplesButton: Widget
    let referenceButton: Widget
    let nameEntry: Widget
    let hostEntry: Widget
    let pathEntry: Widget
    let methodChoice: Widget
    private let methods: [String]
    /// The match's two rows, beside each other's fields, or one over the other when narrow.
    let matchRows: [Widget]
    let view: Widget
    let buffer: UnsafeMutablePointer<GtkTextBuffer>
    let codeScroller: Widget
    let checkIcon: Widget
    let checkLabel: Widget
    let showLineButton: Widget
    let tryRow: Widget
    let tryChoice: Widget
    let tryButton: Widget
    let resultsBox: Widget
    let countLabel: Widget
    private let countDot: Widget
    let searchBar: Widget
    let searchEntry: Widget
    let foundLabel: Widget
    /// Whether the count is to be said once it's known, as screen readers in Find hear nothing of
    /// the words beside it: after Ctrl+G, Shift+Ctrl+G, Enter, or a pause in typing.
    private var saysFound = false
    private let searchSettings: OpaquePointer
    private let searchContext: OpaquePointer
    let narrow: OpaquePointer
    /// Up to 450 sp, the fields stacked too, the header bar's title goes, and Examples shows its
    /// icon alone.
    let narrowest: OpaquePointer
    /// Whether the window is 600 sp wide or less, where the fields stack and the header bar has
    /// no Minimize, Maximize or window icon.
    private var isNarrow = false
    /// Gives the keyboard's focus back to the widget that had it as the window's breakpoints
    /// change, which takes it away for a frame, so you go on typing as the window narrows or
    /// widens, and makes Save the window's default widget again, which GTK takes away then too,
    /// so Enter in a field still saves.
    private var keptFocus: BreakpointFocus?
    private let header: Widget
    /// One tag for each color, and one for punctuation, under them.
    private var tags: [CodeText.Color?: UnsafeMutablePointer<GtkTextTag>] = [:]
    private var recolor: UInt32?

    /// The syntax check's problem, and whether one is due, 350 ms after typing stops, and the
    /// latest check's turn: an older answer is dropped.
    private(set) var syntaxProblem: ScriptProblem?
    private(set) var isChecking = false
    private var checkTimer: UInt32?
    private var checkTurn = 0
    /// The draft's check, 150 ms after a change: the match count and the requests to try it on.
    private var draftTimer: UInt32?
    private var draftTurn = 0
    private(set) var matching: [ExchangeSummary] = []
    private var offered: [String] = []
    /// The request to try the script on, kept as the requests offered change.
    private(set) var trialRequest: ExchangeID?
    /// What Try It found, until the code changes.
    private(set) var trials: [ScriptTrial]?
    private(set) var isTrying = false
    private var saveProblem: String?
    private var isSaving = false
    /// Whether fields are being set by the editor, rather than by you.
    private var isShowing = false
    private var observer: Int?
    /// The live session's listener: new requests, or a cleared session, check the draft again.
    private var listener: Int?
    /// Whether the window has gone: tasks that finish later do nothing.
    private(set) var isGone = false
    /// Whether the rule was in the rules the last time they changed, so deleting it closes this.
    private var ruleWasThere = false

    init(app: App, draft: RuleDraft) {
        self.app = app
        self.draft = draft
        ScriptStyles.install()
        window = adw_window_new()
        gtk_window_set_application(cast(window), cast(app.application))
        gtk_window_set_title(cast(window), ScriptWords.title(isNew: draft.isNew))
        gtk_window_set_icon_name(cast(window), App.id)
        let size = ScriptWords.openingSize(within: MainWindow.workArea())
        gtk_window_set_default_size(cast(window), Int32(size.width), Int32(size.height))
        gtk_widget_set_size_request(window, 360, 294)

        // The header bar: Cancel; Save, the Script Reference and the examples.
        header = adw_header_bar_new()
        cancelButton = gtk_button_new_with_label("Cancel")
        saveButton = gtk_button_new_with_label("Save")
        gtk_widget_add_css_class(saveButton, "suggested-action")
        examplesButton = gtk_menu_button_new()
        gtk_menu_button_set_label(cast(examplesButton), "Examples")
        gtk_widget_set_tooltip_text(examplesButton, "Examples")
        setAccessibleLabel(examplesButton, "Examples")
        referenceButton = gtk_menu_button_new()
        gtk_menu_button_set_icon_name(cast(referenceButton), Self.referenceIcon)
        gtk_widget_set_tooltip_text(referenceButton, "Script Reference")
        setAccessibleLabel(referenceButton, "Script Reference")
        adw_header_bar_pack_start(cast(header), cancelButton)
        adw_header_bar_pack_end(cast(header), saveButton)
        adw_header_bar_pack_end(cast(header), referenceButton)
        adw_header_bar_pack_end(cast(header), examplesButton)

        // The find bar.
        searchEntry = gtk_search_entry_new()
        gtk_widget_set_hexpand(searchEntry, 1)
        setAccessibleLabel(searchEntry, "Find in Script")
        gtk_search_entry_set_placeholder_text(cast(searchEntry), "Find in Script")
        let previous = gtk_button_new_from_icon_name("go-up-symbolic")!
        gtk_widget_set_tooltip_text(previous, "Previous Match (Shift+Ctrl+G)")
        setAccessibleLabel(previous, "Previous Match")
        let next = gtk_button_new_from_icon_name("go-down-symbolic")!
        gtk_widget_set_tooltip_text(next, "Next Match (Ctrl+G)")
        setAccessibleLabel(next, "Next Match")
        foundLabel = gtk_label_new(nil)
        gtk_widget_add_css_class(foundLabel, "dim-label")
        gtk_widget_add_css_class(foundLabel, "numeric")
        setAccessibleRelation(searchEntry, GTK_ACCESSIBLE_RELATION_DESCRIBED_BY, [foundLabel])
        let findLine = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        let linked = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_add_css_class(linked, "linked")
        gtk_box_append(cast(findLine), searchEntry)
        gtk_box_append(cast(findLine), foundLabel)
        gtk_box_append(cast(linked), previous)
        gtk_box_append(cast(linked), next)
        gtk_box_append(cast(findLine), linked)
        let clamp = adw_clamp_new()!
        adw_clamp_set_maximum_size(cast(clamp), 560)
        adw_clamp_set_child(cast(clamp), findLine)
        searchBar = gtk_search_bar_new()
        gtk_search_bar_set_child(cast(searchBar), clamp)
        gtk_search_bar_connect_entry(cast(searchBar), cast(searchEntry))
        SearchBar.heardFromTheFirst(searchEntry, in: searchBar, named: "Find in Script")
        gtk_search_bar_set_show_close_button(cast(searchBar), 1)
        // GTK 4.14 gives the bar's close button no name screen readers can say.
        if let close = Self.closeButton(under: searchBar) {
            gtk_widget_set_tooltip_text(close, ScriptWords.closeFind)
            setAccessibleLabel(close, ScriptWords.closeFind)
        }

        // The match.
        methods = RuleWords.methodChoices(for: draft.method)
        nameEntry = Self.entry("Name", placeholder: draft.defaultName, isCode: false)
        hostEntry = Self.entry("Host", placeholder: ScriptWords.anyHost, isCode: true)
        pathEntry = Self.entry("Path", placeholder: ScriptWords.anyPath, isCode: true)
        methodChoice = withCStrings(methods) { gtk_drop_down_new_from_strings($0) }
        setAccessibleLabel(methodChoice, "Method")
        sayChoice(of: methodChoice)
        let labels = gtk_size_group_new(GTK_SIZE_GROUP_HORIZONTAL)!
        let nameField = Self.field("Name", nameEntry, labels)
        let methodField = Self.field("Method", methodChoice, labels)
        gtk_widget_set_hexpand(methodField, 0)
        let hostField = Self.field("Host", hostEntry, labels)
        let pathField = Self.field("Path", pathEntry, labels)
        g_object_unref(raw(labels))
        let firstRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12)!
        gtk_box_append(cast(firstRow), nameField)
        gtk_box_append(cast(firstRow), methodField)
        let secondRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12)!
        gtk_box_append(cast(secondRow), hostField)
        gtk_box_append(cast(secondRow), pathField)
        matchRows = [firstRow, secondRow]

        // The code.
        let source = gtk_source_buffer_new(nil)!
        buffer = cast(source)
        gtk_source_buffer_set_highlight_syntax(source, 0)
        gtk_source_buffer_set_highlight_matching_brackets(source, 1)
        view = gtk_source_view_new_with_buffer(source)
        g_object_unref(raw(source))
        gtk_text_view_set_monospace(cast(view), 1)
        gtk_text_view_set_wrap_mode(cast(view), GTK_WRAP_NONE)
        for margin in [gtk_text_view_set_top_margin, gtk_text_view_set_bottom_margin] {
            margin(cast(view), 8)
        }
        gtk_text_view_set_left_margin(cast(view), 8)
        gtk_text_view_set_right_margin(cast(view), 8)
        gtk_source_view_set_show_line_numbers(cast(view), 1)
        gtk_source_view_set_show_line_marks(cast(view), 1)
        gtk_source_view_set_auto_indent(cast(view), 1)
        gtk_source_view_set_insert_spaces_instead_of_tabs(cast(view), 1)
        gtk_source_view_set_tab_width(cast(view), 2)
        gtk_source_view_set_indent_width(cast(view), 2)
        gtk_source_view_set_smart_backspace(cast(view), 1)
        gtk_source_view_set_highlight_current_line(cast(view), 1)
        setAccessibleLabel(view, "Script")
        let attributes = gtk_source_mark_attributes_new()!
        gtk_source_mark_attributes_set_icon_name(attributes, "dialog-warning-symbolic")
        gtk_source_view_set_mark_attributes(cast(view), Self.problemMark, attributes, 0)
        g_object_unref(raw(attributes))
        codeScroller = namedScroller("Script")
        gtk_scrolled_window_set_child(cast(codeScroller), view)
        gtk_scrolled_window_set_policy(cast(codeScroller), GTK_POLICY_AUTOMATIC, GTK_POLICY_AUTOMATIC)
        gtk_widget_add_css_class(codeScroller, "card")
        gtk_widget_set_overflow(codeScroller, GTK_OVERFLOW_HIDDEN)
        gtk_widget_set_vexpand(codeScroller, 1)
        gtk_scrolled_window_set_min_content_height(cast(codeScroller), 180)

        // The check, under the code.
        checkIcon = gtk_image_new_from_icon_name("object-select-symbolic")
        setAccessibleHidden(checkIcon, true)
        gtk_widget_set_valign(checkIcon, GTK_ALIGN_START)
        checkLabel = gtk_label_new(nil)
        gtk_label_set_xalign(cast(checkLabel), 0)
        gtk_label_set_wrap(cast(checkLabel), 1)
        gtk_label_set_wrap_mode(cast(checkLabel), PANGO_WRAP_WORD_CHAR)
        gtk_label_set_selectable(cast(checkLabel), 1)
        gtk_widget_set_hexpand(checkLabel, 1)
        showLineButton = gtk_button_new_with_label(ScriptWords.showTheLine)
        gtk_widget_add_css_class(showLineButton, "flat")
        gtk_widget_set_valign(showLineButton, GTK_ALIGN_CENTER)
        gtk_widget_set_visible(showLineButton, 0)
        let checkLine = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        for widget in [checkIcon, checkLabel, showLineButton] {
            gtk_box_append(cast(checkLine), widget)
        }
        // Screen readers hear the check as the code's description, rather than as you type.
        setAccessibleRelation(view, GTK_ACCESSIBLE_RELATION_DESCRIBED_BY, [checkLabel])

        // Try It On.
        let tryLabel = gtk_label_new(ScriptWords.tryItOn)!
        gtk_widget_add_css_class(tryLabel, "dim-label")
        tryChoice = gtk_drop_down_new(cast(gtk_string_list_new(nil)), nil)
        Self.ellipsize(tryChoice)
        gtk_widget_set_hexpand(tryChoice, 1)
        setAccessibleLabel(tryChoice, "Request to Try It On")
        setAccessibleRelation(tryChoice, GTK_ACCESSIBLE_RELATION_LABELLED_BY, [tryLabel])
        sayChoice(of: tryChoice)
        tryButton = gtk_button_new_with_label(ScriptWords.tryIt)
        let choiceLine = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        gtk_box_append(cast(choiceLine), tryChoice)
        gtk_box_append(cast(choiceLine), tryButton)
        gtk_widget_set_hexpand(choiceLine, 1)
        tryRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)
        gtk_box_append(cast(tryRow), tryLabel)
        gtk_box_append(cast(tryRow), choiceLine)
        gtk_label_set_xalign(cast(tryLabel), 0)
        resultsBox = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)
        gtk_widget_add_css_class(resultsBox, "script-results")

        // The match count.
        countDot = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)
        gtk_widget_add_css_class(countDot, "rule-dot")
        gtk_widget_set_valign(countDot, GTK_ALIGN_CENTER)
        setAccessibleHidden(countDot, true)
        countLabel = gtk_label_new(nil)
        gtk_label_set_xalign(cast(countLabel), 0)
        gtk_label_set_wrap(cast(countLabel), 1)
        gtk_widget_add_css_class(countLabel, "rule-count")
        let countLine = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        gtk_box_append(cast(countLine), countDot)
        gtk_box_append(cast(countLine), countLabel)
        RulesStyles.install()

        let content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 10)!
        for widget in [firstRow, secondRow, codeScroller, checkLine, tryRow, resultsBox, countLine] {
            gtk_box_append(cast(content), widget)
        }
        gtk_widget_set_margin_start(content, 12)
        gtk_widget_set_margin_end(content, 12)
        gtk_widget_set_margin_top(content, 6)
        gtk_widget_set_margin_bottom(content, 12)
        // The page scrolls when the window is too short for it all, the code at least 180 px high.
        let page = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(cast(page), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(cast(page), content)
        let toolbar = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(toolbar), header)
        adw_toolbar_view_add_top_bar(cast(toolbar), searchBar)
        adw_toolbar_view_set_content(cast(toolbar), page)
        // Toasts over it all, as in Reqly's other windows: a request that pauses while you're here
        // says so in one.
        toasts = adw_toast_overlay_new()
        adw_toast_overlay_set_child(cast(toasts), toolbar)
        adw_window_set_content(cast(window), toasts)
        gtk_window_set_default_widget(cast(window), saveButton)

        // Up to 600 sp, the match's fields one over the other, and Try It's request over its words.
        narrow = adw_breakpoint_new(adw_breakpoint_condition_parse("max-width: 600sp"))
        adw_window_add_breakpoint(cast(window), narrow)
        narrowest = adw_breakpoint_new(adw_breakpoint_condition_parse("max-width: 450sp"))
        adw_window_add_breakpoint(cast(window), narrowest)
        keptFocus = BreakpointFocus(window: window)

        searchSettings = cast(gtk_source_search_settings_new())
        gtk_source_search_settings_set_wrap_around(cast(searchSettings), 1)
        searchContext = cast(gtk_source_search_context_new(source, cast(searchSettings)))
        gtk_source_search_context_set_highlight(cast(searchContext), 0)

        for color in [nil] + CodeText.Color.allCases {
            let tag = gtk_text_tag_new(nil)!
            gtk_text_tag_table_add(gtk_text_buffer_get_tag_table(buffer), tag)
            g_object_unref(raw(tag))
            tags[color] = tag
        }

        addExamples()
        addReference()
        showMatch()
        // The script as it was, which undo never takes away.
        gtk_text_buffer_begin_irreversible_action(buffer)
        gtk_text_buffer_set_text(buffer, draft.code, -1)
        gtk_text_buffer_end_irreversible_action(buffer)
        var start = GtkTextIter()
        gtk_text_buffer_get_start_iter(buffer, &start)
        gtk_text_buffer_place_cursor(buffer, &start)
        restyle()
        colorNow()
        showCheck()
        showResults()
        connectAll(previous: previous, next: next)
        addShortcuts()
        ruleWasThere = app.model.rules?.set.rules.contains { $0.id == draft.id } ?? false
        observer = app.model.observe { [weak self] in self?.rulesChanged() }
        listener = app.model.live.listen { [weak self] event in
            if case .rows = event {
                self?.trafficChanged()
            }
        }
        gtk_window_set_focus(cast(window), view)
        scheduleCheck(after: 0)
        checkDraftNow()
    }

    isolated deinit {
        stopObserving()
        g_object_unref(raw(searchContext))
        g_object_unref(raw(searchSettings))
    }

    /// The Script Reference's icon.
    static let referenceIcon = "help-about-symbolic"
    /// Examples' icon in a narrow window.
    static let examplesIcon = "text-x-generic-symbolic"
    /// The category of the mark in the margin by the problem's line.
    static let problemMark = "problem"

    private func stopObserving() {
        if let observer {
            app.model.stopObserving(observer)
            self.observer = nil
        }
        if let listener {
            app.model.live.stopListening(listener)
            self.listener = nil
        }
    }

    /// Shows the window, or brings it to the front.
    func present() {
        guard !isGone else { return }
        app.bringForward(window)
    }

    /// Closes the window, dropping what you changed.
    func close() {
        guard !isGone else { return }
        gtk_window_close(cast(window))
    }

    // MARK: - Making it

    private static func entry(_ name: String, placeholder: String, isCode: Bool) -> Widget {
        let entry = gtk_entry_new()!
        gtk_entry_set_placeholder_text(cast(entry), placeholder)
        gtk_entry_set_activates_default(cast(entry), 1)
        gtk_editable_set_width_chars(cast(entry), 6)
        gtk_widget_set_hexpand(entry, 1)
        if isCode {
            gtk_widget_add_css_class(entry, "monospace")
        }
        setAccessibleLabel(entry, name)
        return entry
    }

    /// A field after its name, dimmed, which names it to screen readers too.
    private static func field(_ name: String, _ field: Widget, _ labels: UnsafeMutablePointer<GtkSizeGroup>) -> Widget {
        let label = gtk_label_new(name)!
        gtk_widget_add_css_class(label, "dim-label")
        gtk_label_set_xalign(cast(label), 1)
        gtk_size_group_add_widget(labels, label)
        setAccessibleRelation(field, GTK_ACCESSIBLE_RELATION_LABELLED_BY, [label])
        let box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        gtk_box_append(cast(box), label)
        gtk_box_append(cast(box), field)
        gtk_widget_set_hexpand(box, 1)
        return box
    }

    /// Shows a menu's choices cut short with "…" where there's no room, as a request's line may be
    /// 80 characters, in the button and in its list.
    private static func ellipsize(_ dropDown: Widget) {
        let interface = """
            <interface><template class="GtkListItem"><property name="child"><object class="GtkLabel">
            <property name="xalign">0</property><property name="ellipsize">end</property>
            <property name="width-chars">8</property><property name="max-width-chars">80</property>
            <binding name="label"><lookup name="string" type="GtkStringObject"><lookup name="item">GtkListItem</lookup>
            </lookup></binding></object></property></template></interface>
            """
        let bytes = interface.withCString { g_bytes_new($0, gsize(strlen($0))) }
        let factory = gtk_builder_list_item_factory_new_from_bytes(nil, bytes)
        g_bytes_unref(bytes)
        gtk_drop_down_set_factory(cast(dropDown), factory)
        g_object_unref(raw(factory))
    }

    /// The find bar's own close button, GTK's.
    private static func closeButton(under root: Widget) -> Widget? {
        var child = gtk_widget_get_first_child(root)
        while let widget = child {
            if typeName(raw(widget)) == "GtkButton", gtk_widget_has_css_class(widget, "close") != 0 {
                return widget
            }
            if let found = closeButton(under: widget) {
                return found
            }
            child = gtk_widget_get_next_sibling(widget)
        }
        return nil
    }

    private func addExamples() {
        let menu = g_menu_new()!
        for example in app.model.session?.scriptExamples() ?? ScriptExamples.all {
            let item = g_menu_item_new(example.title, nil)!
            g_menu_item_set_action_and_target_value(item, "editor.example", g_variant_new_string(example.id))
            g_menu_append_item(menu, item)
            g_object_unref(raw(item))
        }
        gtk_menu_button_set_menu_model(cast(examplesButton), cast(menu))
        g_object_unref(raw(menu))
        let actions = g_simple_action_group_new()!
        let type = g_variant_type_new("s")
        let example = g_simple_action_new("example", type)!
        g_variant_type_free(type)
        connect(example, "activate") { [weak self] (arguments: Arguments) in
            guard let id = arguments.variant(1).flatMap({ string(g_variant_get_string($0, nil)) }) else { return }
            self?.useExample(id)
        }
        g_action_map_add_action(cast(actions), cast(example))
        g_object_unref(raw(example))
        gtk_widget_insert_action_group(window, "editor", cast(actions))
        g_object_unref(raw(actions))
    }

    private func addReference() {
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 10)!
        for side in [gtk_widget_set_margin_start, gtk_widget_set_margin_end] {
            side(box, 6)
        }
        gtk_widget_set_margin_top(box, 6)
        gtk_widget_set_margin_bottom(box, 6)
        let title = gtk_label_new(ScriptWords.referenceTitle)!
        gtk_widget_add_css_class(title, "heading")
        gtk_label_set_xalign(cast(title), 0)
        gtk_box_append(cast(box), title)
        let wrapped = { (text: String, style: String?) -> Widget in
            let label = gtk_label_new(text)!
            gtk_label_set_xalign(cast(label), 0)
            gtk_label_set_wrap(cast(label), 1)
            gtk_label_set_max_width_chars(cast(label), 52)
            gtk_label_set_width_chars(cast(label), 20)
            if let style {
                gtk_widget_add_css_class(label, style)
            }
            return label
        }
        for entry in ScriptWords.reference {
            let pair = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
            gtk_box_append(cast(pair), wrapped(entry.name, "script-name"))
            gtk_box_append(cast(pair), wrapped(entry.text, "dim-label"))
            gtk_box_append(cast(box), pair)
        }
        gtk_box_append(cast(box), wrapped(ScriptWords.referenceNote, "dim-label"))
        let popover = gtk_popover_new()!
        gtk_popover_set_child(cast(popover), box)
        gtk_menu_button_set_popover(cast(referenceButton), popover)
    }

    // MARK: - The match

    private func showMatch() {
        isShowing = true
        defer { isShowing = false }
        gtk_editable_set_text(cast(nameEntry), draft.name)
        gtk_editable_set_text(cast(hostEntry), draft.host)
        gtk_editable_set_text(cast(pathEntry), draft.path)
        let method = draft.method.isEmpty ? "Any" : draft.method
        gtk_drop_down_set_selected(cast(methodChoice), UInt32(methods.firstIndex(of: method) ?? 0))
    }

    private func connectAll(previous: Widget, next: Widget) {
        let fields: [(Widget, WritableKeyPath<RuleDraft, String>)] = [
            (nameEntry, \.name), (hostEntry, \.host), (pathEntry, \.path),
        ]
        for (entry, path) in fields {
            connect(entry, "changed") { [weak self] in
                guard let self, !isShowing else { return }
                let text = string(gtk_editable_get_text(cast(entry))) ?? ""
                change { $0[keyPath: path] = text }
            }
        }
        connect(methodChoice, "notify::selected") { [weak self] in
            guard let self, !isShowing else { return }
            let index = Int(gtk_drop_down_get_selected(cast(methodChoice)))
            guard methods.indices.contains(index) else { return }
            let method = methods[index] == "Any" ? "" : methods[index]
            change { $0.method = method }
        }
        connect(raw(buffer), "changed") { [weak self] in self?.codeChanged() }
        connect(tryChoice, "notify::selected") { [weak self] in
            guard let self, !isShowing else { return }
            let index = Int(gtk_drop_down_get_selected(cast(tryChoice)))
            trialRequest = matching.indices.contains(index) ? matching[index].id : nil
        }
        connect(tryButton, "clicked") { [weak self] in self?.tryIt() }
        connect(showLineButton, "clicked") { [weak self] in self?.showProblemLine() }
        connect(cancelButton, "clicked") { [weak self] in self?.close() }
        connect(saveButton, "clicked") { [weak self] in self?.save() }
        connect(narrow, "apply") { [weak self] in self?.narrow(true) }
        connect(narrow, "unapply") { [weak self] in self?.narrow(false) }
        connect(narrowest, "apply") { [weak self] in self?.narrowHeader(true) }
        connect(narrowest, "unapply") { [weak self] in self?.narrowHeader(false) }
        connect(raw(gtk_settings_get_default()), "notify::gtk-decoration-layout", whileAlive: raw(window)) {
            [weak self] in self?.showWindowButtons()
        }
        connect(searchEntry, "search-changed") { [weak self] in self?.searchChanged() }
        connect(searchEntry, "activate") { [weak self] in self?.find(forward: true) }
        connect(searchEntry, "next-match") { [weak self] in self?.find(forward: true) }
        connect(searchEntry, "previous-match") { [weak self] in self?.find(forward: false) }
        connect(searchEntry, "stop-search") { [weak self] in self?.closeFind() }
        connect(next, "clicked") { [weak self] in self?.find(forward: true) }
        connect(previous, "clicked") { [weak self] in self?.find(forward: false) }
        connect(searchBar, "notify::search-mode-enabled") { [weak self] in self?.findShownOrHidden() }
        connect(raw(searchContext), "notify::occurrences-count") { [weak self] in self?.showFound() }
        let manager = adw_style_manager_get_default()
        connect(raw(manager), "notify::dark", whileAlive: raw(buffer)) { [weak self] in self?.restyle() }
        connect(raw(manager), "notify::high-contrast", whileAlive: raw(buffer)) { [weak self] in self?.restyle() }
        connect(window, "destroy") { [weak self] in self?.gone() }
        // Its widgets may go before the window says so, as when the Rules window takes it along.
        connect(searchEntry, "destroy") { [weak self] in self?.gone() }
    }

    private func addShortcuts() {
        // Finding waits while a dialog shows over the editor, such as Keyboard Shortcuts, as the
        // find bar would take the keyboard from it.
        addKeys("<Control>f", to: window) { [weak self] in
            guard let self, !showsDialog(window) else { return false }
            openFind()
            return true
        }
        addKeys("<Control>g", to: window) { [weak self] in
            guard let self, !showsDialog(window) else { return false }
            find(forward: true)
            return true
        }
        addKeys("<Shift><Control>g", to: window) { [weak self] in
            guard let self, !showsDialog(window) else { return false }
            find(forward: false)
            return true
        }
        addKeys("Escape", to: window) { [weak self] in
            guard let self, gtk_search_bar_get_search_mode(cast(searchBar)) != 0 else { return false }
            closeFind()
            return true
        }
        // Ctrl+Return saves, before the code or a field takes the Return. Enter in a field, which
        // saves too, says what to fix while there's something, as Save is off then; in the code
        // it makes a new line, and in Find it finds. Neither while a dialog shows over the editor,
        // such as Keyboard Shortcuts, which has the keys then.
        let keys = gtk_event_controller_key_new()!
        gtk_event_controller_set_propagation_phase(cast(keys), GTK_PHASE_CAPTURE)
        connect(keys, "key-pressed") { [weak self] (arguments: Arguments) in
            let key = arguments.uint(1)
            let modifiers =
                arguments.flags(3) & (GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue | GDK_ALT_MASK.rawValue)
            let isReturn = key == UInt32(GDK_KEY_Return) || key == UInt32(GDK_KEY_KP_Enter)
            guard let self, isReturn, !showsDialog(window) else { return }
            if modifiers == 0 {
                if blocksSaving, isInAField(window), !hasFocus(inside: searchBar) {
                    sayProblem()
                }
                return
            }
            guard modifiers == GDK_CONTROL_MASK.rawValue else { return }
            save()
            arguments.returns(true)
        }
        gtk_widget_add_controller(window, keys)
    }

    private func narrow(_ isNarrow: Bool) {
        let orientation = isNarrow ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL
        for row in matchRows + [tryRow] {
            gtk_orientable_set_orientation(cast(row), orientation)
        }
        gtk_box_set_spacing(cast(tryRow), isNarrow ? 6 : 8)
        self.isNarrow = isNarrow
        showWindowButtons()
    }

    /// The desktop's window buttons, as it changes them, without Minimize, Maximize or the window's
    /// icon in a narrow window: see ``ScriptWords/narrowLayout(_:)``.
    private func showWindowButtons() {
        guard isNarrow else {
            adw_header_bar_set_decoration_layout(cast(header), nil)
            return
        }
        let layout = stringProperty(raw(gtk_settings_get_default()), "gtk-decoration-layout") ?? ":close"
        adw_header_bar_set_decoration_layout(cast(header), ScriptWords.narrowLayout(layout))
    }

    /// The header bar in the narrowest window: no title, which the window's list of windows still
    /// has, and Examples as an icon. libadwaita applies one breakpoint at a time, so this one
    /// stacks the fields too.
    private func narrowHeader(_ isNarrow: Bool) {
        narrow(isNarrow)
        adw_header_bar_set_show_title(cast(header), cBool(!isNarrow))
        if isNarrow {
            gtk_menu_button_set_icon_name(cast(examplesButton), Self.examplesIcon)
        } else {
            gtk_menu_button_set_label(cast(examplesButton), "Examples")
        }
    }

    private func gone() {
        isGone = true
        stopObserving()
        for timer in [checkTimer, draftTimer, recolor].compactMap({ $0 }) {
            g_source_remove(timer)
        }
        checkTimer = nil
        draftTimer = nil
        recolor = nil
    }

    /// Deleting the rule closes its editor.
    private func rulesChanged() {
        guard !isGone, let rules = app.model.rules else { return }
        let isThere = rules.set.rules.contains { $0.id == draft.id }
        if ruleWasThere, !isThere, !isSaving {
            close()
        }
        ruleWasThere = isThere
    }

    // MARK: - Your changes

    private func change(_ body: (inout RuleDraft) -> Void) {
        body(&draft)
        saveProblem = nil
        gtk_entry_set_placeholder_text(cast(nameEntry), draft.defaultName)
        showCheck()
        scheduleDraftCheck()
    }

    /// The code as the buffer has it.
    var code: String {
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_bounds(buffer, &start, &end)
        return takeString(gtk_text_buffer_get_text(buffer, &start, &end, 1)) ?? ""
    }

    private func codeChanged() {
        draft.code = code
        saveProblem = nil
        isChecking = true
        // A check asked before this change says nothing of the code now.
        checkTurn += 1
        if trials != nil {
            trials = nil
            showResults()
        }
        showCheck()
        scheduleCheck(after: 350)
        // Colored before the next frame, once a key's changes are all in.
        if recolor == nil {
            recolor = idle(priority: G_PRIORITY_HIGH_IDLE + 10) { [weak self] in
                self?.recolor = nil
                self?.colorNow()
                return false
            }
        }
    }

    /// Puts an example's code in the editor, as one step undo takes back, and its title as the
    /// name when Name is blank, as on the Mac.
    func useExample(_ id: String) {
        guard let example = ScriptExamples.all.first(where: { $0.id == id }) else { return }
        let used = ScriptWords.use(example, name: draft.name)
        gtk_text_buffer_begin_user_action(buffer)
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_bounds(buffer, &start, &end)
        gtk_text_buffer_delete(buffer, &start, &end)
        gtk_text_buffer_get_start_iter(buffer, &start)
        gtk_text_buffer_insert(buffer, &start, used.code, -1)
        gtk_text_buffer_end_user_action(buffer)
        gtk_text_buffer_get_start_iter(buffer, &start)
        gtk_text_buffer_place_cursor(buffer, &start)
        if used.name != draft.name {
            gtk_editable_set_text(cast(nameEntry), used.name)
        }
        gtk_widget_grab_focus(view)
    }

    // MARK: - Colors

    /// Colors the code from the core's tokens, the whole of it, as the Mac does with each key.
    /// Tags never enter the buffer's undo.
    func colorNow() {
        guard !isGone else { return }
        let text = code
        let runs = CodeText.runs(of: app.model.session?.highlightScript(text) ?? [], in: text)
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_bounds(buffer, &start, &end)
        for tag in tags.values {
            gtk_text_buffer_remove_tag(buffer, tag, &start, &end)
        }
        if let punctuation = tags[nil] {
            gtk_text_buffer_apply_tag(buffer, punctuation, &start, &end)
        }
        for run in runs {
            gtk_text_buffer_get_iter_at_offset(buffer, &start, Int32(run.start))
            gtk_text_buffer_get_iter_at_offset(buffer, &end, Int32(run.end))
            if let tag = tags[run.color] {
                gtk_text_buffer_apply_tag(buffer, tag, &start, &end)
            }
        }
    }

    /// The color the character at `offset` shows in, as the self-check reads it: one of code's,
    /// or "punctuation", or "plain".
    func color(at offset: Int) -> String {
        var place = GtkTextIter()
        gtk_text_buffer_get_iter_at_offset(buffer, &place, Int32(offset))
        for color in CodeText.Color.allCases.reversed() {
            if let tag = tags[color], gtk_text_iter_has_tag(&place, tag) != 0 {
                return "\(color)"
            }
        }
        if let tag = tags[nil], gtk_text_iter_has_tag(&place, tag) != 0 {
            return "punctuation"
        }
        return "plain"
    }

    private func restyle() {
        let look = BodyStyles.Look.now
        for (color, tag) in tags {
            set(raw(tag), "foreground", .string(BodyStyles.css(color, look)))
        }
        let manager = gtk_source_style_scheme_manager_get_default()
        if let scheme = gtk_source_style_scheme_manager_get_scheme(manager, look.isDark ? "Adwaita-dark" : "Adwaita") {
            gtk_source_buffer_set_style_scheme(cast(buffer), scheme)
        }
    }

    // MARK: - Checking

    private func scheduleCheck(after milliseconds: UInt32) {
        if let checkTimer {
            g_source_remove(checkTimer)
        }
        isChecking = true
        checkTimer = timeout(milliseconds) { [weak self] in
            self?.checkTimer = nil
            self?.checkNow()
            return false
        }
    }

    /// Checks the script's syntax now; an answer that comes after a later check's question is
    /// dropped.
    private func checkNow() {
        guard let session = app.model.session else { return }
        checkTurn += 1
        let turn = checkTurn
        let code = draft.code
        Task { [weak self] in
            let problem = await session.scriptProblem(code)
            guard let self, !isGone, turn == checkTurn else { return }
            syntaxProblem = problem
            isChecking = checkTimer != nil
            showCheck()
        }
    }

    private func scheduleDraftCheck() {
        if let draftTimer {
            g_source_remove(draftTimer)
        }
        draftTimer = timeout(150) { [weak self] in
            self?.draftTimer = nil
            self?.checkDraftNow()
            return false
        }
    }

    /// The live session's rows changed, as when requests come or the session is cleared: the draft
    /// is checked again, at most every 300 ms while traffic flows, so the match count and the
    /// requests to try it on follow, as the Mac's do.
    private func trafficChanged() {
        guard !isGone, draftTimer == nil else { return }
        draftTimer = timeout(300) { [weak self] in
            self?.draftTimer = nil
            self?.checkDraftNow()
            return false
        }
    }

    /// Checks the draft now: how many requests it matches, and which to try it on.
    private func checkDraftNow() {
        guard let session = app.model.session else { return }
        draftTurn += 1
        let turn = draftTurn
        let draft = draft
        Task { [weak self] in
            let check = await session.checkRuleDraft(draft)
            guard let self, !isGone, turn == draftTurn else { return }
            offer(check.matching ?? [])
        }
    }

    /// The problem the line under the code shows: the syntax's, the draft's, or a save's.
    var problem: String? {
        saveProblem ?? syntaxProblem?.message ?? draft.problem
    }

    /// The line under the code, Save, Try It and the mark in the margin, as the checks are now.
    private func showCheck() {
        guard !isGone else { return }
        let problem = problem
        let words = problem ?? (isChecking ? ScriptWords.checking : ScriptWords.noProblems)
        gtk_label_set_text(cast(checkLabel), words)
        gtk_widget_set_visible(checkIcon, cBool(problem != nil || !isChecking))
        gtk_image_set_from_icon_name(
            cast(checkIcon), problem != nil ? "dialog-warning-symbolic" : "object-select-symbolic")
        for (widget, style) in [(checkIcon, "warning"), (checkIcon, "success")] {
            gtk_widget_remove_css_class(widget, style)
        }
        if problem != nil {
            gtk_widget_add_css_class(checkIcon, "warning")
        } else if !isChecking {
            gtk_widget_add_css_class(checkIcon, "success")
        }
        if problem == nil, isChecking {
            gtk_widget_add_css_class(checkLabel, "dim-label")
        } else if problem == nil {
            gtk_widget_add_css_class(checkLabel, "dim-label")
        } else {
            gtk_widget_remove_css_class(checkLabel, "dim-label")
        }
        let line = saveProblem == nil ? syntaxProblem?.line : nil
        gtk_widget_set_visible(showLineButton, cBool(line != nil))
        markProblem(at: line)
        let canSave = draft.problem == nil && syntaxProblem == nil && !isSaving
        gtk_widget_set_sensitive(saveButton, cBool(canSave))
        gtk_widget_set_tooltip_text(saveButton, problem)
        setAccessibleDescription(saveButton, problem ?? "")
        showTryButton()
    }

    /// The mark in the margin by the problem's line, or none.
    private func markProblem(at line: Int?) {
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_bounds(buffer, &start, &end)
        gtk_source_buffer_remove_source_marks(cast(buffer), &start, &end, Self.problemMark)
        guard let line, line >= 1 else { return }
        var place = GtkTextIter()
        gtk_text_buffer_get_iter_at_line(buffer, &place, Int32(line - 1))
        gtk_source_buffer_create_source_mark(cast(buffer), nil, Self.problemMark, &place)
    }

    /// The line the margin marks, counted from 1, or nil.
    var markedLine: Int? {
        var start = GtkTextIter()
        gtk_text_buffer_get_start_iter(buffer, &start)
        var place = start
        if gtk_source_buffer_forward_iter_to_source_mark(cast(buffer), &place, Self.problemMark) != 0 {
            return Int(gtk_text_iter_get_line(&place)) + 1
        }
        let marks = gtk_source_buffer_get_source_marks_at_iter(cast(buffer), &start, Self.problemMark)
        defer { g_slist_free(marks) }
        return marks != nil ? 1 : nil
    }

    /// Show the Line: the caret at the start of the line the problem names, in view, and the
    /// keyboard's focus in the code.
    func showProblemLine() {
        guard let line = syntaxProblem?.line, line >= 1 else { return }
        var place = GtkTextIter()
        gtk_text_buffer_get_iter_at_line(buffer, &place, Int32(line - 1))
        gtk_text_buffer_place_cursor(buffer, &place)
        gtk_text_view_scroll_to_mark(cast(view), gtk_text_buffer_get_insert(buffer), 0.1, 0, 0, 0)
        gtk_widget_grab_focus(view)
    }

    /// The caret's line, counted from 1.
    var caretLine: Int {
        var caret = GtkTextIter()
        gtk_text_buffer_get_iter_at_mark(buffer, &caret, gtk_text_buffer_get_insert(buffer))
        return Int(gtk_text_iter_get_line(&caret)) + 1
    }

    // MARK: - Try It On

    /// Offers `requests` to try the script on, keeping the one chosen while it's there, and shows
    /// the match count.
    private func offer(_ requests: [ExchangeSummary]) {
        matching = requests
        let words = requests.isEmpty ? [ScriptWords.noMatchingRequests] : requests.map(RuleDraft.describe)
        let wanted = trialRequest ?? draft.exchange
        isShowing = true
        if words != offered {
            let list: OpaquePointer = cast(gtk_drop_down_get_model(cast(tryChoice)))
            let count = g_list_model_get_n_items(cast(list))
            withCStrings(words) { gtk_string_list_splice(list, 0, count, $0) }
            offered = words
        }
        let index = requests.firstIndex { $0.id == wanted } ?? 0
        gtk_drop_down_set_selected(cast(tryChoice), UInt32(index))
        isShowing = false
        trialRequest = requests.indices.contains(index) ? requests[index].id : nil
        gtk_widget_set_sensitive(tryChoice, cBool(!requests.isEmpty))
        showTryButton()
        gtk_label_set_text(cast(countLabel), ScriptWords.matchCount(requests.count))
        for widget in [countLabel, countDot] {
            if requests.isEmpty {
                gtk_widget_remove_css_class(widget, "matches")
            } else {
                gtk_widget_add_css_class(widget, "matches")
            }
        }
    }

    private func showTryButton() {
        guard !isGone else { return }
        gtk_button_set_label(cast(tryButton), isTrying ? ScriptWords.trying : ScriptWords.tryIt)
        gtk_widget_set_sensitive(tryButton, cBool(trialRequest != nil && !isTrying && syntaxProblem == nil))
    }

    /// Try It: runs the script on the chosen request, as it would run on traffic, and shows what it
    /// would do. Nothing is sent. Screen readers hear the results.
    func tryIt() {
        guard let id = trialRequest, !isTrying, let session = app.model.session else { return }
        // Try It goes off while it runs, which takes the keyboard's focus from it: it comes back
        // after, as long as nothing else took it meanwhile.
        let hadFocus = gtk_widget_has_focus(tryButton) != 0
        isTrying = true
        showTryButton()
        let code = draft.code
        Task { [weak self] in
            let trials = await session.tryScript(code, on: id)
            guard let self, !isGone else { return }
            isTrying = false
            if code == draft.code {
                self.trials = trials
                showResults()
                announce(resultsBox, ScriptWords.spoken(trials), priority: GTK_ACCESSIBLE_ANNOUNCEMENT_PRIORITY_MEDIUM)
            }
            showTryButton()
            if hadFocus, gtk_root_get_focus(cast(window)) == nil {
                gtk_widget_grab_focus(gtk_widget_get_sensitive(tryButton) != 0 ? tryButton : view)
            }
        }
    }

    /// What Try It found, or what it does before it's tried.
    private func showResults() {
        guard !isGone else { return }
        while let child = gtk_widget_get_first_child(resultsBox) {
            gtk_box_remove(cast(resultsBox), child)
        }
        let label = { (text: String, styles: [String]) -> Widget in
            let label = gtk_label_new(text)!
            gtk_label_set_xalign(cast(label), 0)
            gtk_label_set_wrap(cast(label), 1)
            gtk_label_set_wrap_mode(cast(label), PANGO_WRAP_WORD_CHAR)
            gtk_label_set_selectable(cast(label), 1)
            for style in styles {
                gtk_widget_add_css_class(label, style)
            }
            return label
        }
        guard let trials else {
            gtk_widget_remove_css_class(resultsBox, "card")
            gtk_box_append(cast(resultsBox), label(ScriptWords.beforeTrying, ["dim-label"]))
            return
        }
        gtk_widget_add_css_class(resultsBox, "card")
        if trials.isEmpty {
            gtk_box_append(cast(resultsBox), label(ScriptWords.requestGone, ["dim-label"]))
        }
        for trial in trials {
            let line = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
            let part = label(ScriptWords.partName(trial.part), ["script-name"])
            gtk_label_set_wrap(cast(part), 0)
            gtk_label_set_selectable(cast(part), 0)
            gtk_widget_set_valign(part, GTK_ALIGN_START)
            let detail = label(ScriptWords.shownDetail(trial.detail), trial.failed ? ["warning"] : [])
            gtk_widget_set_hexpand(detail, 1)
            gtk_box_append(cast(line), part)
            gtk_box_append(cast(line), detail)
            let one = gtk_box_new(GTK_ORIENTATION_VERTICAL, 4)!
            gtk_box_append(cast(one), line)
            if !trial.logs.isEmpty {
                // Six lines at most, as wrapped, as on the Mac.
                let logs = label(ScriptWords.shownLogs(trial.logs), ["monospace", "dim-label"])
                gtk_label_set_lines(cast(logs), Int32(ScriptWords.logLines))
                gtk_label_set_ellipsize(cast(logs), PANGO_ELLIPSIZE_END)
                gtk_box_append(cast(one), logs)
            }
            gtk_box_append(cast(resultsBox), one)
        }
    }

    // MARK: - Find

    /// Ctrl+F: the find bar, its words selected, to find again or type others.
    func openFind() {
        gtk_search_bar_set_search_mode(cast(searchBar), 1)
        gtk_widget_grab_focus(searchEntry)
        gtk_editable_select_region(cast(searchEntry), 0, -1)
    }

    /// Escape or the bar's close button: the bar goes, and the keyboard's focus goes back to the
    /// code.
    func closeFind() {
        gtk_search_bar_set_search_mode(cast(searchBar), 0)
        gtk_widget_grab_focus(view)
    }

    private func findShownOrHidden() {
        guard !isGone else { return }
        let isShown = gtk_search_bar_get_search_mode(cast(searchBar)) != 0
        gtk_source_search_context_set_highlight(cast(searchContext), cBool(isShown))
        // The focus goes back to the code from the bar, its entry's text or its close button, as
        // the bar hides.
        let focus = gtk_root_get_focus(cast(window))
        if !isShown, focus.map({ $0 == searchBar || gtk_widget_is_ancestor($0, searchBar) != 0 }) ?? true {
            gtk_widget_grab_focus(view)
        }
    }

    private func searchChanged() {
        guard !isGone else { return }
        let text = string(gtk_editable_get_text(cast(searchEntry))) ?? ""
        gtk_source_search_settings_set_search_text(cast(searchSettings), text.isEmpty ? nil : text)
        guard !text.isEmpty else {
            saysFound = false
            showFound()
            return
        }
        saysFound = true
        // From where the selection starts, so the match under it stays chosen as you type.
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_selection_bounds(buffer, &start, &end)
        select(from: start, forward: true)
    }

    /// Ctrl+G or Shift+Ctrl+G: the next match, or the one before, round to the start.
    func find(forward: Bool) {
        let text = string(gtk_editable_get_text(cast(searchEntry))) ?? ""
        guard !text.isEmpty else {
            openFind()
            return
        }
        if gtk_search_bar_get_search_mode(cast(searchBar)) == 0 {
            gtk_search_bar_set_search_mode(cast(searchBar), 1)
        }
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_selection_bounds(buffer, &start, &end)
        saysFound = true
        select(from: forward ? end : start, forward: forward)
    }

    private func select(from place: GtkTextIter, forward: Bool) {
        var place = place
        var matchStart = GtkTextIter()
        var matchEnd = GtkTextIter()
        var wrapped: gboolean = 0
        let found =
            forward
            ? gtk_source_search_context_forward(cast(searchContext), &place, &matchStart, &matchEnd, &wrapped)
            : gtk_source_search_context_backward(cast(searchContext), &place, &matchStart, &matchEnd, &wrapped)
        if found != 0 {
            gtk_text_buffer_select_range(buffer, &matchStart, &matchEnd)
            gtk_text_view_scroll_to_mark(cast(view), gtk_text_buffer_get_insert(buffer), 0.1, 0, 0, 0)
        }
        showFound()
    }

    private func showFound() {
        guard !isGone else { return }
        let text = string(gtk_editable_get_text(cast(searchEntry))) ?? ""
        let count = text.isEmpty ? -1 : Int(gtk_source_search_context_get_occurrences_count(cast(searchContext)))
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_selection_bounds(buffer, &start, &end)
        let position =
            count > 0 ? Int(gtk_source_search_context_get_occurrence_position(cast(searchContext), &start, &end)) : 0
        let words = ScriptWords.found(position: position, count: count)
        gtk_label_set_text(cast(foundLabel), words)
        // Once GtkSourceView has counted, as it may not have yet as you find.
        if saysFound, !words.isEmpty {
            saysFound = false
            announce(searchEntry, words)
        }
    }

    /// The text selected in the code, as find leaves it.
    var selectedText: String {
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_selection_bounds(buffer, &start, &end)
        return takeString(gtk_text_buffer_get_text(buffer, &start, &end, 1)) ?? ""
    }

    // MARK: - Saving

    /// Whether there's something to fix before Save can save, which is off while there is.
    private var blocksSaving: Bool { draft.problem != nil || syntaxProblem != nil }

    /// Says the problem that shows, as screen readers hear nothing of Save being off, nor of the
    /// words beside it changing.
    private func sayProblem() {
        guard let problem else { return }
        announce(window, problem, priority: GTK_ACCESSIBLE_ANNOUNCEMENT_PRIORITY_HIGH)
    }

    /// Save: checks the script once more, then the rule goes to the live session, which turns a
    /// new script's kind on, and the window closes, its row chosen in the Rules window. A problem
    /// keeps it open, saying what to fix.
    ///
    /// The Rules window stays usable meanwhile, so a saved script keeps its switch as the Rules
    /// window has it now, and one deleted there stays deleted: its editor closes. Closing the
    /// window while it saves doesn't stop the save, and the app's rules follow it.
    func save() {
        guard !isSaving, let session = app.model.session else { return }
        guard !blocksSaving else {
            sayProblem()
            return
        }
        isSaving = true
        showCheck()
        let draft = draft
        let app = app
        Task { [weak self] in
            if let problem = await session.scriptProblem(draft.code) {
                guard let self, !isGone else { return }
                isSaving = false
                syntaxProblem = problem
                showCheck()
                sayProblem()
                return
            }
            var saving = draft
            if !draft.isNew {
                guard let rule = await session.rules().set.rules.first(where: { $0.id == draft.id }) else {
                    self?.close()
                    return
                }
                saving.isOn = rule.isOn
            }
            do throws(Problem) {
                let state = try await session.saveRuleDraft(saving)
                app.model.rules = state
                guard let self, !isGone else { return }
                if let rules = app.rulesWindow, let page = rules.pages[.script] {
                    rules.choose(.script, showingPage: true)
                    page.focus(draft.id)
                }
                close()
            } catch {
                guard let self, !isGone else { return }
                isSaving = false
                saveProblem = error.message
                showCheck()
                sayProblem()
            }
        }
    }
}

extension ScriptWords {
    /// What screen readers hear once Try It is done: each part's result, or that the request has
    /// gone.
    static func spoken(_ trials: [ScriptTrial]) -> String {
        guard !trials.isEmpty else { return requestGone }
        return trials.map { "\(partName($0.part)): \($0.detail)" }.joined(separator: " ")
    }
}

/// The script editor's styles on top of libadwaita's: the results' box, and a name in code's
/// font, as on the Mac.
@MainActor
enum ScriptStyles {
    private static var isInstalled = false

    static func install() {
        guard !isInstalled, let display = gdk_display_get_default() else { return }
        isInstalled = true
        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(
            provider,
            """
            .script-results.card { padding: 10px; }
            .script-name { font-family: monospace; font-weight: 500; }
            """)
        gtk_style_context_add_provider_for_display(
            display, cast(provider), UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    }
}
