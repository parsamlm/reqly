import CGtk
import CoreInterface
import DeviceBridge
import Foundation
import GtkBinding

extension SelfCheck {
    /// Your Android App…: opened by the keyboard from the Android Emulators page, after the note
    /// that says your own apps can, and from the Phones and Tablets page, beside its line, under the
    /// setup code for a documentation address, as devices on the network are never allowed here.
    /// Its words in order, its three Copy buttons' clipboard text, the core's own, each said with a
    /// toast, the names screen readers hear, and the focus they hear go in as it opens, each time;
    /// Release Builds Too closed at first, each time; pictures in light and dark, at 880 pixels and
    /// at 360, the narrowest, where it fits and its code scrolls sideways; Escape and Ctrl+W close
    /// it, the focus back on the button that opened it.
    static let androidAppParts: [Part] = [
        Part(name: "android-app", seconds: 180) { try await $0.checkAndroidApp() }
    ]

    func checkAndroidApp() async throws {
        try await closeLeftovers()
        // A Devices window of its own, so the dialog opens for the first time, then again.
        try await closeDevicesWindow()
        _ = try await session()
        try await withoutComplaints("Your Android App… from Android Emulators") {
            try await checkAndroidAppFromEmulators()
        }
        try await withoutComplaints("Your Android App… from Phones and Tablets") {
            try await checkAndroidAppFromPhones()
        }
        try await closeDevicesWindow()
    }

    /// From Android Emulators, by the keyboard: the button after the note, the dialog's words, the
    /// copies, the names, pictures at 880 and 360 pixels, then Escape.
    private func checkAndroidAppFromEmulators() async throws {
        let devices = try await openDevicesWindow(on: .emulators)
        devices.pausesRefresh = true
        defer { devices.pausesRefresh = false }
        let button = devices.emulators.androidAppButton
        let label = string(gtk_button_get_label(cast(button))) ?? ""
        try require(label == AndroidAppWords.button, "Android Emulators' button says \(label)")
        let before = gtk_widget_get_prev_sibling(button).flatMap { string(gtk_label_get_text(cast($0))) } ?? ""
        try require(before == EmulatorWords.httpsOptIn, "Your Android App… comes after “\(before)”")

        let (dialog, heard) = try await openAndroidApp(by: button, in: devices)
        let words = try checkAndroidAppWords(dialog)
        let copies = try await checkAndroidAppCopies(dialog, in: devices)
        let names = try await checkAndroidAppNames(dialog)
        let pictures = try await checkAndroidAppPictures(dialog, in: devices)

        try FakeInput.press("Escape", in: devices.window)
        try await until("Escape to close Your Android App", seconds: 5) {
            !dialog.isShowing && gtk_widget_get_parent(dialog.dialog) == nil
        }
        await settle(devices.window)
        let focus = gtk_root_get_focus(cast(devices.window))
        try require(focus == button, "once Escape closed it, the focus is on \(androidAppFocusName(focus, dialog))")
        note(
            "from Android Emulators, after “\(before)”, by the keyboard: \(heard); \(words); \(copies); \(names); "
                + "\(pictures); Escape closed it, the focus back on Your Android App…")
    }

