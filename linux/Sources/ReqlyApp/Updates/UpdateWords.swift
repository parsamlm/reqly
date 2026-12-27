import AppSetup
import Foundation

/// What the update check says, in Settings › General, the notification and the panel's menu, as
/// the Mac's and Windows' Updates say it, for apt.reqly.net.
enum UpdateWords {
    static let switchTitle = "Check for Updates Automatically"
    static let switchSubtitle =
        "Once a day, Reqly asks apt.reqly.net for the newest version. It never installs anything itself."
    static let checkNow = "Check Now"
    static let checking = "Checking…"
    static let upToDate = "You're up to date."
    static let unreachable = "Reqly couldn't reach apt.reqly.net. Check your internet connection, then try again."
    static let developmentBuild = "Development builds of Reqly don't check for updates."
    static let testRun = "Test runs of Reqly don't check for updates."
    static let notChecked = "Reqly looks for updates at apt.reqly.net."
    /// With the source on: the system's updates install it, as the next two say.
    static let systemInstalls = "Your system's updates install it."
    static let orRun = "Or run sudo apt update && sudo apt upgrade."
    static let command = "sudo apt update && sudo apt upgrade"
    static let openUpdater = "Open Software Updater"
    /// With the source off or missing.
    static let sourceIsOff = "Reqly's updates through apt are off on this computer."
    static let howToTurnOn = "How to Turn Them On"
    /// The install page, which says how to add Reqly's apt source, and how to turn back on one
    /// that's switched off, as Ubuntu's release upgrader leaves it: in Software & Updates, or by
    /// deleting its `Enabled: no` line.
    static let installPage = "https://reqly.net/docs/install/"

    /// The row under the switch, for this copy's version: "Reqly 1.0.0".
    static func version(_ version: String) -> String { "Reqly \(version)" }

    static func available(_ version: DebianVersion) -> String { "Reqly \(version.appVersion) is available." }

    static func installed(_ version: DebianVersion) -> String {
        "Reqly \(version.appVersion) is installed. Quit Reqly and open it again to use it."
    }

    /// A status other than 200 OK, as the Mac's says GitHub's.
    static func answered(_ status: Int) -> String { "apt.reqly.net answered with \(status). Try again later." }

    /// Before any check in this run, the last one that reached apt.reqly.net, as Windows says it.
    static func lastChecked(
        _ date: Date, locale: Locale = TimeLocale.current, timeZone: TimeZone = .current
    ) -> String {
        let style = Date.FormatStyle(
            date: .abbreviated, time: .shortened, locale: TimeLocale.gregorian(locale), calendar: TimeLocale.calendar,
            timeZone: timeZone)
        return "Last checked \(date.formatted(style))."
    }

    /// The button for a copy whose updates through apt are off.
    static func download(_ version: DebianVersion) -> String { "Download Reqly \(version.appVersion)" }

    /// The version's release on GitHub, whose page has its packages.
    static func releasePage(_ version: DebianVersion) -> String {
        "https://github.com/parsamlm/reqly/releases/tag/linux-v\(version.appVersion)"
    }

    /// The notification's title, once for each version.
    static func out(_ version: String) -> String { "Reqly \(version) is out" }

    /// The notification's body: the system's updates install it, or its download is in Settings.
    static func outBody(sourceIsOn: Bool) -> String {
        sourceIsOn ? systemInstalls : sourceIsOff + " Download it from Settings › General."
    }

    /// The panel's menu's entry, as the Mac's and Windows' menus name a window they open.
    static func trayAvailable(_ version: DebianVersion) -> String { "Reqly \(version.appVersion) Is Available…" }
    static func trayInstalled(_ version: DebianVersion) -> String { "Reqly \(version.appVersion) Is Installed…" }
}
