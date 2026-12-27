import CGtk
import Foundation
import GtkBinding
import LinuxDesktop
import LinuxSystem

/// The open-source code inside Reqly for Linux, each package with its license and notices in
/// full, and the libraries it uses from your system, each with its license by name: the list
/// tools/acknowledgements.py writes, linux/packaging/acknowledgements.json. The package installs
/// it as /usr/share/reqly/acknowledgements.json, and a program run from the build folder reads the
/// repository's, as it finds the app's icons there. A development build installed by hand, built
/// where its checkout isn't, reads the copy linux/README.md's steps install in its own data folder.
struct Acknowledgements: Decodable, Equatable {
    /// A package whose code is inside Reqly.
    struct Package: Decodable, Equatable {
        var name: String
        var version: String
        var url: String
        var license: String
        var notices: [Notice]
    }

    /// A license, or a notice a license asks to keep with the code. The title is the file it comes
    /// from, or the code it covers.
    struct Notice: Decodable, Equatable {
        var title: String
        var text: String
    }

    /// The libraries Reqly uses from your system, which the package doesn't carry.
    struct System: Decodable, Equatable {
        var title: String
        var about: String
        var libraries: [Library]
    }

    struct Library: Decodable, Equatable {
        var name: String
        var license: String
        /// The files the program needs, as readelf names them, which package.sh checks the list names.
        var files: [String]
    }

    var packages: [Package]
    var system: System

    /// The package's copy.
    static let installed = URL(filePath: "/usr/share/reqly/acknowledgements.json")
    /// linux/packaging/acknowledgements.json in the checkout this program was built from.
    static let builtFrom = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "packaging/acknowledgements.json")
    /// The copy in the build's own data folder, a development build's `~/.local/share/reqly-devel`,
    /// beside its secrets when there's no keyring.
    static var ownCopy: URL { LinuxFolders().secretsFolder.appending(path: "acknowledgements.json") }

    /// The list `program` reads: the package's, or for any other program the checkout's, as it
    /// takes the app's icons from it (``Icons/usesCheckoutIcons(program:)``), or where the checkout
    /// isn't, as on a desktop that runs a copy built in Docker, `own`.
    static func file(
        program: String = ProxyGuard.currentExecutable, checkout: URL = builtFrom, own: URL = ownCopy
    ) -> URL {
        guard Icons.usesCheckoutIcons(program: program) else { return installed }
        return FileManager.default.fileExists(atPath: checkout.path) ? checkout : own
    }

    /// The list in `file`, or `nil` when there's none or it isn't one.
    static func read(_ file: URL) -> Self? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

extension Acknowledgements.Package {
    /// The line under its name: its version and license, as the Mac's sheet has it.
    var summary: String { "Version \(version) · \(license)" }

    /// Its link's words: the address without its scheme, as the Mac's sheet shows it.
    var shortURL: String {
        guard let parts = URLComponents(string: url), let host = parts.host else { return url }
        return host + parts.path
    }

    /// What its page's text shows: each notice's title, then its words, a blank line between, and
    /// where each title is, in the text's characters, which GTK counts in Unicode scalars.
    var text: (words: String, titles: [Range<Int>]) {
        var words = ""
        var titles: [Range<Int>] = []
        var length = 0
        for notice in notices {
            if !words.isEmpty {
                words += "\n\n"
                length += 2
            }
            titles.append(length..<(length + notice.title.unicodeScalars.count))
            // Without the line its text ends with, which would show as an empty one.
            let body = notice.text.hasSuffix("\n") ? String(notice.text.dropLast()) : notice.text
            words += notice.title + "\n\n" + body
            length += notice.title.unicodeScalars.count + 2 + body.unicodeScalars.count
        }
        return (words, titles)
    }
}

