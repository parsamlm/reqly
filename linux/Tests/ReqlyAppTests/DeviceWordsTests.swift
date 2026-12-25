import CoreInterface
import DeviceBridge
import Foundation
import ReqlyModel
import Testing

@testable import ReqlyApp

@Suite struct DeviceWordsTests {
    @Test func namesTheDevicesYouLetIn() {
        let phone = DevicesState.Known(
            id: "mac:aa:bb:cc:dd:ee:ff", name: "Parsa's Phone", address: "192.168.1.23",
            hardwareAddress: "aa:bb:cc:dd:ee:ff")
        #expect(DeviceWords.name(of: phone) == "Parsa's Phone")
        #expect(DeviceWords.details(of: phone) == "192.168.1.23 · aa:bb:cc:dd:ee:ff")
        let unnamed = DevicesState.Known(id: "ip:192.168.1.40", address: "192.168.1.40")
        #expect(DeviceWords.name(of: unnamed) == "192.168.1.40")
        #expect(DeviceWords.details(of: unnamed) == "192.168.1.40")
        #expect(DeviceWords.name(of: DevicesState.Known(id: "x", name: "", address: "10.0.0.2")) == "10.0.0.2")
    }

    @Test func saysHowToSetUpADevice() {
        let url = DeviceWords.setupAddress("192.0.2.1", port: 9090)
        #expect(url == "http://192.0.2.1:9090/")
        #expect(DeviceWords.codeName(url) == "QR code for http://192.0.2.1:9090/")
        #expect(DeviceWords.on("Wi-Fi") == "On Wi-Fi")
        #expect(
            DeviceWords.currentCertificate("Reqly CA 2026")
                == "Devices need Reqly's current certificate, “Reqly CA 2026”.")
        #expect(DeviceWords.ufwCommand(port: 9191) == "sudo ufw allow 9191/tcp")
        // This computer, never this Mac.
        #expect(DeviceWords.allowSubtitle.contains("this computer"))
        #expect(DeviceWords.noNetwork == "This computer isn't on a network that devices can reach.")
    }

    @Test func followsWhoWaitsWhileItAsks() {
        let phone = AppModel.WaitingDevice(id: "a", address: "192.0.2.21", waiting: 1)
        let tablet = AppModel.WaitingDevice(id: "b", address: "192.0.2.22", waiting: 2)
        // Named by the latest event, read or not.
        #expect(DeviceQuestion.waiting("a", named: phone, read: []) == 1)
        #expect(DeviceQuestion.waiting("a", named: phone, read: ["a"]) == 1)
        // Another asked since: not read yet, it doesn't say this one stopped, and both wait.
        #expect(DeviceQuestion.waiting("a", named: tablet, read: []) == 2)
        #expect(DeviceQuestion.waiting("a", named: tablet, read: ["a", "b"]) == 2)
        #expect(DeviceQuestion.waiting("a", named: nil, read: ["a", "b", "c"]) == 3)
        // Read again without it: answered elsewhere, or turned away as devices were turned off.
        #expect(DeviceQuestion.waiting("a", named: nil, read: []) == nil)
        #expect(DeviceQuestion.waiting("a", named: tablet, read: ["b"]) == nil)
    }

    @Test func asksAboutADeviceThatWaits() {
        #expect(DeviceQuestionWords.heading == "Let This Device Use Reqly?")
        #expect(
            DeviceQuestionWords.body(address: "192.168.1.23")
                == "A device at 192.168.1.23 wants to send its traffic through Reqly. Allow it only if it's yours.")
        #expect(DeviceQuestionWords.moreWaiting(1) == nil)
        #expect(DeviceQuestionWords.moreWaiting(0) == nil)
        #expect(DeviceQuestionWords.moreWaiting(2) == "1 more device is waiting.")
        #expect(DeviceQuestionWords.moreWaiting(4) == "3 more devices are waiting.")
        #expect(DeviceQuestionWords.banner(waiting: 1) == "A device wants to use Reqly")
        #expect(DeviceQuestionWords.banner(waiting: 3) == "3 devices want to use Reqly")
    }

    @Test func saysWhatEachEmulatorDoes() {
        let ready = AndroidEmulator(id: "emulator-5554", name: "Pixel 9 Pro", isReady: true)
        #expect(EmulatorWords.status(of: ready, usesReqly: false) == "Doesn't use Reqly")
        #expect(EmulatorWords.status(of: ready, usesReqly: true) == "Sends its traffic through Reqly")
        var other = ready
        other.proxy = "10.0.2.2:8888"
        #expect(EmulatorWords.status(of: other, usesReqly: false) == "Uses another proxy, 10.0.2.2:8888")
        let starting = AndroidEmulator(id: "emulator-5556", name: "sdk_gphone64", isReady: false)
        #expect(EmulatorWords.status(of: starting, usesReqly: true) == "Starting up")
    }

    @Test func saysAdbIsMissingInLinuxsWords() {
        let missing = Emulators(hasAdb: false, emulators: [], problem: AndroidDebugBridge.missing)
        #expect(
            EmulatorWords.problem(of: missing)
                == "Reqly can't find adb. It comes with Android Studio, or install the adb package with sudo apt install adb."
        )
        let failed = Emulators(hasAdb: true, emulators: [], problem: "Reqly couldn't ask adb about emulators. Gone.")
        #expect(EmulatorWords.problem(of: failed) == "Reqly couldn't ask adb about emulators. Gone.")
        #expect(EmulatorWords.problem(of: Emulators(hasAdb: true, emulators: [])) == nil)
        #expect(EmulatorWords.setUpHTTPSFirst == "Set up HTTPS first, with Set Up HTTPS… in the main menu.")
        #expect(EmulatorWords.changing("Pixel 8 API 35") == "Changing Pixel 8 API 35")
    }

    @Test func saysHowYourAndroidAppTrustsReqly() {
        #expect(AndroidAppWords.button == "Your Android App…")
        #expect(AndroidAppWords.title == "Your Android App")
        #expect(AndroidAppWords.phonesLine == "Your own Android app's debug builds can trust Reqly's certificate too.")
        // Every app's words, the same as the Mac's and Windows'.
        let words = [
            AndroidAppWords.intro, AndroidAppWords.configTitle, AndroidAppWords.config, AndroidAppWords.manifestTitle,
            AndroidAppWords.manifest, AndroidAppWords.cleartext, AndroidAppWords.runTitle, AndroidAppWords.run,
            AndroidAppWords.existingConfig, AndroidAppWords.releaseTitle, AndroidAppWords.release, AndroidAppWords.pins,
            AndroidAppWords.more,
        ].map(AndroidAppWords.plain)
        #expect(
            words == [
                "Since Android 7, apps trust only the system's certificates. Your app's debug builds can trust Reqly's too, with a network security config. Release builds go on trusting only the system's.",
                "Add the Config",
                "Save this in your app's resources as res/xml/network_security_config.xml, such as in app/src/main/res/xml.",
                "Name It in the Manifest",
                "In AndroidManifest.xml, add this to the <application> element:",
                "Once your app has a network security config, Android ignores the manifest's android:usesCleartextTraffic. If your app sends plain HTTP, as React Native's debug builds do to Metro, allow it in the config instead: More on reqly.net says how.",
                "Run a Debug Build",
                "Install Reqly's certificate on the device or emulator and point it at Reqly, then run your app's debug build. Its HTTPS requests to the hosts you decrypt then show up in Reqly, decrypted.",
                #"If your app has a network security config already, add <certificates src="user" /> to the trust anchors of its <debug-overrides>. If it has no <debug-overrides>, add the one above."#,
                "Release Builds Too",
                "To trust Reqly's certificate in release builds as well, use this config instead. Anyone who installs a certificate could then read your app's HTTPS, so keep it out of the builds you publish.",
                "Pins your app checks in its own code, such as with OkHttp's CertificatePinner, still apply. Flutter's HTTP client uses neither Android's proxy setting nor these certificates.",
                "More on reqly.net",
            ])
        #expect(AndroidAppWords.help == "https://reqly.net/docs/android-apps/")
    }

    @Test func showsTheCodeInYourAndroidAppsWordsInMonospace() {
        #expect(
            AndroidAppWords.markup(AndroidAppWords.config)
                == "Save this in your app's resources as <tt>res/xml/network_security_config.xml</tt>, such as in <tt>app/src/main/res/xml</tt>."
        )
        // The code on one line: no-break spaces, and a word joiner after each hyphen.
        #expect(
            AndroidAppWords.markup(AndroidAppWords.existingConfig)
                == "If your app has a network security config already, add <tt>&lt;certificates\u{00A0}src=\"user\"\u{00A0}/&gt;</tt> to the trust anchors of its <tt>&lt;debug-\u{2060}overrides&gt;</tt>. If it has no <tt>&lt;debug-\u{2060}overrides&gt;</tt>, add the one above."
        )
        #expect(AndroidAppWords.markup("Fish & chips, <b>") == "Fish &amp; chips, &lt;b&gt;")
        #expect(AndroidAppWords.markup("Run `a b-c` now") == "Run <tt>a\u{00A0}b-\u{2060}c</tt> now")
        #expect(AndroidAppWords.plain(AndroidAppWords.intro) == AndroidAppWords.intro)
        // As the label shows it: no backticks, and the code on one line.
        #expect(
            AndroidAppWords.shown(AndroidAppWords.existingConfig)
                == "If your app has a network security config already, add <certificates\u{00A0}src=\"user\"\u{00A0}/> to the trust anchors of its <debug-\u{2060}overrides>. If it has no <debug-\u{2060}overrides>, add the one above."
        )
        #expect(AndroidAppWords.shown(AndroidAppWords.config) == AndroidAppWords.plain(AndroidAppWords.config))
        #expect(
            AndroidAppWords.shown(AndroidAppWords.existingConfig).replacingOccurrences(of: "\u{00A0}", with: " ")
                .replacingOccurrences(of: "\u{2060}", with: "") == AndroidAppWords.plain(AndroidAppWords.existingConfig)
        )
    }

    @Test func copiesTheCoresOwnSnippets() {
        let snippets = AndroidAppWords.Snippet.allCases
        #expect(
            snippets.map(\.text) == [
                AndroidAppConfig.debugBuilds, AndroidAppConfig.manifestAttribute, AndroidAppConfig.allBuilds,
            ])
        #expect(snippets.map(\.name) == ["network_security_config.xml", "Manifest attribute", "Release builds config"])
        #expect(
            snippets.map(\.copy) == [
                "Copy the Config", "Copy the Manifest Attribute", "Copy the Release Builds Config",
            ])
        // Copied as they are, with no line added at the end or lost.
        #expect(snippets.allSatisfy { !$0.text.hasSuffix("\n") && !$0.text.hasPrefix("\n") })
    }

    @Test func colorsTheManifestAttributeAsItsElementDoes() {
        let text = AndroidAppDialog.codeText(.manifestAttribute)
        #expect(text.text == AndroidAppConfig.manifestAttribute)
        // The attribute's name, then its value in quotes, as in the element.
        #expect(text.runs.map(\.color) == [.literal, .string])
        #expect(text.runs.first?.start == 0 && text.runs.last?.end == AndroidAppConfig.manifestAttribute.count)
        let config = AndroidAppDialog.codeText(.config)
        #expect(config.text == AndroidAppConfig.debugBuilds && config.isCode && !config.wraps)
        #expect(config.runs.contains { $0.color == .number })
    }

    @Test func notesDevicesThatCanConnectWhileCapturing() {
        let allowed = DevicesState(allowsNetworkDevices: true, known: [], waiting: [], addresses: [])
        #expect(DeviceNotes.notes(isCapturing: true, devices: allowed).map(\.text) == ["Devices can connect"])
        #expect(DeviceNotes.notes(isCapturing: false, devices: allowed).isEmpty)
        var blocked = allowed
        blocked.problem = "Another app uses port 9090 on the network, so devices can't connect."
        #expect(DeviceNotes.notes(isCapturing: true, devices: blocked).isEmpty)
        var off = allowed
        off.allowsNetworkDevices = false
        #expect(DeviceNotes.notes(isCapturing: true, devices: off).isEmpty)
        #expect(DeviceNotes.notes(isCapturing: true, devices: nil).isEmpty)
        let line = StatusLine(
            status: "Capturing on port 9090", notes: DeviceNotes.notes(isCapturing: true, devices: allowed))
        #expect(line.text == "Capturing on port 9090 · Devices can connect")
        #expect(line.description.hasPrefix("Phones and tablets on this computer's network"))
    }

    @Test func namesADevicesFoldAndRename() {
        #expect(SidebarWords.foldTip("Pixel 9", isFolded: false) == "Collapse Pixel 9")
        #expect(SidebarWords.foldTip("Pixel 9", isFolded: true) == "Expand Pixel 9")
        #expect(SidebarWords.renameHeading("Pixel 9") == "Rename Pixel 9")
        #expect(SidebarWords.renameBody == "Its traffic shows with this name.")
        #expect(SidebarWords.isName(" Phone "))
        #expect(!SidebarWords.isName("  "))
    }

    @Test func offersSetUpDeviceForADeviceThatRejectsTheCertificate() {
        let host = "api.weatherly.dev"
        let device = DecryptionNote(.certificateRejected, host: host, isDecrypting: true, device: "Pixel 9")
        #expect(device?.setsUpDevice == true && device?.actionTitle == "Stop Decrypting api.weatherly.dev")
        #expect(DecryptionNote(.certificateRejected, host: host, isDecrypting: true)?.setsUpDevice == false)
        #expect(DecryptionNote(.decrypted, host: host, isDecrypting: true, device: "Pixel 9")?.setsUpDevice == false)
        #expect(DecryptionNote.setUpDevice == "Set Up Device…")
    }

    @Test func givesTheDeviceFilterAToken() {
        var filter = TrafficFilter()
        filter.source = Source(name: "Weatherly")
        filter.device = .device("emulator:Pixel_9")
        filter.host = "api.weatherly.dev"
        let tokens = FilterToken.tokens(for: filter, deviceName: "Pixel 9")
        #expect(tokens.map(\.kind) == [.app, .device, .host])
        #expect(tokens[1].tip == "Device: Pixel 9")
        #expect(tokens[1].removal == "Remove Device Filter")
        var cleared = filter
        tokens[1].clear(&cleared)
        #expect(cleared.device == nil && cleared.source != nil && cleared.host != nil)
    }

    @Test func foldsADevicesAppsAndHosts() {
        let pixel = CoreInterface.Sidebar.DeviceRow(
            key: "device\u{1F}emulator:Pixel_9", device: .device("emulator:Pixel_9"), name: "Pixel 9", kind: .emulator,
            count: 5, apps: [SidebarRowsTests.row("app\u{1F}emulator:Pixel_9\u{1F}Weatherly", "Weatherly", 4)],
            otherHosts: [SidebarRowsTests.row("deviceHost\u{1F}emulator:Pixel_9\u{1F}h2", "h2", 1)])
        let computer = CoreInterface.Sidebar.DeviceRow(
            key: "device\u{1F}", device: .thisMac, count: 7,
            apps: [SidebarRowsTests.row("app\u{1F}\u{1F}curl", "curl", 7)], otherHosts: [])
        let sidebar = SidebarRowsTests.sidebar(devices: [computer, pixel])
        let open = SidebarRows(sidebar, counts: SidebarRows.counts(of: sidebar), chosen: "all", folded: [])
        #expect(open.sections[2].map(\.name) == ["Devices", "This Computer", "curl", "Pixel 9", "Weatherly", "h2"])
        let device = open.row(pixel.key)
        #expect(device?.folds == true && device?.isFolded == false && device?.deviceID == "emulator:Pixel_9")
        #expect(open.row(computer.key)?.deviceID == nil)
        #expect(open.row("app\u{1F}emulator:Pixel_9\u{1F}Weatherly")?.deviceKey == pixel.key)
        #expect(open.row("app\u{1F}emulator:Pixel_9\u{1F}Weatherly")?.isUnderDevice == true)
        #expect(open.row(pixel.key)?.isUnderDevice == false)

        let folded = SidebarRows(
            sidebar, counts: SidebarRows.counts(of: sidebar), chosen: "all", folded: [], foldedDevices: [pixel.key])
        #expect(folded.sections[2].map(\.name) == ["Devices", "This Computer", "curl", "Pixel 9"])
        #expect(folded.row(pixel.key)?.isFolded == true)
        #expect(folded.row("deviceHost\u{1F}emulator:Pixel_9\u{1F}h2") == nil)

        // A device with nothing under it has nothing to fold.
        var bare = pixel
        bare.apps = []
        bare.otherHosts = []
        let lone = SidebarRowsTests.sidebar(devices: [computer, bare])
        let rows = SidebarRows(
            lone, counts: SidebarRows.counts(of: lone), chosen: "all", folded: [], foldedDevices: [bare.key])
        #expect(rows.row(bare.key)?.folds == false && rows.row(bare.key)?.isFolded == false)
    }
}
