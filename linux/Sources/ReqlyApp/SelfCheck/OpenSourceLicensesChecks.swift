import CGtk
import Foundation
import GtkBinding
import LinuxDesktop

extension SelfCheck {
    /// Open-Source Licenses, over About, which shows: Return on its row in About's Details, which
    /// has no tooltip, opens it, and About's Legal page links to it and names that row. It reads the
    /// list the program should, the package's for the installed program and the checkout's for one
    /// run from the build folder, which is the checkout's copy wherever the self-check has one. It
    /// has its title, says what it lists, and has a row for each package of the list, with its
    /// version and license, in order, and From your system, with a row for each library and its
    /// license, each title as it is, not markup. Each package's row has an arrow, and opens its
    /// page, whose text is its notices in full, each title in bold, which you can't change, and
    /// which has the keyboard's focus, with the caret showing at its start. Its text wraps, the
    /// page fits Reqly's windows at their least, and its link's words and its text line up with
    /// the line above, with a line between the link and the text. Its link's tooltip, which screen
    /// readers hear as its description, is its address, and it opens as Reqly's others do, and only
    /// so. From libadwaita 1.9, its search finds a package, which the keyboard opens; before, it has
    /// none, and the list has the focus as it opens. From the keyboard, Escape goes back to the
    /// package's row, then closes it, About's row having the focus again, and so does Ctrl+W.
    /// Screen readers hear each row, and a page's text. Notes how long each page took to show.
    func checkOpenSourceLicenses(in window: MainWindow, about: Widget) async throws {
        let program = ProxyGuard.currentExecutable
        let installed = program.hasPrefix(Icons.installedFolder)
        let expected = installed ? Acknowledgements.installed : Acknowledgements.builtFrom
        let list = try present(Acknowledgements.read(expected), "there's no list of licenses at \(expected.path)")
        var source = "\(expected.path), \(installed ? "the package's" : "the checkout's the program was built from")"
        if let checkout = try? Self.checkoutFile("linux/packaging/acknowledgements.json") {
            try require(
                (try? Data(contentsOf: checkout)) == (try? Data(contentsOf: expected)),
                "\(expected.path) isn't the checkout's \(checkout.path)")
            source += ", the same as the checkout's"
        }
        note("licenses: \(source)")

        // About's Legal page says where they are, with a link.
        let legal = allWidgets(under: about).compactMap { widget -> String? in
            guard g_type_check_instance_is_a(cast(widget), gtk_label_get_type()) != 0 else { return nil }
            return string(gtk_label_get_label(cast(widget)))
        }.first { $0.contains("href=\"\(OpenSourceLicenses.link)\"") }
        try require(legal?.contains("in Details") == true, "About's Legal page doesn't say where the licenses are")

        // Return on About's row, in Details, which has no tooltip: libadwaita's would be its link.
        let navigation = try present(
            allWidgets(under: about).first { typeName(raw($0)) == "AdwNavigationView" }, "About has no pages")
        adw_navigation_view_push_by_tag(cast(navigation), "details")
        let row = try present(
            allWidgets(under: about).first { widget in
                g_type_check_instance_is_a(cast(widget), adw_preferences_row_get_type()) != 0
                    && string(adw_preferences_row_get_title(cast(widget))) == "Open-Source Licenses"
            }, "About's Details have no Open-Source Licenses")
        try requireNoTooltip(row)
        try await until("About's Details to show") { gtk_widget_get_mapped(row) != 0 }
        await settle()
        gtk_widget_grab_focus(row)
        let opening = monotonicMicroseconds()
        try FakeInput.press("Return", in: window.window)
        try await until("Open-Source Licenses to open") {
            window.licenses.map { gtk_widget_get_mapped($0.dialog) != 0 } ?? false
        }
        let licenses = try present(window.licenses, "Open-Source Licenses closed")
        await painted(window.window)
        let opened = (monotonicMicroseconds() - opening) / 1000
        try require(licenses.file == expected, "Open-Source Licenses read \(licenses.file.path), not \(expected.path)")
        try require(licenses.list == list, "Open-Source Licenses doesn't show the list in \(expected.path)")
        await settle()
        let dialog: UnsafeMutablePointer<AdwDialog> = cast(licenses.dialog)
        let size = (adw_dialog_get_content_width(dialog), adw_dialog_get_content_height(dialog))
        try require(size == (760, 640), "Open-Source Licenses asks for \(size.0) × \(size.1), not 760 × 640")
        let title = string(adw_dialog_get_title(dialog)) ?? ""
        try require(title == "Open-Source Licenses", "Open-Source Licenses is titled “\(title)”")
        let searches = adw_preferences_dialog_get_search_enabled(cast(licenses.dialog)) != 0
        try require(
            searches == LibraryVersion.adwaita(atLeast: 9),
            "with libadwaita \(LibraryVersion.adwaita), its search is \(searches ? "on" : "off")")
        if !searches {
            let focus = gtk_root_get_focus(cast(window.window))
            try require(
                focus == licenses.packageRows.first,
                "Open-Source Licenses opens with the focus on \(focus.map { typeName(raw($0)) } ?? "nothing")")
        }

        // Every package, in order, and From your system.
        let rows = licenses.packageRows.map(rowWords)
        let wanted = list.packages.map { ($0.name, $0.summary) }
        try require(
            rows.map(\.0) == wanted.map(\.0) && rows.map(\.1) == wanted.map(\.1),
            "Open-Source Licenses shows \(rows.map { "\($0.0) (\($0.1))" }.joined(separator: ", "))")
        let libraries = licenses.libraryRows.map(rowWords)
        try require(
            libraries.map(\.0) == list.system.libraries.map(\.name)
                && libraries.map(\.1) == list.system.libraries.map(\.license),
            "From your system shows \(libraries.map { "\($0.0) (\($0.1))" }.joined(separator: ", "))")
        let words = shownLabels(under: licenses.dialog)
        try require(
            words.contains("Reqly includes code from these open-source packages, each under its own license."),
            "Open-Source Licenses doesn't say what it lists")
        try require(
            words.contains(list.system.title) && words.contains(list.system.about),
            "Open-Source Licenses has no \(list.system.title) section with its words")
        let marked = (licenses.packageRows + licenses.libraryRows).filter {
            adw_preferences_row_get_use_markup(cast($0)) != 0
        }
        try require(marked.isEmpty, "Open-Source Licenses reads \(marked.map(rowWords).map(\.0)) as markup")
        let arrowless = zip(list.packages, licenses.packageRows).filter { !hasArrow($0.1) }.map(\.0.name)
        try require(arrowless.isEmpty, "the rows of \(arrowless.joined(separator: ", ")) have no arrow")
        note(
            "\(rows.count) packages, \(list.packages.reduce(0) { $0 + $1.text.words.count }) characters; "
                + "\(list.system.title): \(libraries.map(\.0).joined(separator: ", "))")

        // Screen readers hear each row, its name and the words under it.
        let tree = try await AccessibilityTree.read()
        let heard = Set(tree.nodes.map { "\($0.name)|\($0.description)" })
        let unheard = (wanted + libraries).filter { !heard.contains("\($0.0)|\($0.1)") }.map(\.0)
        try require(unheard.isEmpty, "screen readers don't hear the rows of \(unheard.joined(separator: ", "))")

        // Each package's page, with its notices in full, no wider than Reqly's windows at their least.
        var least: Int32 = 0
        gtk_widget_get_size_request(window.window, &least, nil)
        var times: [(String, Int)] = []
        var widths: [(String, Int32)] = []
        for (package, row) in zip(list.packages, licenses.packageRows) {
            let started = monotonicMicroseconds()
            gtk_widget_activate(row)
            try await until("\(package.name)'s page to show") {
                licenses.shown.map { $0.package == package && gtk_widget_get_mapped($0.text) != 0 } ?? false
            }
            await painted(window.window)
            times.append((package.name, (monotonicMicroseconds() - started) / 1000))
            try require(licenses.shownText == package.text.words, "\(package.name)'s page doesn't show its notices")
            let view = try present(licenses.shown?.text, "\(package.name)'s page closed")
            try require(gtk_text_view_get_editable(cast(view)) == 0, "you can change \(package.name)'s page")
            try require(caret(in: view) == 0, "\(package.name)'s page shows with the caret at \(caret(in: view))")
            try require(gtk_text_view_get_cursor_visible(cast(view)) != 0, "\(package.name)'s page shows no caret")
            // A text view doesn't count its lines in the width it needs, so the width below can't
            // tell: text that didn't wrap would be cut off at the right.
            try require(
                gtk_text_view_get_wrap_mode(cast(view)) == GTK_WRAP_WORD_CHAR, "\(package.name)'s text doesn't wrap")
            let shown = try present(licenses.shown, "\(package.name)'s page closed")
            var narrowest: Int32 = 0
            gtk_widget_measure(shown.page, GTK_ORIENTATION_HORIZONTAL, -1, &narrowest, nil, nil, nil)
            try require(
                narrowest <= least,
                "\(package.name)'s page needs \(narrowest) pixels across, more than Reqly's windows' least, \(least)")
            widths.append((package.name, narrowest))
            let start = try present(textIndent(of: shown), "\(package.name)'s text or the line above it isn't placed")
            try require(abs(start) <= 1, "\(package.name)'s text starts \(start) pixels after the line above it")
            let tooltip = string(gtk_widget_get_tooltip_text(shown.link)) ?? ""
            try require(tooltip == package.url, "\(package.name)'s link's tooltip is “\(tooltip)”, not its address")
            let bold = titles(in: view)
            try require(
                bold.weight == 700 && bold.ranges == package.text.titles,
                "\(package.name)'s page has \(bold.ranges) in a weight of \(bold.weight), not its titles, "
                    + "\(package.text.titles), in bold")
            adw_preferences_dialog_pop_subpage(cast(licenses.dialog))
            try await until("the list to show again") { licenses.shown == nil && gtk_widget_get_mapped(row) != 0 }
        }
        let slowest = times.max { $0.1 < $1.1 }.map { "\($0.0)'s, \($0.1) ms" } ?? "none"
        let each = times.map { "\($0.1)" }.joined(separator: ", ")
        note(
            "it showed in \(opened) ms, from Return to its first frame; each package's page in \(each) ms, the "
                + "slowest \(slowest)")
        let widest = widths.max { $0.1 < $1.1 }.map { "\($0.0)'s, \($0.1)" } ?? "none"
        note("the pages fit in \(least) pixels across, the widest \(widest), their text in line with the line above")

        let found = try await checkSearch(licenses, list, in: window)

        // From the keyboard: Return on the biggest package's row, then Escape twice.
        let biggest = try present(
            zip(list.packages, licenses.packageRows).max { $0.0.text.words.count < $1.0.text.words.count },
            "there are no packages")
        gtk_widget_grab_focus(biggest.1)
        try FakeInput.press("Return", in: window.window)
        try await until("\(biggest.0.name)'s page to show") {
            licenses.shown.map { gtk_widget_get_mapped($0.text) != 0 } ?? false
        }
        await settle()
        let page = try present(licenses.shown, "\(biggest.0.name)'s page closed")
        try require(
            gtk_root_get_focus(cast(window.window)) == page.text,
            "\(biggest.0.name)'s page shows without the keyboard's focus on its text")
        let pageTree = try await AccessibilityTree.read(text: true)
        let name = "\(biggest.0.name)'s license and notices"
        let read = try present(pageTree.nodes.first { $0.name == name }, "screen readers don't hear “\(name)”")
        try require(
            read.text.map { !$0.isEmpty && page.package.text.words.hasPrefix($0) } == true,
            "screen readers hear \(biggest.0.name)'s page say “\(read.text?.prefix(80) ?? "nothing")”")
        note("\(biggest.0.name)'s page: the focus on its text, which screen readers hear as “\(name)”, a \(read.role)")
        let described = pageTree.nodes.first { $0.role == "link" && $0.name == page.package.shortURL }?.description
        try require(
            described == page.package.url,
            "screen readers hear \(biggest.0.name)'s link described as “\(described ?? "nothing")”, not its address")
        let below = gtk_widget_get_parent(page.summary).flatMap { gtk_widget_get_next_sibling($0) }
        try require(
            below.map { g_type_check_instance_is_a(cast($0), gtk_separator_get_type()) != 0 } == true,
            "\(biggest.0.name)'s page has no line between its link and its text")

        // Its link, under the line of its version, whose words line up with that line's.
        let link = string(gtk_button_get_label(cast(page.link))) ?? ""
        try require(link == page.package.shortURL, "\(biggest.0.name)'s link says “\(link)”, not its address")
        let indent = try present(indent(of: page), "\(biggest.0.name)'s link or the line above it isn't placed")
        try require(abs(indent) <= 1, "\(biggest.0.name)'s link starts \(indent) pixels after the line above it")
        let passed = linksPassedOn(by: page.link)
        let before = Links.opened.count
        gtk_widget_activate(page.link)
        try await until("its link to be noted") { Links.opened.count > before }
        let noted = Array(Links.opened.dropFirst(before))
        try require(noted == [page.package.url], "\(biggest.0.name)'s link opened \(noted)")
        try require(passed.links.isEmpty, "\(biggest.0.name)'s link goes on to GTK, which would open it too")
        note(
            "its link: “\(link)”, in line with its version's, with its address as its tooltip and as what screen "
                + "readers hear of it, which it opens as Reqly's links do, and only so")

        try FakeInput.press("Escape", in: window.window)
        try await until("Escape to go back to the list") {
            licenses.shown == nil && gtk_widget_get_mapped(biggest.1) != 0
        }
        await settle()
        try require(
            gtk_root_get_focus(cast(window.window)) == biggest.1,
            "Escape goes back without the focus on \(biggest.0.name)'s row")
        try FakeInput.press("Escape", in: window.window)
        try await until("Escape to close Open-Source Licenses") { window.licenses == nil }
        await settle()
        try require(
            gtk_root_get_focus(cast(window.window)) == row,
            "Open-Source Licenses closes without the focus on About's row")

        // Ctrl+W closes it too.
        try FakeInput.press("Return", in: window.window)
        try await until("Open-Source Licenses to open again") {
            window.licenses.map { gtk_widget_get_mapped($0.dialog) != 0 } ?? false
        }
        await settle()
        try FakeInput.press("Control_L", "w", in: window.window)
        try await until("Ctrl+W to close Open-Source Licenses") { window.licenses == nil }
        await settle()
        try require(window.about != nil, "Ctrl+W closed About too")
        try require(
            gtk_root_get_focus(cast(window.window)) == row,
            "Ctrl+W closes Open-Source Licenses without the focus on About's row")
        try requireNoTooltip(row)
        note(
            "Return opens it and a package's page, \(found), Escape goes back to its row, then closes it, as "
                + "Ctrl+W does, About's row with the focus")
    }

