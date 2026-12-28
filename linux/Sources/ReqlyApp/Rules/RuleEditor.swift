import CGtk
import CGtkShim
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

/// A rule's editor, for every kind but Scripts, which have a window of their own, and Slow Network,
/// which has no rules (gnome-design §4.3): an AdwDialog over the Rules window, "New Map Local Rule"
/// or "Edit Map Local Rule", with Cancel and Save, 560 wide, a sheet from the bottom in a window
/// 450 px wide or narrower.
///
/// The requests it matches come first: Name, Host and Path, and Method, with "Any" and the common
/// ones. libadwaita's entry rows have no placeholders, so the group's note says what an empty Host
/// or Path matches, and the name the rule gets when Name is empty, which follows the match. Then
/// what the kind does: what a breakpoint pauses; Map Local's file, with Choose…, and Save the
/// Response as a File… for a rule made from a request with a response, its status and content
/// type; Map Remote's address; Rewrite's changes, each in a row that opens; Block's answer and
/// status. Last, "Matches 3 requests captured so far", 150 ms after each change, a later check's
/// answer taking the place of an older one, and the problem, as words and as Save's description,
/// since Save is off while there's one, and an insensitive button can't have the focus. Enter in a
/// field, or Ctrl+Return, saves; Escape cancels.
@MainActor
final class RuleEditor {
    let dialog: Widget
    private(set) var draft: RuleDraft
    private let session: SessionHost
    private weak var window: RulesWindow?
    let saveButton: Widget
    let cancelButton: Widget
    let page: Widget
    let matchGroup: Widget
    let nameRow: Widget
    let hostRow: Widget
    let pathRow: Widget
    let methodRow: Widget
    private var methodChoices: [String]
    let countLabel: Widget
    private let countDot: Widget
    let problemLabel: Widget
    /// The kind's own rows, for the self-check and for showing the draft.
    private(set) var kindRows: [String: Widget] = [:]
    /// Rewrite's changes, each a row that opens, by the change's ID.
    private var changeRows: [(id: UUID, expander: Widget, rows: ChangeRows)] = []
    private var changesGroup: Widget?
    /// The check that waits for typing to stop, and the latest check's turn: an older answer is
    /// dropped.
    private var checkTimer: UInt32?
    private var checkTurn = 0
    /// The latest check's answer.
    private(set) var check: RuleCheck?
    /// Whether a save is on its way.
    private var isSaving = false
    /// The problem a save gave, until the draft changes.
    private var saveProblem: String?
    /// Whether rows are being set from the draft, rather than by you.
    private var isShowing = false
    private var isClosed = false
    /// Runs once the editor has closed, with the rule saved, or `nil` when it was cancelled.
    var onClose: ((Rule?) -> Void)?
    private var saved: Rule?

    /// A Rewrite change's rows.
    struct ChangeRows {
        var change: Widget
        var part: Widget
        var name: Widget
        var value: Widget
        var status: Widget
        var remove: Widget
    }

    init(draft: RuleDraft, session: SessionHost, window: RulesWindow) {
        self.draft = draft
        self.session = session
        self.window = window
        methodChoices = RuleWords.methodChoices(for: draft.method)

        dialog = cast(adw_dialog_new())
        g_object_ref_sink(raw(dialog))
        adw_dialog_set_title(cast(dialog), RuleWords.editorTitle(draft.kind, isNew: draft.isNew))
        adw_dialog_set_content_width(cast(dialog), 560)
        adw_dialog_set_content_height(cast(dialog), 620)
        let header = adw_header_bar_new()!
        adw_header_bar_set_show_start_title_buttons(cast(header), 0)
        adw_header_bar_set_show_end_title_buttons(cast(header), 0)
        cancelButton = gtk_button_new_with_label("Cancel")
        saveButton = gtk_button_new_with_label("Save")
        gtk_widget_add_css_class(saveButton, "suggested-action")
        adw_header_bar_pack_start(cast(header), cancelButton)
        adw_header_bar_pack_end(cast(header), saveButton)
        page = adw_preferences_page_new()
        let toolbar = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(toolbar), header)
        adw_toolbar_view_set_content(cast(toolbar), page)
        let toasts = adw_toast_overlay_new()!
        adw_toast_overlay_set_child(cast(toasts), toolbar)
        adw_dialog_set_child(cast(dialog), toasts)
        adw_dialog_set_default_widget(cast(dialog), saveButton)

