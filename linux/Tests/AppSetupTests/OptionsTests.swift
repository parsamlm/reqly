import AppSetup
import Foundation
import Testing

@Suite struct OptionsTests {
    @Test func readsTheWindowsAppsNames() throws {
        let options = try Options([
            "--port", "9191", "--starts-capturing", "yes", "--sets-system-proxy", "no",
            "--proxy-settings-stand-in", "/t/proxy.json", "--proxy-restore-file", "/t/restore.json",
            "--settings-file", "/t/Settings.json", "--rules-file", "/t/Rules.json",
            "--connections-file", "/t/Connections.json", "--protobuf-file", "/t/Protobuf.json",
            "--devices-file", "/t/Devices.json", "--sessions-folder", "/t/Sessions",
            "--crash-reports-folder", "/t/Crashes", "--log-file", "/t/reqly.log",
            "--secrets-stand-in", "/t/Secrets.json", "--root-file", "/t/Certificate.dat",
            "--root-stand-in", "/t/Root.dat", "--trust-helper", "/t/reqly-trust",
            "--allows-network-devices", "no", "--checks-for-updates", "no", "--has-seen-welcome", "yes",
            "--theme", "dark", "--smoke", "/t/report.txt", "--smoke-parts", "window,events",
        ])
        #expect(options.command == .open)
        #expect(options.port == 9191)
        #expect(options.startsCapturing == true)
        #expect(options.setsSystemProxy == false)
        #expect(options.proxySettingsStandIn == "/t/proxy.json")
        #expect(options.proxyRestoreFile == "/t/restore.json")
        #expect(options.settingsFile == "/t/Settings.json")
        #expect(options.rulesFile == "/t/Rules.json")
        #expect(options.connectionsFile == "/t/Connections.json")
        #expect(options.protobufFile == "/t/Protobuf.json")
        #expect(options.devicesFile == "/t/Devices.json")
        #expect(options.sessionsFolder == "/t/Sessions")
        #expect(options.crashReportsFolder == "/t/Crashes")
        #expect(options.logFile == "/t/reqly.log")
        #expect(options.secretsStandIn == "/t/Secrets.json")
        #expect(options.rootFile == "/t/Certificate.dat")
        #expect(options.rootStandIn == "/t/Root.dat")
        #expect(options.trustHelper == "/t/reqly-trust")
        #expect(options.allowsNetworkDevices == false)
        #expect(options.checksForUpdates == false)
        #expect(options.hasSeenWelcome == true)
        #expect(options.theme == .dark)
        #expect(options.smokeReport == "/t/report.txt")
        #expect(options.smokeParts == ["window", "events"])
        #expect(options.isTestRun)
    }

    @Test func knowsItsCommands() throws {
        #expect(try Options([]).command == .open)
        #expect(try Options(["--help"]).command == .help)
        #expect(try Options(["-h"]).command == .help)
        #expect(try Options(["--version"]).command == .version)
        let removal = try Options(["--remove-certificate", "--root-stand-in", "/t/Root.dat"])
        #expect(removal.command == .removeCertificate)
        #expect(removal.rootStandIn == "/t/Root.dat")
    }

    /// The files a desktop passes, paths or URIs, which the Reqly that's running opens, each in a
    /// window of its own.
    @Test func takesTheFilesADesktopPasses() throws {
        let options = try Options(["/home/ana/Documents/note.txt", "file:///etc/hostname"])
        #expect(options.command == .open)
        #expect(options.files == ["/home/ana/Documents/note.txt", "file:///etc/hostname"])
        #expect(!options.isTestRun)
        let mixed = try Options(["--port", "9191", "session.reqly"])
        #expect(mixed.port == 9191 && mixed.files == ["session.reqly"])
        #expect(try Options([]).files.isEmpty)
    }