    /// Its search, from libadwaita 1.9: a package's name typed after Ctrl+F, then Tab to what it
    /// finds, Return to go to the package's row in the list, and Return to open its page. Says what
    /// it did.
    private func checkSearch(
        _ licenses: OpenSourceLicenses, _ list: Acknowledgements, in window: MainWindow
    ) async throws -> String {
        guard OpenSourceLicenses.searches else { return "with no search on libadwaita \(LibraryVersion.adwaita)" }
        // A name of letters alone, which no other row's words have, so search finds its row alone.
        let rows = licenses.packageRows + licenses.libraryRows
        let everyWords = rows.map(rowWords).map { "\($0.0) \($0.1)".lowercased() }
        let (package, row) = try present(
            zip(list.packages, licenses.packageRows).first { package, _ in
                let name = package.name.lowercased()
                return name.allSatisfy { $0.isASCII && $0.isLetter }
                    && everyWords.filter { $0.contains(name) }.count == 1
            }, "no package has a name of its own to search for")
        // Its search button, which Ctrl+F presses: a toggle button of its own, not one of its page
        // switcher's.
        let button = try present(
            allWidgets(under: licenses.dialog).first { typeName(raw($0)) == "GtkToggleButton" },
            "it has no search button")
        try require(gtk_toggle_button_get_active(cast(button)) == 0, "it opens searching")
        try FakeInput.press("Control_L", "f", in: window.window)
        try await until("Ctrl+F to start a search") { gtk_toggle_button_get_active(cast(button)) != 0 }
        for letter in package.name.lowercased() {
            try FakeInput.press(String(letter), in: window.window)
        }
        var result: Widget?
        try await until("the search to find \(package.name)") {
            let shown = allWidgets(under: licenses.dialog).filter { widget in
                g_type_check_instance_is_a(cast(widget), adw_preferences_row_get_type()) != 0
                    && gtk_widget_get_mapped(widget) != 0 && !rows.contains(widget)
            }
            result = shown.count == 1 && rowWords(shown[0]).0 == package.name ? shown[0] : nil
            return result != nil
        }
        let found = try present(result, "the search found nothing")
        await settle()
        try FakeInput.press("Tab", in: window.window)
        try await until("Tab to reach what the search found") {
            gtk_root_get_focus(cast(window.window)).map { $0 == found || gtk_widget_is_ancestor($0, found) != 0 }
                ?? false
        }
        try FakeInput.press("Return", in: window.window)
        try await until("Return to go to \(package.name)'s row") { gtk_root_get_focus(cast(window.window)) == row }
        await settle()
        try FakeInput.press("Return", in: window.window)
        try await until("Return to open \(package.name)'s page") {
            licenses.shown.map { $0.package == package && gtk_widget_get_mapped($0.text) != 0 } ?? false
        }
        try require(licenses.shownText == package.text.words, "\(package.name)'s page doesn't show its notices")
        try FakeInput.press("Escape", in: window.window)
        try await until("Escape to go back from \(package.name)'s page") {
            licenses.shown == nil && gtk_widget_get_mapped(row) != 0
        }
        await settle()
        return "its search finds \(package.name) and opens its page from the keyboard"
    }

