/// Which build of Reqly for Linux this program is, and the names that follow from it.
///
/// Only the package's build is Reqly, `net.reqly.Reqly`: a program built with
/// `-Xswiftc -DREQLY_PACKAGE`, as the `.deb` is. Every other build, such as one from the build
/// folder or a copy installed by hand for a desktop, is a development build,
/// `net.reqly.Reqly.Devel`, so it never mixes with an installed Reqly: its D-Bus name, desktop
/// file, icon, login entry, watcher, run-time folder, settings, state and secrets are its own. It
/// shares only the certificate, in your keyring and in `~/.local/share/reqly`, so it decrypts with
/// the one your browsers and computer already trust. The build decides, not where the program is,
/// so a copy can't change its ID by being moved.
public struct Build: Sendable, Equatable {
    /// Whether it's the package's build.
    public let isPackage: Bool

    /// The package's build, Reqly.
    public static let package = Build(isPackage: true)
    /// A development build, which isn't the package's.
    public static let development = Build(isPackage: false)
    /// Both builds, the package's first.
    public static let all = [package, development]

    #if REQLY_PACKAGE
        /// This program's build.
        public static let current = package
    #else
        /// This program's build.
        public static let current = development
    #endif

    /// Whether it's a development build, which never checks for updates.
    public var isDevelopment: Bool { !isPackage }

    /// The app ID: the name a running Reqly holds on the session bus, its desktop file's name and
    /// its icon's, and the start of its other names, such as its login entry's.
    public var appID: String { isPackage ? "net.reqly.Reqly" : "net.reqly.Reqly.Devel" }

    /// Its name, as its desktop file has it: Reqly, or Reqly (Development).
    public var name: String { isPackage ? "Reqly" : "Reqly (Development)" }

    /// The name of its own folder in each of the XDG base directories, for its settings, its state,
    /// its secrets when there's no keyring, and its cache: `reqly`, or `reqly-devel`.
    public var folderName: String { isPackage ? "reqly" : "reqly-devel" }

    /// The folder in your data folder that every build keeps the certificate in, `reqly`, as
    /// Reqly always has.
    public static let certificateFolderName = "reqly"
}
