import CGtk
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

/// A kind's page in the Rules window, but Slow Network's: the kind's switch, with what it does,
/// then its rules, in order, under the Mac's note on how they match and act. Each rule is a row
/// with its switch, Use This Rule, its name, what it matches, such as "GET ·
/// api.weatherly.dev/v2/forecast*", and what it does, such as "Response" or "403", dimmed while
/// it's off. Enter or a click edits it; its menu, with the right button, Shift+F10 or the Menu
/// key, has Edit…, Duplicate, Move Up, Move Down and Delete; Delete deletes it, with Undo in a
/// toast; dragging a row moves it among the others.
///
/// The rows are slots, the first rule in the first, and so on: as the rules change, each row shows
/// the rule now in its place, and rows are added or taken away only at the end, so a row is never
/// put somewhere else, which GTK 4.14 warns of once screen readers have read it, and a switch keeps
/// the keyboard's focus as its rule changes. A row with the focus hands it to the row its rule
/// moves to, as Move Up does, or to the row of the rule a drag or Undo gives it to, before it shows
/// another rule.
@MainActor
final class RuleListPage {
    let kind: RuleKind
    let widget: Widget
    let switchRow: Widget
    let list: Widget
    /// The list, and its row's menu, which the list can't hold.
    let holder: Widget
    let emptyRow: Widget
    private weak var window: RulesWindow?
    /// The rows, in the rules' order, and the rule each shows.
    private(set) var slots: [Slot] = []
    /// The menu on a row, and the rule it's open on.
    let menu: OpaquePointer
    let popover: Widget
    /// The menu's actions, `rule.<name>`, on the menu's parent, where GTK looks for them from the
    /// menu's items.
    let actions: OpaquePointer
    private var menuTarget: UUID?
    /// The place of the row the menu opened on, for when its rule has gone meanwhile.
    private var menuPlace = 0
    /// The rule whose row a change of the page's own, such as a drag, gives the focus, while the
    /// change is made: a row with the focus hands it straight there as the rules show.
    private var pendingFocus: UUID?
    /// Whether the switches are being set to the rules, rather than by you.
    private var isShowing = false
    /// The rules of the kind, as the page last showed them.
    private(set) var shown: [Rule] = []

    /// A row, and the rule it shows now.
    final class Slot {
        let row: Widget
        let toggle: Widget
        let tag: Widget
        /// What dragging the row carries: its rule's ID.
        let source: OpaquePointer
        var rule: Rule

        init(row: Widget, toggle: Widget, tag: Widget, rule: Rule) {
            self.row = row
            self.toggle = toggle
            self.tag = tag
            self.rule = rule
            source = gtk_drag_source_new()
        }
    }

