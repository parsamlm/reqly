import CoreInterface
import DeviceBridge
import Foundation

// What the Devices window, its Your Android App… dialog, the question a device asks and the
// devices' status note say, in the Mac's words with this computer for this Mac, apart from the
// windows, so the words have tests of their own.

/// The Phones and Tablets page's words.
enum DeviceWords {
    static let windowTitle = "Devices"
    static let phonesTitle = "Phones and Tablets"
    static let emulatorsTitle = "Android Emulators"

    static let allowTitle = "Allow Devices on This Network"
    static let allowSubtitle =
        "Phones and tablets on the same Wi-Fi as this computer can send their traffic through Reqly. Reqly asks before it lets a new device in."

    static let waitingTitle = "Waiting for You"
    /// A device that waits, in Waiting for You.
    static func waiting(at address: String) -> String { "A device at \(address)" }
    static let dontAllow = "Don't Allow"
    static let allow = "Allow"

    static let setUpTitle = "Set Up a Device"
    static let startCapturing = "Start capturing, so devices can connect."
    static let startCapturingButton = "Start Capturing"
    static let setUpHTTPS = "Set up HTTPS to see the devices' HTTPS traffic."
    static let setUpHTTPSButton = "Set Up HTTPS…"
    /// Which certificate devices need, since a device keeps the one it was given.
    static func currentCertificate(_ name: String) -> String { "Devices need Reqly's current certificate, “\(name)”." }
    static let currentCertificateNote =
        "A device that trusted an earlier Reqly certificate rejects this one. Open the page above on it, install the certificate, and trust it again."

    /// The address devices open to set themselves up, which the QR code holds.
    static func setupAddress(_ address: String, port: Int) -> String { "http://\(address):\(port)/" }
    /// What screen readers call the QR code.
    static func codeName(_ url: String) -> String { "QR code for \(url)" }
    static let scanNote = "On the device, scan the code with the camera, or open this address in its browser:"
    static let copyAddress = "Copy Address"
    static let pageNote = "The page there has Reqly's certificate, and the steps for iPhone, iPad and Android."

    static let proxyTitle = "Proxy Settings"
    static let proxyNote =
        "On the device, enter these in the Wi-Fi network's proxy settings, under Manual. Set the proxy back to Off when you're done."
    static let server = "Server"
    static let port = "Port"
    /// Another of this computer's addresses, by its connection's name.
    static func on(_ interface: String) -> String { "On \(interface)" }
    static let noNetwork = "This computer isn't on a network that devices can reach."

    static let knownTitle = "Devices You Let In"
    static let knownEmpty = "The devices you let in show up here."
    static let forget = "Forget"
    static let forgetTip = "Reqly asks again the next time this device connects."

    /// A device you let in: the name you gave it, or its address.
    static func name(of device: DevicesState.Known) -> String {
        device.name.flatMap { $0.isEmpty ? nil : $0 } ?? device.address
    }

    /// What's under a device you let in: its address, and its hardware address when that's what
    /// Reqly knows it by.
    static func details(of device: DevicesState.Known) -> String {
        device.hardwareAddress.map { "\(device.address) · \($0)" } ?? device.address
    }

    /// ufw, Ubuntu's firewall, while it's on: it blocks devices until you allow Reqly's port.
    static let ufwNote = "ufw blocks devices until you allow Reqly's port:"
    static func ufwCommand(port: Int) -> String { "sudo ufw allow \(port)/tcp" }
}

/// The question a device that waits asks, over the live window, and the live window's banner while
/// one waits.
enum DeviceQuestionWords {
    static let heading = "Let This Device Use Reqly?"
    static func body(address: String) -> String {
        "A device at \(address) wants to send its traffic through Reqly. Allow it only if it's yours."
    }
    static let name = "Name"
    static let namePrompt = "Name it, if you like"

