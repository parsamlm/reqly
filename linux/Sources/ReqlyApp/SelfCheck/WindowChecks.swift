import AppSetup
import CGtk
import CoreInterface
import GtkBinding

extension SelfCheck {
    /// The window's own parts, which the features build on.
    static let windowParts: [Part] = [
        Part(name: "window") { try await $0.checkWindow() },
        Part(name: "layout", seconds: 90) { try await $0.checkLayout() },
        Part(name: "settings") { try await $0.checkSettings() },
        Part(name: "about", seconds: 60) { try await $0.checkAbout() },
        Part(name: "events") { try await $0.checkEvents() },
        Part(name: "symbolic-icons") { try await $0.checkSymbolicIcons() },
        Part(name: "menu-dialogs") { try await $0.checkMenuDialogs() },
    ]

    /// The menu's actions, which App.swift and WindowActions.swift register.
    private static let menuActions = [
        "app.new-request", "app.open", "win.save-session", "win.export-har", "app.devices", "app.set-up-https",
        "app.open-terminal", "app.copy-terminal-setup", "app.settings", "app.shortcuts", "app.help", "app.welcome",
        "app.report-problem", "app.about", "app.check-for-updates", "app.quit",
    ]

    /// The menu's entries that are off while the window's session has no requests.
    private static let actionsForRequests: Set<String> = ["win.save-session", "win.export-har"]

    /// The window shows the list's header bar, with the capture switch, and the sidebar's, with
    /// the main menu, whose every entry has its action, on but for saving and exporting while the
    /// session has no requests, and whose last section is Settings to Quit, and the status line.
    func checkWindow() async throws {
        let window = window
        try await until("the window to show") { gtk_widget_get_mapped(window.window) != 0 }
        try require(gtk_widget_get_mapped(window.listHeader) != 0, "the list's header bar doesn't show")
        note("list's header bar: \(typeName(raw(window.listHeader)))")

        let captureSwitch = window.captureSwitch
        try require(
            typeName(raw(captureSwitch)) == "GtkSwitch", "the capture switch is a \(typeName(raw(captureSwitch)))")
        try require(
            gtk_widget_is_ancestor(captureSwitch, window.listHeader) != 0,
            "the capture switch isn't in the list's header bar")
        try require(gtk_widget_get_mapped(captureSwitch) != 0, "the capture switch doesn't show")
        let isOn = gtk_switch_get_active(cast(captureSwitch)) != 0
        note("capture switch: in the list's header bar, \(isOn ? "on" : "off")")

        try require(
            gtk_widget_is_ancestor(window.menuButton, window.sidebarHeader) != 0,
            "the main menu isn't in the sidebar's header bar")
        let entries = menuEntries(window.menu)
        let isEmpty = window.list.total == 0
        for entry in entries {
            let isWindows = entry.action.hasPrefix("win.")
            let group: UnsafeMutableRawPointer? = isWindows ? raw(window.window) : raw(app.application)
            let name = String(entry.action.drop { $0 != "." }.dropFirst())
            try require(
                g_action_group_has_action(cast(group), name) != 0,
                "the menu's \(entry.label) has no action \(entry.action)")
            let isOn = g_action_group_get_action_enabled(cast(group), name) != 0
            let isOffWhileEmpty = isEmpty && Self.actionsForRequests.contains(entry.action)
            try require(isOn != isOffWhileEmpty, "the menu's \(entry.label) is \(isOn ? "on" : "off")")
        }
        let missing = Self.menuActions.filter { action in !entries.contains { $0.action == action } }
        try require(missing.isEmpty, "the menu has no entry for \(missing.joined(separator: ", "))")
        let general = [
            "Settings", "Keyboard Shortcuts", "Help", "Welcome to Reqly", "Report a Problem…", "About Reqly",
            "Check for Updates…", "Quit",
        ]
        let sections: UnsafeMutablePointer<GMenuModel> = cast(window.menu)
        let count = g_menu_model_get_n_items(sections)
        let last = count > 0 ? g_menu_model_get_item_link(sections, count - 1, "section") : nil
        defer {
            if let last {
                g_object_unref(raw(last))
            }
        }
        let labels = entries.suffix(general.count).map(\.label)
        try require(
            last.map { g_menu_model_get_n_items($0) } == Int32(general.count) && labels == general,
            "the menu's last section isn't \(general.joined(separator: ", ")): \(labels)")
        note("main menu: \(entries.map { "\($0.label) (\($0.action))" }.joined(separator: ", "))")

        let status = string(gtk_label_get_text(cast(window.statusLabel))) ?? ""
        try require(gtk_widget_get_mapped(window.statusLine) != 0, "the status line doesn't show")
        try require(!status.isEmpty, "the status line says nothing")
        note("status line: \(status)")
    }

