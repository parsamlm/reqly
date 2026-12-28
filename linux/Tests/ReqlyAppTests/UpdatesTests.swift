import AppSetup
import Foundation
import LinuxUpdates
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
        let standIns = try setup(["--apt-sources-stand-in", "/t/apt", "--dpkg-database-stand-in", "/t/dpkg"])
        #expect(standIns.sourcesFolder == "/t/apt" && standIns.dpkgQuery == DpkgQuery(database: "/t/dpkg"))
        // dpkg's own database, which dpkg-query knows, from the system's dpkg-query.
        #expect(try setup().sourcesFolder == "/etc/apt" && setup().dpkgQuery == DpkgQuery())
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
    /// one that failed, and a time in the future as no check.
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
        // The clock put back: a check "tomorrow", or a failure, counts as none.
        #expect(due(lastChecked: 500_000, now: 100) == 30)
        #expect(due(lastFailed: 500_000, now: 100) == 30)
        #expect(UpdateSchedule.wait(until: opened + 30, now: opened) == 30)
        #expect(UpdateSchedule.wait(until: opened + 86_400, now: opened) == 3_600)
        #expect(UpdateSchedule.wait(until: opened, now: opened + 10) == 0)
    }

    /// The app's loop, which waits an hour at most and looks again, with the last check saved as
    /// the clock was ahead and put back since, by an hour, days or a year: the first check comes
    /// 30 seconds after opening, never once the clock has caught up.
    @Test func checksSoonAfterTheClockWasPutBack() {
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        for ahead: TimeInterval in [3_600, 2 * 86_400, 30 * 86_400, 365 * 86_400] {
            var now = opened
            var checkedAt: TimeInterval?
            while checkedAt == nil, now < opened + 400 * 86_400 {
                let due = UpdateSchedule.due(
                    openedAt: opened, lastChecked: opened + ahead, lastFailed: nil, now: now)
                let wait = UpdateSchedule.wait(until: due, now: now)
                if wait == 0 {
                    checkedAt = now.timeIntervalSince(opened)
                }
                now += wait
            }
            #expect(checkedAt == 30, "with the last check \(ahead) seconds ahead")
        }
    }

    /// A checker of a package's build of 1.0.0 that checks by itself, at times the test sets, of a
    /// list in a file, or at `feed`, with stand-ins in `folder` for apt's sources, dpkg's database,
    /// `dpkg`, and the link that says whether the program was replaced, which starts as the
    /// program's own; and the system's dpkg-query, or the one in `tools`, a stand-in's folder.
    func checker(
        in folder: URL, feed: FeedStandIn? = nil, tools: String? = nil
    ) throws -> (UpdatesModel, UpdatesStandInSettings) {
        let given =
            feed.map { ["--updates-feed", $0.address().absoluteString, "--updates-trust", $0.authorityFile] }
            ?? ["--updates-feed", folder.appending(path: "Packages").path]
        var setup = try self.setup(given)
        // A package's build's, which --updates-trust would make a test run's.
        setup.isTestRun = false
        setup.sourcesFolder = folder.appending(path: "apt").path
        let database = folder.appending(path: "dpkg")
        try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
        setup.dpkgQuery.database = database.path
        if let tools {
            setup.dpkgQuery.path = tools
        }
        setup.programLink = folder.appending(path: "exe").path
        try FileManager.default.createSymbolicLink(
            atPath: setup.programLink, withDestinationPath: "/usr/lib/reqly/reqly")
        let store = UpdatesStandInSettings()
        return (UpdatesModel(setup: setup, store: store), store)
    }

    func scratchFolder() throws -> URL {
        let folder = URL(filePath: NSTemporaryDirectory()).appending(path: "reqly-updates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Waits until `condition` holds, for 10 seconds at most.
    func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<1_000 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), "waited 10 seconds for \(what)")
    }

    /// A check by itself under way, which a slow server holds up, as Reqly quits, which stops it,
    /// or as the switch turns checking by itself off: once the answer comes, with a newer version,
    /// it sends no notification, nor notes the version as said, so a later check by itself says
    /// it. A check stopped meanwhile changes nothing at all, as Reqly is quitting.
    @Test func saysNothingOnceStoppedDuringACheck() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = try await FeedStandIn.start(
            answer: .answer(status: 200, body: "Package: reqly\nVersion: 1.1.0-1\n"), folder: folder)
        for stops in [true, false] {
            let place = folder.appending(path: stops ? "stopped" : "switched")
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let (updates, store) = try checker(in: place, feed: feed)
            var said: [String] = []
            updates.onNewVersion = { version, _ in said.append(version.appVersion) }
            var clock = Date(timeIntervalSince1970: 1_800_000_000)
            updates.now = { clock }
            updates.start(waits: false)
            clock += 31
            feed.holds = true
            let requests = feed.requests.count
            let checking = Task { await updates.checkIfDue() }
            try await until("the check's request") { feed.requests.count > requests }
            if stops {
                updates.stop()
            } else {
                try store.changeSettings { $0.checksForUpdates = false }
                updates.reschedule()
            }
            feed.holds = false
            #expect(await checking.value)
            let way = stops ? "stopped" : "switched off"
            #expect(said.isEmpty, "\(way) during the check, it said \(said)")
            #expect(store.settings.notifiedUpdate == nil, "\(way) during the check, it noted the version as said")
            if stops {
                #expect(
                    store.settings.lastCheckedForUpdates == nil && updates.available == nil,
                    "stopped during the check, it found \(updates.available?.description ?? "nothing") and saved it")
            } else {
                #expect(updates.available?.appVersion == "1.1.0", "switched off during the check, it found nothing")
                try store.changeSettings { $0.checksForUpdates = true }
                clock += 86_401
                #expect(await updates.checkIfDue())
                #expect(said == ["1.1.0"] && store.settings.notifiedUpdate == "1.1.0", "switched on, it said \(said)")
            }
        }
        await feed.stop()
    }

    /// A check that fails, as with no network, waits an hour before the next, rather than trying
    /// again at once, as it would against a server that's down; one that reaches the list waits a
    /// day.
    @Test func waitsAnHourAfterAFailedCheck() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (updates, store) = try checker(in: folder)
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        updates.now = { clock }
        updates.start(waits: false)
        clock += 31
        #expect(await updates.checkIfDue())
        #expect(updates.fetches == 1 && updates.status == .unreachable)
        clock += 1
        #expect(!(await updates.checkIfDue()), "checked again a second after a failure")
        clock += 3_598
        #expect(!(await updates.checkIfDue()), "checked again within the hour")
        #expect(updates.fetches == 1)
        clock += 2
        #expect(await updates.checkIfDue(), "didn't check again an hour after a failure")
        #expect(updates.fetches == 2 && store.settings.lastCheckedForUpdates == nil)

        try Data("Package: reqly\nVersion: 1.0.0-1\n".utf8).write(to: folder.appending(path: "Packages"))
        clock += 3_601
        #expect(await updates.checkIfDue())
        #expect(updates.status == .upToDate && store.settings.lastCheckedForUpdates == clock)
        clock += 3_601
        #expect(!(await updates.checkIfDue()), "checked again within the day of a check that reached the list")
        clock += 86_400
        #expect(await updates.checkIfDue() && updates.fetches == 4)
    }

    /// The app's loop, which waits an hour at most and looks again, in a Reqly that opened with
    /// the clock ahead, by hours, days or a year, which is put back while Reqly runs, before its
    /// first check or after it: the first check after that comes 30 seconds after Reqly sees it,
    /// within the hour, never once the clock has caught up with the opening or the check saved
    /// then.
    @Test func checksSoonAfterTheClockIsPutBackWhileItRuns() async throws {
        for ahead: TimeInterval in [12_600, 2 * 86_400, 30 * 86_400, 365 * 86_400] {
            for putBack: TimeInterval in [10, 60] {
                let folder = try scratchFolder()
                defer { try? FileManager.default.removeItem(at: folder) }
                try Data("Package: reqly\nVersion: 1.0.0-1\n".utf8).write(to: folder.appending(path: "Packages"))
                let (updates, store) = try checker(in: folder)
                // The time the loop has waited, and the clock, ahead until it's put back.
                var waited: TimeInterval = 0
                let real = Date(timeIntervalSince1970: 1_800_000_000)
                updates.now = { real + waited + (waited < putBack ? ahead : 0) }
                updates.start(waits: false)
                var checks: [TimeInterval] = []
                while waited < 400 * 86_400, checks.last.map({ $0 < putBack }) ?? true {
                    let wait = try #require(updates.dueIn())
                    if wait > 0 {
                        waited += wait
                    } else {
                        #expect(await updates.checkIfDue())
                        checks.append(waited)
                    }
                }
                let after = checks.last.map { $0 - putBack }
                #expect(
                    after.map { $0 >= 0 && $0 <= 3_630 } == true,
                    "\(ahead / 86_400) days ahead, put back at \(putBack) s: checks at \(checks)")
                #expect(store.settings.lastCheckedForUpdates == real + waited)
            }
        }
    }

    /// As above, with the clock 3.5 hours ahead until it's put back a minute after opening, as on
    /// a computer whose clock keeps local time in a zone 3.5 hours ahead of UTC, and every check
    /// after the first failing, as offline: the check saved while it was ahead is forgotten as
    /// soon as Reqly sees the clock put back, so the failed checks go on coming an hour apart past
    /// the time saved, rather than stop once the clock passes it, until a day after it. It stops
    /// at the first step that goes wrong, rather than say the same for each check after it.
    @Test func forgetsACheckSavedAheadWhileLaterChecksFail() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = folder.appending(path: "Packages")
        try Data("Package: reqly\nVersion: 1.0.0-1\n".utf8).write(to: list)
        let (updates, store) = try checker(in: folder)
        let ahead: TimeInterval = 12_600
        let putBack: TimeInterval = 60
        var waited: TimeInterval = 0
        let real = Date(timeIntervalSince1970: 1_800_000_000)
        updates.now = { real + waited + (waited < putBack ? ahead : 0) }
        updates.start(waits: false)
        var checks: [TimeInterval] = []
        while waited < 2 * 86_400 {
            let wait = try #require(updates.dueIn())
            if waited >= putBack {
                let saved = store.settings.lastCheckedForUpdates
                try #require(
                    saved == nil, "at \(waited) s, with the clock put back, it kept \(String(describing: saved))")
            }
            if wait > 0 {
                waited += wait
                continue
            }
            let checked = await updates.checkIfDue()
            try #require(checked, "at \(waited) s, it was due but didn't check")
            checks.append(waited)
            if checks.count == 1 {
                try #require(store.settings.lastCheckedForUpdates == real + 30 + ahead && updates.status == .upToDate)
                try FileManager.default.removeItem(at: list)
            }
        }
        let gaps = zip(checks.dropFirst(), checks).map { $0 - $1 }
        #expect(checks.first == 30 && updates.status == .unreachable)
        #expect(
            gaps.allSatisfy { $0 <= 3_630 } && (checks.last ?? 0) > ahead + 30,
            "with the checks after the first failing, checks at \(checks)")
    }

    /// A newer version apt installs under this copy while a check waits for its answer: dpkg-query
    /// is asked again once the answer comes, so the version is never said, by a notification or as
    /// available, nor offered with an apt upgrade that would do nothing: it's installed.
    @Test func asksDpkgAgainOnceTheAnswerComes() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let feed = try await FeedStandIn.start(
            answer: .answer(status: 200, body: "Package: reqly\nVersion: 1.1.0-1\n"), folder: folder)
        let (updates, store) = try checker(in: folder, feed: feed)
        var said: [String] = []
        updates.onNewVersion = { version, _ in said.append(version.appVersion) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        updates.now = { clock }
        updates.start(waits: false)
        clock += 31
        feed.holds = true
        let checking = Task { await updates.checkIfDue() }
        try await until("the check's request") { !feed.requests.isEmpty }
        try SelfCheck.writeRecord("install ok installed", "1.1.0-1", in: folder.appending(path: "dpkg"))
        try FileManager.default.removeItem(atPath: updates.setup.programLink)
        try FileManager.default.createSymbolicLink(
            atPath: updates.setup.programLink, withDestinationPath: "/usr/lib/reqly/reqly (deleted)")
        feed.holds = false
        #expect(await checking.value)
        await feed.stop()
        #expect(said.isEmpty && store.settings.notifiedUpdate == nil, "with 1.1.0 installed meanwhile, it said \(said)")
        #expect(updates.installed?.appVersion == "1.1.0" && updates.available == nil)
        #expect(updates.words == "Reqly 1.1.0 is installed. Quit Reqly and open it again to use it.")
        #expect(updates.trayWords == "Reqly 1.1.0 Is Installed…")
    }

    /// What a check found stays until a later one that reaches the list says otherwise: one that
    /// fails, as apt.reqly.net answers 503 or can't be reached, keeps the version found, and says
    /// it before the failure, so Settings' rows under it, which say what installs it, still name
    /// it, and the panel's entry stays; one that finds no newer version takes both away.
    @Test func keepsWhatItFoundUntilTheListSaysOtherwise() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let newer = FeedStandIn.Answer.answer(status: 200, body: "Package: reqly\nVersion: 1.1.0-1\n")
        let feed = try await FeedStandIn.start(answer: newer, folder: folder)
        let (updates, store) = try checker(in: folder, feed: feed)
        await updates.check()
        #expect(updates.words == "Reqly 1.1.0 is available." && updates.trayWords == "Reqly 1.1.0 Is Available…")
        feed.answer = .answer(status: 503, body: "")
        await updates.check()
        #expect(updates.status == .answered(503) && updates.available?.appVersion == "1.1.0")
        #expect(updates.words == "Reqly 1.1.0 is available. apt.reqly.net answered with 503. Try again later.")
        #expect(updates.trayWords == "Reqly 1.1.0 Is Available…")
        feed.answer = .answer(status: 200, body: "Package: reqly\nVersion: 1.0.0-1\n")
        await updates.check()
        #expect(updates.status == .upToDate && updates.words == UpdateWords.upToDate)
        #expect(updates.available == nil && updates.trayWords == nil, "up to date, it kept \(updates.trayWords ?? "")")

        feed.answer = newer
        await updates.check()
        await feed.stop()
        await updates.check()
        #expect(updates.status == .unreachable && updates.trayWords == "Reqly 1.1.0 Is Available…")
        #expect(updates.words == "Reqly 1.1.0 is available. \(UpdateWords.unreachable)")
        #expect(store.settings.notifiedUpdate == "1.1.0", "Check Now didn't note 1.1.0 as said")
    }

    /// A newer version installed under this copy, as dpkg-query says once the program has been
    /// replaced, and gone again, as after a removal or a downgrade under the same copy: dpkg-query
    /// is asked each time, and checking by itself stops and comes back with it.
    @Test func followsTheVersionInstalledUnderThisCopy() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (updates, store) = try checker(in: folder)
        func install(_ status: String, _ version: String) throws {
            try SelfCheck.writeRecord(status, version, in: folder.appending(path: "dpkg"))
        }
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        updates.now = { clock }
        try store.changeSettings { $0.lastCheckedForUpdates = clock - 3_600 }
        #expect(updates.words == UpdateWords.lastChecked(clock - 3_600))
        // Waits by itself, for most of a day, which the test never lets pass.
        updates.start()
        defer { updates.stop() }
        #expect(updates.isScheduled)

        try install("install ok installed", "1.1.0-1")
        await updates.refresh()
        #expect(updates.installed == nil, "found 1.1.0 with the program still there")
        try FileManager.default.removeItem(atPath: updates.setup.programLink)
        try FileManager.default.createSymbolicLink(
            atPath: updates.setup.programLink, withDestinationPath: "/usr/lib/reqly/reqly (deleted)")
        await updates.refresh()
        #expect(updates.installed?.appVersion == "1.1.0" && !updates.canCheck)
        #expect(updates.words == "Reqly 1.1.0 is installed. Quit Reqly and open it again to use it.")
        #expect(updates.trayWords == "Reqly 1.1.0 Is Installed…")
        #expect(!updates.isScheduled, "it still waits to check, with 1.1.0 installed")

        // Removed, its settings kept.
        try install("deinstall ok config-files", "1.1.0-1")
        await updates.refresh()
        #expect(updates.installed == nil && updates.canCheck && updates.trayWords == nil)
        #expect(updates.words == UpdateWords.lastChecked(clock - 3_600))
        #expect(updates.isScheduled, "it doesn't wait to check again, with 1.1.0 gone")

        // Installed again, then a newer one, then put back to this copy's own version.
        try install("install ok installed", "1.1.0-1")
        await updates.refresh()
        #expect(updates.installed?.appVersion == "1.1.0")
        try install("install ok installed", "1.2.0-1")
        await updates.refresh()
        #expect(updates.installed?.appVersion == "1.2.0")
        try install("install ok installed", "1.0.0-1")
        await updates.refresh()
        #expect(updates.installed == nil && updates.isScheduled)
        updates.stop()
        #expect(!updates.isScheduled)
    }

    /// The link that stands in for /proc/self/exe, as once apt has replaced the program.
    func replaceProgram(of updates: UpdatesModel) throws {
        try FileManager.default.removeItem(atPath: updates.setup.programLink)
        try FileManager.default.createSymbolicLink(
            atPath: updates.setup.programLink, withDestinationPath: "/usr/lib/reqly/reqly (deleted)")
    }

    /// A stand-in for dpkg-query that notes it has started in `started`, waits until `go` is
    /// there, then answers `answer`; or, once `started` is there already, answers `later` at once.
    func heldUpDpkgQuery(
        in folder: URL, started: URL, go: URL, answer: String, later: String? = nil
    ) throws -> String {
        let held = """
            : > '\(started.path)'
            while [ ! -e '\(go.path)' ]; do /bin/sleep 0.05; done
            printf '\(answer)\\n'
            """
        guard let later else { return try standInDpkgQuery(held, in: folder) }
        return try standInDpkgQuery(
            "if [ -e '\(started.path)' ]; then printf '\(later)\\n'; exit; fi\n\(held)", in: folder)
    }

    /// dpkg-query, which reads dpkg's database of a few MB, runs only once the link says the
    /// program was replaced, as it seldom is: a stand-in notes each time it runs.
    @Test func asksDpkgQueryOnlyOnceTheProgramWasReplaced() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let runs = folder.appending(path: "runs")
        let tools = try standInDpkgQuery("echo ran >> '\(runs.path)'\nprintf 'installed\\t1.1.0-1\\n'", in: folder)
        let (updates, store) = try checker(in: folder, tools: tools)
        // The checker holds its settings unowned, as the app's holds its model.
        defer { withExtendedLifetime(store) {} }
        await updates.refresh()
        #expect(!FileManager.default.fileExists(atPath: runs.path), "dpkg-query ran with the program still there")
        #expect(updates.installed == nil)
        try replaceProgram(of: updates)
        await updates.refresh()
        #expect(try String(contentsOf: runs, encoding: .utf8) == "ran\n")
        #expect(updates.installed?.appVersion == "1.1.0")
    }

    /// While dpkg-query runs, held up until the test lets it answer, the main thread goes on: this
    /// test, on it, sees it start and lets it answer. Were the model to wait for it there, the test
    /// couldn't until dpkg-query had run to its time limit, which stops it with no answer.
    @Test func goesOnWhileDpkgQueryRuns() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = folder.appending(path: "started")
        let go = folder.appending(path: "go")
        let tools = try heldUpDpkgQuery(in: folder, started: started, go: go, answer: "installed\\t1.1.0-1")
        let (updates, store) = try checker(in: folder, tools: tools)
        // The checker holds its settings unowned, as the app's holds its model.
        defer { withExtendedLifetime(store) {} }
        try replaceProgram(of: updates)
        var changes = 0
        updates.onChange = { changes += 1 }
        let refreshing = Task { await updates.refresh() }
        try await until("dpkg-query to start") { FileManager.default.fileExists(atPath: started.path) }
        #expect(updates.installed == nil && changes == 0)
        try Data().write(to: go)
        await refreshing.value
        #expect(updates.installed?.appVersion == "1.1.0" && changes == 1, "it found \(updates.words)")
    }

    /// A newer version dpkg-query said is installed, then a dpkg-query that fails, as one that runs
    /// past its time limit: a failure says nothing of what's installed, so the version stays, with
    /// no Check Now, and a check by itself that's due, or Check Now's, fetches nothing and says
    /// nothing. The log says why once, and never that dpkg no longer has it.
    @Test func keepsWhatDpkgQuerySaidWhenItFails() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("Package: reqly\nVersion: 1.1.0-1\n".utf8).write(to: folder.appending(path: "Packages"))
        let fails = folder.appending(path: "fails")
        let tools = try standInDpkgQuery(
            """
            if [ -e '\(fails.path)' ]; then echo 'dpkg-query: error: something' >&2; exit 2; fi
            printf 'installed\\t1.1.0-1\\n'
            """, in: folder)
        let (updates, store) = try checker(in: folder, tools: tools)
        var logged: [String] = []
        updates.writeLog = { logged.append($0) }
        var said: [String] = []
        updates.onNewVersion = { version, _ in said.append(version.appVersion) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        updates.now = { clock }
        updates.start(waits: false)
        try replaceProgram(of: updates)
        await updates.refresh()
        #expect(updates.installed?.appVersion == "1.1.0")
        try Data().write(to: fails)
        await updates.refresh()
        #expect(updates.installed?.appVersion == "1.1.0" && !updates.canCheck, "after a failure: \(updates.words)")
        #expect(updates.trayWords == "Reqly 1.1.0 Is Installed…")
        clock += 31
        #expect(!(await updates.checkIfDue()), "it checked by itself, with 1.1.0 installed")
        await updates.check()
        #expect(updates.fetches == 0 && updates.installed?.appVersion == "1.1.0", "it fetched: \(updates.words)")
        #expect(said.isEmpty && store.settings.notifiedUpdate == nil, "with 1.1.0 installed, it said \(said)")
        let failures = logged.filter { $0.hasPrefix("couldn't ask dpkg-query") }
        #expect(failures.count == 1 && !logged.contains { $0.contains("no longer has") }, "the log says \(logged)")
    }

    /// A newer version dpkg-query said is installed, 1.1.0, then 1.2.0 being unpacked over it,
    /// which dpkg-query says as 1.1.0 half-installed until 1.2.0's files are in: that says nothing
    /// settled, so 1.1.0 stays, with no Check Now, and a check by itself that's due fetches nothing
    /// and says nothing, nor does the log say dpkg no longer has it. Then 1.2.0, once it's in.
    @Test func keepsWhatDpkgQuerySaidWhileAnUpgradeUnpacks() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("Package: reqly\nVersion: 1.2.0-1\n".utf8).write(to: folder.appending(path: "Packages"))
        let answer = folder.appending(path: "answer")
        let tools = try standInDpkgQuery("/bin/cat '\(answer.path)'", in: folder)
        func answers(_ line: String) throws { try Data("\(line)\n".utf8).write(to: answer) }
        let (updates, store) = try checker(in: folder, tools: tools)
        var logged: [String] = []
        updates.writeLog = { logged.append($0) }
        var said: [String] = []
        updates.onNewVersion = { version, _ in said.append(version.appVersion) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        updates.now = { clock }
        updates.start(waits: false)
        try replaceProgram(of: updates)
        try answers("installed\t1.1.0-1")
        await updates.refresh()
        #expect(updates.installed?.appVersion == "1.1.0")
        var changes = 0
        updates.onChange = { changes += 1 }
        try answers("half-installed\t1.1.0-1")
        await updates.refresh()
        #expect(updates.installed?.appVersion == "1.1.0" && !updates.canCheck, "as 1.2.0 unpacks: \(updates.words)")
        #expect(updates.trayWords == "Reqly 1.1.0 Is Installed…" && changes == 0)
        clock += 31
        #expect(!(await updates.checkIfDue()), "it checked by itself as 1.2.0 unpacked")
        #expect(updates.fetches == 0 && said.isEmpty && store.settings.notifiedUpdate == nil, "it said \(said)")
        #expect(updates.queryFailures.isEmpty, "it took half-installed as a failure")
        #expect(!logged.contains { $0.contains("no longer has") }, "the log says \(logged)")
        try answers("unpacked\t1.2.0-1")
        await updates.refresh()
        #expect(updates.installed?.appVersion == "1.2.0" && updates.fetches == 0, "once it's in: \(updates.words)")
    }

    /// Two checks at once, as Check Now while a check waits for dpkg-query before it fetches: the
    /// second waits for the first, and the list is fetched once.
    @Test func checksOnceAtATime() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("Package: reqly\nVersion: 1.1.0-1\n".utf8).write(to: folder.appending(path: "Packages"))
        let started = folder.appending(path: "started")
        let go = folder.appending(path: "go")
        let tools = try heldUpDpkgQuery(in: folder, started: started, go: go, answer: "installed\\t1.0.0-1")
        let (updates, store) = try checker(in: folder, tools: tools)
        // The checker holds its settings unowned, as the app's holds its model.
        defer { withExtendedLifetime(store) {} }
        try replaceProgram(of: updates)
        let first = Task { await updates.check() }
        try await until("the first check's dpkg-query") { FileManager.default.fileExists(atPath: started.path) }
        let second = Task { await updates.check() }
        try await Task.sleep(for: .milliseconds(200))
        try Data().write(to: go)
        await first.value
        await second.value
        #expect(updates.fetches == 1, "two checks at once fetched the list \(updates.fetches) times")
        #expect(updates.available?.appVersion == "1.1.0" && updates.installed == nil)
    }

    /// Two asking at once, as Settings opening while a check asks: the answer to the later one
    /// stands, though the earlier one's comes after it, as after a removal between them. Then an
    /// answer that comes once Reqly has stopped checking, which changes nothing.
    @Test func takesTheLaterAnswer() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = folder.appending(path: "started")
        let go = folder.appending(path: "go")
        let tools = try heldUpDpkgQuery(
            in: folder, started: started, go: go, answer: "installed\\t1.1.0-1", later: "config-files\\t1.1.0-1")
        let (updates, store) = try checker(in: folder, tools: tools)
        // The checker holds its settings unowned, as the app's holds its model.
        defer { withExtendedLifetime(store) {} }
        try replaceProgram(of: updates)
        let earlier = Task { await updates.refresh() }
        try await until("the earlier dpkg-query") { FileManager.default.fileExists(atPath: started.path) }
        await updates.refresh()
        #expect(updates.installed == nil)
        try Data().write(to: go)
        await earlier.value
        #expect(updates.installed == nil, "the earlier answer, which came last, stood: \(updates.words)")

        try FileManager.default.removeItem(at: started)
        try FileManager.default.removeItem(at: go)
        let stopped = Task { await updates.refresh() }
        try await until("dpkg-query to start again") { FileManager.default.fileExists(atPath: started.path) }
        updates.stop()
        try Data().write(to: go)
        await stopped.value
        #expect(updates.installed == nil, "an answer after Reqly stopped checking stood: \(updates.words)")
    }

    /// Reqly stopping, as it quits, while Check Now's check waits for dpkg-query before it
    /// fetches: once dpkg-query answers, the check ends without fetching.
    @Test func fetchesNothingOnceStoppedDuringTheFirstDpkgQuery() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("Package: reqly\nVersion: 1.1.0-1\n".utf8).write(to: folder.appending(path: "Packages"))
        let started = folder.appending(path: "started")
        let go = folder.appending(path: "go")
        let tools = try heldUpDpkgQuery(in: folder, started: started, go: go, answer: "installed\\t1.0.0-1")
        let (updates, store) = try checker(in: folder, tools: tools)
        // The checker holds its settings unowned, as the app's holds its model.
        defer { withExtendedLifetime(store) {} }
        try replaceProgram(of: updates)
        let checking = Task { await updates.check() }
        try await until("the check's dpkg-query") { FileManager.default.fileExists(atPath: started.path) }
        updates.stop()
        try Data().write(to: go)
        await checking.value
        #expect(updates.fetches == 0 && updates.status == .notChecked, "stopped, it fetched: \(updates.status)")
    }

    /// Reqly stopping, as it quits, while a check by itself waits for the dpkg-query that follows
    /// its fetch: once dpkg-query answers, nothing is said, by a notification or as available, and
    /// nothing saved.
    @Test func saysNothingOnceStoppedDuringTheDpkgQueryAfterTheFetch() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("Package: reqly\nVersion: 1.1.0-1\n".utf8).write(to: folder.appending(path: "Packages"))
        let first = folder.appending(path: "first")
        let started = folder.appending(path: "started")
        let go = folder.appending(path: "go")
        // It answers at once the first time, before the fetch, and is held up the second.
        let tools = try standInDpkgQuery(
            """
            if [ ! -e '\(first.path)' ]; then : > '\(first.path)'; printf 'installed\\t1.0.0-1\\n'; exit; fi
            : > '\(started.path)'
            while [ ! -e '\(go.path)' ]; do /bin/sleep 0.05; done
            printf 'installed\\t1.0.0-1\\n'
            """, in: folder)
        let (updates, store) = try checker(in: folder, tools: tools)
        var said: [String] = []
        updates.onNewVersion = { version, _ in said.append(version.appVersion) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        updates.now = { clock }
        updates.start(waits: false)
        try replaceProgram(of: updates)
        clock += 31
        let checking = Task { await updates.checkIfDue() }
        try await until("the dpkg-query after the fetch") { FileManager.default.fileExists(atPath: started.path) }
        #expect(updates.fetches == 1)
        updates.stop()
        try Data().write(to: go)
        #expect(await checking.value)
        #expect(said.isEmpty && store.settings.notifiedUpdate == nil, "stopped, it said \(said)")
        #expect(
            store.settings.lastCheckedForUpdates == nil && updates.available == nil,
            "stopped, it found \(updates.available?.description ?? "nothing") and saved it")
    }

    /// No dpkg-query, twice: no newer version, and the reason is noted once, so the log says it
    /// once.
    @Test func notesEachFailureOnce() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let empty = folder.appending(path: "empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let (updates, store) = try checker(in: folder, tools: empty.path)
        // The checker holds its settings unowned, as the app's holds its model.
        defer { withExtendedLifetime(store) {} }
        var logged: [String] = []
        updates.writeLog = { logged.append($0) }
        try replaceProgram(of: updates)
        await updates.refresh()
        await updates.refresh()
        #expect(updates.installed == nil && updates.canCheck)
        #expect(updates.queryFailures == [.missing(path: empty.path)])
        let said = "couldn't ask dpkg-query which Reqly is installed, so what it said before stands"
        #expect(logged == ["\(said): there's no dpkg-query in \(empty.path)"], "the log says \(logged)")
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