    /// How many more wait, after the one asked about, of `waiting` in all, or `nil` for none.
    static func moreWaiting(_ waiting: Int) -> String? {
        switch waiting - 1 {
        case ...0: nil
        case 1: "1 more device is waiting."
        case let more: "\(more) more devices are waiting."
        }
    }

    /// The live window's banner, while `waiting` devices wait.
    static func banner(waiting: Int) -> String {
        waiting > 1 ? "\(waiting) devices want to use Reqly" : "A device wants to use Reqly"
    }
    static let review = "Review…"
}

/// The Android Emulators page's words.
enum EmulatorWords {
    static let intro =
        "Android emulators send their traffic through Reqly once their proxy points at this computer. Reqly sets that up with adb."
    static let startCapturing = "Start capturing, so emulators can connect."
    static let runningTitle = "Running Emulators"
    static let refresh = "Refresh"
    static let none = "No emulators are running. Start one from Android Studio's Device Manager."
    /// Linux's own words for adb that isn't there, which the core says its own way for the Mac.
    static let adbMissing =
        "Reqly can't find adb. It comes with Android Studio, or install the adb package with sudo apt install adb."
    static let installCommand = "sudo apt install adb"
    static let useReqly = "Use Reqly"
    static let stopUsingReqly = "Stop Using Reqly"
    static let copyCertificate = "Copy Certificate"
    static let setUpHTTPSFirst = "Set up HTTPS first, with Set Up HTTPS… in the main menu."
    /// The spinner's name while Reqly changes an emulator, as the buttons stay as they were.
    static func changing(_ name: String) -> String { "Changing \(name)" }
    static let httpsTitle = "HTTPS"
    static let httpsSteps =
        "Copy Certificate puts Reqly's certificate in the emulator's Downloads and opens its security settings. There, choose Encryption & credentials › Install a certificate › CA certificate, then pick Reqly CA. On recent versions of Android, Encryption & credentials is under More security & privacy."
    static let httpsOptIn =
        "On Android 7 and later, apps trust it only if they opt in. Debug builds of your own apps can."

    /// What an emulator's row says under its name.
    static func status(of emulator: AndroidEmulator, usesReqly: Bool) -> String {
        guard emulator.isReady else { return "Starting up" }
        if usesReqly {
            return "Sends its traffic through Reqly"
        }
        if let proxy = emulator.proxy {
            return "Uses another proxy, \(proxy)"
        }
        return "Doesn't use Reqly"
    }

    /// What's wrong with the emulators, as the page says it: Linux's words when adb isn't there,
    /// or the core's.
    static func problem(of emulators: Emulators) -> String? {
        emulators.hasAdb ? emulators.problem : adbMissing
    }
}

/// Your Android App…'s words, from the Android Emulators page and the Phones and Tablets page: how
/// your own Android app's debug builds trust Reqly's certificate, with the core's network security
/// config and manifest attribute, as the Mac's and Windows' Devices windows say it. Code in the
/// words is between backticks, which ``plain(_:)`` drops and ``markup(_:)`` shows in monospace.
enum AndroidAppWords {
    static let button = "Your Android App…"
    static let title = "Your Android App"
    /// The Phones and Tablets page's line, beside the button.
    static let phonesLine = "Your own Android app's debug builds can trust Reqly's certificate too."

