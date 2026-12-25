import CGtk
import CoreInterface
import DeviceBridge
import Foundation
import GtkBinding

extension SelfCheck {
    /// Your Android App…: opened by the keyboard from the Android Emulators page, after the note
    /// that says your own apps can, and from the Phones and Tablets page, beside its line, under the
    /// setup code for a documentation address, as devices on the network are never allowed here.
    /// Its words in order, their code on one line, its three Copy buttons' clipboard text, the
    /// core's own, each said with a toast of its own, the names screen readers hear and the step's
    /// words they hear with each, and the focus they hear go in as it opens, each time; Release
    /// Builds Too closed and the page at its top, each time, and, opened by a click at the page's
    /// bottom edge, scrolled into view; pictures in light and dark, at 880
    /// pixels, at 360, the narrowest, where it fits and its code scrolls sideways, and at 360 by
    /// 294, the window's smallest; Escape and Ctrl+W close it, the focus back on the button that
    /// opened it, or, once that has hidden, on Allow Devices on This Network.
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
        let closed = try await checkAndroidAppHeardClosed(dialog)
        let copies = try await checkAndroidAppCopies(dialog, in: devices)
        let names = try await checkAndroidAppNames(dialog)
        let pictures = try await checkAndroidAppPictures(dialog, in: devices)

        // Left scrolled to its end, so opening it again shows whether it starts from its top.
        let scroll = try androidAppScroll(dialog)
        gtk_adjustment_set_value(scroll, gtk_adjustment_get_upper(scroll) - gtk_adjustment_get_page_size(scroll))
        await settle(devices.window)
        let down = gtk_adjustment_get_value(scroll)
        try require(down > 0, "at 880 pixels, Your Android App doesn't scroll down")
        try FakeInput.press("Escape", in: devices.window)
        try await until("Escape to close Your Android App", seconds: 5) {
            !dialog.isShowing && gtk_widget_get_parent(dialog.dialog) == nil
        }
        await settle(devices.window)
        let focus = gtk_root_get_focus(cast(devices.window))
        try require(focus == button, "once Escape closed it, the focus is on \(androidAppFocusName(focus, dialog))")
        note(
            "from Android Emulators, after “\(before)”, by the keyboard: \(heard); \(words); \(closed); \(copies); "
                + "\(names); \(pictures); Escape closed it, scrolled \(Int(down)) pixels down, the focus back on "
                + "Your Android App…")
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

        // Android Emulators made it, in this Devices window, and left it scrolled down, with
        // Release Builds Too open.
        let kept = devices.androidApp
        let (dialog, heard) = try await openAndroidApp(by: button, in: devices)
        try require(kept != nil && kept === dialog, "Phones and Tablets opened another dialog")
        try require(
            adw_expander_row_get_expanded(cast(dialog.releaseRow)) == 0,
            "opened again, Release Builds Too is still open")
        let top = gtk_adjustment_get_value(try androidAppScroll(dialog))
        try require(top == 0, "opened again, the page is scrolled \(top) down")
        let clicked = try await checkAndroidAppReleaseByClick(dialog, in: devices)
        try FakeInput.press("Control_L", "w", in: devices.window)
        try await until("Ctrl+W to close Your Android App", seconds: 5) {
            !dialog.isShowing && gtk_widget_get_parent(dialog.dialog) == nil
        }
        await settle(devices.window)
        try require(app.devicesWindow === devices, "Ctrl+W in Your Android App closed the Devices window")
        let focus = gtk_root_get_focus(cast(devices.window))
        try require(focus == button, "once Ctrl+W closed it, the focus is on \(androidAppFocusName(focus, dialog))")

