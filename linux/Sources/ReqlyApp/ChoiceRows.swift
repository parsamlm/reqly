import CGtk
import CGtkShim
import GtkBinding

/// Rows that choose one of a few, such as Export as HAR's "Selected request" and "All requests in
/// this list", as screen readers have them: each row a radio button, which says whether it's
/// chosen, and the group one Tab stop, its chosen row, where Up and Down choose the row before or
/// after, as in GTK's own radio buttons, and Home and End the first and the last, and the focus
/// doesn't stay on a row that isn't chosen, from the list's keys or anything else. A check at its
/// start shows the choice, which the row's own click and keys make, as an action row's activatable
/// widget; screen readers skip the check, which GTK 4.14 calls a check box, and Tab skips it, as it
/// would be a second stop on the chosen row.
@MainActor
enum ChoiceRows {
    /// A row of each of `titles` in `group`, a preferences group, and its check, in one group,
    /// none of them chosen until one's check is turned on.
    static func add(_ titles: [String], to group: Widget) -> [(row: Widget, check: Widget)] {
        var rows: [(row: Widget, check: Widget)] = []
        for title in titles {
            // A row that passes Tab on to the chosen one: see choice.c.
            let row: Widget = reqly_choice_row_new(rows.first?.row)
            adw_preferences_row_set_use_markup(cast(row), 0)
            setTitle(title, of: row)
            // libadwaita describes the row by its subtitle, which these rows don't have, and which
            // GTK 4.14 gave as the row itself, so Orca 46 said its name twice.
            gtk_accessible_reset_relation(cast(row), GTK_ACCESSIBLE_RELATION_DESCRIBED_BY)
            let check = gtk_check_button_new()!
            // It can't take the focus, rather than only not being focusable: as Tab reaches it, a
            // check in a group grabs the focus either way, and says it took it, so Tab would stop
            // on the row.
            gtk_widget_set_can_focus(check, 0)
            // Clicks go through it to its row, which then takes the focus and chooses itself, as
            // a click on one of GTK's own radio buttons does. The check would choose its row and
            // leave the focus on the row that was chosen, which would then be a second Tab stop.
            gtk_widget_set_can_target(check, 0)
            setAccessibleHidden(check, true)
            if let first = rows.first {
                gtk_check_button_set_group(cast(check), cast(first.check))
            }
            adw_action_row_add_prefix(cast(row), check)
            adw_action_row_set_activatable_widget(cast(row), check)
            adw_preferences_group_add(cast(group), row)
            // Each check in the group says when it's turned on or off.
            connect(check, "toggled") { showChecked(row, check) }
            rows.append((row, check))
        }
        let made = rows
        for (index, (row, check)) in made.enumerated() {
            showChecked(row, check)
            // Up and Down choose, rather than only move the focus, which GtkListBox would take out
            // of the group at its ends, and so do Ctrl+Up and Ctrl+Down, as in GTK's own radio
            // buttons; Home and End choose the first and the last. The list's other keys that
            // move the focus, Page Up, Page Down and these with Shift, do nothing, so the focus
            // stays on the chosen row, the group's one Tab stop.
            let keys = gtk_event_controller_key_new()!
            connect(keys, "key-pressed") { (arguments: Arguments) in
                let others =
                    GDK_ALT_MASK.rawValue | GDK_SUPER_MASK.rawValue | GDK_HYPER_MASK.rawValue | GDK_META_MASK.rawValue
                let modifiers = arguments.flags(3)
                guard modifiers & others == 0, let way = move(of: arguments.uint(1)) else { return }
                if modifiers & GDK_SHIFT_MASK.rawValue == 0 {
                    choose(way, from: index, in: made)
                }
                arguments.returns(true)
            }
            gtk_widget_add_controller(row, keys)
            // A row that isn't chosen gives the focus to the chosen one as it takes it.
            // GtkListBox's keys in a row past the group in the same list, which that row doesn't
            // take, such as Ctrl+Down and Shift+Down in Block's Status, move the focus on from the
            // list's cursor, and Tab left the cursor on the chosen row, so the focus would go to
            // the row after it.
            let focus = gtk_event_controller_focus_new()!
            connect(focus, "enter") { giveFocusToChosen(from: row) }
            gtk_widget_add_controller(row, focus)
        }
        return made
    }

    /// Gives the focus from `row`, which just took it, to the chosen row of its group, if `row`
    /// still has it and isn't chosen, and the chosen one shows. It waits until nothing more urgent
    /// does, as a click on `row` gives it the focus before it chooses it. The other rows may be
    /// gone by then, as when Escape closes the Block editor at once, with animations off, so it
    /// reads only `row`, which it holds, and the rows of the list `row` is still in while it has
    /// the focus.
    private static func giveFocusToChosen(from row: Widget) {
        g_object_ref(raw(row))
        idle {
            defer { g_object_unref(raw(row)) }
            guard gtk_widget_has_focus(row) != 0 else { return false }
            if let chosen = reqly_choice_row_get_chosen(row), chosen != row, shows(chosen) {
                gtk_widget_grab_focus(chosen)
            }
            return false
        }
    }