    /// From Phones and Tablets, beside its line under the setup code, at 880 and 360 pixels: the
    /// same dialog, from the start again, then Ctrl+W, which leaves the Devices window open.
    private func checkAndroidAppFromPhones() async throws {
        let devices = try await openDevicesWindow(on: .phones)
        let phones = devices.phones
        devices.pausesRefresh = true
        defer {
            phones.endPreview(devices.phonesState)
            devices.pausesRefresh = false
        }
        var state = devices.phonesState
        state.devices = DevicesState(
            allowsNetworkDevices: true, known: [], waiting: [],
            addresses: [SystemParts.Address(interface: "Wi-Fi", address: "192.0.2.1")])
        state.isCapturing = true
        state.certificateName = "Reqly CA"
        phones.preview(state)
        await settle(devices.window)
        let row = phones.androidAppRow
        try require(gtk_widget_get_visible(phones.setUpGroup) != 0, "the setup code doesn't show")
        try require(row.title == AndroidAppWords.phonesLine, "the Android line says \(row.title)")
        let button = phones.androidAppButton
        let label = string(gtk_button_get_label(cast(button))) ?? ""
        try require(label == AndroidAppWords.button, "Phones and Tablets' button says \(label)")
        // The row of the certificate devices need comes just before it.
        let above = gtk_widget_get_prev_sibling(row.row)
        try require(above == phones.httpsRow, "the Android line doesn't follow the certificate's row")
        // In view, for its pictures.
        gtk_widget_grab_focus(button)
        await settle(devices.window)
        let wide = try await picturesInBothStyles(
            of: devices.window, settling: devices.window, "android-app-phones-880")
        try require(!row.isNarrow, "at 880 pixels, Your Android App… is under its line")
        try await resizeWindow(devices.window, to: 360)
        try require(row.isNarrow, "at 360 pixels, Your Android App… is beside its line")
        let fits = contentFits(devices.window)
        try require(fits.fits, "at 360 pixels, Phones and Tablets needs \(fits.needs) of \(fits.has)")
        gtk_widget_grab_focus(button)
        await settle(devices.window)
        let narrow = try await picturesInBothStyles(
            of: devices.window, settling: devices.window, "android-app-phones-360")
        try await resizeWindow(devices.window, to: 880)

        let kept = devices.androidApp
        let (dialog, heard) = try await openAndroidApp(by: button, in: devices)
        try require(kept == nil || kept === dialog, "Phones and Tablets opened another dialog")
        try require(
            adw_expander_row_get_expanded(cast(dialog.releaseRow)) == 0,
            "opened again, Release Builds Too is still open")
        let top = gtk_adjustment_get_value(try androidAppScroll(dialog))
        try require(top == 0, "opened again, the page is scrolled \(top) down")
        try FakeInput.press("Control_L", "w", in: devices.window)
        try await until("Ctrl+W to close Your Android App", seconds: 5) {
            !dialog.isShowing && gtk_widget_get_parent(dialog.dialog) == nil
        }
        await settle(devices.window)
        try require(app.devicesWindow === devices, "Ctrl+W in Your Android App closed the Devices window")
        let focus = gtk_root_get_focus(cast(devices.window))
        try require(focus == button, "once Ctrl+W closed it, the focus is on \(androidAppFocusName(focus, dialog))")
        note(
            "from Phones and Tablets, beside “\(row.title)”, after the certificate's row: \(wide); at 360 pixels, "
                + "under its line: \(narrow); the same dialog opened again, from the start, \(heard); Ctrl+W closed "
                + "it, the Devices window still open, the focus back on Your Android App…")
    }

