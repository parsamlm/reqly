import CGtk
import Foundation
import GtkBinding

/// A row of a list in Settings › Connections, such as a reverse proxy's or a client
/// certificate's: a switch, a title, lines under it, one of which can say a problem in red, and an
/// arrow to its editor. It's an AdwPreferencesRow of Reqly's own, rather than an AdwActionRow, so
/// one line can be red while the others stay dim, and screen readers hear the title as it's meant,
/// such as the arrow in "localhost:8080 → server" as "to". It opens its editor as it's activated,
/// with a click, Enter or Space.
@MainActor
final class SettingsRow {
    let row: Widget
    let toggle: Widget
    let title: Widget
    /// The lines under the title, as many as the row was made with.
    let lines: [Widget]
    /// A warning, beside the arrow, while a line says a problem.
    let warning: Widget
    /// Runs when the row is activated.
    var onActivate: (@MainActor () -> Void)?
    /// Runs when you turn the switch on or off, with its state.
    var onSwitch: (@MainActor (Bool) -> Void)?
    /// Whether the switch is being set to the row's state, rather than by you.
    private var isShowing = false

    /// A row with a switch named `switchName`, such as "Use This Reverse Proxy", and `lineCount`
    /// lines under its title, the title in monospace when it's an address.
    init(switchName: String, lineCount: Int, monospaceTitle: Bool = false) {
        row = adw_preferences_row_new()
        g_object_ref_sink(raw(row))
        gtk_list_box_row_set_activatable(cast(row), 1)
        let box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12)!
        gtk_widget_set_margin_top(box, 8)
        gtk_widget_set_margin_bottom(box, 8)
        gtk_widget_set_margin_start(box, 12)
        gtk_widget_set_margin_end(box, 12)
        toggle = gtk_switch_new()
        gtk_widget_set_valign(toggle, GTK_ALIGN_CENTER)
        setAccessibleLabel(toggle, switchName)
        gtk_widget_set_tooltip_text(toggle, switchName)
        let words = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
        gtk_widget_set_hexpand(words, 1)
        gtk_widget_set_valign(words, GTK_ALIGN_CENTER)
        title = Self.label()
        gtk_label_set_ellipsize(cast(title), PANGO_ELLIPSIZE_MIDDLE)
        if monospaceTitle {
            gtk_widget_add_css_class(title, "monospace")
        }
        gtk_box_append(cast(words), title)
        lines = (0..<lineCount).map { _ in
            let line = Self.label()
            gtk_label_set_wrap(cast(line), 1)
            gtk_label_set_wrap_mode(cast(line), PANGO_WRAP_WORD_CHAR)
            gtk_widget_add_css_class(line, "caption")
            gtk_box_append(cast(words), line)
            return line
        }
        warning = gtk_image_new_from_icon_name(Icons.warning)
        gtk_widget_add_css_class(warning, "warning")
        gtk_widget_set_valign(warning, GTK_ALIGN_CENTER)
        setAccessibleHidden(warning, true)
        gtk_widget_set_visible(warning, 0)
        let arrow = gtk_image_new_from_icon_name("go-next-symbolic")!
        gtk_widget_set_valign(arrow, GTK_ALIGN_CENTER)
        setAccessibleHidden(arrow, true)
        for child in [toggle, words, warning, arrow] {
            gtk_box_append(cast(box), child)
        }
        gtk_list_box_row_set_child(cast(row), box)
        connect(toggle, "notify::active") { [weak self] in
            guard let self, !isShowing else { return }
            onSwitch?(gtk_switch_get_active(cast(toggle)) != 0)
        }
    }

    isolated deinit {
        g_object_unref(raw(row))
    }

    private static func label() -> Widget {
        let label = gtk_label_new(nil)!
        gtk_label_set_xalign(cast(label), 0)
        // Names and messages, not Pango markup.
        gtk_label_set_use_markup(cast(label), 0)
        return label
    }

    /// One of the row's lines: its words, and whether they say a problem, in red, or else dim.
    struct Line: Equatable {
        var text: String
        var isProblem = false
        var isMonospace = false
    }

    /// Shows the row: its title, as screen readers hear it too, its lines, the switch, and the
    /// warning while a line says a problem. The search finds it by its title.
    func show(title text: String, spoken: String? = nil, lines shown: [Line], isOn: Bool) {
        adw_preferences_row_set_title(cast(row), text)
        gtk_label_set_text(cast(title), text)
        for (index, line) in lines.enumerated() {
            let words = index < shown.count ? shown[index] : Line(text: "")
            gtk_label_set_text(cast(line), words.text)
            gtk_widget_set_visible(line, cBool(!words.text.isEmpty))
            if words.isProblem {
                gtk_widget_remove_css_class(line, "dim-label")
                gtk_widget_add_css_class(line, "error")
            } else {
                gtk_widget_remove_css_class(line, "error")
                gtk_widget_add_css_class(line, "dim-label")
            }
            if words.isMonospace {
                gtk_widget_add_css_class(line, "monospace")
            } else {
                gtk_widget_remove_css_class(line, "monospace")
            }
        }
        gtk_widget_set_visible(warning, cBool(shown.contains(where: \.isProblem)))
        let name = spoken ?? text
        setAccessibleLabel(row, name)
        setAccessibleDescription(row, shown.map(\.text).filter { !$0.isEmpty }.joined(separator: ". "))
        setAccessibleDescription(toggle, name)
        isShowing = true
        gtk_switch_set_active(cast(toggle), cBool(isOn))
        isShowing = false
    }

    /// The text the row's lines show, for the self-check.
    var lineTexts: [String] {
        lines.compactMap { gtk_widget_get_visible($0) != 0 ? string(gtk_label_get_text(cast($0))) : nil }
    }
}

/// Settings' lists of rows that open editors: each group's list says which of its rows was
/// activated.
@MainActor
enum SettingsLists {
    /// Has `group`'s list run `activated` with the row activated, once its first row is in it. A
    /// group's rows go in a GtkListBox of its own, which says when a row is activated, by a click,
    /// Enter or Space.
    static func follow(_ group: Widget, row: Widget, _ activated: @escaping @MainActor (Widget) -> Void) {
        guard let list = gtk_widget_get_parent(row), g_object_get_data(cast(list), key) == nil else { return }
        g_object_set_data(cast(list), key, UnsafeMutableRawPointer(bitPattern: 1))
        connect(list, "row-activated") { (arguments: Arguments) in
            if let row = arguments.object(1) {
                activated(row.assumingMemoryBound(to: GtkWidget.self))
            }
        }
    }

    private static let key = "reqly-follows-rows"

    /// A row that says a list has nothing in it yet, such as "No reverse proxies yet.".
    static func emptyRow(_ text: String) -> Widget {
        let row = adw_action_row_new()!
        adw_preferences_row_set_use_markup(cast(row), 0)
        adw_preferences_row_set_title(cast(row), text)
        gtk_widget_add_css_class(row, "dim-label")
        return row
    }

    /// A flat button with an icon, for a group's header, such as Add Reverse Proxy.
    static func headerButton(_ name: String, icon: String = "list-add-symbolic") -> Widget {
        let button = gtk_button_new_from_icon_name(icon)!
        gtk_widget_add_css_class(button, "flat")
        gtk_widget_set_valign(button, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(button, name)
        setAccessibleLabel(button, name)
        return button
    }

    /// A row in the Settings dialog, `row`, unless it has gone from its list.
    static func isShown(_ row: Widget) -> Bool {
        gtk_widget_get_parent(row) != nil
    }
}
