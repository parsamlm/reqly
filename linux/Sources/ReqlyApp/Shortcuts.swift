import CGtk
import GtkBinding

/// Reqly's keyboard shortcuts, in sections, as Keyboard Shortcuts lists them, each with its keys
/// as GTK writes them. A range of keys, such as the details' pages', is a key each, and each item
/// has one key, which its row shows and screen readers hear after its name.
enum ShortcutList {
    struct Item: Equatable, Sendable {
        var title: String
        var keys: String
    }

    struct Section: Equatable, Sendable {
        var title: String
        var items: [Item]
    }

    static let sections: [Section] = [
        Section(
            title: "General",
            items: [
                Item(title: "Main Menu", keys: "F10"), Item(title: "Keyboard Shortcuts", keys: "<Control>question"),
                Item(title: "Help", keys: "F1"),
                Item(title: "Settings", keys: "<Control>comma"), Item(title: "Close Window", keys: "<Control>w"),
                Item(title: "Quit", keys: "<Control>q"),
            ]),
        Section(
            title: "Sessions",
            items: [
                Item(title: "New Request", keys: "<Control>n"), Item(title: "Open", keys: "<Control>o"),
                Item(title: "Save Session", keys: "<Control>s"),
                Item(title: "Export as HAR", keys: "<Shift><Control>e"),
            ]),
        Section(
            title: "Traffic",
            items: [
                Item(title: "Start or Stop Capturing", keys: "<Control>r"), Item(title: "Search", keys: "<Control>f"),
                Item(title: "Clear Traffic", keys: "<Control>k"),
                Item(title: "Show or Hide the Sidebar", keys: "F9"),
                Item(title: "Close the Search, or Go Back", keys: "Escape"), Item(title: "Back", keys: "<Alt>Left"),
                Item(title: "Request's Menu", keys: "<Shift>F10"),
            ]),
        Section(
            title: "Requests",
            items: [
                Item(title: "Copy URL", keys: "<Shift><Control>c"),
                Item(title: "Copy as cURL", keys: "<Control><Alt>c"),
            ] + (DetailsPane.Page.always + [.messages]).map { Item(title: $0.title, keys: "<Control>\($0.key)") }),
        Section(
            title: "Rules and Devices",
            items: [
                Item(title: "Breakpoints", keys: "<Shift><Control>b"),
                Item(title: "Slow Network", keys: "<Shift><Control>t"),
                Item(title: "Continue All Paused Requests", keys: "<Control><Alt>Return"),
                Item(title: "Show Rules", keys: "<Control><Alt>r"), Item(title: "Devices", keys: "<Shift><Control>d"),
                Item(title: "Delete Rule", keys: "Delete"),
            ]),
        Section(
            title: "Editors",
            items: [
                Item(title: "Send, Continue or Save", keys: "<Control>Return"),
                Item(title: "Go to the URL in New Request", keys: "<Control>l"),
                Item(title: "Find Next in a Script", keys: "<Control>g"),
                Item(title: "Find Previous in a Script", keys: "<Shift><Control>g"),
            ]),
    ]

    /// The name of `keys`' key, such as "Question Mark" for `<Control>question`, when it's a
    /// punctuation mark, which screen readers hear in place of the mark: at its usual punctuation
    /// level, Orca leaves "?" and "," out.
    static func markName(in keys: String) -> String? {
        let key = keys.split(separator: ">").last.map(String.init) ?? keys
        return ["question": "Question Mark", "comma": "Comma"][key]
    }
}

/// Keyboard Shortcuts, Ctrl+?: a dialog over the Reqly window you're in, whichever it is: the live
/// window, a file's, or one that belongs to the live window, such as Rules, a composer or the
/// script editor. It has the keyboard while it shows, and gives it back to that window as it
/// closes. It's libadwaita's shortcuts dialog from 1.8, and before that Reqly's own, made like it:
/// a row for each shortcut, with its keys, in a page that scrolls, so it fits the smallest window.
/// GTK's shortcuts window, which GTK 4.18 deprecates, was a window of its own, as big as what it
/// shows, which a small screen cut off, and which Ctrl+W didn't close. Made anew each time it
/// opens, and freed as it closes, or as the window it's over goes: kept and shown again, it would
/// open with no focus from libadwaita 1.7 on, and make GTK warn once a screen reader had read it
/// while it was closed, as Settings does. Escape and Ctrl+W close it.
@MainActor
enum ShortcutsDialog {
    /// The dialog while it shows, from its opening until it has closed or gone with its window.
    private(set) static var showing: Widget?

    /// Shows it over `window`. While it shows over another Reqly window, that one comes to the
    /// front instead, as libadwaita shows a dialog over one window at a time.
    static func present(over window: Widget) {
        if let showing, let root = gtk_widget_get_root(showing).map({ cast($0) as Widget }) {
            if root != window {
                ActivationToken.handOver(to: root)
                gtk_window_present(cast(root))
            }
            return
        }
        let dialog = make()
        showing = dialog
        adw_dialog_present(cast(dialog), window)
    }

    /// Whether it shows.
    static var isShowing: Bool {
        showing != nil
    }