    /// Where the caret is in `view`'s text, in characters.
    private func caret(in view: Widget) -> Int32 {
        let buffer = gtk_text_view_get_buffer(cast(view))
        var iter = GtkTextIter()
        gtk_text_buffer_get_iter_at_mark(buffer, &iter, gtk_text_buffer_get_insert(buffer))
        return gtk_text_iter_get_offset(&iter)
    }

    /// Where `view`'s "title" tag is, in characters, and the weight it gives.
    private func titles(in view: Widget) -> (ranges: [Range<Int>], weight: Int32) {
        let buffer = gtk_text_view_get_buffer(cast(view))
        guard let tag = gtk_text_tag_table_lookup(gtk_text_buffer_get_tag_table(buffer), "title") else {
            return ([], 0)
        }
        var iter = GtkTextIter()
        gtk_text_buffer_get_start_iter(buffer, &iter)
        // The toggles after the start, on then off, and one at the start, which they leave out.
        var toggles = gtk_text_iter_starts_tag(&iter, tag) != 0 ? [0] : []
        while gtk_text_iter_forward_to_tag_toggle(&iter, tag) != 0 {
            toggles.append(Int(gtk_text_iter_get_offset(&iter)))
        }
        let ranges = stride(from: 0, to: toggles.count - 1, by: 2).map { toggles[$0]..<toggles[$0 + 1] }
        var weight = GValue()
        g_value_init(&weight, g_type_from_name("gint"))
        defer { g_value_unset(&weight) }
        g_object_get_property(cast(tag), "weight", &weight)
        return (toggles.count % 2 == 0 ? ranges : [], g_value_get_int(&weight))
    }