    static let intro =
        "Since Android 7, apps trust only the system's certificates. Your app's debug builds can trust Reqly's too, with a network security config. Release builds go on trusting only the system's."
    static let configTitle = "Add the Config"
    static let config =
        "Save this in your app's resources as `\(AndroidAppConfig.path)`, such as in `app/src/main/res/xml`."
    static let manifestTitle = "Name It in the Manifest"
    static let manifest = "In `AndroidManifest.xml`, add this to the `<application>` element:"
    /// Under the attribute: what Android ignores once the app has a config.
    static let cleartext =
        "Once your app has a network security config, Android ignores the manifest's `android:usesCleartextTraffic`. If your app sends plain HTTP, as React Native's debug builds do to Metro, allow it in the config instead: More on reqly.net says how."
    static let runTitle = "Run a Debug Build"
    static let run =
        "Install Reqly's certificate on the device or emulator and point it at Reqly, then run your app's debug build. Its HTTPS requests to the hosts you decrypt then show up in Reqly, decrypted."
    static let existingConfig =
        "If your app has a network security config already, add `\(AndroidAppConfig.userCertificates)` to the trust anchors of its `<debug-overrides>`. If it has no `<debug-overrides>`, add the one above."
    static let releaseTitle = "Release Builds Too"
    static let release =
        "To trust Reqly's certificate in release builds as well, use this config instead. Anyone who installs a certificate could then read your app's HTTPS, so keep it out of the builds you publish."
    static let pins =
        "Pins your app checks in its own code, such as with OkHttp's CertificatePinner, still apply. Flutter's HTTP client uses neither Android's proxy setting nor these certificates."
    static let more = "More on reqly.net"
    static let help = AndroidAppConfig.help.absoluteString

    /// A snippet the dialog shows, with Copy: the core's own text, what screen readers call its
    /// code, and its Copy.
    enum Snippet: CaseIterable {
        case config, manifestAttribute, releaseBuilds

        var text: String {
            switch self {
            case .config: AndroidAppConfig.debugBuilds
            case .manifestAttribute: AndroidAppConfig.manifestAttribute
            case .releaseBuilds: AndroidAppConfig.allBuilds
            }
        }

        var name: String {
            switch self {
            case .config: AndroidAppConfig.path.split(separator: "/").last.map(String.init) ?? AndroidAppConfig.path
            case .manifestAttribute: "Manifest attribute"
            case .releaseBuilds: "Release builds config"
            }
        }

        var copy: String {
            switch self {
            case .config: "Copy the Config"
            case .manifestAttribute: "Copy the Manifest Attribute"
            case .releaseBuilds: "Copy the Release Builds Config"
            }
        }
    }

    /// `words` as they read, without the backticks around their code.
    static func plain(_ words: String) -> String {
        words.replacingOccurrences(of: "`", with: "")
    }

    /// `words` as the dialog shows them, and screen readers hear them: without the backticks, their
    /// code kept on one line.
    static func shown(_ words: String) -> String {
        parts(of: words).map { $0.isCode ? unbroken($0.text) : $0.text }.joined()
    }

    /// `words` as Pango markup, their code in monospace, kept on one line.
    static func markup(_ words: String) -> String {
        parts(of: words).map { part in
            let escaped = part.text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            return part.isCode ? "<tt>\(unbroken(escaped))</tt>" : escaped
        }.joined()
    }

    /// `words` in parts: words, then code, between backticks, and so on.
    private static func parts(of words: String) -> [(text: String, isCode: Bool)] {
        words.split(separator: "`", omittingEmptySubsequences: false).enumerated().map { index, part in
            (String(part), !index.isMultiple(of: 2))
        }
    }

    /// `code` with a no-break space for each space and a word joiner after each hyphen, as the
    /// Mac's sheet has it, so a line never ends inside `<certificates src="user" />` or
    /// `<debug-overrides>`, which you type as it is. A path longer than the line still breaks at a
    /// slash.
    private static func unbroken(_ code: String) -> String {
        code.replacingOccurrences(of: " ", with: "\u{00A0}").replacingOccurrences(of: "-", with: "-\u{2060}")
    }
}

/// The devices' status note, while devices on the network can send their traffic through Reqly.
enum DeviceNotes {
    static let note = StatusNote(
        text: "Devices can connect",
        sentence:
            "Phones and tablets on this computer's network can send their traffic through Reqly, once you let each one in."
    )

    /// The note, while Reqly captures and lets devices on the network in, with nothing in the way,
    /// as the Mac and Windows say it.
    static func notes(isCapturing: Bool, devices: DevicesState?) -> [StatusNote] {
        guard isCapturing, let devices, devices.allowsNetworkDevices, devices.problem == nil else { return [] }
        return [note]
    }
}