    /// Opens Your Android App… with `button`, by the keyboard, and gives it, once it shows with the
    /// keyboard's focus in it, which screen readers heard go there.
    private func openAndroidApp(by button: Widget, in devices: DevicesWindow) async throws -> (
        AndroidAppDialog, String
    ) {
        gtk_widget_grab_focus(button)
        await settle(devices.window)
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 60, children: 60)
        let heard = try await AccessibilityTree.events(["object:state-changed:focused"], seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            try? FakeInput.press("space", in: devices.window)
            try? await Task.sleep(for: .milliseconds(1500))
        }
        try await until("Your Android App to open", seconds: 5) { devices.androidApp?.isShowing == true }
        let dialog = try present(devices.androidApp, "Your Android App didn't open")
        await settle(devices.window)
        let focus = gtk_root_get_focus(cast(devices.window))
        try require(
            hasFocus(inside: dialog.dialog),
            "Your Android App opened with the focus on \(androidAppFocusName(focus, dialog))")
        let name = try present(
            focus.flatMap { androidAppSpokenName($0, dialog) },
            "Your Android App opened with the focus on \(androidAppFocusName(focus, dialog))")
        let focused = heard.filter { $0.type == "object:state-changed:focused" && $0.detail1 == 1 }
        try require(
            focused.contains { $0.name == name },
            "as Your Android App opened with the focus on “\(name)”, screen readers heard the focus go to "
                + "\(focused.map { "\($0.role) “\($0.name)”" })")
        return (dialog, "it opened with the focus on “\(name)”, which screen readers heard")
    }

    /// Its title and paragraphs, in order, the code in them in monospace, each snippet the core's,
    /// in a code view nothing can be typed in, More on reqly.net's address, and Release Builds Too
    /// closed.
    private func checkAndroidAppWords(_ dialog: AndroidAppDialog) throws -> String {
        let title = string(adw_dialog_get_title(cast(dialog.dialog))) ?? ""
        try require(title == AndroidAppWords.title, "the dialog is called \(title)")
        let labels = allWidgets(under: dialog.dialog).filter {
            g_type_check_instance_is_a(cast($0), gtk_label_get_type()) != 0
        }
        let texts = labels.compactMap { string(gtk_label_get_text(cast($0))) }
        let expected = [
            AndroidAppWords.intro, AndroidAppWords.configTitle, AndroidAppWords.config,
            AndroidAppWords.manifestTitle, AndroidAppWords.manifest, AndroidAppWords.runTitle, AndroidAppWords.run,
            AndroidAppWords.existingConfig, AndroidAppWords.releaseTitle, AndroidAppWords.release,
            AndroidAppWords.pins, AndroidAppWords.more,
        ].map(AndroidAppWords.plain)
        var next = expected.startIndex
        for text in texts where next < expected.endIndex && text == expected[next] {
            next += 1
        }
        try require(
            next == expected.endIndex,
            "the dialog doesn't say “\(next < expected.endIndex ? expected[next] : "")” in its place: it says "
                + texts.filter { !$0.isEmpty }.joined(separator: " | "))
        let saveIt = labels.first {
            string(gtk_label_get_text(cast($0))) == AndroidAppWords.plain(AndroidAppWords.config)
        }
        let markup = saveIt.flatMap { string(gtk_label_get_label(cast($0))) } ?? ""
        try require(
            markup.contains("<tt>\(AndroidAppConfig.path)</tt>"), "the config's path isn't in monospace: \(markup)")
        for snippet in AndroidAppWords.Snippet.allCases {
            let code = try present(dialog.codes[snippet], "the dialog has no \(snippet.name)")
            try require(code.shownText == snippet.text, "\(snippet.name) shows \(code.shownText)")
            try require(
                gtk_text_view_get_editable(cast(code.view)) == 0 && gtk_text_view_get_monospace(cast(code.view)) != 0,
                "\(snippet.name) can be typed in, or isn't in monospace")
        }
        let link = string(gtk_link_button_get_uri(cast(dialog.moreLink))) ?? ""
        try require(link == AndroidAppConfig.help.absoluteString, "More on reqly.net goes to \(link)")
        try require(
            adw_expander_row_get_expanded(cast(dialog.releaseRow)) == 0, "Release Builds Too is open at first")
        return "“\(title)”, its \(expected.count) headings and paragraphs in order, the path in monospace, "
            + "each snippet the core's, read-only, More on reqly.net to \(link), Release Builds Too closed"
    }

    /// Each Copy, by the keyboard, puts exactly its snippet on the clipboard and says "Copied" in a
    /// toast over the dialog: the config's and the attribute's, then, with Release Builds Too opened
    /// by the keyboard, the release builds'.
    private func checkAndroidAppCopies(_ dialog: AndroidAppDialog, in devices: DevicesWindow) async throws -> String {
        let clipboard = gdk_display_get_clipboard(gdk_display_get_default())
        for snippet in AndroidAppWords.Snippet.allCases {
            if snippet == .releaseBuilds {
                let header = try present(
                    allWidgets(under: dialog.releaseRow).first {
                        g_type_check_instance_is_a(cast($0), adw_action_row_get_type()) != 0
                    }, "Release Builds Too has no row to open it by")
                gtk_widget_grab_focus(header)
                await settle(devices.window)
                try FakeInput.press("space", in: devices.window)
                try await until("Release Builds Too to open", seconds: 5) {
                    adw_expander_row_get_expanded(cast(dialog.releaseRow)) != 0
                        && dialog.copyButtons[.releaseBuilds].map { gtk_widget_get_mapped($0) != 0 } == true
                }
                await settle(devices.window)
            }
            let copy = try present(dialog.copyButtons[snippet], "\(snippet.name) has no Copy")
            gdk_clipboard_set_text(clipboard, "Not copied yet")
            gtk_widget_grab_focus(copy)
            await settle(devices.window)
            try FakeInput.press("space", in: devices.window)
            try await until("\(snippet.copy) to copy it", seconds: 5) { self.copiedWords() == snippet.text }
            try await until("“Copied”") { self.toastWords(in: dialog.dialog).contains("Copied") }
        }
        return "each Copy, by the keyboard, copied its snippet exactly, with “Copied”; Release Builds Too opened "
            + "by the keyboard"
    }

    /// What screen readers call the dialog, each code view and each Copy, and the links' and
    /// expander's roles, with Release Builds Too open.
    private func checkAndroidAppNames(_ dialog: AndroidAppDialog) async throws -> String {
        let tree = try await AccessibilityTree.read(depth: 60, children: 60)
        let shown = tree.subtree { $0.role == "dialog" && $0.name == AndroidAppWords.title }
        let top = try present(
            shown.first,
            "screen readers have no dialog “\(AndroidAppWords.title)”: "
                + tree.nodes.filter { $0.role == "dialog" }.map { $0.line.trimmingCharacters(in: .whitespaces) }
                .joined(separator: " | "))
        try require(
            top.description == AndroidAppWords.intro, "screen readers describe the dialog as “\(top.description)”")
        var heard: [String] = []
        for snippet in AndroidAppWords.Snippet.allCases {
            let code = shown.first { $0.name == snippet.name && ["text", "entry"].contains($0.role) }
            try require(
                code != nil,
                "screen readers have no code “\(snippet.name)”: "
                    + shown.filter { $0.name == snippet.name }.map(\.line).joined(separator: " | "))
            let copy = shown.first { $0.name == snippet.copy && ["button", "push button"].contains($0.role) }
            try require(copy != nil, "screen readers have no button “\(snippet.copy)”")
            heard.append("\(code!.role) “\(snippet.name)”, button “\(snippet.copy)”")
        }
        let link = shown.first { $0.name == AndroidAppWords.more }
        try require(link?.role == "link", "screen readers have More on reqly.net as \(link?.line ?? "nothing")")
        return "screen readers hear the dialog “\(top.name)”, described by its first paragraph, "
            + heard.joined(separator: ", ") + ", and the link “\(AndroidAppWords.more)”"
    }

    /// Pictures in light and dark, at 880 pixels, from the top, then at the end with Release
    /// Builds Too open; then at 360, where the dialog fits, and the code that's too wide scrolls
    /// sideways.
    private func checkAndroidAppPictures(_ dialog: AndroidAppDialog, in devices: DevicesWindow) async throws
        -> String
    {
        let scroll = try androidAppScroll(dialog)
        // Once the copies' toast has gone, which would cover the page.
        try await until("“Copied” to go", seconds: 10) { self.toastWords(in: dialog.dialog).isEmpty }
        var said: [String] = []
        for width in [Int32(880), 360] {
            try await resizeWindow(devices.window, to: width)
            let fits = androidAppFits(dialog)
            try require(fits.fits, "at \(width) pixels, Your Android App needs \(fits.needs) of \(fits.has)")
            gtk_adjustment_set_value(scroll, 0)
            await settle(devices.window)
            said.append(
                try await picturesInBothStyles(
                    of: devices.window, settling: devices.window, "android-app-\(width)"))
            gtk_adjustment_set_value(scroll, gtk_adjustment_get_upper(scroll) - gtk_adjustment_get_page_size(scroll))
            await settle(devices.window)
            said.append(
                try await picturesInBothStyles(
                    of: devices.window, settling: devices.window, "android-app-\(width)-end"))
        }
        // At 360, what doesn't fit scrolls sideways, rather than being cut off.
        var sideways: [String] = []
        for snippet in AndroidAppWords.Snippet.allCases {
            guard let code = dialog.codes[snippet] else { continue }
            var horizontal = GTK_POLICY_NEVER
            var vertical = GTK_POLICY_NEVER
            gtk_scrolled_window_get_policy(cast(code.widget), &horizontal, &vertical)
            let across = gtk_scrolled_window_get_hadjustment(cast(code.widget))
            let isWider = gtk_adjustment_get_upper(across) > gtk_adjustment_get_page_size(across) + 0.5
            try require(
                !isWider || horizontal != GTK_POLICY_NEVER, "at 360 pixels, \(snippet.name) is cut off at its side")
            if isWider {
                sideways.append(snippet.name)
            }
        }
        try await resizeWindow(devices.window, to: 880)
        gtk_adjustment_set_value(scroll, 0)
        return said.joined(separator: "; ") + "; at 360 pixels it fits, and "
            + (sideways.isEmpty ? "no code is wider" : sideways.joined(separator: ", ") + " scroll sideways")
    }

    /// The scroller of the dialog's page.
    private func androidAppScroll(_ dialog: AndroidAppDialog) throws -> UnsafeMutablePointer<GtkAdjustment> {
        let scroller = try present(
            allWidgets(under: dialog.page).first {
                g_type_check_instance_is_a(cast($0), gtk_scrolled_window_get_type()) != 0
            }, "the dialog's page has no scroller")
        return try present(gtk_scrolled_window_get_vadjustment(cast(scroller)), "the dialog's page doesn't scroll")
    }

    /// Whether the dialog's content fits its width: what it needs, and what it has.
    private func androidAppFits(_ dialog: AndroidAppDialog) -> (fits: Bool, needs: Int32, has: Int32) {
        guard let content = adw_dialog_get_child(cast(dialog.dialog)) else { return (false, 0, 0) }
        var minimum: Int32 = 0
        gtk_widget_measure(content, GTK_ORIENTATION_HORIZONTAL, -1, &minimum, nil, nil, nil)
        let width = gtk_widget_get_width(content)
        return (minimum <= width && width > 0, minimum, width)
    }

    /// What screen readers call `widget`, in the dialog, if it's one of its own that takes the
    /// focus.
    private func androidAppSpokenName(_ widget: Widget, _ dialog: AndroidAppDialog) -> String? {
        for snippet in AndroidAppWords.Snippet.allCases {
            if dialog.codes[snippet]?.view == widget {
                return snippet.name
            }
            if dialog.copyButtons[snippet] == widget {
                return snippet.copy
            }
        }
        return widget == dialog.moreLink ? AndroidAppWords.more : nil
    }

    private func androidAppFocusName(_ focus: Widget?, _ dialog: AndroidAppDialog) -> String {
        guard let focus else { return "nothing" }
        if let name = androidAppSpokenName(focus, dialog) {
            return "“\(name)”"
        }
        let isButton = g_type_check_instance_is_a(cast(focus), gtk_button_get_type()) != 0
        let label = isButton ? string(gtk_button_get_label(cast(focus))) : nil
        return typeName(raw(focus)) + (label.map { " “\($0)”" } ?? "")
    }
}
