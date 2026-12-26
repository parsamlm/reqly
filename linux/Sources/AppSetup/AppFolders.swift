import CoreInterface
import Foundation
import LinuxSystem
import ReqlyBuild

/// Where this run keeps each of its files: where the command line puts them, or else as the XDG
/// base directories say, through ``LinuxFolders``. Your settings and the other files Windows keeps
/// beside them go in `~/.config/reqly`, live sessions in `~/.local/state/reqly/Sessions`, and the
/// certificate and the secrets in `~/.local/share/reqly` when there's no keyring for them. A
/// development build keeps all but the certificate in `reqly-devel` folders instead.
public struct AppFolders: Sendable {
    /// Your settings for Reqly, ``AppSettings``.
    public var settingsFile: URL
    /// The rules, in the JSON the Mac and Windows keep them in.
    public var rulesFile: URL
    /// The upstream proxy, the reverse proxies and the client certificates.
    public var connectionsFile: URL
    /// The `.proto` files bodies are read with, and the message types chosen.
    public var protobufFile: URL
    /// The devices you let in, and the names you gave them.
    public var devicesFile: URL
    /// Each live session's folder, which can grow to gigabytes and goes when Reqly quits.
    public var sessionsFolder: URL
    public var crashReportsFolder: URL
    /// Your proxy settings while Reqly captures, so they come back if it quits unexpectedly.
    public var proxyRestoreFile: URL
    /// Reqly's certificate, and its key when there's no keyring.
    public var rootFile: URL
    /// The secrets, when there's no keyring for them, or a plain file: `--secrets-stand-in`'s, or
    /// one beside `--connections-file`'s file.
    public var secretsFile: URL
    /// Whether the secrets are kept in your keyring, or in ``secretsFile`` while there's none.
    /// Not for a run given connections of its own, whose secrets are in a plain file beside them,
    /// as Connections-Secrets.json for Connections.json: your keyring keeps your connections'
    /// secrets, which a save of the others' would have taken the place of.
    public var protectsSecrets: Bool
    /// Whether the command line named the sessions folder, which may then be a folder of yours.
    private let namesSessionsFolder: Bool

    /// The files for a run with `options`, in `build`'s folders that `environment` names, such as
    /// the process's own. A stand-in for your proxy settings keeps its restore file beside it, such
    /// as `ProxySettings-Restore.json` for `ProxySettings.json`, unless the command line names
    /// one: a test run never touches the restore file of the Reqly you use, which runs beside it.
    public init(
        options: Options, environment: [String: String] = ProcessInfo.processInfo.environment,
        build: Build = .current
    ) {
        let linux = LinuxFolders(environment: environment, build: build)
        func file(_ option: String?, _ fallback: URL) -> URL {
            option.map { URL(filePath: $0) } ?? fallback
        }
        func folder(_ option: String?, _ fallback: URL) -> URL {
            option.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? fallback
        }
        settingsFile = file(options.settingsFile, linux.config.appending(path: "Settings.json"))
        rulesFile = file(options.rulesFile, linux.config.appending(path: "Rules.json"))
        connectionsFile = file(options.connectionsFile, linux.config.appending(path: "Connections.json"))
        protobufFile = file(options.protobufFile, linux.config.appending(path: "Protobuf.json"))
        devicesFile = file(options.devicesFile, linux.config.appending(path: "Devices.json"))
        sessionsFolder = folder(
            options.sessionsFolder, linux.state.appending(path: "Sessions", directoryHint: .isDirectory))
        namesSessionsFolder = options.sessionsFolder != nil
        crashReportsFolder = folder(
            options.crashReportsFolder, linux.state.appending(path: "Crashes", directoryHint: .isDirectory))
        let standInsRestoreFile = options.proxySettingsStandIn.map { path in
            let standIn = URL(filePath: path)
            let name = standIn.deletingPathExtension().lastPathComponent
            return standIn.deletingLastPathComponent().appending(path: "\(name)-Restore.json")
        }
        proxyRestoreFile = file(options.proxyRestoreFile, standInsRestoreFile ?? linux.proxyRestoreFile)
        rootFile = file(options.rootFile, linux.rootFile)
        let connectionsSecrets = options.connectionsFile.map { path in
            let connections = URL(filePath: path)
            let name = connections.deletingPathExtension().lastPathComponent
            return connections.deletingLastPathComponent().appending(path: "\(name)-Secrets.json")
        }
        secretsFile = file(options.secretsStandIn, connectionsSecrets ?? linux.secretsFile)
        protectsSecrets = options.secretsStandIn == nil && options.connectionsFile == nil
    }

    /// Makes the sessions folder if it's missing, which only you can open: sessions hold whatever
    /// your apps sent, passwords and cookies included. Reqly's own folder is made private even when
    /// it's there already. One the command line names that's there already keeps its permissions,
    /// since it may be a folder of yours; each session in it is private all the same.
    public func makeSessionsFolder() throws {
        guard !namesSessionsFolder || !FileManager.default.fileExists(atPath: sessionsFolder.path) else { return }
        try FileManager.default.createDirectory(at: sessionsFolder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionsFolder.path)
    }

    /// What the session opens with: these files, and the stand-ins `options` names. It finds
    /// which app sent each request. Only a real run gets your certificate store, through the root
    /// file; a test run decrypts with its stand-in, or not at all. A test run may open a saved
    /// session instead of a live one, and keep fewer requests.
    public func openOptions(_ options: Options) -> OpenOptions {
        OpenOptions(
            sessionsFolder: sessionsFolder.path, file: options.smokeSession, setsSystemProxy: options.setsSystemProxy,
            proxyRestoreFile: proxyRestoreFile.path, proxySettingsStandIn: options.proxySettingsStandIn,
            findsApps: true, rootFile: options.usesYourCertificates ? rootFile.path : nil,
            rootStandIn: options.rootStandIn, sessionLimit: options.sessionLimit)
    }

    /// What a saved session or HAR file at `file` opens with, in a window of its own: a copy in the
    /// sessions folder, which goes as its window closes. It captures nothing, so it touches none of
    /// your settings, your certificate or your keyring.
    public func openOptions(file: String, _ options: Options) -> OpenOptions {
        OpenOptions(
            sessionsFolder: sessionsFolder.path, file: file, setsSystemProxy: false, findsApps: false,
            sessionLimit: options.sessionLimit)
    }
}
