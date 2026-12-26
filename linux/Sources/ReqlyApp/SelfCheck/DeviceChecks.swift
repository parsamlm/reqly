import CGtk
import Capture
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

extension SelfCheck {
    /// The Devices window, the question when a device asks, the devices' status note, and devices
    /// in the sidebar and the filters. Devices on the network are never allowed: the setup code is
    /// a preview for a documentation address, the devices that ask are made-up events, and the
    /// sidebar's devices are made-up sidebar events, or Mac 1.0.reqly's emulator.
    static let devicesParts: [Part] = [
        Part(name: "devices", seconds: 240) { try await $0.checkDevices() }
    ]

    func checkDevices() async throws {
        try await closeLeftovers()
        _ = try await emptyTheList()
        try await withoutComplaints("the Devices window") { try await checkDevicesWindow() }
        try await withoutComplaints("Allow Devices on This Network") { try await checkAllowSwitch() }
        try await withoutComplaints("a device you let in") { try await checkKnownDevice() }
        try await withoutComplaints("the setup code") { try await checkSetupCode() }
        try await withoutComplaints("the focus as the window narrows") { try await checkDevicesFocusAsItNarrows() }
        try await withoutComplaints("a device that asks") { try await checkDeviceQuestion() }
        try await withoutComplaints("a question whose device stops waiting") { try await checkQuestionFollows() }
        try await withoutComplaints("Waiting for You") { try await checkWaitingInDevices() }
        try await withoutComplaints("the devices' status note") { try await checkDevicesNote() }
        try await withoutComplaints("a device's traffic coming and going") { try await checkSidebarDevices() }
        try await withoutComplaints("Rename…") { try await checkRenameDevice() }
        try await closeDevicesWindow()
    }

    // MARK: - The window

    /// The Devices window, opened from Devices, or made now, with its page.
    func openDevicesWindow(on page: DevicesWindow.Page = .phones) async throws -> DevicesWindow {
        if app.devicesWindow == nil {
            activate("devices")
        }
        try await until("the Devices window") {
            app.devicesWindow.map { gtk_widget_get_mapped($0.window) != 0 } ?? false
        }
        let devices = try present(app.devicesWindow, "there's no Devices window")
        devices.present(on: page)
        await settle(devices.window)
        return devices
    }

    func closeDevicesWindow() async throws {
        guard let devices = app.devicesWindow else { return }
        gtk_window_close(cast(devices.window))
        try await until("the Devices window to close", seconds: 5) { app.devicesWindow == nil }
        await settle()
    }

    /// With devices off: the switch off, no setup code, nothing let in yet, and ufw's row hidden,
    /// as Docker has no ufw; then pictures.
    private func checkDevicesWindow() async throws {
        let devices = try await openDevicesWindow()
        let phones = devices.phones
        let title = string(gtk_window_get_title(cast(devices.window))) ?? ""
        try require(title == "Devices", "the window is called \(title)")
        try require(devices.page == .phones, "the window opened on \(devices.page)")
        try await until("the devices to be read") { phones.shown.devices != nil }
        try require(adw_switch_row_get_active(cast(phones.allowRow)) == 0, "devices on the network are allowed")
        try require(
            gtk_widget_get_visible(phones.setUpGroup) == 0 && gtk_widget_get_visible(phones.noNetworkGroup) == 0,
            "with devices off, the setup code or the no-network line shows")
        try require(
            gtk_widget_get_visible(phones.knownEmptyRow) != 0, "“The devices you let in show up here.” is hidden")
        try require(gtk_widget_get_visible(phones.ufwRow) == 0, "ufw's row shows, with devices off")
        let pictures = try await picturesInBothStyles(of: devices.window, settling: devices.window, "devices-phones")
        let fits = contentFits(devices.window)
        try require(fits.fits, "the window's content needs \(fits.needs) pixels of \(fits.has)")
        gtk_widget_grab_focus(phones.allowRow)
        try FakeInput.press("Control_L", "w", in: devices.window)
        try await until("Ctrl+W to close the Devices window", seconds: 5) { app.devicesWindow == nil }
        try require(window.isShowing, "Ctrl+W in the Devices window closed the live window")
        note("the Devices window: \(title), on Phones and Tablets, devices off, Ctrl+W closed it; \(pictures)")
    }

    /// Allow Devices on This Network clicked on, then off, while Reqly doesn't capture, so nothing
    /// listens beyond loopback meanwhile: the switch goes straight to each, never back while the
    /// live session turns devices on or off, the setting is saved, and with devices allowed the
    /// page shows the setup code, or, with no network, as here, that this computer isn't on one.
    private func checkAllowSwitch() async throws {
        let wasCapturing = model.isCapturing
        if wasCapturing {
            await model.setCapturing(false)
        }
        try require(!model.isCapturing, "Reqly still captures, so devices allowed would be listened for")
        let session = try await session()
        let devices = try await openDevicesWindow()
        let phones = devices.phones
        try await until("the devices to be read") { phones.shown.devices != nil }
        try require(adw_switch_row_get_active(cast(phones.allowRow)) == 0, "devices on the network are allowed")
        let seen = Turns()
        let handler = connect(phones.allowRow, "notify::active") {
            seen.values.append(adw_switch_row_get_active(cast(phones.allowRow)) != 0)
        }
        defer { g_signal_handler_disconnect(raw(phones.allowRow), handler) }
        var shown = ""
        do {
            try FakeInput.click(phones.allowRow)
            try await until("devices on the network to be allowed", seconds: 10) {
                model.devices?.allowsNetworkDevices == true
            }
            await settle(devices.window)
            try require(!model.isCapturing, "Reqly started capturing with devices allowed")
            try require(seen.values == [true], "turned on, the switch went \(seen.values)")
            try require(model.settings.allowsNetworkDevices, "devices allowed wasn't saved")
            let setUp = gtk_widget_get_visible(phones.setUpGroup) != 0
            try require(
                setUp || gtk_widget_get_visible(phones.noNetworkGroup) != 0,
                "with devices allowed, neither the setup code nor the no-network line shows")
            shown = setUp ? "the setup code" : "“\(DeviceWords.noNetwork)”"
            try FakeInput.click(phones.allowRow)
            try await until("devices on the network to be turned away", seconds: 10) {
                model.devices?.allowsNetworkDevices == false
            }
            await settle(devices.window)
            try require(seen.values == [true, false], "turned on and off, the switch went \(seen.values)")
            try require(!model.settings.allowsNetworkDevices, "devices turned away wasn't saved")
        } catch {
            // Never left on, whatever failed.
            try? model.changeSettings { $0.allowsNetworkDevices = false }
            model.devicesChanged(await session.setAllowsNetworkDevices(false))
            throw error
        }
        if wasCapturing {
            await model.setCapturing(true)
        }
        note(
            "Allow Devices on This Network, not capturing: clicked on, the switch went straight on, saved, and "
                + "\(shown) showed; clicked off, straight off, saved")
    }

