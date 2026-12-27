import CoreInterface
import Foundation
import LinuxSystem

/// How this run of Reqly is set up, from its command line: `--name value`, with the Windows app's
/// names where Windows has them (windows/Reqly/AppOptions.cs). Test runs point everything at files
/// of their own and use stand-ins for your settings, as the Mac's and Windows' test launches do:
///
///     reqly --proxy-settings-stand-in <file> --proxy-restore-file <file> --root-stand-in <file>
///         --secrets-stand-in <file> --settings-file <file> --sessions-folder <dir> --port 9191
///
/// A run given a stand-in, its own settings file, a session limit or a `--smoke` option is a test
/// run: it runs beside a Reqly that's open, and leaves your desktop's proxy alone unless it has a
/// stand-in for it.
public struct Options: Sendable, Equatable {
    /// What the run does.
    public enum Command: Sendable, Equatable {
        /// Opens Reqly's window, or brings back the one that's open.
        case open
        /// `--remove-certificate`: removes Reqly's certificate for your account, with no window.
        case removeCertificate
        case help
        case version
    }

    /// A command line Reqly can't follow, with what to fix.
    public struct UsageError: Error, Equatable, CustomStringConvertible {
        public var description: String

        public init(_ description: String) {
            self.description = description
        }
    }

    public var command = Command.open
    /// The port, in place of the one in your settings. 0 picks a free one.
    public var port: Int?
    /// Whether capturing starts at once, in place of the choice in your settings.
    public var startsCapturing: Bool?
    /// `--start-capturing`: the desktop file's Start Capturing. Capturing starts in the Reqly that's
    /// running, through its `start-capturing` action, or else in this one, which starts. It takes
    /// no files: the Reqly that's running gets only the action, and files open without capturing.
    public var startCapturing = false
    /// A JSON file that stands in for your desktop's proxy settings, so the switch runs without
    /// changing yours.
    public var proxySettingsStandIn: String?
    /// Your settings while Reqly captures. With a stand-in and no file named, it's the stand-in's
    /// own, beside it, never the one the Reqly you use keeps.
    public var proxyRestoreFile: String?
    public var settingsFile: String?
    public var sessionsFolder: String?
    /// Where Reqly's standard error goes, such as GLib's warnings, in place of the terminal's.
    public var logFile: String?
    /// Where Reqly's certificate goes, and its key when there's no keyring.
    public var rootFile: String?
    /// A plain file for a certificate that counts as trusted, so the run decrypts while nothing on
    /// the computer trusts it: not your browsers, Firefox or the computer's list.
    public var rootStandIn: String?
    /// The root helper to trust the certificate in the computer's list with, such as a development
    /// build's copy, in place of the installed one. pkexec runs it as root, so it's a full path.
    public var trustHelper: String?

    // With Windows' names: the rules, connections, protobuf and devices files, the secrets, the
    // network devices choice, the update check and Welcome's. The crash reports come in Step 6;
    // they're taken now, so test runs have Windows' command lines.
    public var rulesFile: String?
    public var connectionsFile: String?
    public var protobufFile: String?
    public var devicesFile: String?
    /// A plain file for the secrets, so the run needs nothing of your keyring. Giving one makes
    /// the run a test run already.
    public var secretsStandIn: String?
    public var crashReportsFolder: String?
    /// Whether devices on the network may connect, in place of the choice in your settings.
    public var allowsNetworkDevices: Bool?
    /// Whether Reqly checks for a newer version once a day, in place of the choice in your
    /// settings. A test run never does.
    public var checksForUpdates: Bool?
    /// A list of packages to check for a newer version in, in place of apt.reqly.net's: a file's
    /// full path, a `file:` address or an `https:` one, such as a test repository's. It doesn't
    /// make a run a test run, which checks only with it, and only with Check Now.
    public var updatesFeed: String?
    /// A file of certificates, in PEM, that are the only roots trusted for `updatesFeed` in place
    /// of the system's, as a test's throwaway authority's. Only for a feed on this computer, at
    /// 127.0.0.1, ::1 or localhost, so it can't weaken the check of any other server, and giving
    /// one makes the run a test run.
    public var updatesTrust: String?
    /// A folder that stands in for `/etc/apt`, whose sources say whether apt has Reqly's
    /// repository, and a file for dpkg's record, `/var/lib/dpkg/status`, which says which version
    /// is installed. Giving either makes the run a test run.
    public var aptSourcesStandIn: String?
    public var dpkgStatusStandIn: String?
    /// Whether Welcome to Reqly counts as seen, in place of your settings: yes keeps it from
    /// showing by itself, and no shows it as the live window first shows, whatever they say.
    public var hasSeenWelcome: Bool?
    /// A program that stands in for adb, such as the self-check's script, in place of the adb
    /// Reqly finds, so no real adb runs. Giving one makes the run a test run already.
    public var adbStandIn: String?
    /// Files to open, sessions and HAR files, each in a window of its own, in the Reqly that's
    /// running, as Files' Open With and the desktop file's `%F` pass them: paths, or URIs.
    public var files: [String] = []

