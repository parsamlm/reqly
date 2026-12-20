import CGtk
import Foundation
import GtkBinding

/// An editor in Settings, as a subpage the dialog pushes over its page: a header bar with the back
/// button, which drops what you changed, as the Mac's Revert and Cancel do, and Save or Add, which
/// waits for what you typed to make sense; then its groups of rows. Escape goes back too. Its
/// first row takes the keyboard's focus as it shows.
@MainActor
final class SettingsSubpage {
    /// The AdwNavigationPage the dialog pushes.
    let page: Widget
    let content: Widget
    /// Save or Add.
    let actionButton: Widget
    /// Why Save or Add can't go yet, or what went wrong, in red, under the groups.
    let problem: Widget
    /// What the editor's choices come to, such as where a reverse proxy sends requests, dim.
    let note: Widget
    /// Runs as the page has gone, by its back button, Escape, Save or Add.
    var onHidden: (@MainActor () -> Void)?
    /// The widget that takes the keyboard's focus as the page shows.
    var firstFocus: Widget?

    init(title: String, action: String) {
        let toolbar = adw_toolbar_view_new()!
        let header = adw_header_bar_new()!
        actionButton = gtk_button_new_with_label(action)
        gtk_widget_add_css_class(actionButton, "suggested-action")
        adw_header_bar_pack_end(cast(header), actionButton)
        adw_toolbar_view_add_top_bar(cast(toolbar), header)
        content = adw_preferences_page_new()
        adw_toolbar_view_set_content(cast(toolbar), content)
        page = cast(adw_navigation_page_new(toolbar, title))
        g_object_ref_sink(raw(page))
        let words = adw_preferences_group_new()!
        problem = HTTPSWidgets.message("error")
        note = HTTPSWidgets.message("dim-label")
        adw_preferences_group_add(cast(words), problem)
        adw_preferences_group_add(cast(words), note)
        // Added last, after the editor's own groups.
        self.words = words
        connect(page, "shown") { [weak self] in
            if let focus = self?.firstFocus {
                gtk_widget_grab_focus(focus)
            }
        }
        connect(page, "hidden") { [weak self] in self?.onHidden?() }
    }

    private let words: Widget
    private var hasWords = false

    isolated deinit {
        g_object_unref(raw(page))
    }

    /// Adds a group of rows, in order, before the problem and the note.
    func add(_ group: Widget) {
        adw_preferences_page_add(cast(content), cast(group))
    }

    /// Pushes the page over Settings' page, with the problem and the note after the groups.
    func push(in dialog: Widget) {
        if !hasWords {
            hasWords = true
            adw_preferences_page_add(cast(content), cast(words))
        }
        adw_preferences_dialog_push_subpage(cast(dialog), cast(page))
    }

    /// Shows why Save or Add can't go, or nothing, in red, and as the button's tooltip and
    /// description, since screen readers can't reach a button that's off; and Save or Add on while
    /// `canAct`.
    func show(problem text: String?, canAct: Bool) {
        HTTPSWidgets.say(problem, text)
        gtk_widget_set_sensitive(actionButton, cBool(canAct && text == nil))
        gtk_widget_set_tooltip_text(actionButton, text)
        setAccessibleDescription(actionButton, text ?? "")
    }

    /// Says the problem that shows, if there's one, as screen readers hear nothing of Save or Add
    /// being off, nor of the words under the groups changing: for Enter in a field, which saves,
    /// and for a save that couldn't go.
    func sayProblem() {
        guard gtk_widget_get_visible(problem) != 0, let text = string(gtk_label_get_text(cast(problem))), !text.isEmpty
        else { return }
        announce(page, text, priority: GTK_ACCESSIBLE_ANNOUNCEMENT_PRIORITY_HIGH)
    }

    /// Shows what the editor's choices come to, dim, or nothing.
    func show(note text: String?) {
        HTTPSWidgets.say(note, text)
    }

    /// A group with a title, a description, or neither.
    static func group(_ title: String? = nil, description: String? = nil) -> Widget {
        let group = adw_preferences_group_new()!
        if let title {
            adw_preferences_group_set_title(cast(group), title)
        }
        if let description {
            adw_preferences_group_set_description(cast(group), description)
        }
        return group
    }

    /// A row you type in, called `title`, for text of `purpose`, such as a port's digits.
    static func entry(_ title: String, purpose: GtkInputPurpose = GTK_INPUT_PURPOSE_FREE_FORM) -> Widget {
        let row = adw_entry_row_new()!
        adw_preferences_row_set_title(cast(row), title)
        adw_entry_row_set_input_purpose(cast(row), purpose)
        return row
    }

    /// A row you type a password in, called `title`, which shows dots.
    static func password(_ title: String) -> Widget {
        let row = adw_password_entry_row_new()!
        adw_preferences_row_set_title(cast(row), title)
        return row
    }

    /// A row with a switch, called `title`, with `subtitle` under it.
    static func switchRow(_ title: String, subtitle: String? = nil) -> Widget {
        let row = adw_switch_row_new()!
        adw_preferences_row_set_title(cast(row), title)
        if let subtitle {
            adw_action_row_set_subtitle(cast(row), subtitle)
        }
        return row
    }

    /// A group with Remove, red, which removes what the page edits, once: it turns off as it's
    /// pressed.
    static func removeGroup(_ label: String, _ remove: @escaping @MainActor () -> Void) -> (
        group: Widget, button: Widget
    ) {
        let group = adw_preferences_group_new()!
        let button = gtk_button_new_with_label(label)!
        gtk_widget_add_css_class(button, "destructive-action")
        gtk_widget_set_halign(button, GTK_ALIGN_START)
        connect(button, "clicked") {
            gtk_widget_set_sensitive(button, 0)
            remove()
        }
        adw_preferences_group_add(cast(group), button)
        return (group, button)
    }

    /// The text typed in an entry row.
    static func text(_ row: Widget) -> String {
        string(gtk_editable_get_text(cast(row))) ?? ""
    }

    static func isOn(_ row: Widget) -> Bool {
        adw_switch_row_get_active(cast(row)) != 0
    }
}