    /// A device you let in, from a devices file read again: its name, its addresses, and Forget,
    /// which forgets it, and saves that.
    private func checkKnownDevice() async throws {
        let session = try await session()
        let devices = try await openDevicesWindow()
        devices.pausesRefresh = true
        defer { devices.pausesRefresh = false }
        let file = model.folders.devicesFile
        let id = "mac:aa:bb:cc:dd:ee:ff"
        try Data(
            #"{"version":1,"known":[{"id":"\#(id)","address":"192.0.2.7"}],"names":{"\#(id)":"Test Phone"}}"#.utf8
        ).write(to: file)
        model.devicesChanged(await session.openDevices(file, allowsNetworkDevices: false))
        let phones = devices.phones
        try await until("the device let in to show") { phones.shown.devices?.known.count == 1 }
        await settle(devices.window)
        let rows = actionRows(under: phones.knownGroup).filter { gtk_widget_get_visible($0) != 0 }
        let row = try present(
            rows.first { string(adw_preferences_row_get_title(cast($0))) == "Test Phone" },
            "no row says Test Phone: \(rows.compactMap { string(adw_preferences_row_get_title(cast($0))) })")
        let subtitle = string(adw_action_row_get_subtitle(cast(row))) ?? ""
        try require(subtitle == "192.0.2.7 · aa:bb:cc:dd:ee:ff", "the device's row says \(subtitle)")
        try require(gtk_widget_get_visible(phones.knownEmptyRow) == 0, "the empty line shows beside a device")
        let forget = try present(button(saying: "Forget", under: row), "the device has no Forget")
        let tip = string(gtk_widget_get_tooltip_text(forget)) ?? ""
        try require(tip == DeviceWords.forgetTip, "Forget's tooltip is \(tip)")
        // By the keyboard: the focus goes to the line that says none is let in, as the row goes.
        gtk_widget_grab_focus(forget)
        await settle(devices.window)
        try FakeInput.press("space", in: devices.window)
        try await until("Forget to forget the device") { phones.shown.devices?.known.isEmpty == true }
        await settle(devices.window)
        let focus = gtk_root_get_focus(cast(devices.window))
        try require(
            focus == phones.knownEmptyRow,
            "after Forget, the focus is on \(focus.map { typeName(raw($0)) } ?? "nothing")")
        let saved = try String(contentsOf: file, encoding: .utf8)
        try require(!saved.contains("192.0.2.7"), "the devices file still has the device: \(saved)")
        try await until("the empty line again") { gtk_widget_get_visible(phones.knownEmptyRow) != 0 }
        note(
            "a device let in: “Test Phone”, “\(subtitle)”, then Forget by the keyboard forgot it, saved that, and "
                + "left the focus on the line under it")
    }

    /// The AdwActionRows under `root`.
    func actionRows(under root: Widget) -> [Widget] {
        allWidgets(under: root).filter { g_type_check_instance_is_a(cast($0), adw_action_row_get_type()) != 0 }
    }

