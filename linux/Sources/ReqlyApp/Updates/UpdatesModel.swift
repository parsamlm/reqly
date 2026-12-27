import AppSetup
import Foundation
import LinuxDesktop
import LinuxUpdates

/// How this run checks for updates: what it reads and where, from its command line and its
/// build. The self-check makes setups of its own, from command lines of its own, for a build of
/// the package's in a development build too.
struct UpdatesSetup: Equatable, Sendable {
    /// Why this run never checks, even with Check Now.
    enum Refusal: Equatable, Sendable {
        /// A development build, one built without REQLY_PACKAGE: main keeps a release's version
        /// after it ships, so a build from it would say that release is the newest.
        case developmentBuild
        /// A test run without `--updates-feed`, which would otherwise reach apt.reqly.net.
        case testRun
    }

    /// This copy's version, as About shows it, such as 1.0.0 or 1.1.0-beta.1.
    var version: String
    var isDevelopmentBuild: Bool
    var isTestRun: Bool
    /// `--checks-for-updates`, when it's given.
    var option: Bool?
    /// The list it reads: apt.reqly.net's for this copy's suite and architecture, or the feed
    /// `--updates-feed` names.
    var feed: URL
    var namesFeed: Bool
    /// `--updates-trust`'s certificates, the only ones trusted for the feed.
    var trust: String?
    /// Where apt's sources are, or their stand-in.
    var sourcesFolder: String
    /// How it asks dpkg which version is installed: dpkg-query, of dpkg's own database, or of the
    /// stand-in for its folder.
    var dpkgQuery: DpkgQuery
    /// The link that says whether this copy's program has been replaced, which only the
    /// self-check changes.
    var programLink = "/proc/self/exe"
    /// Where to look for the system's software updater.
    var path: String?

    @MainActor
    init(
        options: Options, version: String = App.version, isDevelopmentBuild: Bool = App.isDevelopmentBuild,
        path: String? = ProcessInfo.processInfo.environment["PATH"]
    ) {
        self.version = version
        self.isDevelopmentBuild = isDevelopmentBuild
        isTestRun = options.isTestRun
        option = options.checksForUpdates
        // Only a feed that reads names one, so a test run given one that doesn't, which Options
        // refuses, still never reaches apt.reqly.net.
        let named = options.updatesFeed.flatMap(Options.updatesFeedAddress)
        namesFeed = named != nil
        feed = named ?? Self.feed(suite: version.contains("-") ? "beta" : "stable", arch: Self.arch)
        trust = options.updatesTrust
        sourcesFolder = options.aptSourcesStandIn ?? "/etc/apt"
        dpkgQuery = DpkgQuery(database: options.dpkgDatabaseStandIn)
        self.path = path
    }

    /// apt.reqly.net's list of packages for a suite, stable for a release and beta for a beta,
    /// and an architecture, as apt reads it.
    static func feed(suite: String, arch: String) -> URL {
        URL(string: "https://\(AptSources.host)/dists/\(suite)/main/binary-\(arch)/Packages")!
    }

    /// The architecture Reqly was built for, as Debian names it.
    static var arch: String {
        #if arch(arm64)
            "arm64"
        #else
            "amd64"
        #endif
    }

    /// This copy's version as its package's, which dpkg's order compares.
    var running: DebianVersion { DebianVersion(appVersion: version) ?? DebianVersion("0")! }

    /// Whether this copy is a beta, which looks for betas as well, as on Windows.
    var isPrerelease: Bool { version.contains("-") }

    var refusal: Refusal? {
        if isDevelopmentBuild {
            return .developmentBuild
        }
        return isTestRun && !namesFeed ? .testRun : nil
    }

    /// Whether it checks by itself, once a day: never in a test run, with `--checks-for-updates
    /// no`, with Settings' switch off, `settingIsOn`, in a development build, or in a version that
    /// ends in -dev, a build from before the first release.
    func checksAutomatically(settingIsOn: Bool) -> Bool {
        refusal == nil && !isTestRun && !version.hasSuffix("-dev") && (option ?? settingIsOn)
    }
}