    init(kind: RuleKind, window: RulesWindow) {
        self.kind = kind
        self.window = window
        widget = adw_preferences_page_new()
        adw_preferences_page_set_title(cast(widget), kind.title)

        let top = adw_preferences_group_new()!
        switchRow = adw_switch_row_new()
        adw_preferences_row_set_title(cast(switchRow), kind.title)
        adw_action_row_set_subtitle(cast(switchRow), kind.explanation)
        adw_preferences_group_add(cast(top), switchRow)
        adw_preferences_page_add(cast(widget), cast(top))

        let group = adw_preferences_group_new()!
        adw_preferences_group_set_title(cast(group), "Rules")
        adw_preferences_group_set_description(cast(group), RuleWords.footer(kind))
        list = gtk_list_box_new()
        gtk_list_box_set_selection_mode(cast(list), GTK_SELECTION_NONE)
        gtk_widget_add_css_class(list, "boxed-list")
        setAccessibleLabel(list, "\(kind.title) Rules")
        emptyRow = adw_action_row_new()
        adw_preferences_row_set_use_markup(cast(emptyRow), 0)
        adw_preferences_row_set_title(cast(emptyRow), RuleWords.noRules)
        adw_preferences_row_set_title_selectable(cast(emptyRow), 0)
        gtk_widget_add_css_class(emptyRow, "dim-label")
        gtk_list_box_row_set_activatable(cast(emptyRow), 0)
        gtk_list_box_append(cast(list), emptyRow)
        // The menu's parent: the list's own dispose would try to remove it as a row, again and
        // again, as GtkListBox does with each child it has.
        holder = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        gtk_box_append(cast(holder), list)
        adw_preferences_group_add(cast(group), holder)
        adw_preferences_page_add(cast(widget), cast(group))

        // The row's menu, for the row it opens on.
        menu = g_menu_new()
        let editing = g_menu_new()!
        g_menu_append(editing, "Edit…", "rule.edit")
        g_menu_append(editing, "Duplicate", "rule.duplicate")
        let moving = g_menu_new()!
        g_menu_append(moving, "Move Up", "rule.move-up")
        g_menu_append(moving, "Move Down", "rule.move-down")
        let deleting = g_menu_new()!
        g_menu_append(deleting, "Delete", "rule.delete")
        for section in [editing, moving, deleting] {
            g_menu_append_section(menu, nil, cast(section))
            g_object_unref(raw(section))
        }
        popover = gtk_popover_menu_new_from_model(cast(menu))
        gtk_popover_set_has_arrow(cast(popover), 0)
        gtk_widget_set_halign(popover, GTK_ALIGN_START)
        // Edit… brings a script's editor forward.
        ActivationToken.followKeys(in: popover)
        // GtkBox lets go of every child as it goes, the menu with them.
        gtk_widget_set_parent(popover, holder)
        actions = cast(g_simple_action_group_new())
        let entries: [(String, @MainActor (RuleListPage, UUID) -> Void)] = [
            ("edit", { $0.window?.editRule($1) }), ("duplicate", { $0.duplicate($1) }),
            ("move-up", { $0.move($1, by: -1) }), ("move-down", { $0.move($1, by: 1) }),
            ("delete", { $0.delete($1) }),
        ]
        for (name, body) in entries {
            let action = g_simple_action_new(name, nil)!
            connect(action, "activate") { [weak self] in
                guard let self, let target = menuTarget else { return }
                body(self, target)
            }
            g_action_map_add_action(cast(actions), cast(action))
            g_object_unref(raw(action))
        }
        gtk_widget_insert_action_group(holder, "rule", cast(actions))
        // As the menu goes, GTK gives the focus to the first of its parents that takes it, the
        // page's scroll pane, as the list's box takes none, so the row the menu was on takes it
        // back. GTK says the menu closed before it runs the item chosen, so an item that moves the
        // focus does so after, and Edit's dialog gives it back to the row.
        connect(popover, "closed") { [weak self] in self?.menuClosed() }

        connect(switchRow, "notify::active") { [weak self] in
            guard let self, !isShowing else { return }
            let isOn = adw_switch_row_get_active(cast(switchRow)) != 0
            let kind = kind
            Task { await self.window?.changeRules { await $0.setRuleKindOn(kind, isOn: isOn) } }
        }
        connect(list, "row-activated") { [weak self] (arguments: Arguments) in
            guard let self, let row = arguments.pointer(1), let slot = slot(of: cast(row)) else { return }
            self.window?.editRule(slot.rule.id)
        }
        listenForTheMenu()
    }

    isolated deinit {
        g_object_unref(raw(menu))
        g_object_unref(raw(actions))
    }

    // MARK: - Showing the rules

    /// Shows `rules`: the kind's switch, and its rules, each in its slot.
    func show(_ rules: RulesState) {
        isShowing = true
        defer { isShowing = false }
        adw_switch_row_set_active(cast(switchRow), cBool(rules.set.kindsOn.contains(kind)))
        let mine = rules.set.rules.filter { $0.kind == kind }
        guard mine != shown || slots.count != mine.count else { return }
        shown = mine
        // The row with the focus, and its rule, read before rows go, so the focus goes with its
        // rule from a row that's taken away too, rather than out of the list. Screen readers say a
        // new name of the element with the focus, so that row shows its new rule last, once the
        // focus has gone with its rule, or to the rule a change of the page's own gives it to.
        let focusedWidget = gtk_widget_get_root(list).flatMap { gtk_root_get_focus($0) }
        let focusedRule = slots.first { $0.row == focusedWidget }?.rule.id
        while slots.count > mine.count, let last = slots.popLast() {
            gtk_list_box_remove(cast(list), last.row)
        }
        let focused = slots.first { $0.row == focusedWidget }
        for (index, rule) in mine.enumerated() {
            if index < slots.count {
                slots[index].rule = rule
                if slots[index] !== focused {
                    fill(slots[index])
                }
            } else {
                let slot = makeSlot(rule)
                slots.append(slot)
                gtk_list_box_append(cast(list), slot.row)
                fill(slot)
            }
        }
        if let focusedRule {
            let followed = pendingFocus ?? focusedRule
            if let moved = slots.first(where: { $0.rule.id == followed }), moved !== focused {
                gtk_widget_grab_focus(moved.row)
            }
            if let focused {
                fill(focused)
            }
        }
        gtk_widget_set_visible(emptyRow, cBool(mine.isEmpty))
    }