    /// A setup code for 192.0.2.1, a documentation address, through the page's preview, as devices
    /// on the network are never allowed here: the code, sharp, named for screen readers, the
    /// address, the capture and HTTPS rows, the proxy settings and ufw's command; at 880, 360, and
    /// 360 pixels with the text at 1.25, the code going over its words when narrow.
    private func checkSetupCode() async throws {
        let devices = try await openDevicesWindow()
        let phones = devices.phones
        devices.pausesRefresh = true
        defer {
            phones.endPreview(devices.phonesState)
            devices.pausesRefresh = false
        }
        var state = devices.phonesState
        state.devices = DevicesState(
            allowsNetworkDevices: true, known: [], waiting: [],
            addresses: [
                SystemParts.Address(interface: "Ethernet", address: "192.0.2.1"),
                SystemParts.Address(interface: "Wi-Fi", address: "192.0.2.2"),
            ])
        // Two devices that wait, one with a long address, whose buttons go under it when narrow.
        state.waiting = [
            DevicesBook.Request(id: "preview-1", address: "192.0.2.61"),
            DevicesBook.Request(id: "preview-2", address: "2001:db8::1234:5678:9abc:def0"),
        ]
        state.isCapturing = false
        state.certificateName = nil
        state.ufwIsOn = true
        state.port = 9191
        phones.preview(state)
        await settle(devices.window)
        let url = "http://192.0.2.1:9191/"
        try require(gtk_widget_get_visible(phones.setUpGroup) != 0, "the setup code doesn't show")
        try require(phones.code.address == url, "the code holds \(phones.code.address ?? "nothing")")
        let shownAddress = string(gtk_label_get_text(cast(phones.code.addressLabel))) ?? ""
        try require(
            shownAddress == url && gtk_label_get_selectable(cast(phones.code.addressLabel)) != 0,
            "the address says \(shownAddress)")
        try require(
            gtk_widget_get_visible(phones.captureRow) != 0, "“Start capturing, so devices can connect.” is hidden")
        let https = string(adw_preferences_row_get_title(cast(phones.httpsRow))) ?? ""
        try require(https == DeviceWords.setUpHTTPS, "the HTTPS row says \(https)")
        let server = string(adw_action_row_get_subtitle(cast(phones.serverRow))) ?? ""
        let port = string(adw_action_row_get_subtitle(cast(phones.portRow))) ?? ""
        try require(server == "192.0.2.1" && port == "9191", "the proxy settings say \(server), \(port)")
        let labels = actionRows(under: phones.proxyGroup).compactMap { string(adw_preferences_row_get_title(cast($0))) }
        try require(labels == ["Server", "Port", "On Wi-Fi"], "the proxy settings' rows are \(labels)")
        let command = string(adw_action_row_get_subtitle(cast(phones.ufwRow))) ?? ""
        try require(
            gtk_widget_get_visible(phones.ufwRow) != 0 && command == "sudo ufw allow 9191/tcp",
            "ufw's row says \(command)")

        // The code: only black and white, whole pixels for each module, its dark ones as many as
        // the code's.
        let file = try picture("devices-code.png")
        let size = try await ownPicture(phones.code.code, to: file)
        let code = try present(QRCode(url), "the address doesn't make a QR code")
        let perModule = phones.code.pixelsPerModule
        let side = (code.size + 2 * QRCard.quietZone) * perModule
        try require(size.width == side && size.height == side, "the code is \(size), not \(side) pixels square")
        let (dark, other) = try Self.darkPixels(in: file)
        let expected = code.modules.joined().filter { $0 }.count * perModule * perModule
        try require(other == 0, "the code has \(other) pixels neither black nor white")
        try require(dark == expected, "the code has \(dark) black pixels, not \(expected)")
        let tree = try await AccessibilityTree.read()
        let image = tree.nodes.first { $0.name == "QR code for \(url)" }
        try require(
            image?.role == "image",
            "screen readers have no image “QR code for \(url)”: \(String(describing: image?.line))")

        let wide = try await picturesInBothStyles(of: devices.window, settling: devices.window, "devices-setup-880")
        var narrow: [String] = []
        for (width, text) in [(Int32(360), 1.0), (360, 1.25)] {
            try await resizeWindow(devices.window, to: width, text: text)
            let fits = contentFits(devices.window)
            try require(
                fits.fits, "at \(width) pixels and text \(text), the content needs \(fits.needs) of \(fits.has)")
            try require(
                gtk_orientable_get_orientation(cast(phones.code.widget)) == GTK_ORIENTATION_VERTICAL,
                "at \(width) pixels, the code isn't over its words")
            try require(
                ["preview-1", "preview-2"].allSatisfy { phones.waitingRow($0)?.isNarrow == true },
                "at \(width) pixels, a waiting device's buttons aren't under its address")
            try require(
                adw_view_switcher_bar_get_reveal(cast(devices.switcherBar)) != 0,
                "at \(width) pixels, the tabs aren't at the bottom")
            narrow.append(
                try await picturesInBothStyles(
                    of: devices.window, settling: devices.window, "devices-setup-\(width)-\(Int(text * 100))"))
        }
        try await resizeWindow(devices.window, to: 880)
        try require(
            gtk_orientable_get_orientation(cast(phones.code.widget)) == GTK_ORIENTATION_HORIZONTAL
                && phones.waitingRow("preview-1")?.isNarrow == false,
            "back at 880 pixels, the code or a waiting device's buttons aren't beside their words")

        // Capturing, with a certificate.
        state.isCapturing = true
        state.certificateName = "Reqly CA"
        phones.preview(state)
        try require(gtk_widget_get_visible(phones.captureRow) == 0, "while capturing, “Start capturing…” shows")
        let certificate = string(adw_preferences_row_get_title(cast(phones.httpsRow))) ?? ""
        try require(
            certificate == "Devices need Reqly's current certificate, “Reqly CA”."
                && gtk_widget_get_visible(phones.setUpHTTPSButton) == 0,
            "with a certificate, the row says \(certificate)")
        note(
            "the setup code for \(url): \(code.size) modules, \(perModule) px each, sharp (\(dark) black pixels, "
                + "none grey), “QR code for \(url)” an image for screen readers; \(wide); "
                + narrow.joined(separator: "; "))
    }