/// When the next check is due, as on Windows: 30 seconds after Reqly opens, then a day after the
/// last that reached apt.reqly.net, which Settings keeps, so a Reqly opened again within the day
/// waits for the rest of it. One that couldn't reach it is tried again an hour later. A time in the
/// future, as when the clock was ahead as Reqly checked and has been put back since, counts as no
/// check at all: a day from it would never come while it stays ahead. The checker forgets it for
/// good, and an opening in the future too: see ``UpdatesModel/dueIn()``.
enum UpdateSchedule {
    static let afterOpening: TimeInterval = 30
    static let between: TimeInterval = 86_400
    static let afterFailing: TimeInterval = 3_600
    /// The longest Reqly waits before it looks at the clock again, since the main loop's time
    /// stands still while the computer sleeps.
    static let longestWait: TimeInterval = 3_600

    static func due(openedAt: Date, lastChecked: Date?, lastFailed: Date?, now: Date) -> Date {
        var due = openedAt.addingTimeInterval(afterOpening)
        if let lastChecked, lastChecked <= now {
            due = max(due, lastChecked.addingTimeInterval(between))
        }
        if let lastFailed, lastFailed <= now {
            due = max(due, lastFailed.addingTimeInterval(afterFailing))
        }
        return due
    }

    /// How long to wait before looking again, at most ``longestWait``, or 0 when it's due.
    static func wait(until due: Date, now: Date) -> TimeInterval {
        min(max(due.timeIntervalSince(now), 0), longestWait)
    }
}

/// Where the update check keeps its settings: the app's own, or the self-check's.
@MainActor
protocol UpdateSettings: AnyObject {
    var settings: AppSettings { get }
    func changeSettings(_ change: (inout AppSettings) -> Void) throws
}

extension AppModel: UpdateSettings {}

/// Reqly's updates, from apt.reqly.net, which apt installs: Reqly never installs anything itself.
/// It reads the list of packages for this copy's suite and architecture, once a day while Settings
/// › General allow it, and whenever you choose Check Now or Check for Updates…, and says whether a
/// newer version is out, and how it gets installed: by the system's updates while apt has Reqly's
/// repository, or by hand. Once apt has installed a newer version under this copy, it says so
/// instead, as dpkg-query says, which it asks on a thread of its own. Each new version is said
/// once, by a notification after a check of its own, or in Settings.
@MainActor
final class UpdatesModel {
    /// What the latest check found.
    enum Status: Equatable {
        case notChecked
        case checking
        case upToDate
        /// A newer version than this copy's.
        case available(DebianVersion)
        case unreachable
        case answered(Int)
    }

    private(set) var setup: UpdatesSetup
    private unowned let store: any UpdateSettings
    private(set) var status = Status.notChecked
    /// The newest version, newer than this copy, that the latest check to reach the list found.
    private(set) var available: DebianVersion?
    /// Whether apt has Reqly's repository, as Reqly last read its sources.
    private(set) var source = AptSource.missing
    /// A newer version apt installed under this copy, once there's one.
    private(set) var installed: DebianVersion?
    /// When this run started checking, and when its last check failed.
    private var openedAt: Date?
    private var lastFailed: Date?
    /// Whether it waits for each check itself, as the app's does, rather than being asked.
    private var waits = false
    private var waiting: Task<Void, Never>?
    private var running: Task<Void, Never>?
    /// The time, which the self-check may set.
    var now: () -> Date = Date.init
    /// Writes a note to the log, which the tests may read.
    var writeLog: (String) -> Void = AppLog.write
    /// Runs after each change.
    var onChange: (@MainActor () -> Void)?
    /// Runs as an automatic check finds a version that hasn't been said, to say it.
    var onNewVersion: (@MainActor (DebianVersion, AptSource) -> Void)?
    /// How many times it fetched the list, for the self-check.
    private(set) var fetches = 0
    /// How many times it has asked dpkg-query, or found the program still there, and the latest
    /// of those whose answer it took: one that comes after a later one's, or after Reqly stopped
    /// checking, changes nothing.
    private var asked = 0
    private var taken = 0
    /// Why dpkg-query gave no answer, each said once in the log.
    private(set) var queryFailures: Set<DpkgQuery.Failure> = []