    /// Settings opens from its action, with General and HTTPS, and closes. Opened again, it's
    /// the same dialog, with the same pages: libadwaita keeps every page a dialog had, so new ones
    /// each time would pile up, each following the model.
    func checkSettings() async throws {
        let window = window
        var opened: [(dialog: Widget, https: HTTPSPage?)] = []
        for _ in 1...2 {
            activate("settings")
            try await until("Settings to open") {
                window.settings.map { $0.isShowing && gtk_widget_get_mapped($0.dialog) != 0 } ?? false
            }
            let settings = try present(window.settings, "Settings didn't open")
            opened.append((settings.dialog, settings.httpsPage))
            // libadwaita 1.5 doesn't close a dialog that's still opening.
            await settle()
            adw_dialog_close(cast(settings.dialog))
            try await until("Settings to close") { window.settings?.isShowing == false }
        }
        let titles = window.settings?.pageTitles ?? []
        note("pages: \(titles.joined(separator: ", "))")
        try require(titles.contains("General") && titles.contains("HTTPS"), "Settings has no General or HTTPS page")
        try require(
            opened[0].dialog == opened[1].dialog && opened[0].https != nil && opened[0].https === opened[1].https,
            "Settings made its dialog or its HTTPS page again")
        note("opened twice: the same dialog and pages")
    }

    /// About opens from its action, with Reqly's name, version, website and license, and what an
    /// issue needs on its Troubleshooting page, and closes. Its Report an Issue, Help and Report a
    /// Problem… open their links, which a test run only notes: Report a Problem…'s and About's
    /// are the same new issue, which asks what happened, filled in with the version, the system,
    /// the desktop and the libraries. Reqly's handler of About's links keeps them from libadwaita,
    /// which would open them too. Its Open-Source Licenses shows every entry of the list the
    /// program reads, with From your system (``checkOpenSourceLicenses(in:about:)``).
    func checkAbout() async throws {
        let window = window
        activate("about")
        try await until("About to open") { window.about.map { gtk_widget_get_mapped($0) != 0 } ?? false }
        let about: OpaquePointer = cast(window.about)
        let name = string(adw_about_dialog_get_application_name(about)) ?? ""
        let version = string(adw_about_dialog_get_version(about)) ?? ""
        let website = string(adw_about_dialog_get_website(about)) ?? ""
        note("about: \(name) \(version), \(website)")
        try require(name == "Reqly" && version == App.version, "About says \(name) \(version)")
        try require(website == "https://reqly.net", "About's website is \(website)")
        try require(adw_about_dialog_get_license_type(about) == GTK_LICENSE_MIT_X11, "About's license isn't MIT")
        let filename = string(adw_about_dialog_get_debug_info_filename(about)) ?? ""
        try require(filename == "Reqly Details.txt", "About's Troubleshooting saves to “\(filename)”")
        let details = string(adw_about_dialog_get_debug_info(about)) ?? ""
        let libraries = "GTK \(LibraryVersion.gtk), libadwaita \(LibraryVersion.adwaita)"
        for line in ["Reqly \(App.version) (\(App.id))", libraries] {
            try require(details.contains(line), "About's Troubleshooting doesn't say “\(line)”: \(details)")
        }
        note("troubleshooting: \(details.split(separator: "\n").joined(separator: " · "))")
        let problem = CrashReports.problemLink(app.runDetails)
        let issue = string(adw_about_dialog_get_issue_url(about)) ?? ""
        try require(issue == CrashReports.newIssue, "About's Report an Issue is \(issue)")
        let row = try present(
            issueRow(under: try present(window.about, "About closed"), link: issue),
            "About has no Report an Issue row")
        let passed = linksPassedOn(by: try present(window.about, "About closed"))
        gtk_widget_activate(row)
        try await until("Report an Issue to be noted") { Links.opened.last == problem }
        try require(passed.links.isEmpty, "About's Report an Issue goes on to libadwaita, which would open it too")
        try await checkOpenSourceLicenses(in: window, about: try present(window.about, "About closed"))
        try require(
            passed.links.isEmpty,
            "About lets \(passed.links.joined(separator: ", ")) go on to libadwaita, which would open it too")
        await settle()
        adw_dialog_close(cast(window.about))
        try await until("About to close") { window.about == nil }

        let body = problem.components(separatedBy: "&body=").last?.removingPercentEncoding ?? ""
        let run = app.runDetails
        let asks = "<!-- What did you do, what did you expect, and what did Reqly do instead? -->"
        try require(
            problem.hasPrefix(CrashReports.newIssue + "?title=&body=") && body.hasPrefix("### What happened\n\(asks)\n")
                && body.contains("\n### Details\n- Reqly \(App.version)\n- \(run.system)\n")
                && body.hasSuffix("\n- \(run.desktop), \(run.libraries)"),
            "Report a Problem…'s link is \(problem)")
        let before = Links.opened.count
        activate("report-problem")
        try await until("Report a Problem… to be noted") { Links.opened.count > before && Links.opened.last == problem }
        activate("help")
        try await until("Help to be noted") { Links.opened.last == "https://reqly.net/docs/" }
        note("Report an Issue and Report a Problem…: a new issue, \(problem.utf8.count) bytes; Help: \(Links.help)")
    }

