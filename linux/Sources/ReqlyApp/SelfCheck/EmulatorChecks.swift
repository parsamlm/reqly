import CGtk
import CoreInterface
import DeviceBridge
import Foundation
import GtkBinding
import LinuxTrust

extension SelfCheck {
    /// Android emulators: here, where there's no adb, Linux's own words for it; then, in a copy of
    /// Reqly with a stand-in for adb, as ``SelfCheck/adbStandIn(in:)`` writes it, the emulator it
    /// lists, Refresh, Use Reqly, Copy Certificate and Stop Using Reqly, with what each ran. A real
    /// adb never runs.
    static let emulatorsParts: [Part] = [
        Part(name: "emulators", seconds: 150) { try await $0.checkEmulators() }
    ]

    /// The copy's half, run only by name, in the copy with the stand-in.
    static let emulatorsStandInParts: [Part] = [
        Part(name: "emulators-stand-in", seconds: 90) { try await $0.checkEmulatorsWithTheStandIn() }
    ]

    func checkEmulators() async throws {
        try await closeLeftovers()
        // Before adb has answered, the page says none runs, as the Mac's does.
        let fresh = EmulatorsPage()
        g_object_ref_sink(raw(fresh.page))
        let meanwhile = gtk_widget_get_visible(fresh.noneRow) != 0
        g_object_unref(raw(fresh.page))
        try require(meanwhile, "before adb has answered, “\(EmulatorWords.none)” is hidden")
        // A computer with adb, such as one with Android Studio, can't show Reqly's words for none;
        // the copy's half runs with its stand-in all the same.
        if let found = AndroidDebugBridge.find() {
            note("this computer has adb at \(found.executable.path), so Reqly's words for none weren't checked")
        } else {
            try await withoutComplaints("Android Emulators with no adb") { try await checkNoAdb() }
        }
        try await closeDevicesWindow()
        let folder = try scratchFolder("adb")
        let adb = try Self.adbStandIn(in: folder)
        let started = monotonicMicroseconds()
        for line in try await runInCopy(["emulators-stand-in"], options: ["--adb-stand-in", adb.path], seconds: 120)
        where !line.hasSuffix("parts passed") {
            note("in a copy: \(line.trimmingCharacters(in: .whitespaces))")
        }
        let calls = try String(contentsOf: folder.appending(path: "calls"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let expected = [
            "-s emulator-5554 shell settings put global http_proxy 10.0.2.2:",
            "-s emulator-5554 push ",
            "-s emulator-5554 shell am start -a android.settings.SECURITY_SETTINGS",
            "-s emulator-5554 shell settings put global http_proxy :0",
        ]
        try require(
            calls.count == expected.count && zip(calls, expected).allSatisfy { $0.hasPrefix($1) }
                && calls[1].hasSuffix(" /sdcard/Download/Reqly CA.crt"),
            "the stand-in was called with \(calls)")
        note(
            "the copy with the stand-in took \((monotonicMicroseconds() - started) / 1_000_000) s; adb ran: "
                + calls.joined(separator: " | "))
    }

    /// With no adb, as in the self-check's container: Linux's words, the command that installs it,
    /// Refresh off, and capturing first.
    private func checkNoAdb() async throws {
        _ = try await session()
        let devices = try await openDevicesWindow(on: .emulators)
        let page = devices.emulators
        try await until("adb to be looked for") { page.shown.emulators != nil && !page.shown.isRefreshing }
        let problem = string(adw_preferences_row_get_title(cast(page.problemRow))) ?? ""
        try require(problem == EmulatorWords.adbMissing, "with no adb, the page says \(problem)")
        try require(gtk_widget_get_visible(page.installButton) != 0, "the command that installs adb has no button")
        try require(gtk_widget_get_sensitive(page.refreshButton) == 0, "Refresh is on with no adb")
        try require(gtk_widget_get_visible(page.noneRow) == 0, "“No emulators are running.” shows with no adb")
        try require(
            gtk_widget_get_visible(page.captureRow) != 0 || model.isCapturing,
            "“Start capturing, so emulators can connect.” is hidden")
        try FakeInput.click(page.installButton)
        try await until("the command on the clipboard") { self.copiedWords() == EmulatorWords.installCommand }
        let pictures = try await picturesInBothStyles(of: devices.window, settling: devices.window, "emulators-no-adb")
        try await resizeWindow(devices.window, to: 360)
        let fits = contentFits(devices.window)
        try require(fits.fits, "at 360 pixels, the content needs \(fits.needs) of \(fits.has)")
        let narrow = try await picturesInBothStyles(of: devices.window, settling: devices.window, "emulators-360")
        try await resizeWindow(devices.window, to: 880)
        note("no adb: “\(problem)”, its command copied, Refresh off; \(pictures); \(narrow)")
    }

    /// In the copy with the stand-in: the emulator it lists, Refresh back within 2 s though each run
    /// leaves a child holding its output, Use Reqly, Copy Certificate once HTTPS is set up, and Stop
    /// Using Reqly, each saying what the emulator does then.
    func checkEmulatorsWithTheStandIn() async throws {
        _ = try present(app.options.adbStandIn, "the copy has no adb stand-in")
        _ = try await session()
        try await withoutComplaints("the stand-in's emulator") {
            let devices = try await openDevicesWindow(on: .emulators)
            devices.pausesRefresh = true
            let page = devices.emulators
            let serial = "emulator-5554"
            try await until("the stand-in's emulator", seconds: 10) { page.row(of: serial) != nil }
            let row = try present(page.buttonsRow(of: serial), "the emulator has no row")
            let buttons = try present(page.buttons(of: serial), "the emulator has no buttons")
            @MainActor func subtitle() -> String { row.subtitle }
            let name = row.title
            try require(
                name == "Pixel 9 Pro" && subtitle() == "Doesn't use Reqly", "the emulator says \(name), \(subtitle())")
            try require(gtk_widget_get_sensitive(buttons.copy) == 0, "Copy Certificate is on before HTTPS is set up")
            let tip = string(gtk_widget_get_tooltip_text(buttons.copy)) ?? ""
            try require(tip == EmulatorWords.setUpHTTPSFirst, "Copy Certificate's tooltip is \(tip)")

            // Refresh and Use Reqly by the keyboard, each keeping the focus.
            gtk_widget_grab_focus(page.refreshButton)
            await settle(devices.window)
            let clicked = monotonicMicroseconds()
            try FakeInput.press("space", in: devices.window)
            try await until("Refresh to start") {
                page.shown.isRefreshing || monotonicMicroseconds() - clicked > 500_000
            }
            try await until("Refresh to come back", seconds: 5) { !page.shown.isRefreshing }
            let refreshed = (monotonicMicroseconds() - clicked) / 1000
            try require(refreshed < 2000, "Refresh took \(refreshed) ms")
            try requireFocus(on: page.refreshButton, in: devices.window, "after Refresh")

            gtk_widget_grab_focus(buttons.useReqly)
            await settle(devices.window)
            try FakeInput.press("space", in: devices.window)
            try await until("Use Reqly", seconds: 10) {
                subtitle() == "Sends its traffic through Reqly"
                    && string(gtk_button_get_label(cast(buttons.useReqly))) == EmulatorWords.stopUsingReqly
                    && page.shown.busy.isEmpty
            }
            await settle(devices.window)
            try requireFocus(on: buttons.useReqly, in: devices.window, "after Use Reqly")
            let https = model.https
            let setUp = await https.setUp(trusting: [], cancellation: Cancellation())
            try require(setUp.failure == nil && https.state?.certificate != nil, setUp.failure ?? "HTTPS isn't set up")
            try await until("Copy Certificate to be on") { gtk_widget_get_sensitive(buttons.copy) != 0 }
            try FakeInput.click(buttons.copy)
            try await until("Copy Certificate", seconds: 10) {
                subtitle().contains("Copied “Reqly CA.crt” to Downloads.") && page.shown.busy.isEmpty
            }
            try await until("its toast") {
                self.toastWords(in: devices.window).contains("Copied “Reqly CA.crt” to Downloads.")
            }
            let pictures = try await picturesInBothStyles(
                of: devices.window, settling: devices.window, "emulators-stand-in")
            let narrow = try await checkNarrowEmulators(devices, row)
            try FakeInput.click(buttons.useReqly)
            try await until("Stop Using Reqly", seconds: 10) {
                subtitle() == "Doesn't use Reqly"
                    && string(gtk_button_get_label(cast(buttons.useReqly))) == EmulatorWords.useReqly
            }
            note(
                "the stand-in's \(name): Refresh in \(refreshed) ms and Use Reqly by the keyboard, each keeping the "
                    + "focus, Copy Certificate, Stop Using Reqly; "
                    + "\(pictures); \(narrow)")
        }
    }

    /// Fails unless `widget` has the keyboard's focus in `window`.
    private func requireFocus(on widget: Widget, in window: Widget, _ when: String) throws {
        let focus = gtk_root_get_focus(cast(window))
        try require(focus == widget, "\(when), the focus is on \(focus.map { typeName(raw($0)) } ?? "nothing")")
    }

    /// The emulator's row at 360 pixels, and at 360 with the text at 1.25: the content fits, the
    /// buttons under its name, and a toast stays over the page, clear of the tabs at the bottom;
    /// then at 880 again, the buttons beside its name.
    private func checkNarrowEmulators(_ devices: DevicesWindow, _ row: ButtonsRow) async throws -> String {
        var said: [String] = []
        for text in [1.0, 1.25] {
            try await resizeWindow(devices.window, to: 360, text: text)
            let fits = contentFits(devices.window)
            try require(fits.fits, "at 360 pixels and text \(text), the content needs \(fits.needs) of \(fits.has)")
            try require(row.isNarrow, "at 360 pixels and text \(text), the emulator's buttons are beside its name")
            devices.toast("Copied")
            var toast = graphene_rect_t()
            var tabs = graphene_rect_t()
            try await until("the toast at 360 pixels") {
                guard
                    let widget = allWidgets(under: devices.window).first(where: {
                        typeName(raw($0)) == "AdwToastWidget" && gtk_widget_get_mapped($0) != 0
                    })
                else { return false }
                return gtk_widget_compute_bounds(widget, devices.window, &toast) != 0
            }
            try require(
                gtk_widget_compute_bounds(devices.switcherBar, devices.window, &tabs) != 0,
                "the tabs at the bottom have no place")
            try require(
                toast.origin.y + toast.size.height <= tabs.origin.y,
                "the toast, down to \(toast.origin.y + toast.size.height), covers the tabs from \(tabs.origin.y)")
            let name = "emulators-stand-in-360-\(Int(text * 100))"
            said.append(try await picturesInBothStyles(of: devices.window, settling: devices.window, name))
        }
        try await resizeWindow(devices.window, to: 880)
        try require(!row.isNarrow, "back at 880 pixels, the emulator's buttons are under its name")
        return
            "at 360 pixels, and with the text at 1.25, it fits, its buttons under its name, a toast clear of the tabs: "
            + said.joined(separator: "; ")
    }
}