/// Open-Source Licenses, from the row of that name in About's Details, or the link in its Legal
/// page: a dialog over About, as the Mac's sheet and Windows' window show the same list. A row for
/// each package, its version and license under its name, then From your system, a row for each
/// library, with its license. A package's row opens its page: its version and license, its link,
/// then its license and notices in full, in a text view you can read with the caret and select,
/// which screen readers read as text. From libadwaita 1.9, its search finds a package by its name:
/// libadwaita 1.5 and 1.7 show what it finds, but no key opens it, only a click, so there it has
/// none, and the list has the focus as it opens. Made anew each time it opens, as About is. Escape
/// goes back from a package's page, and closes it, as Ctrl+W does.
///
/// libadwaita's About could hold the licenses as legal sections, but then its Legal page takes
/// half a second or more to show, on GTK 4.14, 4.18 and 4.22 alike, and is one page about 120,000
/// pixels tall, with no way to find a package in it. A link in a legal section is no way in from
/// the keyboard either: the label takes the focus as a whole, and Enter opens nothing.
@MainActor
final class OpenSourceLicenses {
    /// The link About's row and its Legal page's link open, which About's links handler shows
    /// this dialog for.
    static let link = "reqly:open-source-licenses"

    let dialog: Widget
    /// The file it read, and the list in it, or `nil` when there's none.
    let file: URL
    let list: Acknowledgements?
    /// Each package's row, in the list's order, and each library's.
    private(set) var packageRows: [Widget] = []
    private(set) var libraryRows: [Widget] = []
    /// The package whose page shows, if one does, with the page's line under its name, its link
    /// and its text view.
    private(set) var shown: Shown?

    struct Shown {
        let package: Acknowledgements.Package
        let page: Widget
        let summary: Widget
        let link: Widget
        let text: Widget
    }

    /// Whether it has search: from libadwaita 1.9, which opens what it finds with Return.
    static var searches: Bool { LibraryVersion.adwaita(atLeast: 9) }

    init(file: URL = Acknowledgements.file()) {
        self.file = file
        list = Acknowledgements.read(file)
        dialog = cast(adw_preferences_dialog_new())
        adw_dialog_set_title(cast(dialog), "Open-Source Licenses")
        // License files wrap at about 80 characters, and the text fits that, so their lines don't
        // wrap a second time. Never bigger than the window.
        adw_dialog_set_content_width(cast(dialog), 760)
        adw_dialog_set_content_height(cast(dialog), 640)
        adw_preferences_dialog_set_search_enabled(cast(dialog), Self.searches ? 1 : 0)
        let page = adw_preferences_page_new()!
        adw_preferences_page_set_title(cast(page), "Open-Source Licenses")
        if let list {
            adw_preferences_page_set_description(
                cast(page), "Reqly includes code from these open-source packages, each under its own license.")
            let packages = adw_preferences_group_new()!
            for package in list.packages {
                let row = Self.row(package.name, package.summary)
                gtk_list_box_row_set_activatable(cast(row), 1)
                let arrow = gtk_image_new_from_icon_name("go-next-symbolic")!
                adw_action_row_add_suffix(cast(row), arrow)
                connect(row, "activated") { [weak self] in self?.open(package) }
                adw_preferences_group_add(cast(packages), row)
                packageRows.append(row)
            }
            adw_preferences_page_add(cast(page), cast(packages))
            let system = adw_preferences_group_new()!
            adw_preferences_group_set_title(cast(system), list.system.title)
            adw_preferences_group_set_description(cast(system), list.system.about)
            for library in list.system.libraries {
                let row = Self.row(library.name, library.license)
                adw_preferences_group_add(cast(system), row)
                libraryRows.append(row)
            }
            adw_preferences_page_add(cast(page), cast(system))
        } else {
            adw_preferences_page_set_description(
                cast(page), "Reqly couldn't find its list of open-source licenses, \(file.path).")
        }
        adw_preferences_dialog_add(cast(dialog), cast(page))
        addKeys("<Control>w", to: dialog) { [dialog] in
            adw_dialog_close(cast(dialog))
            return true
        }
    }

    /// Shows it over `widget`, About, which has the keyboard again as it closes.
    func present(over widget: Widget) {
        adw_dialog_present(cast(dialog), widget)
    }

    /// A row of the list: a package's or a library's name, and the words under it, as they are,
    /// which screen readers hear after its name, as its description. libadwaita 1.5 leaves a row's
    /// subtitle out, and later ones describe the row by it, which hides a description of its own.
    private static func row(_ title: String, _ subtitle: String) -> Widget {
        let row = adw_action_row_new()!
        adw_preferences_row_set_use_markup(cast(row), 0)
        adw_preferences_row_set_title(cast(row), title)
        adw_action_row_set_subtitle(cast(row), subtitle)
        gtk_accessible_reset_relation(cast(row), GTK_ACCESSIBLE_RELATION_DESCRIBED_BY)
        setAccessibleDescription(row, subtitle)
        return row
    }