    /// Light or dark, whatever your desktop uses, for pictures of both.
    public var theme: Theme?
    /// `--smoke <report>`: runs the self-check, writes what it found to the report, and quits.
    public var smokeReport: String?
    /// The self-check's parts to run, or all of them.
    public var smokeParts: [String]?
    /// `--smoke-session <file>`: a saved session the run opens in place of a new, live one, such
    /// as one the Mac saved, for the self-check to show what's in it.
    public var smokeSession: String?
    /// `--smoke-crash <kind>`: crashes Reqly on purpose once its live window shows, where the kind
    /// says, so the self-check sees Swift's report of it, and the offer to report it at the next
    /// launch, as Windows' `--smoke-crash` does.
    public var smokeCrash: SmokeCrash?
    /// The most requests the session keeps, in place of 100,000, as the Mac's `-sessionLimit`
    /// does, so the self-check reaches the limit with a few hundred.
    public var sessionLimit: Int?
    /// An application ID of the run's own, in place of Reqly's, under which a test run is the
    /// only one, as a real run is under Reqly's: the self-check starts two with the same ID.
    public var appID: String?
    /// How long a test run's close waits before it starts, in milliseconds, as a close that takes
    /// long does, such as at logout on a busy computer: the self-check's logout part makes one.
    public var closeDelay: Int?
    /// The D-Bus address of a stand-in for logind, which Reqly asks whether your session is locked,
    /// in place of the system bus's, as the self-check's tray part gives.
    public var logindBus: String?
    /// `--sets-system-proxy`, when it's given.
    private var setsSystemProxyOption: Bool?

    public enum Theme: String, Sendable {
        case light, dark
    }

    /// Where `--smoke-crash` crashes Reqly: in the core, on its threads; on the main thread, in a
    /// task of Swift's main actor; in a GTK signal's handler; in GLib's idle callback; as the app
    /// takes in an event of the core's; or in GLib itself, which stops Reqly with an error, after a
    /// GTK critical.
    public enum SmokeCrash: String, Sendable, CaseIterable {
        case core
        case mainThread = "main-thread"
        case signal, idle, event, glib
    }