    /// Shows a slot's rule: its name, what it matches and does, and its switch.
    private func fill(_ slot: Slot) {
        let rule = slot.rule
        adw_preferences_row_set_title(cast(slot.row), rule.name)
        setAccessibleLabel(slot.row, rule.name)
        adw_action_row_set_subtitle(cast(slot.row), rule.match.description)
        gtk_label_set_text(cast(slot.tag), rule.tag)
        setAccessibleLabel(slot.tag, RuleWords.spokenTag(rule.tag, isOn: rule.isOn))
        if gtk_switch_get_active(cast(slot.toggle)) != cBool(rule.isOn) {
            gtk_switch_set_active(cast(slot.toggle), cBool(rule.isOn))
        }
        if rule.isOn {
            gtk_widget_remove_css_class(slot.row, "off")
        } else {
            gtk_widget_add_css_class(slot.row, "off")
        }
        // libadwaita describes the row by its subtitle alone, which hides a description of
        // Reqly's own: screen readers hear what it matches, then what it does, as the row shows
        // them, with “Off” while it's off, and its switch says whether it's on.
        if let subtitle = Self.subtitleLabel(of: slot.row) {
            setAccessibleRelation(slot.row, GTK_ACCESSIBLE_RELATION_DESCRIBED_BY, [subtitle, slot.tag])
        }
        setAccessibleDescription(slot.toggle, rule.name)
        if let provider = Value.string(rule.id.uuidString).with({ gdk_content_provider_new_for_value($0) }) {
            gtk_drag_source_set_content(slot.source, provider)
            g_object_unref(raw(provider))
        }
    }