    @Test func refusesWhatItCantFollow() {
        #expect(throws: Options.UsageError.self) { try Options(["--no-such-option", "1"]) }
        #expect(throws: Options.UsageError.self) { try Options(["-x"]) }
        #expect(throws: Options.UsageError.self) { try Options(["--settings-file"]) }
        #expect(throws: Options.UsageError.self) { try Options(["--port", "nine"]) }
        #expect(throws: Options.UsageError.self) { try Options(["--port", "70000"]) }
        #expect(throws: Options.UsageError.self) { try Options(["--sets-system-proxy", "maybe"]) }
        #expect(throws: Options.UsageError.self) { try Options(["--theme", "blue"]) }
        #expect(throws: Options.UsageError.self) { try Options(["--smoke-parts", ","]) }
        #expect(throws: Options.UsageError("--port takes a number from 0 to 65535, not -1.")) {
            try Options(["--port", "-1"])
        }
        // pkexec would look a bare name up in PATH.
        #expect(
            throws: Options.UsageError("--trust-helper takes the helper's full path, starting with /, not reqly-trust.")
        ) {
            try Options(["--trust-helper", "reqly-trust"])
        }
        #expect(throws: Options.UsageError.self) { try Options(["--trust-helper", "packaging/reqly-trust"]) }
    }

    /// The self-check's emulators part runs a stand-in for adb, by its full path, so no real adb
    /// runs, and the stand-in makes a test run, whose sessions find it in their system's parts.
    @Test func takesAStandInForAdb() throws {
        let options = try Options(["--adb-stand-in", "/t/adb"])
        #expect(options.adbStandIn == "/t/adb" && options.isTestRun)
        #expect(options.systemParts.findAdb()?.executable.path == "/t/adb")
        #expect(try Options([]).adbStandIn == nil)
        #expect(throws: Options.UsageError("--adb-stand-in takes the program's full path, starting with /, not adb.")) {
            try Options(["--adb-stand-in", "adb"])
        }
    }

    /// The self-check's logout part has a copy of Reqly close slowly. The delay alone doesn't make
    /// a test run, and only a test run waits.
    @Test func takesACloseDelay() throws {
        let options = try Options(["--close-delay", "1500"])
        #expect(options.closeDelay == 1500 && !options.isTestRun)
        #expect(throws: Options.UsageError("--close-delay takes milliseconds, from 0 to 60000, not soon.")) {
            try Options(["--close-delay", "soon"])
        }
        #expect(throws: Options.UsageError.self) { try Options(["--close-delay", "-1"]) }
    }

    /// The self-check opens a saved session, or keeps a few hundred requests to reach the limit
    /// with. Either makes a test run.
    @Test func takesASessionForTheSelfCheck() throws {
        let options = try Options(["--smoke-session", "/t/Mac 1.0.reqly", "--session-limit", "300"])
        #expect(options.smokeSession == "/t/Mac 1.0.reqly" && options.sessionLimit == 300)
        #expect(options.isTestRun && !options.setsSystemProxy && !options.usesYourCertificates)
        #expect(try Options(["--smoke-session", "/t/Mac 1.0.reqly"]).isTestRun)
        #expect(try Options(["--session-limit", "1"]).isTestRun)
        #expect(try Options([]).sessionLimit == nil && Options([]).smokeSession == nil)
        #expect(throws: Options.UsageError("--session-limit takes a number of requests, 1 or more, not 0.")) {
            try Options(["--session-limit", "0"])
        }
        #expect(throws: Options.UsageError.self) { try Options(["--session-limit", "many"]) }
        #expect(throws: Options.UsageError.self) { try Options(["--session-limit", "-3"]) }
        #expect(throws: Options.UsageError("--smoke-session needs a value.")) { try Options(["--smoke-session"]) }
    }

    /// A real run sets your desktop's proxy; a test run sets only a stand-in's, unless it's told
    /// otherwise.
    @Test func setsTheDesktopsProxyOnlyForARealRun() throws {
        let real = try Options(["--port", "9191"])
        #expect(!real.isTestRun)
        #expect(real.setsSystemProxy)
        #expect(try !Options(["--sets-system-proxy", "no"]).setsSystemProxy)

        for testRun in [
            ["--settings-file", "/t/Settings.json"], ["--root-stand-in", "/t/Root.dat"],
            ["--secrets-stand-in", "/t/Secrets.json"], ["--smoke", "/t/report.txt"],
        ] {
            let options = try Options(testRun)
            #expect(options.isTestRun)
            #expect(!options.setsSystemProxy)
        }
        let standIn = try Options(["--proxy-settings-stand-in", "/t/proxy.json"])
        #expect(standIn.isTestRun)
        #expect(standIn.setsSystemProxy)
        #expect(try Options(["--settings-file", "/t/Settings.json", "--sets-system-proxy", "yes"]).setsSystemProxy)
    }

    /// The desktop file's Start Capturing, which a real run takes, without files, as the Reqly
    /// that's running would get only the action, and the tray part's stand-in for logind. Neither
    /// makes a test run.
    @Test func takesStartCapturingAndAStandInForLogind() throws {
        let start = try Options(["--start-capturing"])
        #expect(start.startCapturing && start.command == .open && !start.isTestRun && start.files.isEmpty)
        #expect(try !Options([]).startCapturing)
        let noFiles = Options.UsageError("--start-capturing takes no files. Open them with reqly <file>.")
        #expect(throws: noFiles) { try Options(["--start-capturing", "session.reqly"]) }
        #expect(throws: noFiles) { try Options(["session.reqly", "--start-capturing"]) }
        #expect(try Options(["--port", "0", "--start-capturing"]).startCapturing)
        let logind = try Options(["--logind-bus", "unix:path=/t/logind"])
        #expect(logind.logindBus == "unix:path=/t/logind" && !logind.isTestRun)
        #expect(try Options([]).logindBus == nil)
        #expect(throws: Options.UsageError("--logind-bus needs a value.")) { try Options(["--logind-bus"]) }
        #expect(Options.help.contains("--start-capturing") && Options.help.contains("--logind-bus <address>"))
    }

    /// The update check's feed, which alone doesn't make a test run, and the stand-ins for apt's
    /// sources and dpkg's database, and the trust for a feed on this computer, which do.
    @Test func takesTheUpdateChecksStandIns() throws {
        let feed = try Options(["--updates-feed", "https://127.0.0.1:8443/dists/stable/main/binary-amd64/Packages"])
        #expect(feed.updatesFeed == "https://127.0.0.1:8443/dists/stable/main/binary-amd64/Packages")
        #expect(!feed.isTestRun && feed.updatesTrust == nil)
        #expect(try Options(["--updates-feed", "/srv/repo/Packages"]).updatesFeed == "/srv/repo/Packages")
        let file = "file:///srv/repo/Packages"
        #expect(try Options(["--updates-feed", file]).updatesFeed == file)
        let trusted = try Options([
            "--updates-feed", "https://127.0.0.1:8443/Packages", "--updates-trust", "/t/Authority.pem",
        ])
        #expect(trusted.updatesTrust == "/t/Authority.pem" && trusted.isTestRun)
        #expect(try Options(["--updates-feed", "https://localhost/P", "--updates-trust", "/t/a.pem"]).isTestRun)
        #expect(try Options(["--updates-trust", "/t/a.pem", "--updates-feed", "https://[::1]:1/P"]).isTestRun)
        let standIns = try Options(["--apt-sources-stand-in", "/t/apt", "--dpkg-database-stand-in", "/t/dpkg"])
        #expect(standIns.aptSourcesStandIn == "/t/apt" && standIns.dpkgDatabaseStandIn == "/t/dpkg")
        #expect(standIns.isTestRun)
        #expect(try Options(["--apt-sources-stand-in", "/t/apt"]).isTestRun)
        #expect(try Options(["--dpkg-database-stand-in", "/t/dpkg"]).isTestRun)
        #expect(try Options([]).dpkgDatabaseStandIn == nil)
        #expect(throws: Options.UsageError.self) { try Options(["--dpkg-status-stand-in", "/t/status"]) }
        #expect(try Options(["--checks-for-updates", "yes"]).checksForUpdates == true)
        #expect(try Options([]).checksForUpdates == nil)

        let notAFeed = Options.UsageError(
            "--updates-feed takes a file's full path, or an https: address, not Packages.")
        #expect(throws: notAFeed) { try Options(["--updates-feed", "Packages"]) }
        #expect(throws: Options.UsageError.self) { try Options(["--updates-feed", "http://127.0.0.1/Packages"]) }
        // Addresses Reqly couldn't read, which would otherwise leave it reading apt.reqly.net's.
        for unread in [
            "https://127.0.0.1:abc/Packages", "https://[::1/Packages", "https://exa mple.com/P", "https:///P",
            "file:Packages",
        ] {
            #expect(throws: Options.UsageError.self, "\(unread)") { try Options(["--updates-feed", unread]) }
            #expect(Options.updatesFeedAddress(unread) == nil, "\(unread)")
        }
        #expect(Options.updatesFeedAddress("/srv/repo/Packages") == URL(filePath: "/srv/repo/Packages"))
        #expect(Options.updatesFeedAddress("file:///srv/repo/Packages")?.path == "/srv/repo/Packages")
        #expect(Options.updatesFeedAddress("HTTPS://[::1]:8443/P")?.port == 8443)
        // The trust never reaches beyond this computer: never apt.reqly.net, nor any other server.
        let onlyHere = Options.UsageError(
            "--updates-trust takes only an --updates-feed on this computer, such as https://127.0.0.1:8443/Packages.")
        #expect(throws: onlyHere) { try Options(["--updates-trust", "/t/a.pem"]) }
        for elsewhere in ["https://apt.reqly.net/dists/stable/Packages", "https://127.0.0.1.example.com/P", "/t/P"] {
            #expect(throws: onlyHere) { try Options(["--updates-trust", "/t/a.pem", "--updates-feed", elsewhere]) }
        }
        let forTestRuns = Options.help.components(separatedBy: "For test runs")[1]
        let options = [
            "--updates-feed <file or address>", "--updates-trust <file>", "--apt-sources-stand-in <folder>",
            "--dpkg-database-stand-in <folder>", "--checks-for-updates yes|no",
        ]
        for option in options {
            #expect(forTestRuns.contains(option), "--help lacks \(option)")
        }
        #expect(Options.help.split(separator: "\n").allSatisfy { $0.count <= 96 })
    }

    /// The manual page, which the package installs, has each of the options reqly --help gives
    /// you, before those for test runs.
    @Test func manualPageHasTheHelpsOptions() throws {
        let page = try String(
            contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(
                path: "../../packaging/reqly.1"
            ).standardizedFileURL, encoding: .utf8)
        let yours = Options.help.components(separatedBy: "For test runs")[0].split(separator: "\n").compactMap {
            line -> String? in
            let words = line.split(separator: " ")
            return words.first?.hasPrefix("--") == true ? String(words[0]) : nil
        }
        #expect(yours == ["--remove-certificate", "--start-capturing", "--help", "--version"])
        for option in yours {
            let escaped = option.replacingOccurrences(of: "-", with: "\\-")
            #expect(page.contains("\n.B \(escaped)\n"), "reqly.1 lacks \(option)")
        }
    }

    /// The self-check's crash part crashes copies of Reqly on purpose, where --smoke-crash says,
    /// which makes a test run.
    @Test func takesWhereToCrash() throws {
        for kind in Options.SmokeCrash.allCases {
            let options = try Options(["--smoke-crash", kind.rawValue])
            #expect(options.smokeCrash == kind && options.isTestRun && !options.setsSystemProxy)
        }
        #expect(
            Options.SmokeCrash.allCases.map(\.rawValue) == ["core", "main-thread", "signal", "idle", "event", "glib"])
        #expect(try Options([]).smokeCrash == nil)
        #expect(
            throws: Options.UsageError("--smoke-crash takes core, main-thread, signal, idle, event, glib, not soon.")
        ) {
            try Options(["--smoke-crash", "soon"])
        }
        #expect(throws: Options.UsageError("--smoke-crash needs a value.")) { try Options(["--smoke-crash"]) }
        #expect(Options.help.contains("--smoke-crash <kind>"))
    }

    @Test func takesTheLastOfAnOptionGivenTwice() throws {
        let options = try Options(["--port", "9191", "--sets-system-proxy", "yes", "--port", "9292"])
        #expect(options.port == 9292)
        #expect(try Options(["--sets-system-proxy", "yes", "--sets-system-proxy", "no"]).setsSystemProxy == false)
    }
}
