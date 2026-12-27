import CGtk
import Foundation
import GtkBinding
import LinuxDesktop

extension SelfCheck {
    /// Open-Source Licenses, over About, which shows: Return on its row in About's Details opens
    /// it, and About's Legal page links to it and names that row. It reads the list the program
    /// should, the package's for the installed program and the checkout's for one run from the
    /// build folder, which is the checkout's copy wherever the self-check has one. It has a row
    /// for each package of the list, with its version and license, in order, and From your system,
    /// with a row for each library and its license. Each package's row opens its page, whose text
    /// is its notices in full, and which has the keyboard's focus. From the keyboard, Escape goes
    /// back to the package's row, then closes it, About's row having the focus again. Screen
    /// readers hear each row, and a page's text. Notes how long each page took to show.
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

        // Return on About's row, in Details.
        let navigation = try present(
            allWidgets(under: about).first { typeName(raw($0)) == "AdwNavigationView" }, "About has no pages")
        adw_navigation_view_push_by_tag(cast(navigation), "details")
        let row = try present(
            allWidgets(under: about).first { widget in
                g_type_check_instance_is_a(cast(widget), gtk_list_box_row_get_type()) != 0
                    && (string(gtk_widget_get_tooltip_text(widget)) == OpenSourceLicenses.link
                        || linkOf(widget) == OpenSourceLicenses.link)
            }, "About's Details have no Open-Source Licenses")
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
            words.contains(list.system.title) && words.contains(list.system.about),
            "Open-Source Licenses has no \(list.system.title) section with its words")
        note(
            "\(rows.count) packages, \(list.packages.reduce(0) { $0 + $1.text.words.count }) characters; "
                + "\(list.system.title): \(libraries.map(\.0).joined(separator: ", "))")

        // Screen readers hear each row, its name and the words under it.
        let tree = try await AccessibilityTree.read()
        let heard = Set(tree.nodes.map { "\($0.name)|\($0.description)" })
        let unheard = (wanted + libraries).filter { !heard.contains("\($0.0)|\($0.1)") }.map(\.0)
        try require(unheard.isEmpty, "screen readers don't hear the rows of \(unheard.joined(separator: ", "))")

        // Each package's page, with its notices in full.
        var times: [(String, Int)] = []
        for (package, row) in zip(list.packages, licenses.packageRows) {
            let started = monotonicMicroseconds()
            gtk_widget_activate(row)
            try await until("\(package.name)'s page to show") {
                licenses.shown.map { $0.package == package && gtk_widget_get_mapped($0.text) != 0 } ?? false
            }
            await painted(window.window)
            times.append((package.name, (monotonicMicroseconds() - started) / 1000))
            try require(licenses.shownText == package.text.words, "\(package.name)'s page doesn't show its notices")
            adw_preferences_dialog_pop_subpage(cast(licenses.dialog))
            try await until("the list to show again") { licenses.shown == nil && gtk_widget_get_mapped(row) != 0 }
        }
        let slowest = times.max { $0.1 < $1.1 }.map { "\($0.0)'s, \($0.1) ms" } ?? "none"
        let each = times.map { "\($0.1)" }.joined(separator: ", ")
        note(
            "it showed in \(opened) ms, from Return to its first frame; each package's page in \(each) ms, the "
                + "slowest \(slowest)")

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
        note(
            "Return opens it and a package's page, Escape goes back to its row, then closes it, About's row "
                + "with the focus")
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

    /// The link a row of libadwaita's About opens, if it has one: libadwaita 1.9's link rows have it.
    private func linkOf(_ widget: Widget) -> String? {
        let type = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self).pointee.g_class
        let objectClass = UnsafeMutableRawPointer(type)?.assumingMemoryBound(to: GObjectClass.self)
        guard g_object_class_find_property(objectClass, "uri") != nil else { return nil }
        return stringProperty(raw(widget), "uri")
    }
}

/// Whether a window's next frame is drawn.
@MainActor
private final class Painted {
    var isDrawn = false
}