    private func makeSlot(_ rule: Rule) -> Slot {
        let row = adw_action_row_new()!
        adw_preferences_row_set_use_markup(cast(row), 0)
        gtk_list_box_row_set_activatable(cast(row), 1)
        adw_action_row_set_subtitle_lines(cast(row), 1)
        gtk_widget_add_css_class(row, "rule-row")
        // libadwaita has the row labelled by its title, but GTK tells screen readers of no new
        // name when the title shows another rule, so Orca said the rule the row showed before,
        // then the new one. The row's own name is told, as `fill` sets it.
        gtk_accessible_reset_relation(cast(row), GTK_ACCESSIBLE_RELATION_LABELLED_BY)
        let toggle = gtk_switch_new()!
        gtk_widget_set_valign(toggle, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(toggle, "Use This Rule")
        setAccessibleLabel(toggle, "Use This Rule")
        adw_action_row_add_prefix(cast(row), toggle)
        let tag = gtk_label_new(nil)!
        gtk_widget_add_css_class(tag, "rule-tag")
        gtk_widget_set_valign(tag, GTK_ALIGN_CENTER)
        gtk_label_set_ellipsize(cast(tag), PANGO_ELLIPSIZE_END)
        gtk_label_set_max_width_chars(cast(tag), 16)
        adw_action_row_add_suffix(cast(row), tag)
        let slot = Slot(row: row, toggle: toggle, tag: tag, rule: rule)
        connect(toggle, "notify::active") { [weak self, weak slot] in
            guard let self, let slot, !isShowing else { return }
            let isOn = gtk_switch_get_active(cast(toggle)) != 0
            let id = slot.rule.id
            Task { await self.window?.changeRules { await $0.setRuleOn(id, isOn: isOn) } }
        }
        // Delete deletes it.
        let keys = gtk_event_controller_key_new()!
        connect(keys, "key-pressed") { [weak self, weak slot] (arguments: Arguments) in
            let key = arguments.uint(1)
            let shortcut = GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue | GDK_ALT_MASK.rawValue
            guard let self, let slot, key == UInt32(GDK_KEY_Delete), arguments.flags(3) & shortcut == 0 else {
                return
            }
            delete(slot.rule.id)
            arguments.returns(true)
        }
        gtk_widget_add_controller(row, keys)
        addDragging(slot)
        return slot
    }

    /// The label libadwaita shows a row's subtitle in.
    private static func subtitleLabel(of row: Widget) -> Widget? {
        var pending = [row]
        while let widget = pending.popLast() {
            if typeName(raw(widget)) == "GtkLabel", gtk_widget_has_css_class(widget, "subtitle") != 0 {
                return widget
            }
            var child = gtk_widget_get_first_child(widget)
            while let next = child {
                pending.append(next)
                child = gtk_widget_get_next_sibling(next)
            }
        }
        return nil
    }

    private func slot(of row: Widget) -> Slot? {
        slots.first { $0.row == row }
    }

    /// Gives the row of the rule `id` the keyboard's focus, once it shows, unless its window has
    /// gone meanwhile, then tells `then` its place among the page's rules and how many there are.
    func focus(_ id: UUID, then: ((_ place: Int, _ count: Int) -> Void)? = nil) {
        idle { [weak self] in
            guard let self, let window, !window.isClosed, let slot = slots.first(where: { $0.rule.id == id }),
                let place = shown.firstIndex(where: { $0.id == id })
            else { return false }
            gtk_widget_grab_focus(slot.row)
            then?(place, shown.count)
            return false
        }
    }

    // MARK: - The row's menu

    private func listenForTheMenu() {
        let press = gtk_gesture_click_new()!
        gtk_gesture_single_set_button(cast(press), UInt32(GDK_BUTTON_SECONDARY))
        connect(press, "released") { [weak self] (arguments: Arguments) in
            let x = arguments.double(2)
            let y = arguments.double(3)
            guard let self, let row = gtk_list_box_get_row_at_y(cast(list), Int32(y)),
                let slot = slot(of: cast(row))
            else { return }
            openMenu(on: slot, at: GdkRectangle(x: Int32(x), y: Int32(y), width: 1, height: 1))
        }
        gtk_widget_add_controller(list, cast(press))
        let keys = gtk_event_controller_key_new()!
        connect(keys, "key-pressed") { [weak self] (arguments: Arguments) in
            let key = arguments.uint(1)
            let shortcut = GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue | GDK_ALT_MASK.rawValue
            let modifiers = arguments.flags(3) & shortcut
            let isMenuKey = key == UInt32(GDK_KEY_Menu) && modifiers == 0
            let isShiftF10 = key == UInt32(GDK_KEY_F10) && modifiers == GDK_SHIFT_MASK.rawValue
            guard let self, isMenuKey || isShiftF10 else { return }
            arguments.returns(openMenuOnFocus())
        }
        gtk_widget_add_controller(list, keys)
    }

    /// Opens the menu of the row with the keyboard's focus, and says whether there was one.
    @discardableResult
    func openMenuOnFocus() -> Bool {
        guard let root = gtk_widget_get_root(list), let focus = gtk_root_get_focus(root),
            let slot = slots.first(where: { focus == $0.row || gtk_widget_is_ancestor(focus, $0.row) != 0 })
        else { return false }
        var bounds = graphene_rect_t()
        guard gtk_widget_compute_bounds(slot.row, holder, &bounds) != 0 else { return false }
        openMenu(
            on: slot,
            at: GdkRectangle(
                x: Int32(bounds.origin.x) + 12, y: Int32(bounds.origin.y), width: 1,
                height: Int32(bounds.size.height)))
        return true
    }

    private func openMenu(on slot: Slot, at rect: GdkRectangle) {
        menuTarget = slot.rule.id
        let index = slots.firstIndex { $0 === slot } ?? 0
        menuPlace = index
        let enabled = [("move-up", index > 0), ("move-down", index < slots.count - 1)]
        for (name, isOn) in enabled {
            g_simple_action_set_enabled(g_action_map_lookup_action(cast(actions), name), cBool(isOn))
        }
        var rect = rect
        gtk_popover_set_pointing_to(cast(popover), &rect)
        gtk_popover_popup(cast(popover))
    }

    var isMenuOpen: Bool { gtk_widget_get_visible(popover) != 0 }

    /// The menu's gone: if the focus was in it, or nowhere, the row it was on takes it back, or
    /// once its rule has gone, the row now in its place, the last, or the kind's switch.
    private func menuClosed() {
        guard let window, !window.isClosed, gtk_widget_get_mapped(list) != 0, let root = gtk_widget_get_root(list)
        else { return }
        if let focus = gtk_root_get_focus(root), focus != popover, gtk_widget_is_ancestor(focus, popover) == 0 {
            return
        }
        let inItsPlace = slots.indices.contains(menuPlace) ? slots[menuPlace] : slots.last
        let slot = slots.first { $0.rule.id == menuTarget } ?? inItsPlace
        gtk_widget_grab_focus(slot?.row ?? switchRow)
    }

    // MARK: - Changes

    /// Makes `change` to the rules. Meanwhile a row with the keyboard's focus hands it straight to
    /// the row of the rule `id` as they show, rather than first to its own rule's row and then to
    /// `id`'s, as screen readers would say both.
    private func changeRules(
        focusing id: UUID, _ change: @escaping @Sendable (SessionHost) async -> RulesState
    ) async {
        pendingFocus = id
        await window?.changeRules(change)
        if pendingFocus == id {
            pendingFocus = nil
        }
    }

    /// Duplicate: a copy of the rule, "<name> copy", last among its kind's.
    func duplicate(_ id: UUID) {
        Task { [weak self] in
            guard let self else { return }
            let before = Set(shown.map(\.id))
            await window?.changeRules { await $0.duplicateRule(id) }
            if let copy = shown.last(where: { !before.contains($0.id) }) {
                focus(copy.id)
            }
        }
    }

    /// Move Up or Move Down: the rule a place up or down among its kind's, its row's focus with it.
    func move(_ id: UUID, by step: Int) {
        guard let index = shown.firstIndex(where: { $0.id == id }) else { return }
        let place = index + step
        guard shown.indices.contains(place) else { return }
        Task { [weak self] in
            guard let self else { return }
            await changeRules(focusing: id) { await $0.moveRule(id, to: place) }
            // Said once the focus is on the rule's row, which says what it said before, so
            // screen readers hear where it went after the row.
            focus(id) { [weak self] place, count in
                guard let self else { return }
                announce(list, RuleWords.moved(place: place + 1, of: count))
            }
        }
    }

    /// Delete: the rule goes, and a toast offers Undo, which puts it back where it was among the
    /// rules as they are then, so changes made meanwhile stay.
    func delete(_ id: UUID) {
        guard let set = window?.rules?.set, let rule = set.rules.first(where: { $0.id == id }),
            let place = RuleUndo.place(of: id, in: set), let index = shown.firstIndex(where: { $0.id == id })
        else { return }
        Task { [weak self] in
            guard let self else { return }
            await window?.changeRules { await $0.removeRules([id]) }
            // The row now in its place, or the one before, or the kind's switch.
            let next = shown.indices.contains(index) ? shown[index] : shown.last
            if let next {
                focus(next.id)
            } else {
                idle { [weak self] in
                    guard let self, let window, !window.isClosed else { return false }
                    gtk_widget_grab_focus(switchRow)
                    return false
                }
            }
            window?.toast(RuleWords.deleted, button: "Undo") { [weak self] in self?.undo(rule, at: place) }
        }
    }

    /// Undo: `rule` back at `place`, among the rules as they are now.
    func undo(_ rule: Rule, at place: RuleUndo.Place) {
        Task { [weak self] in
            guard let self else { return }
            await changeRules(focusing: rule.id) { session in
                let now = await session.rules().set
                await session.setRules(RuleUndo.putBack(rule, at: place, into: now))
                return await session.rules()
            }
            focus(rule.id)
        }
    }

    // MARK: - Dragging

    /// Dragging a row moves its rule: dropped on the top half of another row, before it, and on
    /// the bottom half, after it.
    private func addDragging(_ slot: Slot) {
        let source = slot.source
        gtk_drag_source_set_actions(source, GDK_ACTION_MOVE)
        connect(source, "drag-begin") { [weak slot] in
            guard let slot else { return }
            let icon = gtk_widget_paintable_new(slot.row)!
            gtk_drag_source_set_icon(source, cast(icon), 12, 12)
            g_object_unref(raw(icon))
        }
        gtk_widget_add_controller(slot.row, cast(source))
        let target = gtk_drop_target_new(g_type_from_name("gchararray"), GDK_ACTION_MOVE)!
        connect(target, "drop") { [weak self, weak slot] (arguments: Arguments) in
            guard let self, let slot, let value = arguments.pointer(1),
                let text = string(g_value_get_string(value.assumingMemoryBound(to: GValue.self))),
                let id = UUID(uuidString: text)
            else {
                arguments.returns(false)
                return
            }
            let isLowerHalf = arguments.double(3) > Double(gtk_widget_get_height(slot.row)) / 2
            arguments.returns(drop(id, on: slot.rule.id, after: isLowerHalf))
        }
        gtk_widget_add_controller(slot.row, cast(target))
    }

    /// Moves the rule `id`, dragged, to just before or after the rule `target`. Says whether it
    /// was one of the kind's.
    @discardableResult
    func drop(_ id: UUID, on target: UUID, after: Bool) -> Bool {
        guard id != target, shown.contains(where: { $0.id == id }) else { return false }
        let others = shown.filter { $0.id != id }
        guard let index = others.firstIndex(where: { $0.id == target }) else { return false }
        let place = index + (after ? 1 : 0)
        Task { [weak self] in
            guard let self else { return }
            await changeRules(focusing: id) { await $0.moveRule(id, to: place) }
            focus(id)
        }
        return true
    }
}
