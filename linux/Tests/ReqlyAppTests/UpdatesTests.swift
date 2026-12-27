import AppSetup
import Foundation
import Testing

@testable import ReqlyApp

/// When the update check runs, and what it reads and says, without fetching anything.
@MainActor
@Suite struct UpdatesTests {
    func setup(
        _ arguments: [String] = [], version: String = "1.0.0", isDevelopmentBuild: Bool = false
    ) throws -> UpdatesSetup {
        UpdatesSetup(options: try Options(arguments), version: version, isDevelopmentBuild: isDevelopmentBuild)
    }

    /// apt.reqly.net's list for the suite and the architecture: stable for a release, beta for a
    /// beta, or the feed a test run names.
    @Test func readsTheListForItsSuite() throws {
        let arch = UpdatesSetup.arch
        #expect(["amd64", "arm64"].contains(arch))
        #expect(
            try setup().feed.absoluteString == "https://apt.reqly.net/dists/stable/main/binary-\(arch)/Packages")
        #expect(
            try setup(version: "1.1.0-beta.1").feed.absoluteString
                == "https://apt.reqly.net/dists/beta/main/binary-\(arch)/Packages")
        #expect(try setup(version: "1.1.0-beta.1").isPrerelease && !setup().isPrerelease)
        #expect(try setup().running.description == "1.0.0-1")
        #expect(try setup(version: "1.1.0-beta.1").running.description == "1.1.0~beta.1-1")
        let named = try setup(["--updates-feed", "/srv/repo/Packages"])
        #expect(named.feed == URL(filePath: "/srv/repo/Packages") && named.namesFeed)
        let address = "https://127.0.0.1:8443/Packages"
        #expect(try setup(["--updates-feed", address]).feed.absoluteString == address)
        let standIns = try setup(["--apt-sources-stand-in", "/t/apt", "--dpkg-status-stand-in", "/t/status"])
        #expect(standIns.sourcesFolder == "/t/apt" && standIns.statusFile == "/t/status")
        #expect(try setup().sourcesFolder == "/etc/apt" && setup().statusFile == "/var/lib/dpkg/status")
        #expect(try setup().programLink == "/proc/self/exe")
    }

    /// Never by itself in a test run, with --checks-for-updates no, the switch off, a development
    /// build or a -dev version; Check Now works with the switch off, but never in a development
    /// build, nor in a test run without a feed, which would reach apt.reqly.net.
    @Test func checksOnlyWhereItMay() throws {
        let release = try setup()
        #expect(release.refusal == nil)
        #expect(release.checksAutomatically(settingIsOn: true))
        #expect(!release.checksAutomatically(settingIsOn: false))
        #expect(!(try setup(["--checks-for-updates", "no"]).checksAutomatically(settingIsOn: true)))
        #expect(try setup(["--checks-for-updates", "yes"]).checksAutomatically(settingIsOn: false))
        let dev = try setup(version: "1.0.0-dev")
        #expect(dev.refusal == nil && !dev.checksAutomatically(settingIsOn: true))
        let development = try setup(isDevelopmentBuild: true)
        #expect(development.refusal == .developmentBuild && !development.checksAutomatically(settingIsOn: true))
        let developmentWithFeed = try setup(["--updates-feed", "/t/Packages"], isDevelopmentBuild: true)
        #expect(developmentWithFeed.refusal == .developmentBuild)
        let testRun = try setup(["--settings-file", "/t/Settings.json"])
        #expect(testRun.refusal == .testRun && !testRun.checksAutomatically(settingIsOn: true))
        let testRunWithFeed = try setup(["--settings-file", "/t/Settings.json", "--updates-feed", "/t/Packages"])
        #expect(testRunWithFeed.refusal == nil && !testRunWithFeed.checksAutomatically(settingIsOn: true))
        let yes = try setup(["--settings-file", "/t/S.json", "--updates-feed", "/t/P", "--checks-for-updates", "yes"])
        #expect(!yes.checksAutomatically(settingIsOn: true))
        // A feed alone, as for a test repository, is a real run's, which checks by itself.
        #expect(try setup(["--updates-feed", "/t/Packages"]).checksAutomatically(settingIsOn: true))
        // A test run's feed that doesn't read, which Options refuses, names none, so it's refused
        // rather than reading apt.reqly.net's.
        for unread in ["https://127.0.0.1:abc/Packages", "https://[::1/Packages"] {
            var options = try Options(["--settings-file", "/t/S.json"])
            options.updatesFeed = unread
            let named = UpdatesSetup(options: options, version: "1.0.0", isDevelopmentBuild: false)
            #expect(!named.namesFeed && named.refusal == .testRun, "\(unread)")
        }
    }

    /// 30 seconds after opening, a day after the last check that reached the list, an hour after
    /// one that failed, and a time in the future as now.
    @Test func schedulesAsWindowsDoes() {
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        func due(lastChecked: TimeInterval? = nil, lastFailed: TimeInterval? = nil, now: TimeInterval) -> TimeInterval {
            UpdateSchedule.due(
                openedAt: opened, lastChecked: lastChecked.map { opened + $0 },
                lastFailed: lastFailed.map { opened + $0 },
                now: opened + now
            ).timeIntervalSince(opened)
        }
        #expect(due(now: 0) == 30)
        #expect(due(lastChecked: -90_000, now: 0) == 30)
        #expect(due(lastChecked: -3_600, now: 0) == 82_800)
        #expect(due(lastChecked: 31, now: 31) == 86_431)
        #expect(due(lastChecked: 31, lastFailed: 90_000, now: 90_000) == 93_600)
        #expect(due(lastFailed: 31, now: 31) == 3_631)
        // The clock put back: a check "tomorrow" counts as now.
        #expect(due(lastChecked: 500_000, now: 100) == 86_500)
        #expect(UpdateSchedule.wait(until: opened + 30, now: opened) == 30)
        #expect(UpdateSchedule.wait(until: opened + 86_400, now: opened) == 3_600)
        #expect(UpdateSchedule.wait(until: opened, now: opened + 10) == 0)
    }

    /// The words, as the plan has them, and the notification's.
    @Test func saysWhatItFound() throws {
        let version = try #require(DebianVersion("1.1.0-1"))
        let beta = try #require(DebianVersion("1.2.0~beta.1-1"))
        #expect(UpdateWords.available(version) == "Reqly 1.1.0 is available.")
        #expect(UpdateWords.available(beta) == "Reqly 1.2.0-beta.1 is available.")
        #expect(
            UpdateWords.installed(version) == "Reqly 1.1.0 is installed. Quit Reqly and open it again to use it.")
        #expect(UpdateWords.trayAvailable(version) == "Reqly 1.1.0 Is Available…")
        #expect(UpdateWords.trayInstalled(version) == "Reqly 1.1.0 Is Installed…")
        #expect(UpdateWords.download(version) == "Download Reqly 1.1.0")
        #expect(UpdateWords.releasePage(beta) == "https://github.com/parsamlm/reqly/releases/tag/linux-v1.2.0-beta.1")
        #expect(UpdateWords.answered(503) == "apt.reqly.net answered with 503. Try again later.")
        let utc = try #require(TimeZone(identifier: "UTC"))
        let checked = UpdateWords.lastChecked(
            Date(timeIntervalSince1970: 1_792_143_660), locale: Locale(identifier: "en_US"), timeZone: utc)
        #expect(checked == "Last checked Oct 16, 2026 at 9:41\u{202F}AM.")

        let on = Attention(.updateOut(version: "1.1.0", sourceIsOn: true))
        #expect(on.title == "Reqly 1.1.0 is out" && on.body == "Your system's updates install it.")
        #expect(on.id == "update" && on.action == "show-updates" && on.actionTarget() == nil)
        #expect(on.notificationTimeout == -1)
        let off = Attention(.updateOut(version: "1.1.0", sourceIsOn: false))
        #expect(
            off.body == "Reqly's updates through apt are off on this computer. Download it from Settings › General.")
        // One ID for every version, so a newer one's takes the place of the one before.
        #expect(Attention(.updateOut(version: "1.2.0", sourceIsOn: true)).id == on.id)
    }
}
