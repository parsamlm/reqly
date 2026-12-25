import CGtk
import GtkBinding

/// A banner for a state that lasts, such as a request a breakpoint holds, a device that waits to be
/// let in, or a rules file's or the connections' problem: an AdwBanner under a header bar. Screen
/// readers hear its words once, as it shows or as they change, rather than each time it's drawn
/// or laid out again, and only while its window is the one you're in.
@MainActor
final class Banner {
    let widget: Widget
    /// The words it shows, while it shows.
    private(set) var title: String?
    private var onButton: (@MainActor () -> Void)?
    /// Whether it says nothing while its pane is out of view, as the live window's banners do
    /// under the details over its list, where a toast says what they show.
    private let isQuietOutOfView: Bool

    /// A banner, `quietOutOfView` as the live window's are, where a toast says what they show
    /// while their pane is out of view.
    init(quietOutOfView: Bool = false) {
        isQuietOutOfView = quietOutOfView
        widget = adw_banner_new("")
        // Its words may hold a name, which isn't Pango markup.
        adw_banner_set_use_markup(cast(widget), 0)
        connect(widget, "button-clicked") { [weak self] in self?.onButton?() }
    }

    /// Whether it shows.
    var isShowing: Bool { title != nil }

    /// Shows `title`, with a button named `button`, such as Show or Review…, that runs `onButton`,
    /// or none. Screen readers hear `title` as it shows, and again only once it has changed, while
    /// its window is the active one. Behind the window you're in, it says nothing: what needs you
    /// comes as a toast in that window, or as a notification, which the live window's banners
    /// would only say again, a paused request twice more. Made quiet out of view, as the live
    /// window's are, nor does it say anything while its pane is out of view, as the live window's
    /// list is under its details when narrow: a toast says it then. Nor are its words said once you
    /// come to its window, unless they change: you heard them from the toast, whose Show brings you
    /// there, or you find them there, as a problem the Rules window shows while you're in another
    /// window.
    func show(_ title: String, button: String? = nil, onButton: (@MainActor () -> Void)? = nil) {
        self.onButton = onButton
        adw_banner_set_button_label(cast(widget), button)
        guard title != self.title else { return }
        self.title = title
        adw_banner_set_title(cast(widget), title)
        adw_banner_set_revealed(cast(widget), 1)
        // From its window, as GTK says nothing from a widget that's only now coming into view.
        if let window = gtk_widget_get_root(widget).map({ cast($0) as Widget }),
            gtk_window_is_active(cast(window)) != 0,
            !isQuietOutOfView || gtk_widget_get_parent(widget).map({ gtk_widget_get_mapped($0) != 0 }) ?? false
        {
            announce(window, title)
        }
    }

    /// Hides it. Shown again, it's heard again.
    func hide() {
        guard title != nil else { return }
        title = nil
        onButton = nil
        adw_banner_set_revealed(cast(widget), 0)
    }
}
