import AppSetup
import CGtk
import CoreInterface
import Foundation
import GtkBinding
import LinuxApps
import LinuxDesktop
import LinuxSystem
import LinuxTrust
import ReqlyBuild

extension SelfCheck {
    /// Which build this is, and the names and folders that follow from it.
    static let buildParts: [Part] = [
        Part(name: "build") { try await $0.checkBuild() }
    ]

    /// The names this build gives what it makes, and the folders it keeps its files in: a
    /// development build's own, after `net.reqly.Reqly.Devel` and in `reqly-devel` folders, or the
    /// package's, after `net.reqly.Reqly` and in `reqly` folders, as Reqly has always had them.
    /// Either way the certificate is the one both share. A development build's windows are
    /// striped, with libadwaita's `devel` style. Nothing is written: it only works out where
    /// things go.
    func checkBuild() async throws {
        let isDevelopment = App.isDevelopmentBuild
        let id = isDevelopment ? "net.reqly.Reqly.Devel" : "net.reqly.Reqly"
        let own = isDevelopment ? "reqly-devel" : "reqly"
        try require(App.id == id && Build.current.appID == id, "the app ID is \(App.id), not \(id)")
        note(isDevelopment ? "a development build, \(id)" : "the package's build, \(id)")

        // The application's ID, unless --app-id names another, and the program's name, which is
        // the window's X11 class.
        let application = string(g_application_get_application_id(cast(app.application))) ?? ""
        try require(application == (app.options.appID ?? id), "the application's ID is \(application)")
        let program = string(g_get_prgname()) ?? ""
        try require(program == id, "the program's name is \(program)")
        try require(ProxyGuard.appName == id, "a running Reqly holds \(ProxyGuard.appName) on the session bus")
        note("application: \(application), the program's name \(program), and on the session bus \(id)")

        // The live window, and one made now, as Rules or a composer is.
        let made = try present(adw_application_window_new(cast(app.application)), "no window was made")
        defer { gtk_window_destroy(cast(made)) }
        for (name, shown) in [("the live window", window.window), ("a window made now", made)] {
            let isStriped = gtk_widget_has_css_class(shown, "devel") != 0
            try require(isStriped == isDevelopment, "\(name) is \(isStriped ? "" : "not ")striped")
        }
        note(isDevelopment ? "windows: striped, with libadwaita's devel style" : "windows: not striped")

        // The app's icon, at every size, where GTK finds it: in the checkout it was built from, for a
        // run from the build folder, or in /usr/share/icons, where the package puts it, and only
        // there for the package's program.
        let theme = try present(gtk_icon_theme_get_for_display(gdk_display_get_default()), "there's no icon theme")
        try require(gtk_icon_theme_has_icon(theme, id) != 0, "the icon theme has no \(id)")
        var iconFolders: Set<String> = []
        for size: Int32 in [16, 24, 32, 48, 64, 128, 256, 512] {
            let icon = gtk_icon_theme_lookup_icon(
                theme, id, nil, size, 1, GTK_TEXT_DIR_LTR, GtkIconLookupFlags(rawValue: 0))
            defer { g_object_unref(raw(icon)) }
            let file = gtk_icon_paintable_get_file(icon)
            defer { g_object_unref(raw(file)) }
            let path = takeString(g_file_get_path(file)) ?? ""
            let place = "/\(size)x\(size)/apps/\(id).png"
            try require(
                path.hasSuffix("/hicolor" + place), "at \(size) pixels, the icon is \(path.isEmpty ? "missing" : path)")
            iconFolders.insert(String(path.dropLast(place.count)))
        }
        // The package's program takes only the icons the package installs.
        if !Icons.usesCheckoutIcons(program: ProxyGuard.currentExecutable) {
            try require(iconFolders == ["/usr/share/icons/hicolor"], "the installed program's icon isn't the package's")
        }
        note("app icon: \(id), at its 8 sizes, 16 to 512 pixels, from \(iconFolders.sorted().joined(separator: ", "))")

        // What's named after the app ID: the login entry, the watcher, the requests you write, and
        // the run-time folder.
        let environment = ProcessInfo.processInfo.environment
        func folder(_ variable: String) throws -> String {
            try present(environment[variable], "the run has no \(variable)")
        }
        let config = try folder("XDG_CONFIG_HOME")
        let state = try folder("XDG_STATE_HOME")
        let data = try folder("XDG_DATA_HOME")
        let runtime = try folder("XDG_RUNTIME_DIR")
        let entry = LoginEntry()
        try require(
            entry.file.path == config + "/autostart/\(id)-restore-proxy.desktop"
                && entry.folderNote?.path == state + "/\(own)/MadeAutostartFolder",
            "the login entry is \(entry.file.path), its folder's note \(entry.folderNote?.path ?? "none")")
        let watcher = ProxyGuard.watcherUnit(pid: 4242, started: 1)
        try require(watcher == "\(id)-restore-4242", "the watcher for process 4242 is \(watcher)")
        try require(
            Crediting.reqlyID == id && SystemParts.linuxReqly.bundleID == id,
            "the requests you write are \(SystemParts.linuxReqly.bundleID ?? "nobody")'s")
        try require(
            Crediting.reqlyIDs == ["net.reqly.Reqly", "net.reqly.Reqly.Devel"],
            "Reqly is credited by \(Crediting.reqlyIDs.sorted())")
        let icons = Icons.folder(environment: environment)?.path
        let images = PreviewView.openingFolder(environment: environment)?.path
        try require(
            icons == runtime + "/\(id)/icons" && images == runtime + "/\(id)/images",
            "the run-time folders are \(icons ?? "none") and \(images ?? "none")")
        note("login entry: \(entry.file.lastPathComponent), watcher: \(watcher), requests you write: \(id)")
        note("run-time folder: \(id)")

        // Its own settings, state and secrets, and the certificate both builds share.
        let folders = AppFolders(options: try Options([]), environment: environment)
        let files: [(String, URL, String)] = [
            ("settings", folders.settingsFile, "\(config)/\(own)/Settings.json"),
            ("rules", folders.rulesFile, "\(config)/\(own)/Rules.json"),
            ("devices", folders.devicesFile, "\(config)/\(own)/Devices.json"),
            ("sessions", folders.sessionsFolder, "\(state)/\(own)/Sessions"),
            ("crash reports", folders.crashReportsFolder, "\(state)/\(own)/Crashes"),
            ("restore file", folders.proxyRestoreFile, "\(state)/\(own)/ProxyRestore.json"),
            ("secrets", folders.secretsFile, "\(data)/\(own)/Secrets.json"),
        ]
        for (name, file, wanted) in files {
            try require(file.path == wanted, "the \(name) are at \(file.path), not \(wanted)")
        }
        let secrets = SecretServiceKeyring.Item.secrets
        try require(secrets.schema == "\(id).Secrets", "the keyring's secrets item is \(secrets.schema)")
        let kept = try present(
            SystemParts.linux.secrets(folders.secretsFile, true) as? KeyringSecrets, "the secrets aren't the keyring's")
        try require(
            (kept.keyring as? SecretServiceKeyring)?.item == secrets && kept.file == folders.secretsFile,
            "the secrets are kept in \(kept.file.path)")
        note(
            "its own: Settings.json and the others in $XDG_CONFIG_HOME/\(own), Sessions, Crashes and "
                + "ProxyRestore.json in $XDG_STATE_HOME/\(own), Secrets.json in $XDG_DATA_HOME/\(own), and the "
                + "keyring's \(secrets.schema), “\(secrets.label)”")

        let store = SystemParts.linuxRootStore(file: folders.rootFile)
        let shared = [store.file, store.pemFile, store.bundleFile, store.recordFile].map(\.path)
        let names = ["Certificate.dat", "Reqly CA.pem", "ca-certificates.crt", "CertificateRecord.json"]
        try require(
            shared == names.map { "\(data)/reqly/\($0)" } && store.keys.file == folders.rootFile,
            "the certificate's files are \(shared)")
        let certificate = SecretServiceKeyring.Item.certificate
        try require(
            certificate.schema == "net.reqly.Reqly.Certificate"
                && (store.keys.keyring as? SecretServiceKeyring)?.item == certificate,
            "the keyring's certificate item is \(certificate.schema)")
        note(
            "shared: \(names.joined(separator: ", ")) in $XDG_DATA_HOME/reqly, and the keyring's "
                + "\(certificate.schema), “\(certificate.label)”")
    }
}
