import AppSetup
import Foundation
import ReqlyBuild
import Testing

@Suite struct AppFoldersTests {
    private let environment = [
        "HOME": "/home/ana", "XDG_CONFIG_HOME": "/c", "XDG_STATE_HOME": "/s", "XDG_DATA_HOME": "/d",
    ]

    /// The package's build keeps each file where Reqly always has, so it finds what an earlier one
    /// kept. A development build keeps all but the certificate in folders of its own.
    @Test func keepsEachFileWhereThePlanSays() throws {
        let folders = AppFolders(options: try Options([]), environment: environment, build: .package)
        #expect(folders.settingsFile.path == "/c/reqly/Settings.json")
        #expect(folders.rulesFile.path == "/c/reqly/Rules.json")
        #expect(folders.connectionsFile.path == "/c/reqly/Connections.json")
        #expect(folders.protobufFile.path == "/c/reqly/Protobuf.json")
        #expect(folders.devicesFile.path == "/c/reqly/Devices.json")
        #expect(folders.sessionsFolder.path == "/s/reqly/Sessions")
        #expect(folders.crashReportsFolder.path == "/s/reqly/Crashes")
        #expect(folders.proxyRestoreFile.path == "/s/reqly/ProxyRestore.json")
        #expect(folders.rootFile.path == "/d/reqly/Certificate.dat")
        #expect(folders.secretsFile.path == "/d/reqly/Secrets.json")

        let development = AppFolders(options: try Options([]), environment: environment, build: .development)
        #expect(development.settingsFile.path == "/c/reqly-devel/Settings.json")
        #expect(development.rulesFile.path == "/c/reqly-devel/Rules.json")
        #expect(development.connectionsFile.path == "/c/reqly-devel/Connections.json")
        #expect(development.protobufFile.path == "/c/reqly-devel/Protobuf.json")
        #expect(development.devicesFile.path == "/c/reqly-devel/Devices.json")
        #expect(development.sessionsFolder.path == "/s/reqly-devel/Sessions")
        #expect(development.crashReportsFolder.path == "/s/reqly-devel/Crashes")
        #expect(development.proxyRestoreFile.path == "/s/reqly-devel/ProxyRestore.json")
        #expect(development.rootFile.path == "/d/reqly/Certificate.dat")
        #expect(development.secretsFile.path == "/d/reqly-devel/Secrets.json")
        #expect(development.protectsSecrets)

        // This program's build, as it was built.
        let current = AppFolders(options: try Options([]), environment: environment)
        #expect(current.settingsFile == (Build.current.isPackage ? folders : development).settingsFile)
    }

    @Test func takesTheCommandLinesFiles() throws {
        let options = try Options([
            "--settings-file", "/t/Settings.json", "--rules-file", "/t/Rules.json",
            "--connections-file", "/t/Connections.json", "--protobuf-file", "/t/Protobuf.json",
            "--devices-file", "/t/Devices.json", "--sessions-folder", "/t/Sessions",
            "--crash-reports-folder", "/t/Crashes", "--proxy-restore-file", "/t/ProxyRestore.json",
            "--root-file", "/t/Certificate.dat", "--secrets-stand-in", "/t/Secrets.json",
        ])
        let folders = AppFolders(options: options, environment: environment)
        #expect(folders.settingsFile.path == "/t/Settings.json")
        #expect(folders.rulesFile.path == "/t/Rules.json")
        #expect(folders.connectionsFile.path == "/t/Connections.json")
        #expect(folders.protobufFile.path == "/t/Protobuf.json")
        #expect(folders.devicesFile.path == "/t/Devices.json")
        #expect(folders.sessionsFolder.path == "/t/Sessions")
        #expect(folders.crashReportsFolder.path == "/t/Crashes")
        #expect(folders.proxyRestoreFile.path == "/t/ProxyRestore.json")
        #expect(folders.rootFile.path == "/t/Certificate.dat")
        #expect(folders.secretsFile.path == "/t/Secrets.json")
        #expect(!folders.protectsSecrets)
    }

    /// Connections of a run's own keep their secrets in a plain file beside them, unless a
    /// stand-in names one, so they never take the place of yours in your keyring.
    @Test func keepsOtherConnectionsSecretsBesideThem() throws {
        let own = AppFolders(
            options: try Options(["--connections-file", "/t/Connections.json"]), environment: environment)
        #expect(own.secretsFile.path == "/t/Connections-Secrets.json")
        #expect(!own.protectsSecrets)
        let yours = AppFolders(
            options: try Options(["--settings-file", "/t/Settings.json"]), environment: environment, build: .package)
        #expect(yours.connectionsFile.path == "/c/reqly/Connections.json")
        #expect(yours.secretsFile.path == "/d/reqly/Secrets.json")
        #expect(yours.protectsSecrets)
    }