    /// Allow Devices on This Network keeps the keyboard's focus as the window narrows to 520
    /// pixels, past 550 sp, and widens back to 880, as the window's breakpoint hides all it holds
    /// for a frame. On each page, a focus on its tab goes to its tab where the tabs are now, at the
    /// bottom at 520 pixels and back in the header bar at 880, rather than to a page's widget, or
    /// to whichever tab libadwaita gives it to, as it gives the focus to the window's first widget
    /// and moves it on as GTK asked meanwhile: on 1.5, to Android Emulators' tab, the second.
    private func checkDevicesFocusAsItNarrows() async throws {
        let devices = try await openDevicesWindow()
        devices.pausesRefresh = true
        defer {
            devices.pausesRefresh = false
            devices.present(on: .phones)
        }
        let phones = devices.phones
        let focus = { gtk_root_get_focus(cast(devices.window)) }
        try await resizeWindow(devices.window, to: 880)
        gtk_widget_grab_focus(phones.allowRow)
        try await until("Allow Devices on This Network to have the focus", seconds: 3) {
            focus().map { $0 == phones.allowRow || gtk_widget_is_ancestor($0, phones.allowRow) != 0 } == true
        }
        let had = try present(focus(), "nothing has the focus")
        for (pixels, isNarrow) in [(Int32(520), true), (880, false)] {
            try await resizeWindow(devices.window, to: pixels)
            let narrows = adw_application_window_get_current_breakpoint(cast(devices.window)) == devices.narrow
            try require(
                narrows == isNarrow, "at \(pixels) pixels, the window's breakpoint \(narrows ? "applies" : "doesn't")")
            let now = focus()
            try require(
                now == had,
                "at \(pixels) pixels, the \(now.map { typeName(raw($0)) } ?? "nothing") has the focus, not Allow "
                    + "Devices on This Network")
        }

        let pages: [(String, DevicesWindow.Page)] = [
            ("Android Emulators' tab", .emulators), ("Phones and Tablets' tab", .phones),
        ]
        for (name, page) in pages {
            devices.present(on: page)
            await settle(devices.window)
            let tab = try present(DetailsPane.chosenTab(in: devices.switcher), "the header bar shows no chosen tab")
            gtk_widget_grab_focus(tab)
            try await until("\(name) to have the focus", seconds: 3) { focus() == tab }
            for (pixels, isNarrow) in [(Int32(520), true), (880, false)] {
                try await resizeWindow(devices.window, to: pixels)
                let narrows = adw_application_window_get_current_breakpoint(cast(devices.window)) == devices.narrow
                try require(
                    narrows == isNarrow,
                    "at \(pixels) pixels, the window's breakpoint \(narrows ? "applies" : "doesn't")")
                let place = isNarrow ? "at the bottom" : "in the header bar"
                let chosen = try present(
                    DetailsPane.chosenTab(in: isNarrow ? devices.switcherBar : devices.switcher),
                    "at \(pixels) pixels, no chosen tab shows \(place)")
                let now = focus()
                try require(
                    now == chosen && devices.page == page,
                    "at \(pixels) pixels, the \(now.map { typeName(raw($0)) } ?? "nothing") has the focus, not "
                        + "\(name) \(place), on the \(devices.page) page")
            }
        }
        note(
            "the focus as the window narrows: Allow Devices on This Network kept it at 520 pixels, past 550 sp, and "
                + "back at 880; Android Emulators' tab, and Phones and Tablets', went to their tab at the bottom at "
                + "520, and back in the header bar at 880")
    }

    /// The pixels of a PNG that are black, and those that are neither black nor white.
    private static func darkPixels(in file: URL) throws -> (dark: Int, other: Int) {
        var error: UnsafeMutablePointer<GError>?
        guard let texture = gdk_texture_new_from_filename(file.path, &error) else {
            throw Failure("couldn't read \(file.lastPathComponent): \(message(error))")
        }
        defer { g_object_unref(raw(texture)) }
        let width = Int(gdk_texture_get_width(texture))
        let height = Int(gdk_texture_get_height(texture))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBufferPointer { gdk_texture_download(texture, $0.baseAddress, gsize(width * 4)) }
        var dark = 0
        var other = 0
        for pixel in stride(from: 0, to: bytes.count, by: 4) {
            let (blue, green, red, alpha) = (bytes[pixel], bytes[pixel + 1], bytes[pixel + 2], bytes[pixel + 3])
            if alpha == 255, red == 0, green == 0, blue == 0 {
                dark += 1
            } else if !(alpha == 255 && red == 255 && green == 255 && blue == 255) {
                other += 1
            }
        }
        return (dark, other)
    }

    // MARK: - The question

    /// Made-up devices that ask: the banner, said once, Review…, the question, with a name and how
    /// many more wait, Allow with Return, then the banner gone; another, with Escape, which
    /// doesn't allow it.
    private func checkDeviceQuestion() async throws {
        try await closeDevicesWindow()
        let window = window
        app.presentLive()
        await settle()
        model.handle(.deviceWaiting(id: "made-up-1", address: "192.0.2.21", waiting: 2))
        try await until("the device banner") { window.deviceBanner.title == "2 devices want to use Reqly" }
        let way = app.getAttention(
            Attention(deviceWaiting: "made-up-1", address: "192.0.2.21"), activeWindow: window.window)
        try require(way == .nothing, "with the live window active and its banner showing, the way was \(way)")
        await settle()
        let review = try present(
            button(saying: "Review…", under: window.deviceBanner.widget), "the banner has no Review…")
        try FakeInput.click(review)
        let question = try await shownQuestion(over: window)
        let heading = string(adw_alert_dialog_get_heading(cast(question.alert))) ?? ""
        let body = string(adw_alert_dialog_get_body(cast(question.alert))) ?? ""
        try require(heading == "Let This Device Use Reqly?", "the question is \(heading)")
        try require(body == DeviceQuestionWords.body(address: "192.0.2.21"), "the question says \(body)")
        let labels = shownLabels(under: question.alert)
        for line in ["1 more device is waiting.", "Name it, if you like"] {
            try require(labels.contains(line), "the question doesn't say “\(line)”: \(labels)")
        }
        let pictures = try await picturesInBothStyles(of: window.window, settling: window.window, "devices-question")
        gtk_editable_set_text(cast(question.nameRow), "Lab Phone")
        gtk_widget_grab_focus(question.nameRow)
        try FakeInput.press("Return", in: window.window)
        try await until("Return to allow the device, and the banner to go", seconds: 10) {
            !window.deviceBanner.isShowing && visibleDialog(over: window.window) == nil
        }
        try require(question.answer == true, "the device wasn't allowed")
        try require(model.waitingDevice == nil, "a device still waits")

        model.handle(.deviceWaiting(id: "made-up-2", address: "192.0.2.22", waiting: 1))
        try await until("the banner again") { window.deviceBanner.title == "A device wants to use Reqly" }
        window.reviewWaitingDevice()
        let second = try await shownQuestion(over: window)
        let more = shownLabels(under: second.alert).filter { $0.contains("more device") }
        try require(more.isEmpty, "with one device waiting, the question says \(more)")
        try FakeInput.press("Escape", in: window.window)
        try await until("Escape to turn the device away, and the banner to go", seconds: 10) {
            !window.deviceBanner.isShowing && visibleDialog(over: window.window) == nil
        }
        try require(second.answer == false, "Escape allowed the device")
        await settle()
        note(
            "a device that asks: the banner, Review…, the question with “1 more device is waiting.”, Return allowed "
                + "it and the banner went; another, Escape didn't allow it; \(pictures)")
    }

    /// The question follows who waits: a device turned away in the Devices window's Waiting for
    /// You closes its question, which answers nothing; another question says "1 more device is
    /// waiting." as a second device asks, and closes as devices on the network are turned off.
    private func checkQuestionFollows() async throws {
        let window = window
        let session = try await session()
        let devices = try await openDevicesWindow()
        devices.pausesRefresh = true
        defer { devices.pausesRefresh = false }
        model.handle(.deviceWaiting(id: "made-up-4", address: "192.0.2.24", waiting: 1))
        try await until("the banner") { window.deviceBanner.isShowing }
        window.reviewWaitingDevice()
        let first = try await shownQuestion(over: window)
        devices.present(on: .phones)
        try await until("the device in Waiting for You") { devices.phones.waitingRow("made-up-4") != nil }
        await settle(devices.window)
        let row = try present(devices.phones.waitingRow("made-up-4"), "Waiting for You has no row for the device")
        try FakeInput.click(try present(button(saying: "Don't Allow", under: row.row), "the device has no Don't Allow"))
        try await until("the question to close as its device was turned away", seconds: 10) {
            visibleDialog(over: window.window) == nil && !window.deviceBanner.isShowing
        }
        try require(
            first.closedUnanswered && first.answer == nil, "the question answered \(String(describing: first.answer))")
        try await closeDevicesWindow()

        app.presentLive()
        await settle()
        model.handle(.deviceWaiting(id: "made-up-5", address: "192.0.2.25", waiting: 1))
        try await until("the banner again") { window.deviceBanner.isShowing }
        window.reviewWaitingDevice()
        let second = try await shownQuestion(over: window)
        try require(
            gtk_widget_get_visible(second.moreLabel) == 0, "with one device waiting, the question says more wait")
        model.handle(.deviceWaiting(id: "made-up-6", address: "192.0.2.26", waiting: 2))
        try await until("the question to say another waits") {
            gtk_widget_get_visible(second.moreLabel) != 0
                && string(gtk_label_get_text(cast(second.moreLabel))) == "1 more device is waiting."
        }
        // As turning devices off does: the session turns away every device that waits.
        model.devicesChanged(await session.setAllowsNetworkDevices(false))
        try await until("the question to close as devices were turned off", seconds: 10) {
            visibleDialog(over: window.window) == nil && !window.deviceBanner.isShowing
        }
        try require(
            second.closedUnanswered && second.answer == nil,
            "the question answered \(String(describing: second.answer))")
        await settle()

        // Turned off as the question is still coming into view.
        model.handle(.deviceWaiting(id: "made-up-7", address: "192.0.2.27", waiting: 1))
        try await until("the banner a third time") { window.deviceBanner.isShowing }
        window.reviewWaitingDevice()
        try await until("the third question") {
            DeviceQuestion.shown.map { $0 !== second && visibleDialog(over: window.window) == $0.alert } ?? false
        }
        let third = try present(DeviceQuestion.shown, "there's no third question")
        model.devicesChanged(await session.setAllowsNetworkDevices(false))
        try await until("the question just shown to close as devices were turned off", seconds: 10) {
            visibleDialog(over: window.window) == nil
        }
        try require(third.closedUnanswered && third.answer == nil, "the third question answered")
        await settle()
        note(
            "the question follows who waits: turned away in Waiting for You, it closed, answering nothing; "
                + "“1 more device is waiting.” as another asked; closed as devices were turned off, and so did one "
                + "turned off as it came into view")
    }

    private func shownQuestion(over window: MainWindow) async throws -> DeviceQuestion {
        try await until("the question") {
            DeviceQuestion.shown.map { visibleDialog(over: window.window) == $0.alert } ?? false
        }
        await settle()
        return try present(DeviceQuestion.shown, "there's no question")
    }

    /// A made-up device in the Devices window's Waiting for You, with Don't Allow, which turns it
    /// away, and the way Reqly gets your attention there: nothing on Phones and Tablets, which
    /// shows it, unless Your Android App… shows over it, when a toast with Review… does, in the
    /// dialog, gone as the dialog closes; and a toast with Review… on Android Emulators, and in
    /// Your Android App… over them, which, once it has gone by itself, doesn't come back in the
    /// window as the dialog closes.
    private func checkWaitingInDevices() async throws {
        let devices = try await openDevicesWindow()
        devices.pausesRefresh = true
        defer { devices.pausesRefresh = false }
        let window = window
        // Said as it shows, as Reqly asks for your attention no other way here.
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 4) {
            try? await Task.sleep(for: .milliseconds(1500))
            model.handle(.deviceWaiting(id: "made-up-3", address: "192.0.2.23", waiting: 1))
            try? await Task.sleep(for: .milliseconds(1000))
        }
        let said = heard.compactMap(\.detail)
        try require(said.contains("A device wants to use Reqly"), "screen readers heard \(said) as a device waited")
        let attention = Attention(deviceWaiting: "made-up-3", address: "192.0.2.23")
        try await until("Waiting for You") { gtk_widget_get_visible(devices.phones.waitingGroup) != 0 }
        await settle(devices.window)
        let shown = app.getAttention(attention, activeWindow: devices.window)
        try require(shown == .nothing, "with Phones and Tablets showing, the way was \(shown)")
        // Your Android App… over the page hides it: a toast in the dialog, with Review…, which goes
        // as the dialog closes, with none in its place, as the page shows the device again.
        devices.showAndroidApp()
        try await until("Your Android App to open", seconds: 5) { devices.androidApp?.isShowing == true }
        let androidApp = try present(devices.androidApp, "no Your Android App").dialog
        await settle(devices.window)
        let under = app.getAttention(attention, activeWindow: devices.window)
        try require(under == .toast, "under Your Android App…, the way was \(under)")
        try await until("the toast in Your Android App", seconds: 2) {
            self.toastWords(in: androidApp).contains(attention.title)
                && RulesCheckKit.toastButton(attention.button, in: androidApp) != nil
        }
        adw_dialog_close(cast(androidApp))
        try await until("Your Android App to close, and its toast to go, with none in the window", seconds: 2) {
            !showsDialog(devices.window) && !self.toastWords(in: androidApp).contains(attention.title)
                && !self.toastWords(in: devices.window).contains(attention.title)
        }
        devices.present(on: .emulators)
        await settle(devices.window)
        let toasted = app.getAttention(attention, activeWindow: devices.window)
        try require(toasted == .toast, "with Android Emulators showing, the way was \(toasted)")
        try await until("the toast in the Devices window") {
            self.toastWords(in: devices.window).contains("A device wants to use Reqly")
        }
        // A toast in Your Android App… over them that has gone by itself, after its time, said it
        // in full: none comes back in the window as the dialog closes, though the page doesn't
        // show the device. With a screen reader, it stays until it's used or closed: closed here,
        // as its close button does.
        devices.showAndroidApp()
        try await until("Your Android App to open over Android Emulators", seconds: 5) {
            devices.androidApp?.isShowing == true
        }
        let overEmulators = try present(devices.androidApp, "no Your Android App").dialog
        await settle(devices.window)
        let inDialog = app.getAttention(attention, activeWindow: devices.window)
        try require(inDialog == .toast, "under Your Android App… over Android Emulators, the way was \(inDialog)")
        try await until("the toast in Your Android App over Android Emulators", seconds: 2) {
            self.toastWords(in: overEmulators).contains(attention.title)
        }
        let started = monotonicMicroseconds()
        if DetailsBlocks.lastToastTimeout == 0, let toast = app.attentionToasts[attention.id] {
            adw_toast_dismiss(toast)
        }
        try await until("the toast in Your Android App over Android Emulators to go", seconds: 8) {
            !self.toastWords(in: devices.window).contains(attention.title)
        }
        let went = String(format: "%.1f", Double(monotonicMicroseconds() - started) / 1_000_000)
        adw_dialog_close(cast(overEmulators))
        try await until("Your Android App over Android Emulators to close") { !showsDialog(devices.window) }
        try? await Task.sleep(for: .milliseconds(1500))
        try require(
            !toastWords(in: devices.window).contains(attention.title),
            "the toast that went in Your Android App… after \(went) s came back in Devices as the dialog closed")
        devices.present(on: .phones)
        await settle(devices.window)
        let waiting = try present(devices.phones.waitingRow("made-up-3"), "Waiting for You has no row for the device")
        try require(waiting.title == "A device at 192.0.2.23", "the waiting device's row says \(waiting.title)")
        let row = waiting.row
        let dontAllow = try present(button(saying: "Don't Allow", under: row), "the device has no Don't Allow")
        try require(button(saying: "Allow", under: row) != nil, "the device has no Allow")
        // By the keyboard: the focus goes to the switch over the group as the row goes, and Ctrl+W
        // then closes the window.
        gtk_widget_grab_focus(dontAllow)
        await settle(devices.window)
        try FakeInput.press("space", in: devices.window)
        try await until("Don't Allow to turn the device away") {
            gtk_widget_get_visible(devices.phones.waitingGroup) == 0 && !window.deviceBanner.isShowing
        }
        await settle(devices.window)
        let focus = gtk_root_get_focus(cast(devices.window))
        try require(
            focus == devices.phones.allowRow,
            "after Don't Allow, the focus is on \(focus.map { typeName(raw($0)) } ?? "nothing")")
        try FakeInput.press("Control_L", "w", in: devices.window)
        try await until("Ctrl+W after Don't Allow to close the Devices window", seconds: 5) {
            app.devicesWindow == nil
        }
        note(
            "Waiting for You: “A device at 192.0.2.23”, heard as it came, Don't Allow by the keyboard turned it "
                + "away, the focus went to the switch, and Ctrl+W closed the window; attention: nothing on Phones and "
                + "Tablets, a toast in Your Android App… over it, gone as it closed, and a toast on Android Emulators, "
                + "and in Your Android App… over them, gone after \(went) s, with none in the window as it closed")
    }

    /// " · Devices can connect", while Reqly captures and devices may connect, as made up in the
    /// app's model, with its sentence in the tooltip, then gone.
    private func checkDevicesNote() async throws {
        try await closeDevicesWindow()
        let window = window
        let traffic = try await startTraffic()
        defer { traffic.server.stop() }
        let real = model.devices
        defer { model.devices = real }
        var allowed = try present(real, "the live session has no devices")
        allowed.allowsNetworkDevices = true
        allowed.problem = nil
        model.devices = allowed
        let label = window.statusLabel
        try await until("the status line to say devices can connect") {
            (string(gtk_label_get_text(cast(label))) ?? "").contains(" · Devices can connect")
        }
        let tooltip = string(gtk_widget_get_tooltip_text(label)) ?? ""
        try require(tooltip.contains(DeviceNotes.note.sentence), "the status line's tooltip is \(tooltip)")
        let line = string(gtk_label_get_text(cast(label))) ?? ""
        model.devices = real
        try await until("the note to go") {
            !(string(gtk_label_get_text(cast(label))) ?? "").contains("Devices can connect")
        }
        try await stopTraffic()
        note("the status note: “\(line)”, its sentence in the tooltip, gone once devices can't connect")
    }

    // MARK: - The sidebar and the filters

    /// Mac 1.0.reqly's window, whose emulator sent some of its traffic: made-up sidebar events take
    /// the emulator away and bring it back three times, the last two with one of its apps chosen,
    /// which is chosen again as it's back, while screen readers read the window, with nothing from
    /// GTK; folding the emulator chooses it, → and ← fold it, ← on its app goes up to it, and
    /// its menu has no Rename… in a file's window; then the Device filter, its token, and a device
    /// chosen whose traffic has gone.
    private func checkSidebarDevices() async throws {
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window") { app.fileWindows.first?.list.total ?? 0 > 0 }
        let file = try present(app.fileWindows.first, "there's no file window")
        defer { app.closeWindow(file) }
        let sidebar = file.sidebar
        try await until("Mac 1.0.reqly's devices") { !sidebar.latest.devices.isEmpty }
        let real = sidebar.latest
        let emulator = try present(
            real.devices.first { $0.kind == .emulator }, "Mac 1.0.reqly has no emulator: \(real.devices.map(\.name))")
        let child = try present(emulator.apps.first ?? emulator.otherHosts.first, "the emulator has nothing under it")
        let name = emulator.name ?? ""
        var gone = real
        gone.devices = []
        gone.apps = real.devices.first { $0.device == .thisMac }?.apps ?? []
        await settle(file.window)
        _ = try await AccessibilityTree.read()
        for round in 1...3 {
            if round > 1 {
                sidebar.choose(child.key)
                try await until("\(child.name) to be chosen") { sidebar.scope.key == child.key }
            }
            file.model.receive(.sidebar(gone))
            await settle(file.window)
            try require(sidebar.rows.row(emulator.key) == nil, "round \(round): the emulator's row stayed")
            _ = try await AccessibilityTree.read()
            file.model.receive(.sidebar(real))
            await settle(file.window)
            try require(sidebar.rows.row(child.key) != nil, "round \(round): \(child.name) didn't come back")
            if round > 1 {
                let position = sidebar.rows.position(of: child.key).map(UInt32.init) ?? .max
                try require(sidebar.selectedPosition == position, "round \(round): \(child.name) isn't chosen again")
            }
            _ = try await AccessibilityTree.read()
        }

        // Folding.
        sidebar.foldDevice(emulator.key, true)
        try await until("folding to choose the emulator") { sidebar.scope.key == emulator.key }
        try require(sidebar.rows.row(child.key) == nil, "folded, \(child.name) still shows")
        try require(
            model.settings.sidebarFoldedDevices.contains(emulator.key), "your settings don't remember the fold")
        try await until("the sidebar to take the focus") { sidebar.focus() }
        await settle(file.window)
        try FakeInput.press("Right", in: file.window)
        try await until("→ to unfold the emulator") { sidebar.rows.row(child.key) != nil }
        try FakeInput.press("Left", in: file.window)
        try await until("← to fold the emulator") { sidebar.rows.row(child.key) == nil }
        try FakeInput.press("Right", in: file.window)
        try await until("→ to unfold it again") { sidebar.rows.row(child.key) != nil }
        sidebar.choose(child.key)
        try await until("\(child.name) to be chosen") { sidebar.scope.key == child.key }
        _ = sidebar.focus()
        await settle(file.window)
        try FakeInput.press("Left", in: file.window)
        try await until("← on \(child.name) to go up to the emulator") { sidebar.scope.key == emulator.key }
        try require(!model.settings.sidebarFoldedDevices.contains(emulator.key), "your settings still fold it")
        try require(sidebar.openDeviceMenu(emulator.key, at: nil), "the emulator's menu didn't open")
        await settle(file.window)
        let entries = shownLabels(under: sidebar.deviceMenu)
        gtk_popover_popdown(cast(sidebar.deviceMenu))
        try require(entries == ["Collapse"], "a file's emulator's menu has \(entries)")

        // The Device filter, over all of the file's traffic.
        sidebar.choose("all")
        try await until("All Traffic to be chosen", seconds: 5) {
            sidebar.scope.key == "all" && file.list.count == file.list.total
        }
        let filters = file.filters
        gtk_menu_button_popup(cast(filters.filtersButton))
        await settle(file.window)
        try require(gtk_widget_get_visible(filters.deviceChoice) != 0, "the filters have no Device menu")
        let offered = filters.devices.map(\.name)
        try require(
            offered.contains(SidebarRows.thisComputer) && offered.contains(name), "the Device menu offers \(offered)")
        let index = try present(filters.devices.firstIndex { $0.name == name }, "the Device menu has no \(name)")
        gtk_drop_down_set_selected(cast(filters.deviceChoice), UInt32(index + 1))
        try await until("the list to show the emulator's traffic") {
            filters.filter.device == emulator.device && file.list.count == emulator.count
        }
        try require(filters.tokens.map(\.tip) == ["Device: \(name)"], "the tokens are \(filters.tokens.map(\.tip))")
        // Its traffic gone, it's still chosen, and offered.
        file.model.receive(.sidebar(gone))
        await settle(file.window)
        try require(
            filters.devices.map(\.name).contains(name),
            "with its traffic gone, the menu offers \(filters.devices.map(\.name))")
        try require(
            gtk_drop_down_get_selected(cast(filters.deviceChoice)) != 0, "with its traffic gone, it isn't chosen")
        file.model.receive(.sidebar(real))
        gtk_popover_popdown(cast(filters.popover))
        await settle(file.window)
        // The token, or the one that stands for every token, where they don't fit.
        let tokens = gtk_widget_get_visible(filters.tokensBox) != 0 ? filters.tokensBox : filters.foldedToken
        let remove = try present(
            allWidgets(under: tokens).first { g_type_check_instance_is_a(cast($0), gtk_button_get_type()) != 0 },
            "the Device token has no button")
        gtk_widget_activate(remove)
        try await until("the token's button to take the filter off", seconds: 10) {
            filters.filter.device == nil && file.list.count == file.list.total
        }
        let pictures = try await picturesInBothStyles(of: file.window, settling: file.window, "devices-sidebar")
        note(
            "Mac 1.0.reqly's \(name): its traffic went and came back three times, \(child.name) chosen again; "
                + "folding chose it, → ← folded it, ← went up from \(child.name), its menu: \(entries); the Device "
                + "filter, “Device: \(name)”, kept with its traffic gone; \(pictures)")
    }

    /// Rename… in the live window, on a device of a made-up sidebar event: the question, Rename
    /// waiting for a name, and the name saved for the device.
    private func checkRenameDevice() async throws {
        let window = window
        app.presentLive()
        let sidebar = window.sidebar
        let deviceID = "ip:192.0.2.30"
        // Let in, so its new name shows in Devices You Let In.
        let session = try await session()
        let file = model.folders.devicesFile
        try Data(#"{"version":1,"known":[{"id":"\#(deviceID)","address":"192.0.2.30"}],"names":{}}"#.utf8).write(
            to: file)
        model.devicesChanged(await session.openDevices(file, allowsNetworkDevices: false))
        let device = CoreInterface.Sidebar.DeviceRow(
            key: "device\u{1F}\(deviceID)", device: .device(deviceID), name: "Pixel Test", kind: .network, count: 1,
            apps: [CoreInterface.Sidebar.Row(key: "app\u{1F}\(deviceID)\u{1F}Weatherly", name: "Weatherly", count: 1)],
            otherHosts: [])
        let computer = CoreInterface.Sidebar.DeviceRow(
            key: "device\u{1F}", device: .thisMac, count: 0, apps: [], otherHosts: [])
        window.model.receive(
            .sidebar(
                CoreInterface.Sidebar(
                    total: 1, pinned: 0, apps: [], hosts: [], devices: [computer, device], methods: [], sources: [])))
        await settle()
        try require(sidebar.openDeviceMenu(device.key, at: nil), "the device's menu didn't open")
        await settle()
        let entries = shownLabels(under: sidebar.deviceMenu)
        gtk_popover_popdown(cast(sidebar.deviceMenu))
        try require(entries == ["Collapse", "Rename…"], "the live window's device menu has \(entries)")
        await settle()
        sidebar.rename(device.key)
        let alert = try present(sidebar.renameAlert, "Rename… asked nothing")
        try await until("the Rename question") { visibleDialog(over: window.window) == alert }
        let heading = string(adw_alert_dialog_get_heading(cast(alert))) ?? ""
        let body = string(adw_alert_dialog_get_body(cast(alert))) ?? ""
        try require(
            heading == "Rename Pixel Test" && body == "Its traffic shows with this name.", "it asks \(heading) \(body)")
        let entry = try present(
            allWidgets(under: alert).first { g_type_check_instance_is_a(cast($0), adw_entry_row_get_type()) != 0 },
            "the question has no Name")
        try require(string(gtk_editable_get_text(cast(entry))) == "Pixel Test", "the name doesn't start as it is")
        gtk_editable_set_text(cast(entry), "  ")
        try require(adw_alert_dialog_get_response_enabled(cast(alert), "rename") == 0, "Rename is on with no name")
        gtk_editable_set_text(cast(entry), "Lab Tablet")
        try require(adw_alert_dialog_get_response_enabled(cast(alert), "rename") != 0, "Rename is off with a name")
        let pictures = try await picturesInBothStyles(of: window.window, settling: window.window, "devices-rename")
        gtk_widget_grab_focus(entry)
        try FakeInput.press("Return", in: window.window)
        try await until("the name to be saved", seconds: 10) {
            ((try? String(contentsOf: self.model.folders.devicesFile, encoding: .utf8)) ?? "").contains("Lab Tablet")
        }
        try await until("the question to close") { visibleDialog(over: window.window) == nil }
        // At once, not with the devices read again a few seconds later.
        try await until("the devices to have the new name", seconds: 3) {
            self.model.devices?.known.first { $0.id == deviceID }?.name == "Lab Tablet"
        }
        model.devicesChanged(await session.forgetDevice(deviceID))
        await settle()
        note(
            "Rename…: “\(heading)”, Rename off with no name, Return saved “Lab Tablet”, which the devices let in "
                + "had at once; \(pictures)")
    }
}

/// The values a switch went to, in order.
@MainActor
private final class Turns {
    var values: [Bool] = []
}
