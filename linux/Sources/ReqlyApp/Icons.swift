import CGtk
import Foundation
import GtkBinding
import LinuxDesktop
import ReqlyBuild

/// The few symbolic icons Reqly shows that not every icon theme has: the lock in the list's
/// Status column and on Settings › HTTPS, and the open lock of the details' decryption note, the
/// arrows of the list's empty page, Settings › General's gear, and the warning, pause, pin and
/// speech bubble of the list, the sidebar, the filters and the details, which KDE's Breeze and
/// Adwaita lack some of, and the Rules button's two, which no theme has. Debian's Cinnamon uses
/// the `gnome` theme, which has none of them, so GTK would draw its broken-image picture. Reqly
/// writes its own, simple ones to a folder of its own, as hicolor's, which GTK looks in after every
/// theme, so your theme's own still come first. And the app's own icon, for a run from the build
/// folder, and the notification area's glyph.
enum Icons {
    /// Each icon's name and its SVG, drawn on a 16-pixel grid in one color, which GTK paints in
    /// the text's color, as with any symbolic icon.
    static let symbolic: [(name: String, svg: String)] = [
        (
            lock,
            svg(
                #"<path d="M8 1a4 4 0 0 0-4 4v2H3v8h10V7h-1V5a4 4 0 0 0-4-4zm0 2a2 2 0 0 1 2 2v2H6V5a2 2 0 0 1 2-2z"/>"#
            )
        ),
        (openLock, svg(#"<path d="M8 1a4 4 0 0 0-4 4v2H3v8h10V7H6V5a2 2 0 0 1 4 0h2a4 4 0 0 0-4-4z"/>"#)),
        ("network-transmit-receive-symbolic", svg(#"<path d="M4 1 .5 5H3v10h2V5h2.5zm8 14 3.5-4H13V1h-2v10H8.5z"/>"#)),
        (
            "preferences-system-symbolic",
            svg(
                #"<path fill-rule="evenodd" d="M8 3a5 5 0 1 0 0 10A5 5 0 0 0 8 3zm0 3a2 2 0 1 1 0 4 2 2 0 0 1 0-4z"/>"#
                    + [0, 45, 90, 135].map {
                        #"<path transform="rotate(\#($0) 8 8)" d="M6.75 1h2.5v3h-2.5zm0 11h2.5v3h-2.5z"/>"#
                    }.joined())
        ),
        (warning, svg(#"<path fill-rule="evenodd" d="M8 1 15.5 15H.5zM7 6v4.5h2V6zm0 5.5v2h2v-2z"/>"#)),
        // Settings › Connections and Protobuf, and the Protobuf page's files and folders.
        (connections, svg(#"<path d="M2 4h8V1.5L14 5l-4 3.5V6H2zm12 6H6V7.5L2 11l4 3.5V12h8z"/>"#)),
        (
            protobuf,
            svg(
                #"<path d="M3 2h3v1.5H4.5V7H3zm0 7h1.5v3.5H6V14H3zM1 7.25h2.5v1.5H1zM10 2h3v5h-1.5V3.5H10zm1.5 7H13v5h-3v-1.5h1.5zm1-1.75H15v1.5h-2.5z"/>"#
            )
        ),
        (folder, svg(#"<path d="M1 3h5l1.5 2H15v8H1z"/>"#)),
        (document, svg(#"<path fill-rule="evenodd" d="M3 1h6l4 4v10H3zM5 8v1.5h6V8zm0 3v1.5h6V11z"/>"#)),
        (openFolder, svg(#"<path d="M1 3h5l1.5 2H13v2H3.5L1 12zm3 5h12l-3 6H1z"/>"#)),
        (
            newFolder,
            svg(
                #"<path fill-rule="evenodd" d="M1 3h5l1.5 2H15v8H1zm6.25 3.5v1.75H5.5v1.5h1.75v1.75h1.5V9.75h1.75v-1.5H8.75V6.5z"/>"#
            )
        ),
        (pause, svg(#"<path d="M4 2h3v12H4zm5 0h3v12H9z"/>"#)),
        (pin, svg(#"<path d="M5 1h6v1.5L10 3v4l2.5 2.5V11H8.75v4h-1.5v-4H3.5V9.5L6 7V3L5 2.5z"/>"#)),
        (
            comment,
            svg(
                #"<path fill-rule="evenodd" d="M2 2h12a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1H7.5L4 15v-3H2a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1zm2 3v1.5h8V5zm0 3v1.5h5V8z"/>"#
            )
        ),
        (RulesMenu.icon, svg(#"<path d="M1 3h2v2H1zm4 0h10v2H5zM1 7h2v2H1zm4 0h10v2H5zm-4 4h2v2H1zm4 0h10v2H5z"/>"#)),
        (
            RulesMenu.onIcon,
            svg(
                #"<path d="M1 3h2v2H1zm4 0h5v2H5zM1 7h2v2H1zm4 0h10v2H5zm-4 4h2v2H1zm4 0h10v2H5z"/><circle cx="13" cy="4" r="3"/>"#
            )
        ),
    ]

    /// An encrypted connection, and a host Reqly decrypts.
    static let lock = "channel-secure-symbolic"
    static let openLock = "channel-insecure-symbolic"
    /// For a request that failed or paused, and one that's pinned or has a comment.
    static let warning = "dialog-warning-symbolic"
    static let pause = "media-playback-pause-symbolic"
    static let pin = "view-pin-symbolic"
    static let comment = "edit-comment-symbolic"
    /// Settings' Connections and Protobuf pages, and a `.proto` file's or folder's row, with the
    /// button that opens the folder it's in, and Add Folder….
    static let connections = "reqly-connections-symbolic"
    static let protobuf = "reqly-protobuf-symbolic"
    static let folder = "folder-symbolic"
    static let document = "text-x-generic-symbolic"
    static let openFolder = "folder-open-symbolic"
    static let newFolder = "folder-new-symbolic"

    /// The notification area's glyph: the Mac's menu-bar mark in Windows' 16-pixel layout, as
    /// tools/windows_icon.py draws it, with the line across a pixel high and outside the disc, and
    /// the line inside the disc a pixel above it, so the gap between them shows, as it does on the
    /// Mac. It has no mask or clip path, so GTK can paint it in the panel's text color as it paints
    /// any symbolic icon, and it has KDE's `current-color-scheme` style, which Plasma paints it by.
    /// The same as linux/packaging/icons/hicolor/symbolic/apps/net.reqly.Reqly-symbolic.svg, which
    /// the package installs.
    static let glyph = """
        <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16">
          <style id="current-color-scheme" type="text/css">.ColorScheme-Text { color: #222222; }</style>
          <path class="ColorScheme-Text" fill="currentColor"
            d="M1 7H3.5279A4.5 4.5 0 0 0 3.5279 8H1Z
              M15 7H12.4721A4.5 4.5 0 0 1 12.4721 8H15Z"/>
          <circle class="ColorScheme-Text" fill="currentColor" fill-opacity="0.38" cx="8" cy="7.5" r="4.5"/>
          <path class="ColorScheme-Text" fill="currentColor"
            d="M4.2583 5H11.7417A4.5 4.5 0 0 1 12.2426 6H3.7574A4.5 4.5 0 0 1 4.2583 5Z"/>
        </svg>

        """

    /// The glyph's name, by the build's app ID, as the package installs it in hicolor, and as
    /// Reqly writes it to its icons' folder, in hicolor's symbolic apps and at the folder's top,
    /// for a panel that looks for it there: a development build's is the same mark, named
    /// `net.reqly.Reqly.Devel-symbolic`.
    static let glyphName = "\(Build.current.appID)-symbolic"

    /// Writes the icons to their folder and adds it to the icon theme's search path. Without a
    /// display, or a folder to write in, the theme's own icons are all there is.
    @MainActor
    static func install(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let display = gdk_display_get_default(), let theme = gtk_icon_theme_get_for_display(display),
            let folder = folder(environment: environment)
        else { return }
        // As hicolor's, which every theme falls back to last. GTK paints an icon in no theme's
        // folder as it's drawn, rather than in the text's color.
        let icons = folder.appending(path: "hicolor/scalable/actions", directoryHint: .isDirectory)
        let apps = folder.appending(path: "hicolor/symbolic/apps", directoryHint: .isDirectory)
        let files =
            (symbolic + RuleIcons.symbolic).map { (icons.appending(path: "\($0.name).svg"), $0.svg) }
            + [apps, folder].map { ($0.appending(path: "\(glyphName).svg"), glyph) }
        do {
            for (file, svg) in files {
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = Data(svg.utf8)
                // Another Reqly, such as a test run, may be reading them.
                if (try? Data(contentsOf: file)) != data {
                    try data.write(to: file, options: .atomic)
                }
            }
        } catch {
            AppLog.write("couldn't write Reqly's icons to \(folder.path): \(error.localizedDescription)")
            return
        }
        gtk_icon_theme_add_search_path(theme, folder.path)
    }

    /// Adds the app's own icon, named by its app ID, `net.reqly.Reqly` or a development build's
    /// striped `net.reqly.Reqly.Devel`, for the window and About, when Reqly runs from its build
    /// folder: linux/packaging/icons, in the hicolor theme's folders, from the checkout it was
    /// built from, while that's where it was. A package puts its icons in /usr/share/icons, where
    /// GTK looks anyway, so the program it installs never looks in a checkout, even one where
    /// its build's was, as in CI.
    @MainActor
    static func installAppIcon() {
        guard usesCheckoutIcons(program: ProxyGuard.currentExecutable),
            let display = gdk_display_get_default(), let theme = gtk_icon_theme_get_for_display(display),
            FileManager.default.fileExists(atPath: builtFrom.appending(path: "hicolor").path)
        else { return }
        gtk_icon_theme_add_search_path(theme, builtFrom.path)
    }

    /// linux/packaging/icons in the checkout this program was built from.
    static let builtFrom = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "packaging/icons", directoryHint: .isDirectory)

    /// The folder the package installs the program in.
    static let installedFolder = "/usr/lib/reqly/"

    /// Whether `program` takes the app's icon from the checkout it was built from: any program
    /// but the package's, in ``installedFolder``.
    static func usesCheckoutIcons(program: String) -> Bool {
        !program.hasPrefix(installedFolder)
    }

    /// The icons' folder: `build`'s in `XDG_RUNTIME_DIR`, named by its app ID, which only you can
    /// open, or its own in your cache folder.
    static func folder(environment: [String: String], build: Build = .current) -> URL? {
        if let runtime = environment["XDG_RUNTIME_DIR"], runtime.hasPrefix("/") {
            return URL(filePath: runtime, directoryHint: .isDirectory).appending(path: "\(build.appID)/icons")
        }
        let cache =
            environment["XDG_CACHE_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil }
            ?? environment["HOME"].map { $0 + "/.cache" }
        return cache.map {
            URL(filePath: $0, directoryHint: .isDirectory).appending(path: "\(build.folderName)/icons")
        }
    }

    private static func svg(_ shapes: String) -> String {
        ##"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16"><g fill="#222222">"##
            + shapes + "</g></svg>\n"
    }
}
