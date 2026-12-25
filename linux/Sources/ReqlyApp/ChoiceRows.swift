import CGtk
import CGtkShim
import GtkBinding

/// Rows that choose one of a few, such as Export as HAR's "Selected request" and "All requests in
/// this list", as screen readers have them: each row a radio button, which says whether it's
/// chosen, and the group one Tab stop, its chosen row, where Up and Down choose the row before or
/// after, as in GTK's own radio buttons. A check at its start shows the choice, which the row's own
/// click and keys make, as an action row's activatable widget; screen readers skip the check,
/// which GTK 4.14 calls a check box, and Tab skips it, as it would be a second stop on the chosen
/// row.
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
            // of the group at its ends.
            let keys = gtk_event_controller_key_new()!
            connect(keys, "key-pressed") { (arguments: Arguments) in
                let modifiers = GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue | GDK_ALT_MASK.rawValue
                guard arguments.flags(3) & modifiers == 0, let move = step(of: arguments.uint(1)) else { return }
                choose(from: index, by: move, in: made)
                arguments.returns(true)
            }
            gtk_widget_add_controller(row, keys)
        }
        return made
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

    /// Which way `key` goes among the rows: Up to the one before, Down to the one after.
    private static func step(of key: UInt32) -> Int? {
        if [GDK_KEY_Up, GDK_KEY_KP_Up].contains(where: { UInt32($0) == key }) {
            return -1
        }
        if [GDK_KEY_Down, GDK_KEY_KP_Down].contains(where: { UInt32($0) == key }) {
            return 1
        }
        return nil
    }

    /// Chooses the row `step` from the one at `index` among `rows`, past those that don't show or
    /// are off, and gives it the focus. Past the first or the last, nothing changes, and the focus
    /// stays, as in GTK's radio buttons.
    private static func choose(from index: Int, by step: Int, in rows: [(row: Widget, check: Widget)]) {
        var next = index + step
        while rows.indices.contains(next),
            gtk_widget_get_visible(rows[next].row) == 0 || gtk_widget_is_sensitive(rows[next].row) == 0
        {
            next += step
        }
        guard rows.indices.contains(next) else { return }
        gtk_check_button_set_active(cast(rows[next].check), 1)
        gtk_widget_grab_focus(rows[next].row)
    }
}

/// Has screen readers say the choice `widget` shows, an AdwComboRow or a GtkDropDown of strings,
/// with its name, before GTK 4.22, which gives them a combo box's value itself, as 4.14 and 4.18
/// don't: Orca 46 says only the name on GTK 4.14, as "Method combo box", and Orca 48 the row's
/// title in the value's place on 4.18, as "Method combo box Method", so it's its description, as
/// "Any", which follows the choice and the choices. On 4.22 Orca says "Method combo box Any".
@MainActor
func sayChoice(of widget: Widget) {
    guard gtk_get_minor_version() < 22 else { return }
    let isRow = g_type_check_instance_is_a(cast(widget), adw_combo_row_get_type()) != 0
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