    /// Opens `package`'s page over the list: its version and license, and its link, which opens
    /// as Reqly's others do, then its license and notices in full, each under its title in bold.
    /// The text takes the keyboard's focus as it shows, with the caret at its start, where screen
    /// readers start reading.
    func open(_ package: Acknowledgements.Package) {
        let toolbar = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(toolbar), adw_header_bar_new())
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        let heading = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
        gtk_widget_set_margin_start(heading, 18)
        gtk_widget_set_margin_end(heading, 18)
        gtk_widget_set_margin_bottom(heading, 8)
        let summary = gtk_label_new(package.summary)!
        gtk_label_set_xalign(cast(summary), 0)
        gtk_label_set_wrap(cast(summary), 1)
        gtk_widget_add_css_class(summary, "dim-label")
        gtk_box_append(cast(heading), summary)
        let link = gtk_link_button_new_with_label(package.url, package.shortURL)!
        gtk_widget_set_halign(link, GTK_ALIGN_START)
        // Its words line up with the line above and the text below.
        gtk_widget_add_css_class(link, "flush-link")
        gtk_widget_set_tooltip_text(link, package.url)
        connect(link, "activate-link") { [weak self] (arguments: Arguments) in
            Links.open(package.url, from: self?.dialog)
            arguments.returns(true)
        }
        gtk_box_append(cast(heading), link)
        gtk_box_append(cast(box), heading)
        gtk_box_append(cast(box), gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
        let view = Self.textView(package)
        let scroller = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(cast(scroller), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(cast(scroller), view)
        gtk_widget_set_vexpand(scroller, 1)
        gtk_box_append(cast(box), scroller)
        adw_toolbar_view_set_content(cast(toolbar), box)
        let page: Widget = cast(adw_navigation_page_new(toolbar, package.name))
        connect(page, "shown") { gtk_widget_grab_focus(view) }
        connect(page, "hidden") { [weak self] in
            if self?.shown?.page == page {
                self?.shown = nil
            }
        }
        shown = Shown(package: package, page: page, summary: summary, link: link, text: view)
        adw_preferences_dialog_push_subpage(cast(dialog), cast(page))
    }

    /// A text view of `package`'s license and notices, which you can read with the caret and
    /// select, but not change.
    private static func textView(_ package: Acknowledgements.Package) -> Widget {
        let view = gtk_text_view_new()!
        gtk_text_view_set_editable(cast(view), 0)
        gtk_text_view_set_cursor_visible(cast(view), 1)
        gtk_text_view_set_accepts_tab(cast(view), 0)
        gtk_text_view_set_wrap_mode(cast(view), GTK_WRAP_WORD_CHAR)
        gtk_text_view_set_top_margin(cast(view), 12)
        gtk_text_view_set_bottom_margin(cast(view), 18)
        gtk_text_view_set_left_margin(cast(view), 18)
        gtk_text_view_set_right_margin(cast(view), 18)
        setAccessibleLabel(view, "\(package.name)'s license and notices")
        let buffer = gtk_text_view_get_buffer(cast(view))
        let text = package.text
        gtk_text_buffer_set_text(buffer, text.words, -1)
        let title = gtk_text_tag_new("title")!
        set(raw(title), "weight", .int(700))
        gtk_text_tag_table_add(gtk_text_buffer_get_tag_table(buffer), title)
        g_object_unref(raw(title))
        for range in text.titles {
            var start = GtkTextIter()
            var end = GtkTextIter()
            gtk_text_buffer_get_iter_at_offset(buffer, &start, Int32(range.lowerBound))
            gtk_text_buffer_get_iter_at_offset(buffer, &end, Int32(range.upperBound))
            gtk_text_buffer_apply_tag_by_name(buffer, "title", &start, &end)
        }
        var start = GtkTextIter()
        gtk_text_buffer_get_start_iter(buffer, &start)
        gtk_text_buffer_place_cursor(buffer, &start)
        return view
    }

    /// The words the text view of the page that shows has, for the self-check.
    var shownText: String? {
        guard let view = shown?.text else { return nil }
        let buffer = gtk_text_view_get_buffer(cast(view))
        var start = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_bounds(buffer, &start, &end)
        return takeString(gtk_text_buffer_get_text(buffer, &start, &end, 0))
    }
}