    public init(_ arguments: [String]) throws(UsageError) {
        var rest = arguments[...]
        while let name = rest.popFirst() {
            func value() throws(UsageError) -> String {
                guard let value = rest.popFirst() else { throw UsageError("\(name) needs a value.") }
                return value
            }
            func yesOrNo() throws(UsageError) -> Bool {
                switch try value() {
                case "yes": return true
                case "no": return false
                case let other: throw UsageError("\(name) takes yes or no, not \(other).")
                }
            }
            switch name {
            case "--help", "-h": command = .help
            case "--version": command = .version
            case "--remove-certificate": command = .removeCertificate
            case "--port":
                let text = try value()
                guard let number = Int(text), (0...65535).contains(number) else {
                    throw UsageError("--port takes a number from 0 to 65535, not \(text).")
                }
                port = number
            case "--starts-capturing": startsCapturing = try yesOrNo()
            case "--start-capturing": startCapturing = true
            case "--sets-system-proxy": setsSystemProxyOption = try yesOrNo()
            case "--proxy-settings-stand-in": proxySettingsStandIn = try value()
            case "--proxy-restore-file": proxyRestoreFile = try value()
            case "--settings-file": settingsFile = try value()
            case "--rules-file": rulesFile = try value()
            case "--connections-file": connectionsFile = try value()
            case "--protobuf-file": protobufFile = try value()
            case "--devices-file": devicesFile = try value()
            case "--sessions-folder": sessionsFolder = try value()
            case "--crash-reports-folder": crashReportsFolder = try value()
            case "--log-file": logFile = try value()
            case "--secrets-stand-in": secretsStandIn = try value()
            case "--root-file": rootFile = try value()
            case "--root-stand-in": rootStandIn = try value()
            case "--trust-helper":
                // pkexec looks a bare name up in PATH, so it could run another program than the
                // one Reqly checked.
                let path = try value()
                guard path.hasPrefix("/") else {
                    throw UsageError("--trust-helper takes the helper's full path, starting with /, not \(path).")
                }
                trustHelper = path
            case "--allows-network-devices": allowsNetworkDevices = try yesOrNo()
            case "--checks-for-updates": checksForUpdates = try yesOrNo()
            case "--updates-feed":
                let feed = try value()
                guard Self.updatesFeedAddress(feed) != nil else {
                    throw UsageError("--updates-feed takes a file's full path, or an https: address, not \(feed).")
                }
                updatesFeed = feed
            case "--updates-trust": updatesTrust = try value()
            case "--apt-sources-stand-in": aptSourcesStandIn = try value()
            case "--dpkg-status-stand-in": dpkgStatusStandIn = try value()
            case "--has-seen-welcome": hasSeenWelcome = try yesOrNo()
            case "--adb-stand-in":
                // A bare name would be looked up in PATH, which may have a real adb.
                let path = try value()
                guard path.hasPrefix("/") else {
                    throw UsageError("--adb-stand-in takes the program's full path, starting with /, not \(path).")
                }
                adbStandIn = path
            case "--theme":
                let text = try value()
                guard let chosen = Theme(rawValue: text) else {
                    throw UsageError("--theme takes light or dark, not \(text).")
                }
                theme = chosen
            case "--smoke": smokeReport = try value()
            case "--smoke-parts":
                let parts = try value().split(separator: ",").map(String.init)
                guard !parts.isEmpty else { throw UsageError("--smoke-parts needs the names of parts.") }
                smokeParts = parts
            case "--smoke-session": smokeSession = try value()
            case "--smoke-crash":
                let text = try value()
                guard let kind = SmokeCrash(rawValue: text) else {
                    let kinds = SmokeCrash.allCases.map(\.rawValue).joined(separator: ", ")
                    throw UsageError("--smoke-crash takes \(kinds), not \(text).")
                }
                smokeCrash = kind
            case "--session-limit":
                let text = try value()
                guard let number = Int(text), number > 0 else {
                    throw UsageError("--session-limit takes a number of requests, 1 or more, not \(text).")
                }
                sessionLimit = number
            case "--app-id": appID = try value()
            case "--logind-bus": logindBus = try value()
            case "--close-delay":
                let text = try value()
                guard let number = Int(text), (0...60000).contains(number) else {
                    throw UsageError("--close-delay takes milliseconds, from 0 to 60000, not \(text).")
                }
                closeDelay = number
            case let file where !file.hasPrefix("-"):
                files.append(file)
            default:
                throw UsageError("Reqly has no option \(name). See reqly --help.")
            }
        }
        if startCapturing, !files.isEmpty {
            throw UsageError("--start-capturing takes no files. Open them with reqly <file>.")
        }
        if updatesTrust != nil {
            let feed = updatesFeed.flatMap { URLComponents(string: $0) }
            guard feed?.scheme?.lowercased() == "https", let host = feed?.host?.lowercased(),
                ["127.0.0.1", "::1", "[::1]", "localhost"].contains(host)
            else {
                throw UsageError(
                    "--updates-trust takes only an --updates-feed on this computer, such as "
                        + "https://127.0.0.1:8443/Packages.")
            }
        }
    }

    /// The list `--updates-feed` names, as the update check reads it: a file's full path, a
    /// `file:` address, or an `https:` address with a host. Nil for anything else, such as an
    /// address whose port isn't a number, which Reqly couldn't read.
    public static func updatesFeedAddress(_ feed: String) -> URL? {
        if feed.hasPrefix("/") {
            return URL(filePath: feed)
        }
        guard let address = URL(string: feed), let scheme = address.scheme?.lowercased() else { return nil }
        if scheme == "file" {
            return address.isFileURL && address.path.hasPrefix("/") ? address : nil
        }
        guard scheme == "https", let host = address.host, !host.isEmpty else { return nil }
        return address
    }