    /// How far right of the line above it a package's link's words start, in pixels.
    private func indent(of page: OpenSourceLicenses.Shown) -> Float? {
        guard let words = gtk_button_get_child(cast(page.link)), let heading = gtk_widget_get_parent(page.summary)
        else { return nil }
        var link = graphene_rect_t()
        var line = graphene_rect_t()
        guard gtk_widget_compute_bounds(words, heading, &link) != 0,
            gtk_widget_compute_bounds(page.summary, heading, &line) != 0
        else { return nil }
        return link.origin.x - line.origin.x
    }

    /// Whether a package's row has its arrow.
    private func hasArrow(_ row: Widget) -> Bool {
        allWidgets(under: row).contains { widget in
            g_type_check_instance_is_a(cast(widget), gtk_image_get_type()) != 0
                && gtk_widget_get_visible(widget) != 0
                && string(gtk_image_get_icon_name(cast(widget))) == "go-next-symbolic"
        }
    }

    /// Waits for `window`'s next frame to be drawn, at most 5 s.
    private func painted(_ window: Widget) async {
        guard let clock = gtk_widget_get_frame_clock(window) else { return }
        let frame = Painted()
        let handler = connect(clock, "after-paint") { frame.isDrawn = true }
        defer { g_signal_handler_disconnect(raw(clock), handler) }
        gtk_widget_queue_draw(window)
        let start = monotonicMicroseconds()
        while !frame.isDrawn, monotonicMicroseconds() - start < 5_000_000 {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// A row's title and the words under it.
    private func rowWords(_ row: Widget) -> (String, String) {
        (
            string(adw_preferences_row_get_title(cast(row))) ?? "",
            string(adw_action_row_get_subtitle(cast(row))) ?? ""
        )
    }

    /// Fails if About's Open-Source Licenses row has a tooltip, which libadwaita gives a link's row:
    /// its link, which for this row is the name Reqly's own handler knows it by.
    private func requireNoTooltip(_ row: Widget) throws {
        let tooltip = string(gtk_widget_get_tooltip_text(row))
        try require(
            tooltip == nil && gtk_widget_get_has_tooltip(row) == 0,
            "About's Open-Source Licenses has a tooltip, “\(tooltip ?? "")”")
    }

    /// How far right of the line above it a package's text starts, in pixels: where its first
    /// character is.
    private func textIndent(of page: OpenSourceLicenses.Shown) -> Float? {
        guard let heading = gtk_widget_get_parent(page.summary), let box = gtk_widget_get_parent(heading) else {
            return nil
        }
        let view: UnsafeMutablePointer<GtkTextView> = cast(page.text)
        var start = GtkTextIter()
        gtk_text_buffer_get_start_iter(gtk_text_view_get_buffer(view), &start)
        var character = GdkRectangle()
        gtk_text_view_get_iter_location(view, &start, &character)
        var x: Int32 = 0
        var y: Int32 = 0
        gtk_text_view_buffer_to_window_coords(view, GTK_TEXT_WINDOW_WIDGET, character.x, character.y, &x, &y)
        var point = graphene_point_t(x: Float(x), y: Float(y))
        var placed = graphene_point_t()
        var line = graphene_rect_t()
        guard gtk_widget_compute_point(page.text, box, &point, &placed) != 0,
            gtk_widget_compute_bounds(page.summary, box, &line) != 0
        else { return nil }
        return placed.x - line.origin.x
    }
}

extension SelfCheck {
    /// A handler of `widget`'s activate-link, About's or a link button's, after Reqly's, which runs
    /// only if Reqly's let the link go on to libadwaita or GTK, whose own handler would open it
    /// too: it notes the link, and stops it there, so a test run still opens nothing.
    func linksPassedOn(by widget: Widget) -> PassedLinks {
        let passed = PassedLinks()
        connect(widget, "activate-link") { (arguments: Arguments) in
            let link = arguments.count > 1 ? arguments.string(1) : string(gtk_link_button_get_uri(cast(widget)))
            passed.links.append(link ?? "")
            arguments.returns(true)
        }
        return passed
    }
}

/// The links Reqly's handlers let go on, which libadwaita or GTK would open.
@MainActor
final class PassedLinks {
    var links: [String] = []
}

/// Whether a window's next frame is drawn.
@MainActor
private final class Painted {
    var isDrawn = false
}