    init(setup: UpdatesSetup, store: any UpdateSettings) {
        self.setup = setup
        self.store = store
    }

    /// Whether Check Now shows: not where this run never checks, nor once a newer version is
    /// installed.
    var canCheck: Bool { setup.refusal == nil && installed == nil }

    var isChecking: Bool { status == .checking }

    /// The words for the row with this copy's version. A check that fails keeps the version an
    /// earlier one found, which is still out, and says it before the failure, as the rows under it
    /// go on to say what installs it.
    var words: String {
        if let refusal = setup.refusal {
            return refusal == .developmentBuild ? UpdateWords.developmentBuild : UpdateWords.testRun
        }
        if let installed {
            return UpdateWords.installed(installed)
        }
        switch status {
        case .checking: return UpdateWords.checking
        case .unreachable: return afterFound(UpdateWords.unreachable)
        case .answered(let code): return afterFound(UpdateWords.answered(code))
        case .available(let version): return UpdateWords.available(version)
        case .upToDate: return UpdateWords.upToDate
        case .notChecked:
            return store.settings.lastCheckedForUpdates.map { UpdateWords.lastChecked($0) } ?? UpdateWords.notChecked
        }
    }

    /// A failure's words, after the version found before, if one was.
    private func afterFound(_ failure: String) -> String {
        available.map { "\(UpdateWords.available($0)) \(failure)" } ?? failure
    }

    /// The panel's menu's entry while there's a newer version, or one is installed.
    var trayWords: String? {
        if let installed {
            return UpdateWords.trayInstalled(installed)
        }
        return available.map(UpdateWords.trayAvailable)
    }

    // MARK: - When it checks

    /// Starts checking by itself, as Settings › General and the command line allow: see
    /// ``UpdatesSetup/checksAutomatically(settingIsOn:)``. The self-check starts its own without
    /// `waits`, and calls ``checkIfDue()`` itself, at times of its own.
    func start(waits: Bool = true) {
        openedAt = now()
        self.waits = waits
        reschedule()
    }

    /// Whether it waits for its next check by itself now, for the self-check and the tests.
    var isScheduled: Bool { waiting != nil }

    /// Whether it has started as the app starts it as it opens, to wait for each check itself, and
    /// not stopped since, even where it never checks by itself, as in a test run, and so never
    /// waits: for the self-check. A start that leaves each check to its caller, as the self-check's
    /// own, doesn't count, as a package's build started that way would never check by itself.
    var hasStarted: Bool { openedAt != nil && waits }