    /// Requests Reqly sends itself reach the list: their rows events arrive on the main thread,
    /// one version after another.
    func checkEvents() async throws {
        let session = try await session()
        let seen = SeenRows()
        model.listen { event in
            guard seen.isListening, case .rows(let version, _, _, _) = event else { return }
            seen.versions.append(version)
            if !MainLoop.isMainThread {
                seen.offMainThread += 1
            }
        }
        defer { seen.isListening = false }
        let before = window.list.total
        // Nothing listens on port 9, so each request fails at once, without leaving the computer.
        // A moment apart, so the session doesn't send them all in one rows event.
        for number in 1...5 {
            _ = try await session.send(RequestDraft(url: "http://127.0.0.1:9/\(number)"))
            try await Task.sleep(for: .milliseconds(100))
        }
        try await until("the requests in the list") { window.list.total >= before + 5 }
        let inOrder = zip(seen.versions, seen.versions.dropFirst()).allSatisfy { $1 == $0 + 1 }
        let versions = seen.versions.map(String.init).joined(separator: ", ")
        note("rows events: versions \(versions), \(seen.offMainThread) off the main thread")
        note("list: \(window.list.total) requests")
        try require(inOrder, "the rows events came out of order")
        try require(seen.offMainThread == 0, "\(seen.offMainThread) rows events came off the main thread")
    }

    /// Reqly's own symbolic icons stand in where the icon theme has none, as Debian Cinnamon's
    /// `gnome` theme hasn't: with only hicolor, every one is found, not drawn as a broken image,
    /// and drawn in the text's color, as symbolic icons are.
    func checkSymbolicIcons() async throws {
        let theme = try present(gtk_icon_theme_get_for_display(gdk_display_get_default()), "there's no icon theme")
        let settings = try present(gtk_settings_get_default(), "there are no GTK settings")
        let before = stringProperty(raw(settings), "gtk-icon-theme-name") ?? ""
        set(raw(settings), "gtk-icon-theme-name", .string("hicolor"))
        defer { gtk_settings_reset_property(settings, "gtk-icon-theme-name") }
        let missing = Icons.symbolic.map(\.name).filter { gtk_icon_theme_has_icon(theme, $0) == 0 }
        note("icon theme: hicolor, instead of \(before.isEmpty ? "the default" : before)")
        note("found: \(Icons.symbolic.map(\.name).filter { !missing.contains($0) }.joined(separator: ", "))")
        try require(missing.isEmpty, "with only hicolor, there's no \(missing.joined(separator: ", "))")
        let plain = Icons.symbolic.map(\.name).filter { name in
            let icon = gtk_icon_theme_lookup_icon(
                theme, name, nil, 16, 1, GTK_TEXT_DIR_LTR, GtkIconLookupFlags(rawValue: 0))
            defer { g_object_unref(raw(icon)) }
            return gtk_icon_paintable_is_symbolic(icon) == 0
        }
        try require(plain.isEmpty, "with only hicolor, \(plain.joined(separator: ", ")) aren't in the text's color")
        note("each in the text's color, as a symbolic icon")
    }