    /// Closes `dialog` if it's Keyboard Shortcuts, as Ctrl+W does in a file's window, where the
    /// window's own Ctrl+W comes first.
    static func close(ifItIs dialog: Widget) {
        if dialog == showing {
            adw_dialog_close(cast(dialog))
        }
    }

    /// The dialog, libadwaita's or Reqly's own, which the window it's presented over holds until
    /// it closes. Ctrl+W closes it in the windows where it reaches the dialog: the live window,
    /// whose Ctrl+W is off, and the windows that belong to it, whose own Ctrl+W comes after it.
    private static func make() -> Widget {
        let dialog = libadwaitasDialog() ?? ownDialog()
        addKeys("<Control>w", to: dialog) {
            adw_dialog_close(cast(dialog))
            return true
        }
        // A window that goes, as a window of the live window's does as the live window hides,
        // takes the dialog along without closing it.
        connect(dialog, "closed") { forget(dialog) }
        connect(dialog, "destroy") { forget(dialog) }
        return dialog
    }

    private static func forget(_ dialog: Widget) {
        if showing == dialog {
            showing = nil
        }
    }

    /// libadwaita's shortcuts dialog, from 1.8, through its functions, which libadwaita 1.5's
    /// headers don't have.
    private static func libadwaitasDialog() -> Widget? {
        typealias NewDialog = @convention(c) () -> Widget?
        typealias NewSection = @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?
        typealias NewItem = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?
        typealias Add = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
        guard LibraryVersion.adwaita(atLeast: 8),
            let newDialog = Newer.lookup("adw_shortcuts_dialog_new", as: NewDialog.self),
            let newSection = Newer.lookup("adw_shortcuts_section_new", as: NewSection.self),
            let newItem = Newer.lookup("adw_shortcuts_item_new", as: NewItem.self),
            let addSection = Newer.lookup("adw_shortcuts_dialog_add", as: Add.self),
            let addItem = Newer.lookup("adw_shortcuts_section_add", as: Add.self),
            let dialog = newDialog()
        else { return nil }
        for section in ShortcutList.sections {
            let made = newSection(section.title)
            for item in section.items {
                // The section keeps the item, and the dialog the section, which live as long as
                // the dialog does.
                addItem(made, newItem(item.title, item.keys))
            }
            addSection(raw(dialog), made)
        }
        return dialog
    }

    /// Reqly's own, before libadwaita 1.8: a preferences dialog of one page, as wide as
    /// libadwaita's, with a group for each section and a row for each shortcut, its keys at the
    /// row's end, which screen readers hear after its name, as GTK writes them, such as
    /// "Shift+Ctrl+E", or a mark by its name. Unlike libadwaita's, it has no search: a preferences
    /// dialog's results show a row's name and group, but not its keys, which are what you'd look
    /// for.
    private static func ownDialog() -> Widget {
        let dialog: Widget = cast(adw_preferences_dialog_new())
        adw_dialog_set_title(cast(dialog), "Keyboard Shortcuts")
        adw_dialog_set_content_width(cast(dialog), 600)
        let page = adw_preferences_page_new()!
        adw_preferences_page_set_title(cast(page), "Keyboard Shortcuts")
        for section in ShortcutList.sections {
            let group = adw_preferences_group_new()!
            adw_preferences_group_set_title(cast(group), section.title)
            for item in section.items {
                let row = adw_action_row_new()!
                adw_preferences_row_set_use_markup(cast(row), 0)
                adw_preferences_row_set_title(cast(row), item.title)
                let keys = gtk_shortcut_label_new(item.keys)!
                gtk_widget_set_valign(keys, GTK_ALIGN_CENTER)
                // Screen readers hear the keys only as the row's description: Orca 48 said the
                // label's key caps in their place, as "Ctrl" for Ctrl+?, and left the description
                // out as too like them.
                setAccessibleHidden(keys, true)
                adw_action_row_add_suffix(cast(row), keys)
                // libadwaita describes the row by its subtitle, which hides a description of its
                // own, and this row has none.
                gtk_accessible_reset_relation(cast(row), GTK_ACCESSIBLE_RELATION_DESCRIBED_BY)
                setAccessibleDescription(row, words(for: item.keys))
                adw_preferences_group_add(cast(group), row)
            }
            adw_preferences_page_add(cast(page), cast(group))
        }
        adw_preferences_dialog_add(cast(dialog), cast(page))
        return dialog
    }

    /// `keys`, such as `<Shift><Control>e`, as GTK writes them for people, "Shift+Ctrl+E", but a
    /// punctuation mark by its name, "Ctrl+Question Mark" for Ctrl+?, which Orca would say without
    /// its key.
    private static func words(for keys: String) -> String {
        var key: guint = 0
        var modifiers = GdkModifierType(rawValue: 0)
        guard gtk_accelerator_parse(keys, &key, &modifiers) != 0 else { return keys }
        if let mark = ShortcutList.markName(in: keys) {
            // GTK's words for the keys held, "Ctrl", without a key.
            let held = takeString(gtk_accelerator_get_label(0, modifiers)) ?? ""
            return held.isEmpty ? mark : "\(held)+\(mark)"
        }
        return takeString(gtk_accelerator_get_label(key, modifiers)) ?? keys
    }
}
