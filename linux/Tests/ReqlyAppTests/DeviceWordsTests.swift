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