    /// Whether this is a test run: one given a stand-in, its own settings file, its own
    /// application ID, a session limit, `--updates-trust`, `--smoke`, `--smoke-session` or
    /// `--smoke-crash`.
    public var isTestRun: Bool {
        proxySettingsStandIn != nil || rootStandIn != nil || secretsStandIn != nil || settingsFile != nil
            || smokeReport != nil || appID != nil || sessionLimit != nil || smokeSession != nil || adbStandIn != nil
            || updatesTrust != nil || aptSourcesStandIn != nil || dpkgStatusStandIn != nil || smokeCrash != nil
    }

    /// Whether capturing points your desktop's proxy at Reqly, or the stand-in's: as
    /// `--sets-system-proxy` says, or else yes, but for a test run only with a stand-in, so a test
    /// never changes your own settings unless it's told to.
    public var setsSystemProxy: Bool {
        setsSystemProxyOption ?? (!isTestRun || proxySettingsStandIn != nil)
    }

    /// Whether HTTPS uses your certificate store: Reqly's certificate in your keyring, and the
    /// places that trust it. Only a real run does. A test run decrypts with its stand-in, or not at
    /// all, so it never changes your certificate, its key or the places that trust it.
    public var usesYourCertificates: Bool { !isTestRun }

    /// Linux's parts for the session, with `--trust-helper`'s root helper and `--adb-stand-in`'s
    /// program if there are.
    public var systemParts: SystemParts {
        trustHelper == nil && adbStandIn == nil ? .linux : .linux(trustHelper: trustHelper, adb: adbStandIn)
    }

    /// What `--help` says.
    public static let help = """
        Usage: reqly [options] [<file>...]

        Reqly shows what your apps send and receive. Each file, a session or a HAR file, opens in
        a window of its own, in the Reqly that's running.

          --remove-certificate  Remove Reqly's certificate from your browsers, this computer's
                                list and your keyring, then quit, as before uninstalling Reqly.
                                Removing it from the computer's list asks for a password.
          --start-capturing     Start capturing in the Reqly that's running, or start Reqly
                                and capture, as Start Capturing in its desktop file does.
          --help                Show this help, then quit.
          --version             Show Reqly's version, then quit.

        For test runs, each in place of your settings or of the file Reqly keeps:
          --port <number>                   --starts-capturing yes|no
          --sets-system-proxy yes|no        --proxy-settings-stand-in <file>
          --proxy-restore-file <file>       --settings-file <file>
          --sessions-folder <folder>        --log-file <file>
          --crash-reports-folder <folder>   --smoke-crash <kind>
          --root-file <file>                --root-stand-in <file>
          --trust-helper <full path>        --theme light|dark
          --smoke <report>                  --smoke-parts <part>,<part>...
          --smoke-session <file>            --session-limit <requests>
          --app-id <id>                     --close-delay <milliseconds>
          --rules-file <file>               --connections-file <file>
          --protobuf-file <file>            --devices-file <file>
          --secrets-stand-in <file>         --allows-network-devices yes|no
          --adb-stand-in <full path>        --has-seen-welcome yes|no
          --logind-bus <address>            --checks-for-updates yes|no
          --updates-feed <file or address>  --updates-trust <file>
          --apt-sources-stand-in <folder>   --dpkg-status-stand-in <file>

        A run with a stand-in, its own settings file, --app-id, --session-limit, --updates-trust
        or a --smoke option is a test run: it runs beside the Reqly that's open, as the only run
        under its --app-id if it has one, and changes your desktop's own proxy only when given
        --sets-system-proxy yes and no --proxy-settings-stand-in. It never uses your
        certificate: it decrypts only with --root-stand-in. A stand-in for the proxy keeps its
        restore file beside it, unless --proxy-restore-file names one. Connections are yours,
        with their secrets in your keyring, unless --connections-file names others, whose
        secrets go in a file beside them that only you can read, or --secrets-stand-in names
        one for them.
        --smoke-session opens a saved session in place of a new one, and --session-limit keeps
        that many requests at most, in place of 100,000.
        A test run never checks for updates by itself. With --updates-feed, a list of packages
        to check in place of apt.reqly.net's, Check Now checks it; --updates-trust names the
        only certificates trusted for a feed on this computer, in place of the system's.

        """
}