    /// A dialog opened from the main menu's entry, from the keyboard, leaves the window's focus
    /// on a widget that shows once it closes, so its shortcuts and Tab still work: libadwaita 1.5
    /// gave it back to the entry, in the closed menu. The Method column has room for CONNECT.
    func checkMenuDialogs() async throws {
        let window = window
        let menuButton: OpaquePointer = cast(window.menuButton)
        let popover = try present(gtk_menu_button_get_popover(menuButton), "the menu has no popover")
        for entry in ["Settings", "About Reqly", "Settings"] {
            gtk_menu_button_popup(menuButton)
            try await until("the menu to open") { gtk_widget_get_mapped(cast(popover)) != 0 }
            let item = try present(
                descendants(of: cast(popover)).first {
                    typeName(raw($0)) == "GtkModelButton" && stringProperty(raw($0), "text") == entry
                }, "the menu has no \(entry)")
            gtk_widget_grab_focus(item)
            gtk_widget_activate(item)
            let dialog: () -> Widget? = { entry == "Settings" ? window.settings?.dialog : window.about }
            try await until("\(entry) to open") { dialog().map { gtk_widget_get_mapped($0) != 0 } ?? false }
            await settle()
            adw_dialog_close(cast(dialog()))
            try await until("\(entry) to close") {
                entry == "Settings" ? window.settings?.isShowing == false : window.about == nil
            }
            await settle()
            let focus = gtk_root_get_focus(cast(window.window))
            note("after \(entry): the focus is on \(focus.map { typeName(raw($0)) } ?? "nothing")")
            try require(focus.map { gtk_widget_get_mapped($0) != 0 } ?? false, "the focus isn't on a widget that shows")
        }

        let columns = gtk_column_view_get_columns(cast(window.list.view))
        let method: OpaquePointer? = cast(g_list_model_get_item(columns, 1))
        defer { g_object_unref(raw(method)) }
        let width = gtk_column_view_column_get_fixed_width(method)
        let layout = gtk_widget_create_pango_layout(window.list.view, "CONNECT")
        // In a monospace font, as the cell shows it.
        let font = pango_font_description_copy(pango_context_get_font_description(pango_layout_get_context(layout)))
        pango_font_description_set_family(font, "monospace")
        pango_layout_set_font_description(layout, font)
        pango_font_description_free(font)
        var needed: Int32 = 0
        pango_layout_get_pixel_size(layout, &needed, nil)
        g_object_unref(raw(layout))
        note("Method column: \(width) px, CONNECT \(needed) px")
        try require(width >= needed + 12, "the Method column, \(width) px, cuts CONNECT, \(needed) px")
    }

    /// Every widget under `root`, depth first.
    private func descendants(of root: Widget) -> [Widget] {
        var found: [Widget] = []
        var child = gtk_widget_get_first_child(root)
        while let widget = child {
            found.append(widget)
            found += descendants(of: widget)
            child = gtk_widget_get_next_sibling(widget)
        }
        return found
    }

    /// About's Report an Issue row, as you click it, with `link`: libadwaita 1.5's and 1.7's
    /// action row, whose tooltip is the link, or 1.9's link row, whose `uri` is.
    private func issueRow(under about: Widget, link: String) -> Widget? {
        allWidgets(under: about).first { widget in
            guard g_type_check_instance_is_a(cast(widget), gtk_list_box_row_get_type()) != 0 else { return false }
            if string(gtk_widget_get_tooltip_text(widget)) == link {
                return true
            }
            let type = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GTypeInstance.self).pointee.g_class
            let objectClass = UnsafeMutableRawPointer(type)?.assumingMemoryBound(to: GObjectClass.self)
            return g_object_class_find_property(objectClass, "uri") != nil && stringProperty(raw(widget), "uri") == link
        }
    }

    /// The label and action of each entry in a menu of sections.
    private func menuEntries(_ menu: OpaquePointer) -> [(label: String, action: String)] {
        func text(_ model: UnsafeMutablePointer<GMenuModel>, _ item: Int32, _ attribute: String) -> String {
            guard let value = g_menu_model_get_item_attribute_value(model, item, attribute, nil) else { return "" }
            defer { g_variant_unref(value) }
            return string(g_variant_get_string(value, nil)) ?? ""
        }
        let sections: UnsafeMutablePointer<GMenuModel> = cast(menu)
        var entries: [(label: String, action: String)] = []
        for index in 0..<g_menu_model_get_n_items(sections) {
            guard let section = g_menu_model_get_item_link(sections, index, "section") else { continue }
            defer { g_object_unref(raw(section)) }
            for item in 0..<g_menu_model_get_n_items(section) {
                entries.append((text(section, item, "label"), text(section, item, "action")))
            }
        }
        return entries
    }
}

/// The rows events the events part saw.
@MainActor
private final class SeenRows {
    var versions: [Int] = []
    var offMainThread = 0
    var isListening = true
}