        // Opened again, and Set Up a Device hides while it shows, as when the refresh finds no
        // address: once it closes, the focus is on Allow Devices on This Network, which shows.
        gtk_widget_grab_focus(button)
        await settle(devices.window)
        try FakeInput.press("space", in: devices.window)
        try await until("Your Android App to open again", seconds: 5) {
            dialog.isShowing && hasFocus(inside: dialog.dialog)
        }
        var noAddress = state
        noAddress.devices?.addresses = []
        phones.preview(noAddress)
        await settle(devices.window)
        try require(
            gtk_widget_get_mapped(button) == 0 && gtk_widget_get_visible(phones.setUpGroup) == 0,
            "with no address, Your Android App… still shows")
        try FakeInput.press("Escape", in: devices.window)
        try await until("Escape to close Your Android App", seconds: 5) {
            !dialog.isShowing && gtk_widget_get_parent(dialog.dialog) == nil
        }
        await settle(devices.window)
        let shown = gtk_root_get_focus(cast(devices.window))
        try require(
            shown.map { $0 == phones.allowRow || gtk_widget_is_ancestor($0, phones.allowRow) != 0 } == true,
            "once it closed with Your Android App… hidden, the focus is on \(androidAppFocusName(shown, dialog))")
        note(
            "from Phones and Tablets, beside “\(row.title)”, after the certificate's row: \(wide); at 360 pixels, "
                + "under its line: \(narrow); the same dialog opened again, from its top, Release Builds Too "
                + "closed, \(heard); \(clicked); Ctrl+W closed it, the Devices window still open, the focus back on Your "
                + "Android App…; opened again and Set Up a Device hidden, Escape left the focus on "
                + "“\(DeviceWords.allowTitle)”")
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
            AndroidAppWords.manifestTitle, AndroidAppWords.manifest, AndroidAppWords.cleartext,
            AndroidAppWords.runTitle, AndroidAppWords.run, AndroidAppWords.existingConfig,
            AndroidAppWords.releaseTitle, AndroidAppWords.release, AndroidAppWords.pins, AndroidAppWords.more,
        ].map(AndroidAppWords.shown)
        var next = expected.startIndex
        for text in texts where next < expected.endIndex && text == expected[next] {
            next += 1
        }
        try require(
            next == expected.endIndex,
            "the dialog doesn't say “\(next < expected.endIndex ? expected[next] : "")” in its place: it says "
                + texts.filter { !$0.isEmpty }.joined(separator: " | "))
        let saveIt = labels.first {
            string(gtk_label_get_text(cast($0))) == AndroidAppWords.shown(AndroidAppWords.config)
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
                let header = dialog.releaseHeader
                try require(
                    g_type_check_instance_is_a(cast(header), adw_action_row_get_type()) != 0,
                    "Release Builds Too has no row to open it by")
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
            // The toasts that show already, such as the copy before's, which this one's replaces.
            let before = Set(androidAppToasts(dialog))
            try FakeInput.press("space", in: devices.window)
            try await until("\(snippet.copy) to copy it", seconds: 5) { self.copiedWords() == snippet.text }
            try await until("“Copied” from \(snippet.copy)") {
                self.androidAppToasts(dialog).contains {
                    !before.contains($0) && self.toastWords(in: $0).contains("Copied")
                }
            }
        }
        return "each Copy, by the keyboard, copied its snippet exactly, with a “Copied” of its own; Release Builds "
            + "Too opened by the keyboard"
    }

    /// The toasts that show over the dialog, or go.
    private func androidAppToasts(_ dialog: AndroidAppDialog) -> [Widget] {
        allWidgets(under: dialog.dialog).filter { typeName(raw($0)) == "AdwToastWidget" }
    }

    /// What screen readers call the dialog, each code view, described by its step's words, and
    /// each Copy, the link, described by the note over it, and Release Builds Too, described by
    /// its warning, with it open.
    private func checkAndroidAppNames(_ dialog: AndroidAppDialog) async throws -> String {
        let shown = try await androidAppHeard()
        let top = shown[0]
        try require(
            top.description == AndroidAppWords.intro, "screen readers describe the dialog as “\(top.description)”")
        let steps: [AndroidAppWords.Snippet: String] = [
            .config: AndroidAppWords.config, .manifestAttribute: AndroidAppWords.manifest,
            .releaseBuilds: AndroidAppWords.release,
        ]
        var heard: [String] = []
        for snippet in AndroidAppWords.Snippet.allCases {
            let code = try present(
                shown.first { $0.name == snippet.name && ["text", "entry"].contains($0.role) },
                "screen readers have no code “\(snippet.name)”: "
                    + shown.filter { $0.name == snippet.name }.map(\.line).joined(separator: " | "))
            // Described by its step's paragraph, which GTK 4.14 gives screen readers as the relation,
            // as the rules' rows are.
            let step = AndroidAppWords.shown(steps[snippet]!)
            try require(
                code.relations["described-by"] == [step],
                "screen readers have “\(snippet.name)” described by \(code.relations["described-by"] ?? [])")
            let copy = shown.first { $0.name == snippet.copy && ["button", "push button"].contains($0.role) }
            try require(copy != nil, "screen readers have no button “\(snippet.copy)”")
            heard.append("\(code.role) “\(snippet.name)”, described by its step, button “\(snippet.copy)”")
        }
        let link = shown.first { $0.name == AndroidAppWords.more }
        try require(
            link?.role == "link" && link?.relations["described-by"] == [AndroidAppWords.shown(AndroidAppWords.pins)],
            "screen readers have More on reqly.net as \(link?.line ?? "nothing"), described by "
                + "\(link?.relations["described-by"] ?? [])")
        let release = try androidAppReleaseHeard(in: shown, isOpen: true)
        return "screen readers hear the dialog “\(top.name)”, described by its first paragraph, "
            + heard.joined(separator: ", ") + ", the link “\(AndroidAppWords.more)”, described by the note over "
            + "it, and \(release)"
    }

    /// Before Release Builds Too opens: screen readers hear it described by its warning, and the
    /// note under the manifest attribute and Run a Debug Build's two paragraphs take the focus, so
    /// Tab reaches the words that describe no code.
    private func checkAndroidAppHeardClosed(_ dialog: AndroidAppDialog) async throws -> String {
        let shown = try await androidAppHeard()
        let release = try androidAppReleaseHeard(in: shown, isOpen: false)
        for words in [AndroidAppWords.cleartext, AndroidAppWords.run, AndroidAppWords.existingConfig] {
            let label = shown.first { $0.role == "label" && $0.name == AndroidAppWords.shown(words) }
            try require(
                label?.has("focusable") == true,
                "screen readers have “\(AndroidAppWords.plain(words))” as \(label?.line ?? "nothing")")
        }
        return "with Release Builds Too closed, screen readers hear \(release), and the manifest's note and Run a "
            + "Debug Build's two paragraphs, which take the focus"
    }

    /// What screen readers have of the dialog, the dialog itself first, named by its title.
    private func androidAppHeard() async throws -> [AccessibilityTree.Node] {
        let tree = try await AccessibilityTree.read(depth: 60, children: 60)
        let shown = tree.subtree { $0.role == "dialog" && $0.name == AndroidAppWords.title }
        try require(
            !shown.isEmpty,
            "screen readers have no dialog “\(AndroidAppWords.title)”: "
                + tree.nodes.filter { $0.role == "dialog" }.map { $0.line.trimmingCharacters(in: .whitespaces) }
                .joined(separator: " | "))
        return shown
    }

    /// Release Builds Too as screen readers have it, open or closed: what takes the focus,
    /// described by its warning.
    private func androidAppReleaseHeard(in shown: [AccessibilityTree.Node], isOpen: Bool) throws -> String {
        let warning = AndroidAppWords.shown(AndroidAppWords.release)
        let start = shown.firstIndex { $0.name == AndroidAppWords.releaseTitle } ?? shown.endIndex
        let around = shown[start...].prefix(8).map { $0.line.trimmingCharacters(in: .whitespaces) }
        let named = shown.filter { $0.name == AndroidAppWords.releaseTitle && $0.has("focusable") }
        let header = try present(
            named.first { $0.description == warning } ?? named.first,
            "screen readers have no Release Builds Too that takes the focus: \(around.joined(separator: " | "))")
        try require(
            header.description == warning && header.has("expanded") == isOpen,
            "screen readers have Release Builds Too, \(isOpen ? "open" : "closed"), as "
                + around.joined(separator: " | "))
        return "\(header.role) “\(header.name)”, \(isOpen ? "expanded" : "not expanded"), described by its warning"
    }

    /// Release Builds Too, opened by a click with the page scrolled to its end, where it's at the
    /// page's bottom edge: the page scrolls until the release builds config is in view, with
    /// nothing else, such as the keyboard's focus, to scroll it there.
    private func checkAndroidAppReleaseByClick(_ dialog: AndroidAppDialog, in devices: DevicesWindow)
        async throws -> String
    {
        let scroller = try androidAppScroller(dialog)
        let scroll = try androidAppScroll(dialog)
        gtk_adjustment_set_value(scroll, gtk_adjustment_get_upper(scroll) - gtk_adjustment_get_page_size(scroll))
        await settle(devices.window)
        let before = gtk_adjustment_get_value(scroll)
        let name = AndroidAppWords.Snippet.releaseBuilds.name
        let code = try present(dialog.codes[.releaseBuilds], "the dialog has no \(name)")
        try FakeInput.click(dialog.releaseHeader)
        try await until("a click to open Release Builds Too", seconds: 5) {
            adw_expander_row_get_expanded(cast(dialog.releaseRow)) != 0
        }
        try await until("\(name) to scroll into view", seconds: 5) { self.isInView(code.widget, in: scroller) }
        await settle(devices.window)
        try require(
            isInView(code.widget, in: scroller), "once Release Builds Too opened by a click, \(name) is out of view")
        let after = gtk_adjustment_get_value(scroll)
        return "a click opened Release Builds Too at the page's end, scrolled \(Int(before)) pixels down, and the "
            + "page scrolled to \(Int(after)), its config in view"
    }

    /// Whether all of `widget` shows in `scroller`'s view.
    private func isInView(_ widget: Widget, in scroller: Widget) -> Bool {
        var bounds = graphene_rect_t()
        guard gtk_widget_get_mapped(widget) != 0, gtk_widget_compute_bounds(widget, scroller, &bounds) != 0 else {
            return false
        }
        return bounds.size.height > 0 && bounds.origin.y >= -0.5
            && bounds.origin.y + bounds.size.height <= Float(gtk_widget_get_height(scroller)) + 0.5
    }

    /// Pictures in light and dark, at 880 pixels, from the top, then at the end with Release
    /// Builds Too open; then at 360, where the dialog fits, and the code that's too wide scrolls
    /// sideways; then at the window's smallest size, 360 by 294, where its page scrolls and its
    /// close button shows. At each width, the code in the words is on one line.
    private func checkAndroidAppPictures(_ dialog: AndroidAppDialog, in devices: DevicesWindow) async throws
        -> String
    {
        let scroll = try androidAppScroll(dialog)
        // Once the copies' toast has gone, which would cover the page.
        try await until("“Copied” to go", seconds: 10) { self.toastWords(in: dialog.dialog).isEmpty }
        let existing = try present(
            allWidgets(under: dialog.page).first {
                g_type_check_instance_is_a(cast($0), gtk_label_get_type()) != 0
                    && string(gtk_label_get_text(cast($0))) == AndroidAppWords.shown(AndroidAppWords.existingConfig)
            }, "the dialog has no note on a config of your app's own")
        // The code in it, as the label shows it.
        let inline = [AndroidAppConfig.userCertificates, "<debug-overrides>"]
        var said: [String] = []
        for width in [Int32(880), 360] {
            try await resizeWindow(devices.window, to: width)
            let fits = androidAppFits(dialog)
            try require(fits.fits, "at \(width) pixels, Your Android App needs \(fits.needs) of \(fits.has)")
            for code in inline {
                try require(
                    isOnOneLine(AndroidAppWords.shown("`\(code)`"), in: existing),
                    "at \(width) pixels, \(code) breaks across two lines")
            }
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
        let smallest = try await checkAndroidAppAtSmallest(dialog, in: devices)
        try await resizeWindow(devices.window, to: 880)
        return said.joined(separator: "; ") + "; at 360 pixels it fits, "
            + (sideways.isEmpty ? "no code is wider" : sideways.joined(separator: ", ") + " scroll sideways")
            + ", and at both widths \(inline.joined(separator: " and ")) are each on "
            + "one line; \(smallest)"
    }

    /// At the Devices window's smallest size, 360 by 294: the dialog fits, its page scrolls, and its
    /// close button shows in the window; pictures in light and dark.
    private func checkAndroidAppAtSmallest(_ dialog: AndroidAppDialog, in devices: DevicesWindow) async throws
        -> String
    {
        var least: (width: Int32, height: Int32) = (0, 0)
        gtk_widget_get_size_request(devices.window, &least.width, &least.height)
        gtk_window_set_default_size(cast(devices.window), least.width, least.height)
        // GTK keeps the window on the screen, inside the shadow's margin.
        try await until("the window to be \(least.width) by \(least.height) pixels", seconds: 5) {
            let width = gtk_widget_get_width(devices.window)
            let height = gtk_widget_get_height(devices.window)
            return width <= least.width + 1 && width > least.width - 20 && height <= least.height + 1
                && height > least.height - 20
        }
        await settle(devices.window)
        let size = "\(least.width) by \(least.height) pixels"
        let fits = androidAppFits(dialog)
        try require(fits.fits, "at \(size), Your Android App needs \(fits.needs) of \(fits.has)")
        let scroll = try androidAppScroll(dialog)
        let page = gtk_adjustment_get_page_size(scroll)
        try require(
            page > 0 && gtk_adjustment_get_upper(scroll) > page,
            "at \(size), Your Android App's page doesn't scroll: \(page) of \(gtk_adjustment_get_upper(scroll))")
        let close = try present(
            allWidgets(under: dialog.dialog).first {
                g_type_check_instance_is_a(cast($0), gtk_button_get_type()) != 0
                    && gtk_widget_has_css_class($0, "close") != 0
            }, "Your Android App has no close button")
        var bounds = graphene_rect_t()
        let isPlaced = gtk_widget_compute_bounds(close, devices.window, &bounds) != 0
        let height = Float(gtk_widget_get_height(devices.window))
        try require(
            gtk_widget_get_mapped(close) != 0 && isPlaced && bounds.origin.y >= 0
                && bounds.origin.y + bounds.size.height <= height && bounds.size.height > 0,
            "at \(size), Your Android App's close button doesn't show: at \(bounds.origin.y), "
                + "\(bounds.size.height) high, in \(height)")
        gtk_adjustment_set_value(scroll, 0)
        await settle(devices.window)
        let pictures = try await picturesInBothStyles(
            of: devices.window, settling: devices.window, "android-app-\(least.width)x\(least.height)")
        return "at \(size), the smallest, it fits, its page scrolls (\(Int(page)) of "
            + "\(Int(gtk_adjustment_get_upper(scroll))) pixels shown) and its close button shows: \(pictures)"
    }

    /// Whether `code`, in `label`'s words, is on one line of it, as the label is laid out now.
    private func isOnOneLine(_ code: String, in label: Widget) -> Bool {
        guard let layout = gtk_label_get_layout(cast(label)), let text = string(pango_layout_get_text(layout)),
            let range = text.range(of: code)
        else { return false }
        let start = Int32(text.utf8.distance(from: text.startIndex, to: range.lowerBound))
        let end = Int32(text.utf8.distance(from: text.startIndex, to: range.upperBound))
        for index in 0..<pango_layout_get_line_count(layout) {
            guard let line = pango_layout_get_line_readonly(layout, index) else { continue }
            if line.pointee.start_index > start && line.pointee.start_index < end {
                return false
            }
        }
        return true
    }

    /// The scroller of the dialog's page.
    private func androidAppScroller(_ dialog: AndroidAppDialog) throws -> Widget {
        try present(
            allWidgets(under: dialog.page).first {
                g_type_check_instance_is_a(cast($0), gtk_scrolled_window_get_type()) != 0
            }, "the dialog's page has no scroller")
    }

    /// How far the dialog's page is scrolled down.
    private func androidAppScroll(_ dialog: AndroidAppDialog) throws -> UnsafeMutablePointer<GtkAdjustment> {
        let scroller = try androidAppScroller(dialog)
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
