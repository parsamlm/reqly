import Foundation
import ReqlyBuild

/// Where Reqly for Linux keeps its files, as the XDG base directories say: your settings in your
/// config folder, what it keeps while it runs in your state folder, and its certificate in your
/// data folder. A development build keeps its settings, its state and its secrets in folders of
/// its own, `reqly-devel`, and shares only the certificate's folder with the package's build: see
/// ``Build``.
public struct LinuxFolders: Sendable {
    /// `~/.config/reqly`, or a development build's `~/.config/reqly-devel`: the settings, the rules
    /// and the other files Reqly keeps as Windows does, in the same JSON.
    public var config: URL
    /// `~/.local/state/reqly`, or `~/.local/state/reqly-devel`: live sessions, crash files and the
    /// proxy restore file.
    public var state: URL
    /// `~/.local/share/reqly`, for every build: the certificate, and its key when there's no
    /// keyring. Only you can open it.
    public var data: URL
    /// Where the other secrets go when there's no keyring: ``data`` for the package's build, and
    /// `~/.local/share/reqly-devel` for a development build, so it never reads or replaces the
    /// package's.
    public var secretsFolder: URL

    /// The folders for `environment`, such as the process's own, and `build`. A variable that's
    /// empty or not an absolute path counts as unset, as the XDG specification says.
    public init(environment: [String: String] = ProcessInfo.processInfo.environment, build: Build = .current) {
        let home = URL(filePath: environment["HOME"] ?? NSHomeDirectory(), directoryHint: .isDirectory)
        func base(_ variable: String, _ fallback: String) -> URL {
            if let path = environment[variable], path.hasPrefix("/") {
                return URL(filePath: path, directoryHint: .isDirectory)
            }
            return home.appending(path: fallback, directoryHint: .isDirectory)
        }
        let own = build.folderName
        config = base("XDG_CONFIG_HOME", ".config").appending(path: own, directoryHint: .isDirectory)
        state = base("XDG_STATE_HOME", ".local/state").appending(path: own, directoryHint: .isDirectory)
        let dataHome = base("XDG_DATA_HOME", ".local/share")
        data = dataHome.appending(path: Build.certificateFolderName, directoryHint: .isDirectory)
        secretsFolder = dataHome.appending(path: own, directoryHint: .isDirectory)
    }

    /// Your proxy settings, kept while Reqly captures, so they come back if it quits
    /// unexpectedly.
    public var proxyRestoreFile: URL { state.appending(path: "ProxyRestore.json") }
    /// Where Reqly's certificate and its key go when there's no keyring to keep the key in, as
    /// `OpenOptions.rootFile`. The certificate's other files go beside it.
    public var rootFile: URL { data.appending(path: "Certificate.dat") }
    /// Where the upstream proxy's password and client certificates' keys go when there's no
    /// keyring to keep them in, as the core's `openConnections` call names it.
    public var secretsFile: URL { secretsFolder.appending(path: "Secrets.json") }
}