    /// Looks at when the next check is due again, as after the switch changed, or as a newer
    /// version is installed under this copy, or goes.
    func reschedule() {
        waiting?.cancel()
        waiting = nil
        guard waits, openedAt != nil, installed == nil,
            setup.checksAutomatically(settingIsOn: store.settings.checksForUpdates)
        else { return }
        waiting = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.dueIn() else { return }
                if wait > 0 {
                    try? await Task.sleep(for: .seconds(wait))
                    continue
                }
                await self?.checkIfDue()
            }
        }
    }

    /// Checks, as it does by itself, if a check is due now, and gives whether it checked.
    @discardableResult
    func checkIfDue() async -> Bool {
        guard dueIn() == 0 else { return false }
        await check(automatic: true)
        return true
    }

    /// Seconds until the next check, or nil once it never checks by itself again. A clock put
    /// back past when this run opened, or past the last check or failure, as when it was ahead and
    /// has been put right since while Reqly runs, counts from now: this run opened now, and the
    /// check or failure is forgotten for good, since a day from it would come only once the clock
    /// had caught up with it, and the check after that a day later still.
    func dueIn() -> TimeInterval? {
        guard var openedAt, installed == nil,
            setup.checksAutomatically(settingIsOn: store.settings.checksForUpdates)
        else { return nil }
        let now = now()
        if now < openedAt {
            openedAt = now
            self.openedAt = now
        }
        if let lastFailed, lastFailed > now {
            self.lastFailed = nil
        }
        if let lastChecked = store.settings.lastCheckedForUpdates, lastChecked > now {
            do {
                try store.changeSettings { $0.lastCheckedForUpdates = nil }
            } catch {
                writeLog("couldn't forget a check for updates saved in the future: \(error.localizedDescription)")
            }
        }
        let due = UpdateSchedule.due(
            openedAt: openedAt, lastChecked: store.settings.lastCheckedForUpdates, lastFailed: lastFailed, now: now)
        return UpdateSchedule.wait(until: due, now: now)
    }

    /// Stops checking, as Reqly quits: a check under way then ends with nothing saved or said, as
    /// Reqly's notifications have gone, and an answer dpkg-query gives after this changes nothing.
    func stop() {
        waiting?.cancel()
        waiting = nil
        openedAt = nil
        running?.cancel()
        running = nil
        taken = asked
    }

    /// Points this checker at `setup` from now on, with the time from `now`, as it was before any
    /// check, and stopped: for the self-check, which checks the app's own, as the app shows what
    /// it finds, against a stand-in, then puts this run's setup back.
    func standIn(_ setup: UpdatesSetup, now: @escaping () -> Date) {
        stop()
        self.setup = setup
        self.now = now
        status = .notChecked
        available = nil
        installed = nil
        source = .missing
        lastFailed = nil
        onChange?()
    }

    // MARK: - Checking

    /// Check Now, or Check for Updates…: a check, unless one runs, which this one waits for.
    func check() async {
        await check(automatic: false)
    }

    /// A check, as one: one that starts while another runs, even while it waits for dpkg-query
    /// before it fetches, waits for that one.
    private func check(automatic: Bool) async {
        if let running {
            await running.value
            return
        }
        guard setup.refusal == nil else { return }
        let task = Task { [self] in
            guard !(await showInstalled()), !Task.isCancelled else { return }
            await fetch(automatic: automatic)
        }
        running = task
        await task.value
        if running == task {
            running = nil
        }
    }

    /// As Settings opens: whether a newer version has been installed since, and whether apt's
    /// sources have changed. Settings shows what it finds once it has, as dpkg-query answers.
    func refresh() async {
        guard setup.refusal == nil, !(await showInstalled()) else { return }
        let read = AptSources.reqlys(in: setup.sourcesFolder)
        if read != source {
            source = read
            onChange?()
        }
    }

    /// Whether a newer version is installed under this copy, as dpkg-query says now, which shows
    /// in its place while it is. Asked each time, as a removal or a downgrade under the same copy
    /// takes it away again, and checking by itself comes back with it, but only once the link
    /// says this copy's program was replaced, as it seldom is. dpkg-query runs on a thread of its
    /// own, so the window goes on meanwhile, and this waits for it. When two ask at once, as
    /// Settings opening while a check asks, the answer to the later one stands, whichever comes
    /// first. When dpkg-query isn't there or fails, which says nothing of what's installed, what
    /// it said before stands, none at first, and the log says why, once. What it said before
    /// stands too while dpkg is partway through unpacking or removing Reqly, as when it unpacks
    /// another upgrade: dpkg-query says Reqly is half-installed then, with the version before.
    private func showInstalled() async -> Bool {
        asked += 1
        let number = asked
        let thisCopy = setup.running
        var newest: DebianVersion?
        if InstalledVersion.programWasReplaced(link: setup.programLink) {
            switch await onOwnThread({ [query = setup.dpkgQuery] in query.run() }) {
            case .success(.settled(let version)):
                newest = version
            case .success(.unsettled):
                return installed != nil
            case .failure(let failure):
                if queryFailures.insert(failure).inserted {
                    writeLog(
                        "couldn't ask dpkg-query which Reqly is installed, so what it said before stands: \(failure)")
                }
                return installed != nil
            }
        }
        guard number > taken else { return installed != nil }
        taken = number
        let newer = newest.flatMap { thisCopy < $0 ? $0 : nil }
        guard newer != installed else { return newer != nil }
        installed = newer
        if let newer {
            writeLog("Reqly \(newer.appVersion) is installed under this copy, which runs \(setup.version)")
        } else {
            writeLog("dpkg no longer has a newer Reqly installed than this copy, which runs \(setup.version)")
        }
        reschedule()
        onChange?()
        return newer != nil
    }

    private func fetch(automatic: Bool) async {
        status = .checking
        onChange?()
        fetches += 1
        let fetched = await UpdateFetch.fetch(setup.feed, userAgent: "Reqly/\(setup.version)", trust: setup.trust)
        guard !stoppedMeanwhile else { return }
        let isInstalled = await showInstalled()
        guard !stoppedMeanwhile else { return }
        if isInstalled {
            status = .notChecked
            onChange?()
            return
        }
        switch fetched {
        case .success(let data):
            lastFailed = nil
            do {
                try store.changeSettings { $0.lastCheckedForUpdates = now() }
            } catch {
                writeLog("couldn't save when Reqly checked for updates: \(error.localizedDescription)")
            }
            let list = String(decoding: data, as: UTF8.self)
            let newest = AptPackages.newest(in: list, includesPrereleases: setup.isPrerelease)
            source = AptSources.reqlys(in: setup.sourcesFolder)
            if let newest, setup.running < newest {
                available = newest
                status = .available(newest)
                writeLog("checked for updates: Reqly \(newest.appVersion) is out, and apt's source is \(source)")
                say(newest, automatic: automatic)
            } else {
                available = nil
                status = .upToDate
                writeLog("checked for updates: this is the newest Reqly")
            }
        case .failure(let failure):
            lastFailed = now()
            if case .answered(let code) = failure {
                status = .answered(code)
            } else {
                status = .unreachable
            }
            writeLog("couldn't check for updates: \(failure)")
        }
        onChange?()
    }

    /// Whether Reqly stopped checking while this check waited, for its answer or dpkg-query's, so
    /// the check changes nothing.
    private var stoppedMeanwhile: Bool {
        guard Task.isCancelled else { return false }
        writeLog("a check for updates ended once Reqly had stopped checking, so it changes nothing")
        return true
    }

    /// Says a version once: a notification after an automatic check, or Settings itself after
    /// Check Now, which shows it already. Not once the switch has turned checking by itself off
    /// during the check, which then leaves it to a later one.
    private func say(_ version: DebianVersion, automatic: Bool) {
        guard store.settings.notifiedUpdate != version.appVersion else { return }
        if automatic, !setup.checksAutomatically(settingIsOn: store.settings.checksForUpdates) {
            return
        }
        do {
            try store.changeSettings { $0.notifiedUpdate = version.appVersion }
        } catch {
            writeLog("couldn't save that Reqly said \(version.appVersion) is out: \(error.localizedDescription)")
        }
        if automatic {
            onNewVersion?(version, source)
        }
    }

    // MARK: - Installing it

    /// The system's software updater, where it's installed: Ubuntu's Software Updater, or GNOME
    /// Software on its Updates page. Looked for once, as Settings shows it again on each change.
    private(set) lazy var softwareUpdater: [String]? = {
        if let updater = Programs.find("update-manager", in: setup.path) {
            return [updater]
        }
        if let software = Programs.find("gnome-software", in: setup.path) {
            return [software, "--mode=updates"]
        }
        return nil
    }()
}

extension App {
    /// Starts the update check: a new version is said once, by a notification, and shows in the
    /// panel's menu while it's out, or once it's installed, where choosing it opens Settings on
    /// General, with the focus on Updates' version row.
    func followUpdates() {
        let updates = model.updates
        updates.onNewVersion = { [weak self] version, source in self?.sayUpdateIsOut(version, source: source) }
        var shown: String?
        model.observe { [weak self] in
            let words = updates.trayWords
            guard words != shown else { return }
            shown = words
            self?.showUpdateInTray(words)
        }
        updates.start()
    }

    /// The notification that `version` is out, once for each.
    func sayUpdateIsOut(_ version: DebianVersion, source: AptSource) {
        sendNotification(Attention(.updateOut(version: version.appVersion, sourceIsOn: source == .on)))
    }

    /// The panel's menu's update entry, with `words`, or none.
    func showUpdateInTray(_ words: String?) {
        tray?.update = words.map { words in
            (words, { @MainActor [weak self] in self?.presentLive(fromDesktop: true)?.showUpdates() })
        }
    }
}
