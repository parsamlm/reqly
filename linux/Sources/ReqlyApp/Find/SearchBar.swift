import CGtk
import Foundation
import GtkBinding

/// The search bar, under the list's header bar. Ctrl+F or the header bar's search button opens
/// it, and so does typing in the list, and it searches the list and the session's store together
/// as you type, as on the Mac: the session narrows the list at once, by the requests' addresses,
/// methods, apps, devices and comments, and from 3 characters, 150 ms after you stop, adds those
/// with the text in their headers or bodies. Escape closes it, which clears the search. The window
/// puts ``widget`` under the list's header bar, with the filter bar under it, and binds its search
/// button to it.
@MainActor
final class SearchBar {
    /// The GtkSearchBar, which shows and hides the field.
    let widget: Widget
    /// The field.
    let entry: Widget
    /// What the session searches for: the field's text, without the spaces around it.
    private(set) var query = ""
    /// Runs once the session searches for new text, and the list shows what it found so far.
    var onSearch: (() -> Void)?
    private let model: SessionModel
    /// The latest search. The next one waits for it, so the session gets them in order.
    private var searching: Task<Void, Never>?

    init(model: SessionModel) {
        self.model = model
        entry = gtk_search_entry_new()
        gtk_search_entry_set_placeholder_text(cast(entry), "Search requests")
        setAccessibleLabel(entry, "Search requests")
        gtk_widget_set_hexpand(entry, 1)
        // At once, rather than after GTK's 150 ms: the session waits that long for its store.
        gtk_search_entry_set_search_delay(cast(entry), 0)
        let clamp = adw_clamp_new()!
        adw_clamp_set_maximum_size(cast(clamp), 400)
        adw_clamp_set_child(cast(clamp), entry)
        widget = gtk_search_bar_new()
        gtk_search_bar_set_child(cast(widget), clamp)
        gtk_search_bar_connect_entry(cast(widget), cast(entry))
        Self.heardFromTheFirst(entry, in: widget, named: "Search requests")
        connect(entry, "search-changed") { [weak self] in self?.searchChanged() }
    }

    /// Makes sure screen readers hear `entry`, in the GtkSearchBar `bar`, take the keyboard's
    /// focus the first time the bar opens, as they do the next times. The bar gives its entry the
    /// focus as soon as it starts to reveal it, before the entry has ever been drawn, and GTK tells
    /// screen readers nothing of a widget that hasn't been realized, so the first Ctrl+F was
    /// silent. Realized as the bar first shows, closed, as GTK leaves it once it has opened and
    /// closed, the entry and its text are heard from the first. GTK names a widget that doesn't
    /// show "", so they'd hear a field with no name, as it isn't shown yet, and keep that name:
    /// once it shows, it's `named` again, and its focus told anew.
    static func heardFromTheFirst(_ entry: Widget, in bar: Widget, named name: String) {
        let text = gtk_editable_get_delegate(cast(entry)).map { cast($0) as Widget } ?? entry
        connect(bar, "map") {
            if gtk_widget_get_realized(text) == 0 {
                gtk_widget_realize(text)
            }
        }
        let unfinished = Unfinished()
        connect(text, "preedit-changed") { (arguments: Arguments) in
            unfinished.text = !(arguments.string(1) ?? "").isEmpty
        }
        connect(entry, "map") {
            // Once GTK has marked it as showing, which it does after telling of the map.
            g_object_ref(raw(entry))
            _ = idle {
                Self.tellFocusAnew(entry, named: name, unfinished: unfinished.text)
                g_object_unref(raw(entry))
                return false
            }
        }
    }

    /// Whether an input method has text in a field it hasn't finished, such as a dead key's accent
    /// waiting for its letter.
    private final class Unfinished {
        var text = false
    }

    /// Names `entry` again, as `name`, and tells screen readers anew that it has the focus, if it
    /// has: those that took its name while it didn't show have it afresh. Orca says the new name
    /// of the widget it has as the focus, and nothing more of its focus told again; others may
    /// wait for the focus. Before GTK 4.18 that takes moving the focus away and back, which would
    /// lose an input method's `unfinished` text, as when a dead key opened the bar: then screen
    /// readers have the name alone.
    private static func tellFocusAnew(_ entry: Widget, named name: String, unfinished: Bool) {
        guard gtk_widget_get_mapped(entry) != 0, let root = gtk_widget_get_root(entry),
            let focus = gtk_root_get_focus(root), focus == entry || gtk_widget_is_ancestor(focus, entry) != 0
        else { return }
        // Set to what it is, the name wouldn't change, so it's let go of first.
        gtk_accessible_reset_property(cast(entry), GTK_ACCESSIBLE_PROPERTY_LABEL)
        setAccessibleLabel(entry, name)
        typealias Update = @convention(c) (UnsafeMutableRawPointer?, UInt32) -> Void
        if gtk_get_minor_version() >= 18,
            let update = Newer.lookup("gtk_accessible_update_platform_state", as: Update.self)
        {
            update(raw(entry), UInt32(GTK_ACCESSIBLE_PLATFORM_STATE_FOCUSED.rawValue))
            return
        }
        // A search field takes the focus back without choosing its text afresh.
        guard !unfinished else { return }
        gtk_root_set_focus(root, nil)
        gtk_widget_grab_focus(entry)
    }

    /// Whether the bar shows.
    var isOpen: Bool {
        gtk_search_bar_get_search_mode(cast(widget)) != 0
    }

    /// Shows the bar, and gives its field the keyboard's focus.
    func open() {
        gtk_search_bar_set_search_mode(cast(widget), 1)
        gtk_widget_grab_focus(entry)
    }

    /// Hides the bar, which clears its field, and the search with it.
    func close() {
        gtk_search_bar_set_search_mode(cast(widget), 0)
    }

    /// Runs `body` once the session has the latest search, as when closing the bar has cleared it.
    func afterSearching(_ body: @escaping @MainActor () -> Void) {
        let latest = searching
        Task {
            await latest?.value
            body()
        }
    }

    /// Typing in `pane`, such as the list's, opens the bar, with what you typed in its field.
    func captureTyping(in pane: Widget) {
        gtk_search_bar_set_key_capture_widget(cast(widget), pane)
    }

    private func searchChanged() {
        let text = string(gtk_editable_get_text(cast(entry))) ?? ""
        let query = text.trimmingCharacters(in: .whitespaces)
        guard query != self.query, let session = model.session else { return }
        self.query = query
        let previous = searching
        searching = Task {
            await previous?.value
            await session.setSearch(query)
            onSearch?()
        }
    }
}