    @Test func opensTheLiveSessionWithTheStandIns() throws {
        let options = try Options([
            "--sessions-folder", "/t/Sessions", "--proxy-settings-stand-in", "/t/proxy.json",
            "--proxy-restore-file", "/t/ProxyRestore.json", "--root-stand-in", "/t/Root.dat",
        ])
        let open = AppFolders(options: options, environment: environment).openOptions(options)
        #expect(open.sessionsFolder == "/t/Sessions")
        #expect(open.file == nil)
        #expect(open.setsSystemProxy == true)
        #expect(open.proxyRestoreFile == "/t/ProxyRestore.json")
        #expect(open.proxySettingsStandIn == "/t/proxy.json")
        #expect(open.findsApps == true)
        #expect(open.rootStandIn == "/t/Root.dat")

        #expect(open.sessionLimit == nil)

        let real = try Options([])
        let realOpen = AppFolders(options: real, environment: environment).openOptions(real)
        #expect(realOpen.setsSystemProxy == true)
        #expect(realOpen.proxySettingsStandIn == nil)
        #expect(realOpen.rootStandIn == nil)
        #expect(realOpen.rootFile == "/d/reqly/Certificate.dat")
        #expect(realOpen.file == nil && realOpen.sessionLimit == nil)
    }

    /// The self-check's saved session opens in place of a live one, and its limit goes to the
    /// session.
    @Test func opensTheSelfChecksSession() throws {
        let options = try Options([
            "--smoke", "/t/report.txt", "--smoke-session", "/t/Mac 1.0.reqly", "--session-limit", "300",
        ])
        let open = AppFolders(options: options, environment: environment).openOptions(options)
        #expect(open.file == "/t/Mac 1.0.reqly" && open.sessionLimit == 300)
        #expect(open.rootFile == nil && open.setsSystemProxy == false)
    }

    /// A file opened in a window of its own, from Files or Open…, never captures, so it gets none of
    /// the live session's parts, even in a run that has them.
    @Test func opensAFileWithNothingOfTheLiveSessions() throws {
        let options = try Options(["--root-stand-in", "/t/Root.dat", "--proxy-settings-stand-in", "/t/Proxy.json"])
        let open = AppFolders(options: options, environment: environment, build: .package).openOptions(
            file: "/home/ana/Windows.reqly", options)
        #expect(open.file == "/home/ana/Windows.reqly" && open.sessionsFolder == "/s/reqly/Sessions")
        #expect(open.setsSystemProxy == false && open.findsApps == false && open.proxySettingsStandIn == nil)
        #expect(open.rootFile == nil && open.rootStandIn == nil && open.proxyRestoreFile == nil)
    }

    /// A test run never reaches the files the Reqly you use keeps, which runs beside it: not its
    /// restore file, and not your certificate store.
    @Test func keepsATestRunAwayFromYourRestoreFileAndCertificate() throws {
        let standIn = try Options(["--proxy-settings-stand-in", "/t/ProxySettings.json"])
        let folders = AppFolders(options: standIn, environment: environment)
        #expect(folders.proxyRestoreFile.path == "/t/ProxySettings-Restore.json")
        #expect(folders.openOptions(standIn).proxyRestoreFile == "/t/ProxySettings-Restore.json")

        for arguments in [
            ["--settings-file", "/t/Settings.json"], ["--app-id", "net.reqly.Test"], ["--smoke", "/t/report.txt"],
            ["--root-file", "/t/Certificate.dat", "--secrets-stand-in", "/t/Secrets.json"],
        ] {
            let testRun = try Options(arguments)
            #expect(!testRun.usesYourCertificates)
            #expect(AppFolders(options: testRun, environment: environment).openOptions(testRun).rootFile == nil)
        }
        #expect(try Options([]).usesYourCertificates)
        #expect(try Options(["--trust-helper", "/usr/local/libexec/reqly/reqly-trust"]).usesYourCertificates)
    }

    @Test func makesASessionsFolderOnlyYouCanOpen() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = folder.appending(path: "state")
        let sessions = state.appending(path: "\(Build.current.folderName)/Sessions")
        let folders = AppFolders(options: try Options([]), environment: ["XDG_STATE_HOME": state.path])
        #expect(folders.sessionsFolder.path == sessions.path)
        try folders.makeSessionsFolder()
        #expect(try mode(of: sessions) == 0o700)
        // One made before, which others could open, is made private too.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sessions.path)
        try folders.makeSessionsFolder()
        #expect(try mode(of: sessions) == 0o700)
    }

    /// A folder the command line names that's there already may be one of yours, such as
    /// Documents, so it keeps its permissions. One Reqly makes is private.
    @Test func leavesTheModeOfAFolderYouNameAlone() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let yours = folder.appending(path: "Documents")
        try FileManager.default.createDirectory(at: yours, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: yours.path)
        try AppFolders(options: try Options(["--sessions-folder", yours.path]), environment: environment)
            .makeSessionsFolder()
        #expect(try mode(of: yours) == 0o755)

        let made = folder.appending(path: "test/Sessions")
        try AppFolders(options: try Options(["--sessions-folder", made.path]), environment: environment)
            .makeSessionsFolder()
        #expect(try mode(of: made) == 0o700)
    }
}