        // The requests it matches.
        matchGroup = adw_preferences_group_new()
        nameRow = Self.entryRow("Name")
        hostRow = Self.entryRow("Host", isCode: true)
        pathRow = Self.entryRow("Path", isCode: true)
        methodRow = Self.comboRow("Method", methodChoices)
        for row in [nameRow, hostRow, pathRow, methodRow] {
            adw_preferences_group_add(cast(matchGroup), row)
        }
        adw_preferences_page_add(cast(page), cast(matchGroup))

        // How many it matches, and what to fix.
        let countGroup = adw_preferences_group_new()!
        let countLine = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        countDot = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)
        gtk_widget_add_css_class(countDot, "rule-dot")
        gtk_widget_set_valign(countDot, GTK_ALIGN_CENTER)
        setAccessibleHidden(countDot, true)
        countLabel = gtk_label_new(nil)
        gtk_label_set_xalign(cast(countLabel), 0)
        gtk_label_set_wrap(cast(countLabel), 1)
        gtk_widget_add_css_class(countLabel, "rule-count")
        gtk_box_append(cast(countLine), countDot)
        gtk_box_append(cast(countLine), countLabel)
        problemLabel = gtk_label_new(nil)
        gtk_label_set_xalign(cast(problemLabel), 0)
        gtk_label_set_wrap(cast(problemLabel), 1)
        gtk_widget_add_css_class(problemLabel, "error")
        gtk_widget_set_visible(problemLabel, 0)
        let lines = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6)!
        gtk_box_append(cast(lines), countLine)
        gtk_box_append(cast(lines), problemLabel)
        adw_preferences_group_add(cast(countGroup), lines)

        RulesStyles.install()
        addKindRows()
        adw_preferences_page_add(cast(page), cast(countGroup))
        showDraft()
        showWhatsKnown()
        connectRows()
        adw_dialog_set_focus(cast(dialog), nameRow)
    }

    isolated deinit {
        if let checkTimer {
            g_source_remove(checkTimer)
        }
        g_object_unref(raw(dialog))
    }

    /// Says `words` in a toast at the editor's bottom.
    func toast(_ words: String) {
        guard !isClosed else { return }
        DetailsBlocks.toast(words, from: page)
    }

    /// Shows the editor over the Rules window, and checks the draft at once.
    func present() {
        guard let window else { return }
        adw_dialog_present(cast(dialog), window.window)
        checkNow()
    }

    // MARK: - Rows

    private static func entryRow(_ title: String, isCode: Bool = false) -> Widget {
        let row = adw_entry_row_new()!
        adw_preferences_row_set_title(cast(row), title)
        adw_entry_row_set_activates_default(cast(row), 1)
        if isCode {
            gtk_widget_add_css_class(row, "monospace")
        }
        return row
    }

    private static func comboRow(_ title: String, _ choices: [String]) -> Widget {
        let row = adw_combo_row_new()!
        adw_preferences_row_set_title(cast(row), title)
        setChoices(row, choices)
        sayChoice(of: row)
        return row
    }

    private static func setChoices(_ row: Widget, _ choices: [String]) {
        let list = withCStrings(choices) { gtk_string_list_new($0) }!
        adw_combo_row_set_model(cast(row), cast(list))
        g_object_unref(raw(list))
    }

    /// The numbers a status row takes. A rule takes 200 to 599, which its problem asks for, but an older
    /// Reqly took any from 100, so a rule it saved may have a 1xx. From 100, the row shows that status as
    /// the rule has it, rather than 200, which it would show while the rule kept the 1xx.
    nonisolated static let statuses = 100.0...599.0

    private static func statusRow(_ title: String = "Status") -> Widget {
        let row = spinRow(statuses.lowerBound, statuses.upperBound, step: 1)
        adw_preferences_row_set_title(cast(row), title)
        adw_spin_row_set_numeric(cast(row), 1)
        nameNumberField(of: row)
        // Enter saves, as in the other fields, once GTK has read the number typed: from the text
        // the number's typed in, as GTK 4.14 doesn't pass a spin button's own setting on to it.
        if let field = numberField(of: row), let text = descendant(of: field, { typeName(raw($0)) == "GtkText" }) {
            set(raw(text), "activates-default", .bool(true))
        }
        return row
    }

    /// A spin row from `lower` to `upper`, by `step`, as `adw_spin_row_new_with_range` makes one,
    /// but a list item to screen readers, as on libadwaita 1.5: libadwaita 1.7 and 1.9 make it a
    /// presentation, which GTK 4.18 and 4.22 leave out of what screen readers have, and its number
    /// field with it.
    static func spinRow(_ lower: Double, _ upper: Double, step: Double) -> Widget {
        var role = GValue()
        g_value_init(&role, gtk_accessible_role_get_type())
        g_value_set_enum(&role, Int32(GTK_ACCESSIBLE_ROLE_LIST_ITEM.rawValue))
        defer { g_value_unset(&role) }
        let row: Widget = withCStrings(["accessible-role"]) { names in
            cast(g_object_new_with_properties(adw_spin_row_get_type(), 1, UnsafeMutablePointer(mutating: names), &role))
        }
        let adjustment = gtk_adjustment_new(lower, lower, upper, step, step * 10, 0)
        let digits = step >= 1 ? 0 : UInt32(min(abs(Int(floor(log10(step)))), 20))
        adw_spin_row_configure(cast(row), adjustment, step, digits)
        adw_spin_row_set_numeric(cast(row), 1)
        return row
    }

    /// The spin button where a spin row's number is typed.
    static func numberField(of row: Widget) -> Widget? {
        descendant(of: row) { typeName(raw($0)) == "GtkSpinButton" }
    }

    /// Names a spin row's number field by the row's title, and describes it by its subtitle, such
    /// as its unit, when it has one: libadwaita 1.5 labels it by the row, which screen readers
    /// hear as the number alone.
    static func nameNumberField(of row: Widget) {
        guard let field = numberField(of: row) else { return }
        let label = { (style: String) in
            descendant(of: row) { typeName(raw($0)) == "GtkLabel" && gtk_widget_has_css_class($0, style) != 0 }
        }
        if let title = label("title") {
            setAccessibleRelation(field, GTK_ACCESSIBLE_RELATION_LABELLED_BY, [title])
        }
        if let subtitle = label("subtitle"), gtk_widget_get_visible(subtitle) != 0 {
            setAccessibleRelation(field, GTK_ACCESSIBLE_RELATION_DESCRIBED_BY, [subtitle])
        }
    }

    /// The first widget under `root`, depth first, that `matches` takes.
    private static func descendant(of root: Widget, _ matches: (Widget) -> Bool) -> Widget? {
        var pending = [root]
        while let widget = pending.popLast() {
            if widget != root, matches(widget) {
                return widget
            }
            var child = gtk_widget_get_last_child(widget)
            while let previous = child {
                pending.append(previous)
                child = gtk_widget_get_prev_sibling(previous)
            }
        }
        return nil
    }

    /// The kind's own rows, in a group of their own.
    private func addKindRows() {
        let group = adw_preferences_group_new()!
        switch draft.kind {
        case .breakpoint:
            let pause = Self.comboRow("Pause", BreakpointPhase.allCases.map(\.title))
            kindRows["pause"] = pause
            adw_preferences_group_add(cast(group), pause)
        case .mapLocal:
            adw_preferences_group_set_description(cast(group), "\(RuleWords.fileNote) \(RuleWords.contentTypeNote)")
            let file = Self.entryRow("File", isCode: true)
            let choose = gtk_button_new_with_label("Choose…")!
            gtk_widget_add_css_class(choose, "flat")
            gtk_widget_set_valign(choose, GTK_ALIGN_CENTER)
            adw_entry_row_add_suffix(cast(file), choose)
            let status = Self.statusRow()
            let type = Self.entryRow("Content type")
            for row in [file, status, type] {
                adw_preferences_group_add(cast(group), row)
            }
            // libadwaita 1.6's button rows aren't on 1.5: a button under the rows.
            let saveResponse = gtk_button_new_with_label("Save the Response as a File…")!
            // What the Mac's save panel says, as GTK's file dialog has no words of Reqly's.
            gtk_widget_set_tooltip_text(saveResponse, RuleWords.saveResponseNote)
            gtk_widget_set_halign(saveResponse, GTK_ALIGN_START)
            gtk_widget_set_margin_top(saveResponse, 12)
            gtk_widget_set_visible(saveResponse, 0)
            adw_preferences_group_add(cast(group), saveResponse)
            kindRows["file"] = file
            kindRows["choose"] = choose
            kindRows["status"] = status
            kindRows["type"] = type
            kindRows["save-response"] = saveResponse
            showSaveResponse(saveResponse)
        case .mapRemote:
            adw_preferences_group_set_description(cast(group), RuleWords.sendToNote)
            let destination = Self.entryRow("Send to", isCode: true)
            adw_entry_row_set_input_purpose(cast(destination), GTK_INPUT_PURPOSE_URL)
            adw_preferences_group_add(cast(group), destination)
            kindRows["destination"] = destination
        case .rewrite:
            adw_preferences_group_set_title(cast(group), "Changes")
            let add = gtk_button_new()!
            let content = adw_button_content_new()!
            adw_button_content_set_icon_name(cast(content), "list-add-symbolic")
            adw_button_content_set_label(cast(content), "Add Change")
            gtk_button_set_child(cast(add), content)
            gtk_widget_add_css_class(add, "flat")
            adw_preferences_group_set_header_suffix(cast(group), add)
            kindRows["add-change"] = add
            changesGroup = group
            for change in draft.changes {
                addChangeRow(change, expanded: draft.isNew)
            }
            connect(add, "clicked") { [weak self] in self?.addChange() }
        case .block:
            adw_preferences_group_set_description(cast(group), RuleWords.blockNote)
            let ways = ChoiceRows.add([RuleWords.withAStatus, RuleWords.byClosing], to: group)
            for ((row, check), key) in zip(ways, ["with-status", "closing"]) {
                kindRows[key] = check
                kindRows[key + "-row"] = row
            }
            let status = Self.statusRow()
            adw_preferences_group_add(cast(group), status)
            kindRows["block-status"] = status
            // The list's Down keys that Status's field leaves, such as Ctrl+Down and Shift+Page
            // Down, do nothing in the list's last row, rather than move the focus down from the
            // chosen way above, where Tab left the list's cursor, to the next way, which gives it
            // back to the chosen one, so a Down key took the focus up. Its Up keys, such as
            // Ctrl+Up, go straight to the chosen way: once a click on Status's title puts the
            // list's cursor there, the list would move the focus to the way above Status, which
            // gives it on to the chosen one.
            let keys = gtk_event_controller_key_new()!
            let firstWay = ways[0].row
            connect(keys, "key-pressed") { (arguments: Arguments) in
                let downs = [GDK_KEY_Down, GDK_KEY_KP_Down, GDK_KEY_Page_Down, GDK_KEY_KP_Page_Down]
                let ups = [GDK_KEY_Up, GDK_KEY_KP_Up, GDK_KEY_Page_Up, GDK_KEY_KP_Page_Up]
                let others =
                    GDK_ALT_MASK.rawValue | GDK_SUPER_MASK.rawValue | GDK_HYPER_MASK.rawValue | GDK_META_MASK.rawValue
                let key = arguments.uint(1)
                guard arguments.flags(3) & others == 0 else { return }
                if downs.contains(where: { UInt32($0) == key }) {
                    arguments.returns(true)
                } else if ups.contains(where: { UInt32($0) == key }),
                    let chosen = reqly_choice_row_get_chosen(firstWay)
                {
                    gtk_widget_grab_focus(chosen)
                    arguments.returns(true)
                }
            }
            gtk_widget_add_controller(status, keys)
        case .script, .slowNetwork:
            break
        }
        adw_preferences_page_add(cast(page), cast(group))
    }

    /// Save the Response as a File… shows for a rule made from a request in the live session with a
    /// response to save.
    private func showSaveResponse(_ button: Widget) {
        guard let id = draft.exchange else { return }
        let session = session
        Task { [weak self] in
            guard let summary = await session.rows([id]).first, summary.kind == .http, summary.status != nil,
                let self, !isClosed
            else { return }
            gtk_widget_set_visible(button, 1)
        }
    }

    // MARK: - Showing the draft

    private func showDraft() {
        isShowing = true
        defer { isShowing = false }
        setText(nameRow, draft.name)
        setText(hostRow, draft.host)
        setText(pathRow, draft.path)
        adw_combo_row_set_selected(cast(methodRow), UInt32(methodChoices.firstIndex(of: draft.method) ?? 0))
        switch draft.kind {
        case .breakpoint:
            let index = BreakpointPhase.allCases.firstIndex(of: draft.phase) ?? 2
            adw_combo_row_set_selected(cast(kindRows["pause"]), UInt32(index))
        case .mapLocal:
            setText(kindRows["file"]!, draft.file)
            adw_spin_row_set_value(cast(kindRows["status"]), Double(draft.status))
            setText(kindRows["type"]!, draft.contentType)
        case .mapRemote:
            setText(kindRows["destination"]!, draft.destination)
        case .rewrite:
            for change in draft.changes {
                showChange(change)
            }
        case .block:
            gtk_check_button_set_active(cast(kindRows[draft.closesConnection ? "closing" : "with-status"]), 1)
            adw_spin_row_set_value(cast(kindRows["block-status"]), Double(draft.blockStatus))
            gtk_widget_set_sensitive(kindRows["block-status"], cBool(!draft.closesConnection))
        case .script, .slowNetwork:
            break
        }
    }

    // MARK: - Your changes

    private func connectRows() {
        let fields: [(Widget, WritableKeyPath<RuleDraft, String>)] = [
            (nameRow, \.name), (hostRow, \.host), (pathRow, \.path),
        ]
        for (row, path) in fields {
            connect(row, "changed") { [weak self] in
                guard let self, !isShowing else { return }
                let text = text(of: row)
                change { $0[keyPath: path] = text }
            }
        }
        connect(methodRow, "notify::selected") { [weak self] in
            guard let self, !isShowing else { return }
            let index = Int(adw_combo_row_get_selected(cast(methodRow)))
            guard methodChoices.indices.contains(index) else { return }
            let method = methodChoices[index] == "Any" ? "" : methodChoices[index]
            change { $0.method = method }
        }
        switch draft.kind {
        case .breakpoint:
            let pause = kindRows["pause"]!
            connect(pause, "notify::selected") { [weak self] in
                guard let self, !isShowing else { return }
                let index = Int(adw_combo_row_get_selected(cast(pause)))
                guard BreakpointPhase.allCases.indices.contains(index) else { return }
                change { $0.phase = BreakpointPhase.allCases[index] }
            }
        case .mapLocal:
            let file = kindRows["file"]!
            let status = kindRows["status"]!
            let type = kindRows["type"]!
            connect(file, "changed") { [weak self] in
                guard let self, !isShowing else { return }
                let text = text(of: file)
                change { $0.file = text }
            }
            connect(status, "notify::value") { [weak self] in
                guard let self, !isShowing else { return }
                let value = Int(adw_spin_row_get_value(cast(status)))
                change { $0.status = value }
            }
            connect(type, "changed") { [weak self] in
                guard let self, !isShowing else { return }
                let text = text(of: type)
                change { $0.contentType = text }
            }
            connect(kindRows["choose"]!, "clicked") { [weak self] in self?.chooseFile() }
            connect(kindRows["save-response"]!, "clicked") { [weak self] in self?.saveResponse() }
        case .mapRemote:
            let destination = kindRows["destination"]!
            connect(destination, "changed") { [weak self] in
                guard let self, !isShowing else { return }
                let text = text(of: destination)
                change { $0.destination = text }
            }
        case .block:
            let closing = kindRows["closing"]!
            let status = kindRows["block-status"]!
            connect(closing, "notify::active") { [weak self] in
                guard let self, !isShowing else { return }
                let isOn = gtk_check_button_get_active(cast(closing)) != 0
                gtk_widget_set_sensitive(status, cBool(!isOn))
                change { $0.closesConnection = isOn }
            }
            connect(status, "notify::value") { [weak self] in
                guard let self, !isShowing else { return }
                let value = Int(adw_spin_row_get_value(cast(status)))
                change { $0.blockStatus = value }
            }
        case .rewrite, .script, .slowNetwork:
            break
        }
        connect(cancelButton, "clicked") { [weak self] in
            guard let self else { return }
            adw_dialog_close(cast(dialog))
        }
        connect(saveButton, "clicked") { [weak self] in self?.save() }
        connect(dialog, "closed") { [weak self] in self?.closed() }
        // Ctrl+Return saves, before a field takes the Return. Enter in a field, which saves too,
        // says what to fix while there's something, as Save is off then.
        let keys = gtk_event_controller_key_new()!
        gtk_event_controller_set_propagation_phase(cast(keys), GTK_PHASE_CAPTURE)
        connect(keys, "key-pressed") { [weak self] (arguments: Arguments) in
            let key = arguments.uint(1)
            let modifiers =
                arguments.flags(3) & (GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue | GDK_ALT_MASK.rawValue)
            let isReturn = key == UInt32(GDK_KEY_Return) || key == UInt32(GDK_KEY_KP_Enter)
            guard let self, isReturn else { return }
            if modifiers == 0 {
                if let problem = draft.problem, isInAField(dialog) {
                    announce(dialog, problem, priority: GTK_ACCESSIBLE_ANNOUNCEMENT_PRIORITY_HIGH)
                }
                return
            }
            guard modifiers == GDK_CONTROL_MASK.rawValue else { return }
            save()
            arguments.returns(true)
        }
        gtk_widget_add_controller(dialog, keys)
    }

    /// Changes the draft, as you did in a row, and checks it once you stop typing.
    private func change(_ body: (inout RuleDraft) -> Void) {
        body(&draft)
        saveProblem = nil
        showWhatsKnown()
        scheduleCheck()
    }

    /// What the draft says without the session: the name it gets, and what to fix.
    private func showWhatsKnown() {
        adw_preferences_group_set_description(cast(matchGroup), RuleWords.matchNote(defaultName: draft.defaultName))
        showProblem(saveProblem ?? draft.problem)
    }

    // MARK: - Rewrite's changes

    private func addChangeRow(_ change: RewriteDraft, expanded: Bool) {
        guard let changesGroup else { return }
        let expander = adw_expander_row_new()!
        adw_preferences_row_set_use_markup(cast(expander), 0)
        adw_expander_row_set_expanded(cast(expander), cBool(expanded))
        let remove = gtk_button_new_from_icon_name("list-remove-symbolic")!
        gtk_widget_add_css_class(remove, "flat")
        gtk_widget_set_valign(remove, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(remove, "Remove Change")
        setAccessibleLabel(remove, "Remove Change")
        adw_expander_row_add_suffix(cast(expander), remove)
        let rows = ChangeRows(
            change: Self.comboRow("Change", RewriteDraft.Change.allCases.map(\.title)),
            part: Self.comboRow("Part", [MessagePart.request.title, MessagePart.response.title]),
            name: Self.entryRow("Header", isCode: true), value: Self.entryRow("Value", isCode: true),
            status: Self.statusRow(), remove: remove)
        for row in [rows.change, rows.part, rows.name, rows.value, rows.status] {
            adw_expander_row_add_row(cast(expander), row)
        }
        adw_preferences_group_add(cast(changesGroup), expander)
        let id = change.id
        changeRows.append((id, expander, rows))
        showChange(change)
        connect(remove, "clicked") { [weak self] in self?.removeChange(id) }
        connect(rows.change, "notify::selected") { [weak self] in
            guard let self, !isShowing else { return }
            let index = Int(adw_combo_row_get_selected(cast(rows.change)))
            guard RewriteDraft.Change.allCases.indices.contains(index) else { return }
            changeChange(id) { $0.change = RewriteDraft.Change.allCases[index] }
        }
        connect(rows.part, "notify::selected") { [weak self] in
            guard let self, !isShowing else { return }
            let part: MessagePart = adw_combo_row_get_selected(cast(rows.part)) == 1 ? .response : .request
            changeChange(id) { $0.part = part }
        }
        connect(rows.name, "changed") { [weak self] in
            guard let self, !isShowing else { return }
            let text = text(of: rows.name)
            changeChange(id) { $0.name = text }
        }
        connect(rows.value, "changed") { [weak self] in
            guard let self, !isShowing else { return }
            let text = text(of: rows.value)
            changeChange(id) { $0.value = text }
        }
        connect(rows.status, "notify::value") { [weak self] in
            guard let self, !isShowing else { return }
            let value = Int(adw_spin_row_get_value(cast(rows.status)))
            changeChange(id) { $0.status = value }
        }
    }

    /// Shows a change in its row: its title and summary, and the rows its kind of change has.
    private func showChange(_ change: RewriteDraft) {
        guard let (_, expander, rows) = changeRows.first(where: { $0.id == change.id }) else { return }
        let wasShowing = isShowing
        isShowing = true
        defer { isShowing = wasShowing }
        adw_preferences_row_set_title(cast(expander), change.change.title)
        adw_expander_row_set_subtitle(cast(expander), RuleWords.changeSummary(change))
        let index = RewriteDraft.Change.allCases.firstIndex(of: change.change) ?? 0
        if adw_combo_row_get_selected(cast(rows.change)) != UInt32(index) {
            adw_combo_row_set_selected(cast(rows.change), UInt32(index))
        }
        adw_combo_row_set_selected(cast(rows.part), change.part == .response ? 1 : 0)
        gtk_widget_set_visible(rows.part, cBool(change.change.hasPart))
        if let title = change.change.nameTitle {
            adw_preferences_row_set_title(cast(rows.name), title)
        }
        gtk_widget_set_visible(rows.name, cBool(change.change.nameTitle != nil))
        if let title = change.change.valueTitle {
            adw_preferences_row_set_title(cast(rows.value), title)
        }
        gtk_widget_set_visible(rows.value, cBool(change.change.valueTitle != nil))
        gtk_widget_set_visible(rows.status, cBool(change.change == .setStatus))
        setText(rows.name, change.name)
        setText(rows.value, change.value)
        if adw_spin_row_get_value(cast(rows.status)) != Double(change.status) {
            adw_spin_row_set_value(cast(rows.status), Double(change.status))
        }
        adw_expander_row_set_subtitle(cast(expander), RuleWords.changeSummary(change))
    }

    private func changeChange(_ id: UUID, _ body: (inout RewriteDraft) -> Void) {
        guard let index = draft.changes.firstIndex(where: { $0.id == id }) else { return }
        change { body(&$0.changes[index]) }
        showChange(draft.changes[index])
        showCompressionNote()
    }

    private func addChange() {
        let change = RewriteDraft()
        self.change { $0.changes.append(change) }
        addChangeRow(change, expanded: true)
        if let row = changeRows.last {
            gtk_widget_grab_focus(row.rows.change)
        }
        showCompressionNote()
    }

    private func removeChange(_ id: UUID) {
        guard let index = changeRows.firstIndex(where: { $0.id == id }), let changesGroup else { return }
        let removed = changeRows.remove(at: index)
        change { $0.changes.removeAll { $0.id == id } }
        adw_preferences_group_remove(cast(changesGroup), removed.expander)
        let next = changeRows.indices.contains(index) ? changeRows[index].expander : changeRows.last?.expander
        gtk_widget_grab_focus(next ?? kindRows["add-change"]!)
        showCompressionNote()
    }

    /// "Reqly asks servers not to compress the bodies it changes.", while a change replaces body
    /// text.
    private func showCompressionNote() {
        guard let changesGroup else { return }
        let replaces = draft.changes.contains { $0.change == .replaceBody }
        adw_preferences_group_set_description(cast(changesGroup), replaces ? RuleWords.compressionNote : nil)
    }

    // MARK: - Map Local's file

    /// Choose…: the file to answer with, kept with `~` for your home folder, as on the Mac.
    private func chooseFile() {
        Task { [weak self] in
            guard let self, let parent = window?.window,
                let url = await FileDialogs.open(title: "Choose the File to Answer With", over: parent)
            else { return }
            setText(kindRows["file"]!, Self.withTilde(url.path))
        }
    }

    /// Save the Response as a File…: the response the rule was made from, unpacked, saved where you
    /// choose, which becomes the file to answer with, with its status and type.
    private func saveResponse() {
        guard let id = draft.exchange else { return }
        let session = session
        Task { [weak self] in
            guard let self else { return }
            let file: ResponseFile
            do throws(Problem) {
                file = try await session.responseFile(id)
            } catch {
                showProblem(error.message)
                return
            }
            guard let parent = window?.window,
                let url = await FileDialogs.save(title: "Save the Response", over: parent, name: file.suggestedName)
            else { return }
            // Written away from GTK's thread, as a response may be large.
            let data = file.data
            let failure = await Task.detached { () -> String? in
                do {
                    try data.write(to: url, options: .atomic)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure {
                showProblem("Reqly couldn't save the response. \(failure)")
                return
            }
            setText(kindRows["file"]!, Self.withTilde(url.path))
            adw_spin_row_set_value(cast(kindRows["status"]), Double(file.status))
            setText(kindRows["type"]!, file.contentType ?? "")
        }
    }

    /// A path with your home folder as `~`, as the Mac keeps it, and the core reads it.
    nonisolated static func withTilde(_ path: String, home: String = NSHomeDirectory()) -> String {
        guard !home.isEmpty, home != "/" else { return path }
        if path == home {
            return "~"
        }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: - Checking and saving

    private func scheduleCheck() {
        if let checkTimer {
            g_source_remove(checkTimer)
        }
        checkTimer = timeout(150) { [weak self] in
            self?.checkTimer = nil
            self?.checkNow()
            return false
        }
    }

    /// Checks the draft now: what to fix, the name it gets, and how many requests it matches. An
    /// answer that comes after a later check's question is dropped.
    private func checkNow() {
        checkTurn += 1
        let turn = checkTurn
        let draft = draft
        let session = session
        Task { [weak self] in
            let check = await session.checkRuleDraft(draft)
            guard let self, turn == checkTurn, !isClosed else { return }
            show(check)
        }
    }

    private func show(_ check: RuleCheck) {
        self.check = check
        gtk_label_set_text(cast(countLabel), RuleWords.matchCount(check.matchCount))
        for widget in [countLabel, countDot] {
            if check.matchCount > 0 {
                gtk_widget_add_css_class(widget, "matches")
            } else {
                gtk_widget_remove_css_class(widget, "matches")
            }
        }
    }

    /// Shows what to fix, as words under the count and as Save's description, and Save off while
    /// there's something.
    private func showProblem(_ problem: String?) {
        gtk_label_set_text(cast(problemLabel), problem ?? "")
        gtk_widget_set_visible(problemLabel, cBool(problem != nil))
        gtk_widget_set_sensitive(saveButton, cBool(draft.problem == nil && !isSaving))
        gtk_widget_set_tooltip_text(saveButton, problem)
        setAccessibleDescription(saveButton, problem ?? "")
    }

    /// The problem to fix, as the editor shows it now.
    var problem: String? {
        gtk_widget_get_visible(problemLabel) != 0 ? string(gtk_label_get_text(cast(problemLabel))) : nil
    }

    /// Save: the rule goes to the live session, which turns a new rule's kind on, and the editor
    /// closes. A problem keeps it open, saying what to fix.
    func save() {
        takeTypedNumbers()
        guard !isSaving else { return }
        // Save is off, so Ctrl+Return says what to fix, as nothing else would.
        if let problem = draft.problem {
            announce(dialog, problem, priority: GTK_ACCESSIBLE_ANNOUNCEMENT_PRIORITY_HIGH)
            return
        }
        isSaving = true
        gtk_widget_set_sensitive(saveButton, 0)
        let draft = draft
        let session = session
        // The rules are the session's even if the editor went as it saved, so they show.
        let app = window?.app
        Task { [weak self] in
            do throws(Problem) {
                let state = try await session.saveRuleDraft(draft)
                app?.model.rules = state
                guard let self else { return }
                saved = draft.rule
                isSaving = false
                adw_dialog_close(cast(dialog))
            } catch {
                guard let self else { return }
                isSaving = false
                saveProblem = error.message
                showProblem(error.message)
                announce(dialog, error.message, priority: GTK_ACCESSIBLE_ANNOUNCEMENT_PRIORITY_HIGH)
            }
        }
    }

    /// Reads the numbers typed in the Status rows that GTK hasn't read yet, as it reads one only
    /// once you press Enter in it or leave it: Ctrl+Return saves what they show.
    private func takeTypedNumbers() {
        let rows = [kindRows["status"], kindRows["block-status"]].compactMap { $0 } + changeRows.map(\.rows.status)
        for row in rows {
            if let field = Self.numberField(of: row) {
                gtk_spin_button_update(cast(field))
            }
        }
    }

    private func closed() {
        guard !isClosed else { return }
        isClosed = true
        onClose?(saved)
    }

    // MARK: - Helpers

    private func setText(_ row: Widget, _ text: String) {
        if self.text(of: row) != text {
            gtk_editable_set_text(cast(row), text)
        }
    }

    private func text(of row: Widget) -> String {
        string(gtk_editable_get_text(cast(row))) ?? ""
    }

    /// For the self-check: the rows of a Rewrite change, by its place.
    func changeRowsAt(_ index: Int) -> (expander: Widget, rows: ChangeRows)? {
        changeRows.indices.contains(index) ? (changeRows[index].expander, changeRows[index].rows) : nil
    }
}
