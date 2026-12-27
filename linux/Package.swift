// swift-tools-version: 6.2
import PackageDescription

// Reqly for Linux: the app, `reqly`, in GTK 4 and libadwaita, and what only Linux has, which the
// app hands the core as its SystemParts, as WindowsSystem does on Windows. The app links the core
// and CoreInterface directly, in one process, with no C interface between them. Build and test it
// with linux/scripts/app.sh, in Ubuntu 24.04's development packages, the oldest Reqly supports.
//
// - ReqlyApp: the app itself, the program `reqly`: its window, its settings and its self-check.
// - AppSetup: what the app reads before its window opens: its command line, your settings and
//   where its files go.
// - ReqlyBuild: which build this is, the package's, net.reqly.Reqly, or a development build,
//   net.reqly.Reqly.Devel, and the names and folders that follow from it.
// - CGtk, CGtkSource, CGtkShim, GtkBinding: GTK 4, libadwaita and GtkSourceView's C API as Swift
//   calls it: the headers, the little C that Swift can't write (GObject's macros, one signal
//   marshaller, and the source that runs Swift's main actor from GLib's main loop), and Swift
//   helpers over them.
// - CGio, CSecret: GIO (GSettings and D-Bus) and libsecret, the system's own, through pkg-config.
// - CSQLite: SQLite, the system's, which the core links already, for reading a copy of Chromium's
//   own list of certificates.
// - CLinux: the little C that Swift can't write cleanly: asking the kernel who owns a socket,
//   waiting for a process to end, and starting one that inherits none of Reqly's descriptors.
// - LinuxDesktop: your desktop's proxy setting, GNOME's and KDE's, the watcher that puts it back,
//   the login entry, the terminal set up for Reqly, the notification area's icon and its menu on
//   the session bus, and whether your session is locked, from logind.
// - LinuxTrust: where Reqly's certificate is kept and trusted: its key in your keyring or a file,
//   the browsers' NSS databases, Firefox's profiles, and the computer's list, through the helper;
//   and whether Chromium's own list, which only you can change, still trusts it.
// - LinuxApps: which app opened a connection, this computer's addresses and its neighbors'.
// - LinuxSystem: SystemParts.linux, from the three, and the folders Reqly keeps its files in.
// - LinuxUpdates: the update check's fetch of apt.reqly.net's list of packages, over HTTPS,
//   straight there, and a stand-in for it on 127.0.0.1 that the tests and the self-check use. It
//   names SwiftNIO and swift-nio-ssl itself, at the versions the core resolves, which
//   Package.resolved pins.
let package = Package(
    name: "ReqlyLinux",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "reqly", targets: ["ReqlyApp"]),
        .library(name: "LinuxSystem", targets: ["LinuxSystem"]),
    ],
    dependencies: [
        .package(path: "../core"), .package(path: "../core-interface"),
        // The core's own, as it asks for them, so they resolve to the versions it does.
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.103.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.37.0"),
    ],
    targets: [
        .systemLibrary(
            name: "CGio",
            pkgConfig: "gio-2.0",
            providers: [.apt(["libglib2.0-dev"])]
        ),
        .systemLibrary(
            name: "CSecret",
            pkgConfig: "libsecret-1",
            providers: [.apt(["libsecret-1-dev"])]
        ),
        // Linked as the core's GRDB links it, with no pkg-config file.
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        // Only the floor's headers, so anything newer needs a version check and a lookup.
        .systemLibrary(
            name: "CGtk",
            pkgConfig: "libadwaita-1",
            providers: [.apt(["libadwaita-1-dev"])]
        ),
        // GtkSourceView 5, the code view, on its own, since a target takes one pkg-config name.
        .systemLibrary(
            name: "CGtkSource",
            pkgConfig: "gtksourceview-5",
            providers: [.apt(["libgtksourceview-5-dev"])]
        ),
        .target(name: "CLinux"),
        // The package's build is the one built with -Xswiftc -DREQLY_PACKAGE.
        .target(name: "ReqlyBuild"),
        .target(name: "CGtkShim", dependencies: ["CGtk"]),
        .target(name: "GtkBinding", dependencies: ["CGtk", "CGtkSource", "CGtkShim"]),
        .target(
            name: "LinuxDesktop",
            dependencies: ["CGio", "CLinux", "ReqlyBuild", .product(name: "ReqlyModel", package: "core")]
        ),
        .target(
            name: "LinuxTrust",
            dependencies: [
                "CGio", "CSecret", "CSQLite", "CLinux", "ReqlyBuild",
                .product(name: "CertificateAuthority", package: "core"),
                .product(name: "ReqlyModel", package: "core"),
            ]
        ),
        .target(
            name: "LinuxApps",
            dependencies: [
                "CLinux", "ReqlyBuild",
                .product(name: "DeviceBridge", package: "core"),
                .product(name: "ReqlyModel", package: "core"),
            ]
        ),
        .target(
            name: "LinuxSystem",
            dependencies: [
                "LinuxDesktop", "LinuxTrust", "LinuxApps", "ReqlyBuild",
                .product(name: "CoreInterface", package: "core-interface"),
                .product(name: "CertificateAuthority", package: "core"),
                .product(name: "DeviceBridge", package: "core"),
                .product(name: "ReqlyModel", package: "core"),
            ]
        ),
        .target(
            name: "LinuxUpdates",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOTLS", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "CertificateAuthority", package: "core"),
            ]
        ),
        .target(
            name: "AppSetup",
            dependencies: [
                "LinuxSystem", "ReqlyBuild",
                .product(name: "CoreInterface", package: "core-interface"),
                .product(name: "ReqlyModel", package: "core"),
            ]
        ),
        .executableTarget(
            name: "ReqlyApp",
            dependencies: [
                "AppSetup", "CGio", "CGtk", "CGtkSource", "GtkBinding", "LinuxDesktop", "LinuxTrust", "LinuxApps",
                "LinuxSystem", "LinuxUpdates", "ReqlyBuild",
                .product(name: "CoreInterface", package: "core-interface"),
                .product(name: "BodyKit", package: "core"),
                .product(name: "Capture", package: "core"),
                .product(name: "CertificateAuthority", package: "core"),
                .product(name: "DeviceBridge", package: "core"),
                .product(name: "Presentation", package: "core"),
                .product(name: "ReqlyModel", package: "core"),
            ]
        ),
        // The app's own logic that needs no window: what the status line says, the list's rows as
        // the session's events change them, where each app's icon comes from, and what a body's
        // views say and show.
        .testTarget(
            name: "ReqlyAppTests",
            dependencies: [
                "ReqlyApp", "AppSetup", "LinuxDesktop", "LinuxApps", "LinuxTrust", "LinuxUpdates", "ReqlyBuild",
                .product(name: "CoreInterface", package: "core-interface"),
                .product(name: "BodyKit", package: "core"),
                .product(name: "DeviceBridge", package: "core"),
                .product(name: "Presentation", package: "core"),
                .product(name: "ReqlyModel", package: "core"),
            ]
        ),
        // DebianVersions.txt is dpkg's own order, which linux/scripts/check-debian-versions.sh
        // writes and checks.
        .testTarget(
            name: "AppSetupTests",
            dependencies: [
                "AppSetup", "ReqlyBuild",
                .product(name: "CoreInterface", package: "core-interface"),
                .product(name: "ReqlyModel", package: "core"),
            ],
            exclude: ["Crashes", "DebianVersions.txt"]
        ),
        .testTarget(name: "LinuxUpdatesTests", dependencies: ["LinuxUpdates"]),
        .testTarget(
            name: "LinuxDesktopTests",
            dependencies: [
                "LinuxDesktop", "CGio", "CLinux", "ReqlyBuild", .product(name: "ReqlyModel", package: "core"),
            ],
            // Each released version's proxy restore file, which a test reads.
            exclude: ["RestoreFiles"]
        ),
        .testTarget(
            name: "LinuxTrustTests",
            dependencies: [
                "LinuxTrust", "CSQLite", "ReqlyBuild",
                .product(name: "CertificateAuthority", package: "core"),
                .product(name: "ReqlyModel", package: "core"),
            ]
        ),
        .testTarget(
            name: "LinuxAppsTests",
            dependencies: ["LinuxApps", "CLinux", "ReqlyBuild", .product(name: "ReqlyModel", package: "core")]
        ),
        // Sessions with Linux's own parts, through the stand-ins test runs of the app ask for.
        .testTarget(
            name: "LinuxSystemTests",
            dependencies: [
                "LinuxSystem", "LinuxDesktop", "LinuxTrust", "LinuxApps", "ReqlyBuild",
                .product(name: "CoreInterface", package: "core-interface"),
                .product(name: "ReqlyModel", package: "core"),
            ]
        ),
    ]
)
