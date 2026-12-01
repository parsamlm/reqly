import CGtk
import GtkBinding

/// A row with a title, a line under it, and buttons, as an AdwActionRow with suffixes shows them,
/// beside the words; in a narrow window the buttons go under the words, one over the other, so a
/// device's or an emulator's buttons never squeeze its name into a letter a line. Screen readers
/// hear the row as an action row: its title, then the line under it.
@MainActor
final class ButtonsRow {
    let row: Widget
    let titleLabel: Widget
    let subtitleLabel: Widget
    /// The words and the spinner, then the buttons: beside each other, or one over the other.
    let box: Widget
    private let buttonsBox: Widget

    /// A row with `buttons` at its end, `spinner`, if any, just before them, and `prefix`, if any,
    /// such as an icon, at its start.
    init(buttons: [Widget], spinner: Widget? = nil, prefix: Widget? = nil, isNarrow: Bool) {
        row = adw_preferences_row_new()
        adw_preferences_row_set_use_markup(cast(row), 0)
        gtk_list_box_row_set_activatable(cast(row), 0)
        gtk_list_box_row_set_selectable(cast(row), 0)
        titleLabel = gtk_label_new(nil)
        subtitleLabel = gtk_label_new(nil)
        for label in [titleLabel, subtitleLabel] {
            gtk_label_set_wrap(cast(label), 1)
            gtk_label_set_wrap_mode(cast(label), PANGO_WRAP_WORD_CHAR)
            gtk_label_set_xalign(cast(label), 0)
        }
        // As an action row's line under its title.
        gtk_widget_add_css_class(subtitleLabel, "dim-label")
        gtk_widget_add_css_class(subtitleLabel, "caption")
        gtk_widget_set_visible(subtitleLabel, 0)
        let words = gtk_box_new(GTK_ORIENTATION_VERTICAL, 3)!
        gtk_widget_set_valign(words, GTK_ALIGN_CENTER)
        gtk_widget_set_hexpand(words, 1)
        gtk_box_append(cast(words), titleLabel)
        gtk_box_append(cast(words), subtitleLabel)
        let top = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_widget_set_hexpand(top, 1)
        if let prefix {
            gtk_widget_set_valign(prefix, GTK_ALIGN_CENTER)
            gtk_box_append(cast(top), prefix)
        }
        gtk_box_append(cast(top), words)
        if let spinner {
            gtk_box_append(cast(top), spinner)
        }
        buttonsBox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)
        gtk_widget_set_valign(buttonsBox, GTK_ALIGN_CENTER)
        for button in buttons {
            gtk_box_append(cast(buttonsBox), button)
        }
        box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)
        gtk_box_append(cast(box), top)
        gtk_box_append(cast(box), buttonsBox)
        // As an action row: 12 pixels at each side, and at least 50 high.
        gtk_widget_set_margin_start(box, 12)
        gtk_widget_set_margin_end(box, 12)
        gtk_widget_set_margin_top(box, 6)
        gtk_widget_set_margin_bottom(box, 6)
        gtk_widget_set_size_request(box, -1, 38)
        gtk_list_box_row_set_child(cast(row), box)
        setAccessibleRelation(row, GTK_ACCESSIBLE_RELATION_LABELLED_BY, [titleLabel])
        setAccessibleRelation(row, GTK_ACCESSIBLE_RELATION_DESCRIBED_BY, [subtitleLabel])
        narrow(isNarrow)
    }

    var title: String { string(gtk_label_get_text(cast(titleLabel))) ?? "" }
    var subtitle: String { string(gtk_label_get_text(cast(subtitleLabel))) ?? "" }

    /// The row's title, and the line under it, which hides while there's none.
    func show(title: String, subtitle: String) {
        if title != self.title {
            gtk_label_set_text(cast(titleLabel), title)
            adw_preferences_row_set_title(cast(row), title)
        }
        if subtitle != self.subtitle {
            gtk_label_set_text(cast(subtitleLabel), subtitle)
        }
        gtk_widget_set_visible(subtitleLabel, cBool(!subtitle.isEmpty))
    }

    /// The buttons under the words, one over the other, while the window is narrow, or beside
    /// them.
    func narrow(_ isNarrow: Bool) {
        let orientation = isNarrow ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL
        gtk_orientable_set_orientation(cast(box), orientation)
        gtk_orientable_set_orientation(cast(buttonsBox), orientation)
    }

    /// Whether the buttons are under the words, for checks.
    var isNarrow: Bool {
        gtk_orientable_get_orientation(cast(box)) == GTK_ORIENTATION_VERTICAL
    }
}