    /// Whether `row` shows and is on, so it can be chosen.
    private static func shows(_ row: Widget) -> Bool {
        gtk_widget_get_visible(row) != 0 && gtk_widget_is_sensitive(row) != 0
    }

    /// Shows `title` in `row`, which screen readers call by it.
    static func setTitle(_ title: String, of row: Widget) {
        adw_preferences_row_set_title(cast(row), title)
        setAccessibleLabel(row, title)
    }

    /// Whether `row` is chosen, as screen readers have it, as its check shows.
    private static func showChecked(_ row: Widget, _ check: Widget) {
        let isChecked = gtk_check_button_get_active(cast(check)) != 0
        let state = isChecked ? GTK_ACCESSIBLE_TRISTATE_TRUE : GTK_ACCESSIBLE_TRISTATE_FALSE
        setAccessibleState(row, GTK_ACCESSIBLE_STATE_CHECKED, .int(Int32(state.rawValue)))
    }

    /// Where a key that moves the focus in a list goes among the rows.
    private enum Move {
        /// To the one before, -1, or after, 1.
        case step(Int)
        /// To the first, -1, or the last, 1.
        case end(Int)
        /// Nowhere.
        case stay
    }

    /// Where `key`, one GtkListBox moves the focus with, goes among the rows: Up to the one
    /// before, Down to the one after, Home to the first, End to the last, and Page Up and Page
    /// Down nowhere.
    private static func move(of key: UInt32) -> Move? {
        let isAny = { (keys: [Int32]) in keys.contains { UInt32($0) == key } }
        if isAny([GDK_KEY_Up, GDK_KEY_KP_Up]) {
            return .step(-1)
        }
        if isAny([GDK_KEY_Down, GDK_KEY_KP_Down]) {
            return .step(1)
        }
        if isAny([GDK_KEY_Home, GDK_KEY_KP_Home]) {
            return .end(-1)
        }
        if isAny([GDK_KEY_End, GDK_KEY_KP_End]) {
            return .end(1)
        }
        if isAny([GDK_KEY_Page_Up, GDK_KEY_KP_Page_Up, GDK_KEY_Page_Down, GDK_KEY_KP_Page_Down]) {
            return .stay
        }
        return nil
    }

    /// Chooses the row `move` goes to from the one at `index` among `rows`, past those that don't
    /// show or are off, and gives it the focus. Past the first or the last, nothing changes, and
    /// the focus stays, as in GTK's radio buttons.
    private static func choose(_ move: Move, from index: Int, in rows: [(row: Widget, check: Widget)]) {
        let order: [Int]
        switch move {
        case .step(let step): order = Array(stride(from: index + step, to: step < 0 ? -1 : rows.count, by: step))
        case .end(let end): order = end < 0 ? Array(rows.indices) : rows.indices.reversed()
        case .stay: return
        }
        guard let next = order.first(where: { shows(rows[$0].row) }) else { return }
        gtk_check_button_set_active(cast(rows[next].check), 1)
        gtk_widget_grab_focus(rows[next].row)
    }
}

/// Has screen readers say the choice `widget` shows, an AdwComboRow or a GtkDropDown of strings,
/// with its name, where they don't have it as its value (see ``choiceIsValue(isRow:)``): Orca 46
/// says only the name on GTK 4.14, as "Method combo box", and Orca 48 the row's title in the
/// value's place on 4.18, as "Method combo box Method", so it's its description, as "Any", which
/// follows the choice and the choices. On 4.22 Orca says "Method combo box Any".
@MainActor
func sayChoice(of widget: Widget) {
    let isRow = g_type_check_instance_is_a(cast(widget), adw_combo_row_get_type()) != 0
    guard !choiceIsValue(isRow: isRow) else { return }
    func show() {
        let item: UnsafeMutableRawPointer? =
            isRow ? adw_combo_row_get_selected_item(cast(widget)) : gtk_drop_down_get_selected_item(cast(widget))
        let isString = item.map { g_type_check_instance_is_a(cast($0), gtk_string_object_get_type()) != 0 } ?? false
        if isString, let words = string(gtk_string_object_get_string(cast(item))) {
            setAccessibleDescription(widget, words)
        } else {
            gtk_accessible_reset_property(cast(widget), GTK_ACCESSIBLE_PROPERTY_DESCRIPTION)
        }
    }
    if isRow {
        // An action row's template describes it by its subtitle, which GTK 4.14 says in place of
        // the description, and which these rows don't have.
        gtk_accessible_reset_relation(cast(widget), GTK_ACCESSIBLE_RELATION_DESCRIBED_BY)
    }
    connect(widget, "notify::selected-item") { show() }
    show()
}

/// Whether screen readers have the choice of a combo row, `isRow`, or else of a drop-down, as its
/// value, which GTK gives them from 4.20.2, and which a drop-down sets from then, and libadwaita's
/// combo row from 1.8.1. GTK 4.14 and 4.18 give no value, even one that's set.
func choiceIsValue(isRow: Bool) -> Bool {
    LibraryVersion.gtk >= LibraryVersion(major: 4, minor: 20, micro: 2)
        && (!isRow || LibraryVersion.adwaita >= LibraryVersion(major: 1, minor: 8, micro: 1))
}
