import AppSetup
import CGtk
import Foundation
import GtkBinding
import LinuxTrust
import LinuxUpdates

extension SelfCheck {
    /// Updates: the update check, against a stand-in for apt.reqly.net.
    static let updatesParts: [Part] = [
        Part(name: "updates", seconds: 60) { try await $0.checkUpdates() }
    ]

    /// The update check, against a stand-in for apt.reqly.net over HTTPS on 127.0.0.1, whose
    /// throwaway authority only these checks trust, as `--updates-trust` names it, with stand-ins
    /// for apt's sources and dpkg's database, which the system's dpkg-query reads. This run's own
    /// check never checks, as a test run's: its Settings › General says so, for the build this is,
    /// and Check for Updates… fetches nothing. Then checks of the part's own, each from a command
    /// line, as a package's build's, whatever this build is: up to date; a newer version, with its
    /// words, the panel's entry and the notification, once; a beta that sees betas and a release
    /// that ignores them; the three states of apt's source, and what Settings shows for each; a
    /// newer version installed under this copy, one still being installed, in dpkg's journal
    /// alone, and the next being unpacked over it, which keeps it; dpkg's own database, never the
    /// ones `DPKG_ADMINDIR` and `DPKG_ROOT` name; the schedule, and nothing fetched with the
    /// switch off or `--checks-for-updates no`; a status other than 200, a feed nobody answers
    /// at, and a certificate nothing but the throwaway authority trusts. Then the app's own
    /// check, pointed at the stand-in, as the app shows what it finds, and put back. Never
    /// apt.reqly.net itself.
    func checkUpdates() async throws {
        try await checkOwnUpdates()
        let ownSetup = model.updates.setup
        let folder = try scratchFolder("updates")
        let feed = try await FeedStandIn.start(
            answer: .answer(status: 200, body: Self.list(["1.0.0-1"])), folder: folder)
        do {
            try await checkUpdates(feed: feed, folder: folder)
        } catch {
            await feed.stop()
            app.showUpdateInTray(nil)
            throw error
        }
        await feed.stop()
        let own = model.updates
        let words = App.isDevelopmentBuild ? UpdateWords.developmentBuild : UpdateWords.testRun
        try require(
            own.setup == ownSetup && own.words == words && !own.isScheduled && app.tray?.update == nil,
            "this run's own check wasn't put back: it says “\(own.words)”, and the panel "
                + "“\(app.tray?.update?.words ?? "")”")
        note("this run's own check is a test run's again, and the stand-in heard \(feed.requests.count) requests")
    }

    /// This run's own, which the app started as it opened: a test run with no feed, which never
    /// checks, nor shows Check Now, with the words of a development build, or a test run's, for
    /// the package's build. Check for Updates… opens Settings on General, with the keyboard's focus
    /// on the version row, and checks nothing.
    private func checkOwnUpdates() async throws {
        let own = model.updates
        try require(own.hasStarted, "the app didn't start its update check as it opened, to check by itself")
        let refusal: UpdatesSetup.Refusal = App.isDevelopmentBuild ? .developmentBuild : .testRun
        try require(
            own.setup.refusal == refusal, "this run's check is refused as \(String(describing: own.setup.refusal))")
        try require(!own.setup.checksAutomatically(settingIsOn: true), "this run would check by itself")
        let words = App.isDevelopmentBuild ? UpdateWords.developmentBuild : UpdateWords.testRun
        try require(own.words == words, "this run's check says “\(own.words)”")
        activate("check-for-updates")
        try await until("Check for Updates… to open Settings") { window.settings?.isShowing == true }
        let settings = try present(window.settings, "Settings didn't open")
        let page = string(adw_preferences_dialog_get_visible_page_name(cast(settings.dialog))) ?? ""
        try require(page == "general", "Check for Updates… opened Settings on \(page)")
        let group = try present(settings.updatesGroup, "Settings › General has no Updates")
        try require(subtitle(group.versionRow) == words, "Settings says “\(subtitle(group.versionRow))”")
        try require(title(group.versionRow) == "Reqly \(App.version)", "the row is “\(title(group.versionRow))”")
        try require(!isVisible(group.checkNow), "Check Now shows where this run never checks")
        try require(title(group.switchRow) == UpdateWords.switchTitle, "the switch is “\(title(group.switchRow))”")
        try require(
            subtitle(group.switchRow) == UpdateWords.switchSubtitle, "the switch says “\(subtitle(group.switchRow))”")
        try require(!isVisible(group.systemRow) && !isVisible(group.offRow), "Settings shows a version found")
        let root = try present(gtk_widget_get_root(settings.dialog), "Settings has no window")
        try await until("the focus on this copy's version row", seconds: 5) {
            gtk_root_get_focus(root) == group.versionRow
        }
        await settle()
        try require(own.fetches == 0 && !own.isChecking, "Check for Updates… checked in a test run")
        adw_dialog_close(cast(settings.dialog))
        try await until("Settings to close") { !settings.isShowing }
        note(
            "this run, started as the app opened: “\(words)”, with no Check Now; Check for Updates… opened Settings "
                + "on General, with the focus on the version row, and fetched nothing")
    }

    private func checkUpdates(feed: FeedStandIn, folder: URL) async throws {
        let sources = folder.appending(path: "apt")
        let database = folder.appending(path: "dpkg")
        try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
        let link = folder.appending(path: "exe")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr/lib/reqly/reqly")
        let withoutDatabase = [
            "--updates-feed", feed.address().absoluteString, "--updates-trust", feed.authorityFile,
            "--apt-sources-stand-in", sources.path,
        ]
        let given = withoutDatabase + ["--dpkg-database-stand-in", database.path]
        // A check of the part's own, for a package's build of `version`, with settings of its own,
        // kept for the part, as a check holds its settings unowned, as the app's holds its model.
        var stores: [UpdatesStandInSettings] = []
        defer { withExtendedLifetime(stores) {} }
        func checker(_ version: String, _ arguments: [String]) throws -> (UpdatesModel, UpdatesStandInSettings) {
            var setup = UpdatesSetup(options: try Options(arguments), version: version, isDevelopmentBuild: false)
            setup.programLink = link.path
            let store = UpdatesStandInSettings()
            stores.append(store)
            return (UpdatesModel(setup: setup, store: store), store)
        }

        // Where it reads, without the stand-in: stable for a release, beta for a beta, for the
        // architecture built. Never fetched here.
        let release = UpdatesSetup(options: try Options([]), version: "1.0.0", isDevelopmentBuild: false)
        let beta = UpdatesSetup(options: try Options([]), version: "1.1.0-beta.1", isDevelopmentBuild: false)
        let arch = UpdatesSetup.arch
        try require(
            release.feed.absoluteString == "https://apt.reqly.net/dists/stable/main/binary-\(arch)/Packages"
                && beta.feed.absoluteString == "https://apt.reqly.net/dists/beta/main/binary-\(arch)/Packages",
            "the feeds are \(release.feed) and \(beta.feed)")
        try require(
            release.refusal == nil && release.checksAutomatically(settingIsOn: true), "a release wouldn't check")
        let dev = UpdatesSetup(options: try Options([]), version: "1.0.0-dev", isDevelopmentBuild: false)
        try require(!dev.checksAutomatically(settingIsOn: true) && dev.refusal == nil, "a -dev build's rules")
        note(
            "feeds: \(release.feed.path) for a release, \(beta.feed.path) for a beta; "
                + "a -dev build checks on Check Now only")

        // Up to date, over HTTPS, with Reqly's User-Agent, and the time saved.
        try writeSource(.on, in: sources)
        let (current, currentSettings) = try checker("1.0.0", given)
        try require(current.words == UpdateWords.notChecked, "before a check, it says “\(current.words)”")
        await current.check()
        try require(current.status == .upToDate, "with 1.0.0 the newest, it's \(current.status)")
        try require(current.words == UpdateWords.upToDate, "up to date, it says “\(current.words)”")
        try require(current.trayWords == nil, "up to date, the panel's menu has “\(current.trayWords ?? "")”")
        let heard = try present(feed.requests.last, "the stand-in heard nothing")
        try require(
            heard.userAgent == "Reqly/1.0.0" && heard.path == feed.address().path,
            "the stand-in heard \(heard.path) from \(heard.userAgent ?? "no User-Agent")")
        try require(currentSettings.settings.lastCheckedForUpdates != nil, "the check's time wasn't saved")
        note("1.0.0, up to date: “\(current.words)”, asked with \(heard.userAgent ?? "")")

        // A newer release, and betas, which a release leaves out and a beta counts.
        feed.answer = .answer(status: 200, body: Self.list(["1.0.0-1", "1.1.0-1", "1.2.0~beta.1-1", "1.0.0~rc.1-1"]))
        let (newer, newerSettings) = try checker("1.0.0", given)
        var said: [String] = []
        newer.onNewVersion = { version, source in said.append("\(version.appVersion), \(source)") }
        await newer.check()
        let version = try present(DebianVersion("1.1.0-1"), "1.1.0-1 doesn't read")
        try require(newer.available == version, "a release found \(newer.available?.description ?? "nothing")")
        try require(newer.words == "Reqly 1.1.0 is available.", "with 1.1.0 out, it says “\(newer.words)”")
        try require(newer.trayWords == "Reqly 1.1.0 Is Available…", "the panel's menu has “\(newer.trayWords ?? "")”")
        try require(said.isEmpty, "Check Now sent a notification: \(said)")
        try require(newerSettings.settings.notifiedUpdate == "1.1.0", "Check Now didn't note that 1.1.0 was said")
        let (betaCheck, _) = try checker("1.1.0-beta.1", given)
        await betaCheck.check()
        try require(betaCheck.words == "Reqly 1.2.0-beta.1 is available.", "a beta says “\(betaCheck.words)”")
        let (latest, _) = try checker("1.1.0", given)
        await latest.check()
        try require(latest.status == .upToDate, "1.1.0, with only a beta newer, is \(latest.status)")
        note("1.0.0 finds 1.1.0, past the betas; 1.1.0-beta.1 finds 1.2.0-beta.1; 1.1.0 is up to date")

        try await checkSources(newer, sources: sources)
        try await checkTrayEntry(newer)
        try await checkSchedule(checker: { try checker("1.0.0", given) }, feed: feed)
        try await checkInstalled(checker: { try checker("1.0.0", given) }, database: database, link: link, feed: feed)
        try await checkDpkgsOwnDatabase(checker: { try checker("1.0.0", withoutDatabase) }, link: link)
        try await checkFailures(checker: checker, given: given, feed: feed)
        try await checkAppsOwn(given: given, feed: feed, sources: sources, database: database, link: link)
    }

    /// The app's own check, as the app shows what it finds, pointed at the stand-in for a
    /// package's build of 1.0.0 that checks by itself, at times the part sets, then put back as
    /// this run's: "Last checked" before a check; after a scheduled check, the panel's entry and
    /// one notification, which says whether apt's source is on; the notification's action opening
    /// Settings on General; Check Now there, its row saying Checking… and then what it found while
    /// Settings shows, with the keyboard's focus back on Check Now and the words heard; a newer
    /// version installed under this copy as Settings opens, then removed; the switch, saved, which
    /// stops and starts the schedule; Check for Updates…, which checks, with the focus on Updates
    /// and its end heard; and a failed check, which
    /// keeps what the one before found. Quitting stops the check too, which the part can't see, as
    /// Reqly ends then.
    private func checkAppsOwn(
        given: [String], feed: FeedStandIn, sources: URL, database: URL, link: URL
    ) async throws {
        let own = model.updates
        let ownSetup = own.setup
        let kept = model.settings
        var setup = UpdatesSetup(options: try Options(given), version: "1.0.0", isDevelopmentBuild: false)
        setup.isTestRun = false
        setup.programLink = link.path
        var clock = Date()
        own.standIn(setup) { clock }
        defer {
            if let settings = window.settings, settings.isShowing {
                adw_dialog_close(cast(settings.dialog))
            }
            own.standIn(ownSetup, now: Date.init)
            own.start()
            try? model.changeSettings {
                $0.checksForUpdates = kept.checksForUpdates
                $0.lastCheckedForUpdates = kept.lastCheckedForUpdates
                $0.notifiedUpdate = kept.notifiedUpdate
            }
            app.notified.removeAll { $0.id == "update" }
        }
        let before = clock - 2 * 86_400
        try model.changeSettings {
            $0.checksForUpdates = true
            $0.lastCheckedForUpdates = before
            $0.notifiedUpdate = nil
        }
        try require(own.words == UpdateWords.lastChecked(before), "before a check, it says “\(own.words)”")

        // A scheduled check, with apt's source on, then a day later with it off.
        let tray = try present(app.tray, "Reqly has no notification area icon")
        let notified = app.notified.count
        try writeSource(.on, in: sources)
        feed.answer = .answer(status: 200, body: Self.list(["1.0.0-1", "1.1.0-1"]))
        own.start(waits: false)
        clock += 31
        try require(await own.checkIfDue(), "the app's own didn't check 30 seconds after opening")
        try require(
            tray.update?.words == "Reqly 1.1.0 Is Available…", "the panel's entry is “\(tray.update?.words ?? "none")”")
        try writeSource(.off, in: sources)
        feed.answer = .answer(status: 200, body: Self.list(["1.0.0-1", "1.1.0-1", "1.2.0-1"]))
        clock += 86_401
        try require(await own.checkIfDue(), "the app's own didn't check a day later")
        let out = app.notified.dropFirst(notified).map { "\($0.title). \($0.body)" }
        let expected = [
            "Reqly 1.1.0 is out. \(UpdateWords.outBody(sourceIsOn: true))",
            "Reqly 1.2.0 is out. \(UpdateWords.outBody(sourceIsOn: false))",
        ]
        try require(out == expected, "the notifications are \(out)")
        try require(
            tray.update?.words == "Reqly 1.2.0 Is Available…", "the panel's entry is “\(tray.update?.words ?? "none")”")
        note(
            "the app's own: “Last checked”, then scheduled, “\(expected.joined(separator: "”, “"))”, and the "
                + "panel's entry")

        // The notification's action, show-updates, opens Settings on General, which shows it.
        if let settings = window.settings {
            adw_preferences_dialog_set_visible_page_name(cast(settings.dialog), "https")
        }
        activate("show-updates")
        try await until("the notification's action to open Settings") { window.settings?.isShowing == true }
        let settings = try present(window.settings, "Settings didn't open")
        let page = string(adw_preferences_dialog_get_visible_page_name(cast(settings.dialog))) ?? ""
        try require(page == "general", "the notification's action opened Settings on \(page)")
        let group = try present(settings.updatesGroup, "Settings › General has no Updates")
        try require(
            subtitle(group.versionRow) == "Reqly 1.2.0 is available." && isVisible(group.offRow),
            "Settings says “\(subtitle(group.versionRow))”, its source off: \(isVisible(group.offRow))")
        await settle()

        try await checkCheckNow(own, group: group, settings: settings, feed: feed, sources: sources)
        try await checkInstalledAsSettingsOpens(
            group: group, settings: settings, tray: tray, database: database, link: link, feed: feed)

        // The switch, saved, stops checking by itself, and starts it again.
        own.start()
        try require(own.isScheduled, "the app's own doesn't wait to check by itself")
        adw_switch_row_set_active(cast(group.switchRow), 0)
        try require(!model.settings.checksForUpdates && !own.isScheduled, "the switch didn't turn the check off")
        adw_switch_row_set_active(cast(group.switchRow), 1)
        try require(model.settings.checksForUpdates && own.isScheduled, "the switch didn't turn the check on")
        own.stop()
        adw_dialog_close(cast(settings.dialog))
        try await until("Settings to close") { !settings.isShowing }

        note("show-updates opens Settings on General; the switch saves and reschedules")
        try await checkCheckForUpdates(own, group: group, settings: settings, feed: feed)

        // A check that fails once one found 1.3.0 keeps it, before the failure, with the row
        // that says what installs it.
        feed.answer = .answer(status: 503, body: "Service Unavailable")
        // Check for Updates…' check has ended once its task has.
        await settle()
        let checked = own.fetches
        await own.check()
        try require(own.fetches == checked + 1, "the check after Check for Updates… fetched nothing")
        let failed = "Reqly 1.3.0 is available. \(UpdateWords.answered(503))"
        try require(
            subtitle(group.versionRow) == failed && isVisible(group.systemRow),
            "after a 503, Settings says “\(subtitle(group.versionRow))”, with the system's row: "
                + "\(isVisible(group.systemRow))")
        feed.answer = .answer(status: 200, body: Self.list(["1.0.0-1", "1.3.0-1"]))
        note("a 503 once 1.3.0 was found: “\(failed)”, with “\(UpdateWords.systemInstalls)”")
    }

    /// Check Now from the keyboard, with Settings showing: its row says Checking…, then what the
    /// check found, and the focus, which GTK gave to nothing as the button turned insensitive
    /// while the check ran, comes back to it, as screen readers hear the words. Then Copy, which
    /// says “Copied”.
    private func checkCheckNow(
        _ own: UpdatesModel, group: UpdatesGroup, settings: SettingsDialog, feed: FeedStandIn, sources: URL
    ) async throws {
        try writeSource(.on, in: sources)
        feed.answer = .answer(status: 200, body: Self.list(["1.0.0-1", "1.3.0-1"]))
        var seen: [String] = []
        var clickableWhileChecking = false
        let watching = model.observe { [weak self] in
            guard let self else { return }
            let words = subtitle(group.versionRow)
            if seen.last != words { seen.append(words) }
            if own.isChecking, gtk_widget_get_sensitive(group.checkNow) != 0 {
                clickableWhileChecking = true
            }
        }
        defer { model.stopObserving(watching) }
        let root = try present(gtk_widget_get_root(settings.dialog), "Settings has no window")
        gtk_widget_grab_focus(group.checkNow)
        try require(gtk_root_get_focus(root) == group.checkNow, "Check Now didn't take the focus")
        let fetches = own.fetches
        let found = "Reqly 1.3.0 is available."
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 60, children: 60)
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 5) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            gtk_widget_activate(group.checkNow)
            try? await self.until("Check Now's check") { own.fetches == fetches + 1 && !own.isChecking }
            try? await self.until("the focus back on Check Now", seconds: 2) {
                gtk_root_get_focus(root) == group.checkNow
            }
        }
        try require(own.fetches == fetches + 1, "Check Now fetched \(own.fetches - fetches) times")
        try require(
            seen.contains(UpdateWords.checking) && seen.last == found && subtitle(group.versionRow) == found,
            "as Check Now checked, the row said \(seen)")
        try require(!clickableWhileChecking, "Check Now could be clicked while its check ran")
        try require(isVisible(group.systemRow), "with the source on, Settings doesn't say the system's updates do")
        let focus = gtk_root_get_focus(root).map { typeName(raw($0)) } ?? "nothing"
        try require(gtk_root_get_focus(root) == group.checkNow, "after Check Now, the focus is on \(focus)")
        let said = heard.compactMap(\.detail)
        try require(said.contains(found), "screen readers heard \(said), not “\(found)”")

        // Copy, which says so in a toast of its own, which screen readers hear.
        let toasts = { self.allWidgets(under: settings.dialog).filter { typeName(raw($0)) == "AdwToastWidget" } }
        let before = Set(toasts())
        if let display = gdk_display_get_default() {
            gdk_clipboard_set_text(gdk_display_get_clipboard(display), "Not copied yet")
        }
        // A button clicks a moment after it's activated, as with Space.
        gtk_widget_activate(group.copyButton)
        try await until("Copy to copy the commands", seconds: 5) { self.clipboardText() == UpdateWords.command }
        try await until("Copy to say “Copied”", seconds: 5) {
            toasts().contains { !before.contains($0) && self.toastWords(in: $0).contains("Copied") }
        }
        note(
            "Check Now: “\(seen.joined(separator: "”, “"))”, insensitive while it checked, the focus back on it, and "
                + "“\(found)” heard; Copy copied the commands, with “Copied”")
    }

    /// Check for Updates…, where this copy checks, in a window too short to show Updates as
    /// Settings opens: Settings on General, with the keyboard's focus on this copy's version row,
    /// in view, and screen readers hear what the check found. The stand-in holds its answer until
    /// the reader has read Settings, as GTK tells it of an element only once it has. Then a new
    /// version's notification and the panel's update entry, each with the focus on the row too.
    private func checkCheckForUpdates(
        _ own: UpdatesModel, group: UpdatesGroup, settings: SettingsDialog, feed: FeedStandIn
    ) async throws {
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        defer { gtk_window_set_default_size(cast(window.window), width, height) }
        gtk_window_set_default_size(cast(window.window), width, 490)
        try await until("the window to be 490 pixels tall", seconds: 5) {
            gtk_widget_get_height(self.window.window) <= 500
        }
        let fetches = own.fetches
        let requests = feed.requests.count
        feed.holds = true
        defer { feed.holds = false }
        activate("check-for-updates")
        try await until("Check for Updates… to open Settings and check") {
            settings.isShowing && feed.requests.count > requests
        }
        let page = string(adw_preferences_dialog_get_visible_page_name(cast(settings.dialog))) ?? ""
        try require(page == "general", "Check for Updates… opened Settings on \(page)")
        let root = try present(gtk_widget_get_root(settings.dialog), "Settings has no window")
        let found = "Reqly 1.3.0 is available."
        _ = try await AccessibilityTree.read(depth: 60, children: 60)
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 5) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            feed.holds = false
            try? await self.until("Check for Updates…' check") { own.fetches == fetches + 1 && !own.isChecking }
            try? await self.until("the focus on this copy's version row", seconds: 2) {
                gtk_root_get_focus(root) == group.versionRow
            }
        }
        try require(own.fetches == fetches + 1, "Check for Updates… fetched \(own.fetches - fetches) times")
        let words = subtitle(group.versionRow)
        try require(words == found, "after Check for Updates…, Settings says “\(words)”")
        let focus = gtk_root_get_focus(root).map { typeName(raw($0)) } ?? "nothing"
        try require(gtk_root_get_focus(root) == group.versionRow, "after Check for Updates…, the focus is on \(focus)")
        let scroller = try present(
            gtk_widget_get_ancestor(group.group, gtk_scrolled_window_get_type()), "Updates isn't in a scroller")
        try require(
            isInView(group.versionRow, in: scroller),
            "in a window \(gtk_widget_get_height(window.window)) pixels tall, the version row is out of view")
        let said = heard.compactMap(\.detail)
        try require(said.contains(found), "after Check for Updates…, screen readers heard \(said), not “\(found)”")
        note(
            "Check for Updates…, 490 pixels tall: Settings on General, the focus on the version row, in view, and "
                + "“\(found)” heard")

        // The notification's Show and the panel's entry, there only to show the update, give the
        // row the focus too, from Settings closed on another page, and check nothing.
        let tray = try present(app.tray, "Reqly has no notification area icon")
        let entry = try present(tray.update, "the panel has no update entry")
        let ways: [(name: String, show: @MainActor () -> Void)] = [
            ("the notification's Show", { self.activate("show-updates") }),
            ("the panel's \(entry.words)", { tray.update?.choose() }),
        ]
        for way in ways {
            adw_preferences_dialog_set_visible_page_name(cast(settings.dialog), "https")
            adw_dialog_close(cast(settings.dialog))
            try await until("Settings to close") { !settings.isShowing }
            let checked = own.fetches
            way.show()
            try await until("\(way.name) to open Settings") { settings.isShowing }
            let page = string(adw_preferences_dialog_get_visible_page_name(cast(settings.dialog))) ?? ""
            try require(page == "general", "\(way.name) opened Settings on \(page)")
            let root = try present(gtk_widget_get_root(settings.dialog), "Settings has no window")
            try await until("the focus on this copy's version row after \(way.name)", seconds: 5) {
                gtk_root_get_focus(root) == group.versionRow
            }
            try require(
                isInView(group.versionRow, in: scroller),
                "after \(way.name), in a window \(gtk_widget_get_height(window.window)) pixels tall, the version row "
                    + "is out of view")
            await settle()
            try require(own.fetches == checked && !own.isChecking, "\(way.name) checked for updates")
        }
        note("\(ways.map(\.name).joined(separator: " and ")): the focus on the version row, in view, and no check")
    }

    /// A newer version installed under this copy, as dpkg-query says once Settings has opened,
    /// then removed under it, then installed again as Check Now checks, which finds it once the
    /// answer comes.
    private func checkInstalledAsSettingsOpens(
        group: UpdatesGroup, settings: SettingsDialog, tray: Tray, database: URL, link: URL, feed: FeedStandIn
    ) async throws {
        func reopen() async throws {
            adw_dialog_close(cast(settings.dialog))
            try await until("Settings to close") { !settings.isShowing }
            activate("settings")
            try await until("Settings to open") { settings.isShowing }
        }
        try Self.writeRecord("install ok installed", "1.3.0-1", in: database)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: "/usr/lib/reqly/reqly (deleted)")
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr/lib/reqly/reqly")
            try? Self.writeRecord(nil, in: database)
        }
        try await reopen()
        let installed = "Reqly 1.3.0 is installed. Quit Reqly and open it again to use it."
        try await until("Settings to say 1.3.0 is installed, as dpkg-query answers", seconds: 5) {
            self.subtitle(group.versionRow) == installed
        }
        try require(!isVisible(group.checkNow), "with 1.3.0 installed, Check Now still shows")
        try require(
            tray.update?.words == "Reqly 1.3.0 Is Installed…", "the panel's entry is “\(tray.update?.words ?? "none")”")
        try Self.writeRecord("deinstall ok config-files", "1.3.0-1", in: database)
        try await reopen()
        try await until("Settings to say 1.3.0 is available again, as dpkg-query answers", seconds: 5) {
            self.subtitle(group.versionRow) == "Reqly 1.3.0 is available."
        }
        try require(isVisible(group.checkNow), "with 1.3.0 removed, there's no Check Now")
        try require(
            tray.update?.words == "Reqly 1.3.0 Is Available…", "the panel's entry is “\(tray.update?.words ?? "none")”")

        // Installed again while Check Now's check waits for its answer: once the answer comes, it
        // finds it, and the button goes, so its row takes the focus, which GTK gave to nothing as
        // the button turned insensitive. Then removed again, for what comes after.
        let root = try present(gtk_widget_get_root(settings.dialog), "Settings has no window")
        gtk_widget_grab_focus(group.checkNow)
        try require(gtk_root_get_focus(root) == group.checkNow, "Check Now didn't take the focus")
        let requests = feed.requests.count
        feed.holds = true
        defer { feed.holds = false }
        gtk_widget_activate(group.checkNow)
        try await until("Check Now's request") { feed.requests.count > requests }
        try Self.writeRecord("install ok installed", "1.3.0-1", in: database)
        feed.holds = false
        try await until("Check Now to find 1.3.0 installed, with the focus on its row", seconds: 5) {
            self.subtitle(group.versionRow) == installed && gtk_root_get_focus(root) == group.versionRow
        }
        try require(!isVisible(group.checkNow), "with 1.3.0 installed, Check Now still shows")
        try Self.writeRecord("deinstall ok config-files", "1.3.0-1", in: database)
        await model.updates.refresh()
        try require(isVisible(group.checkNow), "with 1.3.0 removed again, there's no Check Now")
        note(
            "as Settings opened: “\(installed)”, then, removed, “Reqly 1.3.0 is available.” again; installed "
                + "again during Check Now's check, which found it and gave the focus to its row")
    }

    /// The three states of apt's source, as Settings › General shows each with the version found:
    /// on, with the commands and Copy; off or missing, with the download and the install page,
    /// which a test run notes rather than opens. Each says in a toast when it couldn't open, as a
    /// test run has it for the links it's told fail.
    private func checkSources(_ updates: UpdatesModel, sources: URL) async throws {
        let settings = UpdatesStandInSettings()
        let toasts = UpdatesToasts()
        let group = UpdatesGroup(updates: updates, store: settings) { toasts.words.append($0) }
        g_object_ref_sink(raw(group.group))
        defer {
            g_object_unref(raw(group.group))
            withExtendedLifetime(settings) {}
        }
        try writeSource(.on, in: sources)
        await updates.refresh()
        group.show()
        try require(updates.source == .on, "with Reqly's source, apt's sources read \(updates.source)")
        try require(isVisible(group.systemRow) && !isVisible(group.offRow), "with the source on, the rows are wrong")
        try require(
            title(group.systemRow) == UpdateWords.systemInstalls && subtitle(group.systemRow) == UpdateWords.orRun,
            "with the source on, it says “\(title(group.systemRow)) \(subtitle(group.systemRow))”")
        emit("clicked", group.copyButton)
        try require(clipboardText() == UpdateWords.command, "Copy copied “\(clipboardText() ?? "")”")
        try require(toasts.words == ["Copied"], "Copy said “\(toasts.words.joined(separator: " "))”")
        toasts.words = []
        let updater = updates.softwareUpdater
        try require(isVisible(group.updaterButton) == (updater != nil), "Open Software Updater shows wrongly")
        if let updater {
            let before = Links.opened.count
            emit("clicked", group.updaterButton)
            let opened = Array(Links.opened.dropFirst(before))
            try require(opened == [updater.joined(separator: " ")], "it opened \(opened)")
        }
        try require(isVisible(group.checkNow), "with a version found, there's no Check Now")
        // The system's updater, where one is installed: Ubuntu's Software Updater, or else GNOME
        // Software on its Updates page, which the button starts, and a test run only notes.
        let programs = try scratchFolder("updaters")
        var withUpdaters = updates.setup
        withUpdaters.path = programs.path
        for name in ["gnome-software", "update-manager"] {
            let file = programs.appending(path: name)
            try Data("#!/bin/sh\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            let found = UpdatesModel(setup: withUpdaters, store: settings)
            let command = name == "update-manager" ? [file.path] : [file.path, "--mode=updates"]
            try require(found.softwareUpdater == command, "with \(name), the updater is \(found.softwareUpdater ?? [])")
            let shown = UpdatesGroup(updates: found, store: settings) { toasts.words.append($0) }
            g_object_ref_sink(raw(shown.group))
            defer { g_object_unref(raw(shown.group)) }
            try require(isVisible(shown.updaterButton), "with \(name), there's no Open Software Updater")
            let before = Links.opened.count
            emit("clicked", shown.updaterButton)
            let opened = Array(Links.opened.dropFirst(before))
            try require(opened == [command.joined(separator: " ")], "the button opened \(opened)")
            try require(toasts.words.isEmpty, "with \(name), it said “\(toasts.words.joined(separator: " "))”")
            Links.failing = [command.joined(separator: " ")]
            defer { Links.failing = [] }
            emit("clicked", shown.updaterButton)
            try require(
                toasts.words == ["Reqly couldn't open the software updater."],
                "with \(name) not starting, it said “\(toasts.words.joined(separator: " "))”")
            toasts.words = []
        }
        note(
            "source on: “\(UpdateWords.systemInstalls) \(UpdateWords.orRun)”, Copy, and "
                + "\(updater?.first ?? "no updater"); Open Software Updater starts update-manager, or else "
                + "gnome-software --mode=updates")

        for state in [AptSource.off, .missing] {
            try writeSource(state, in: sources)
            await updates.refresh()
            group.show()
            try require(updates.source == state, "apt's sources read \(updates.source), not \(state)")
            try require(
                !isVisible(group.systemRow) && isVisible(group.offRow) && isVisible(group.linkRow),
                "with the source \(state), the rows are wrong")
            try require(title(group.offRow) == UpdateWords.sourceIsOff, "it says “\(title(group.offRow))”")
            let download = string(gtk_button_get_label(cast(group.downloadButton))) ?? ""
            try require(download == "Download Reqly 1.1.0", "the button says “\(download)”")
        }
        let before = Links.opened.count
        emit("clicked", group.downloadButton)
        emit("activated", group.linkRow)
        let opened = Array(Links.opened.dropFirst(before))
        try require(
            opened == ["https://github.com/parsamlm/reqly/releases/tag/linux-v1.1.0", UpdateWords.installPage],
            "the download and the install page opened \(opened)")
        try require(toasts.words.isEmpty, "the download and the install page said “\(toasts.words)”")
        Links.failing = Set(opened)
        defer { Links.failing = [] }
        emit("clicked", group.downloadButton)
        emit("activated", group.linkRow)
        let couldnt = opened.map { "Reqly couldn't open \($0)." }
        try require(toasts.words == couldnt, "with the pages not opening, it said “\(toasts.words)”")
        note(
            "source off and missing: “\(UpdateWords.sourceIsOff)”, Download Reqly 1.1.0 and "
                + "\(UpdateWords.howToTurnOn); where a page or the updater doesn't open, it says so in a toast")
        try writeSource(.on, in: sources)
        await updates.refresh()
    }

    /// The panel's menu's entry while a version is out, which opens Settings on General, then
    /// goes.
    private func checkTrayEntry(_ updates: UpdatesModel) async throws {
        let tray = try present(app.tray, "Reqly has no notification area icon")
        app.showUpdateInTray(updates.trayWords)
        defer { app.showUpdateInTray(nil) }
        let entry = try present(tray.update, "the panel's menu has no update entry")
        try require(entry.words == "Reqly 1.1.0 Is Available…", "the panel's entry says “\(entry.words)”")
        let settings = window.settings
        if let settings {
            adw_preferences_dialog_set_visible_page_name(cast(settings.dialog), "https")
        }
        entry.choose()
        try await until("the panel's entry to open Settings") { window.settings?.isShowing == true }
        let shown = try present(window.settings, "Settings didn't open")
        let page = string(adw_preferences_dialog_get_visible_page_name(cast(shown.dialog))) ?? ""
        try require(page == "general", "the panel's entry opened Settings on \(page)")
        adw_dialog_close(cast(shown.dialog))
        try await until("Settings to close") { !shown.isShowing }
        app.showUpdateInTray(nil)
        try require(tray.update == nil, "the update entry stayed")
        note("panel: “\(entry.words)”, which opened Settings on General")
    }

    /// The schedule, at times the part sets: 30 seconds after opening, then a day after the last
    /// check, an hour after one that failed; a notification once for each version; nothing with
    /// the switch off, until Check Now, or with --checks-for-updates no.
    private func checkSchedule(
        checker: () throws -> (UpdatesModel, UpdatesStandInSettings), feed: FeedStandIn
    ) async throws {
        let (updates, settings) = try checker()
        var setup = updates.setup
        setup.isTestRun = false
        let scheduled = UpdatesModel(setup: setup, store: settings)
        var clock = Date()
        scheduled.now = { clock }
        scheduled.onNewVersion = { [weak self] version, source in self?.app.sayUpdateIsOut(version, source: source) }
        let notified = app.notified.count
        scheduled.start(waits: false)
        try require(!(await scheduled.checkIfDue()), "it checked as it opened")
        clock += 31
        try require(await scheduled.checkIfDue(), "it didn't check 30 seconds after opening")
        try require(
            scheduled.fetches == 1 && scheduled.available?.appVersion == "1.1.0", "it found \(scheduled.status)")
        let out = Array(app.notified.dropFirst(notified))
        try require(
            out.map(\.title) == ["Reqly 1.1.0 is out"] && out.first?.body == UpdateWords.systemInstalls,
            "the notifications are \(out.map { "\($0.title). \($0.body)" })")
        clock += 3_600
        try require(!(await scheduled.checkIfDue()), "it checked again within the day")
        clock += 86_400
        try require(await scheduled.checkIfDue(), "it didn't check again a day later")
        try require(app.notified.count == notified + 1, "1.1.0 was said again: \(app.notified.map(\.title))")
        feed.answer = .answer(status: 200, body: Self.list(["1.1.0-1", "1.2.0-1"]))
        clock += 86_401
        try require(await scheduled.checkIfDue(), "it didn't check on the third day")
        try require(
            app.notified.dropFirst(notified).map(\.title) == ["Reqly 1.1.0 is out", "Reqly 1.2.0 is out"],
            "the notifications are \(app.notified.dropFirst(notified).map(\.title))")
        note("scheduled: at 31 s, not an hour later, then a day later; one notification for 1.1.0, one for 1.2.0")

        // The switch off: nothing by itself, but Check Now.
        try settings.changeSettings { $0.checksForUpdates = false }
        clock += 86_401
        let fetches = scheduled.fetches
        try require(!(await scheduled.checkIfDue()), "it checked with the switch off")
        try require(scheduled.fetches == fetches, "it fetched with the switch off")
        await scheduled.check()
        try require(scheduled.fetches == fetches + 1, "Check Now didn't check with the switch off")
        try settings.changeSettings { $0.checksForUpdates = true }
        clock += 86_401
        var noSetup = setup
        noSetup.option = false
        let refused = UpdatesModel(setup: noSetup, store: settings)
        refused.now = { clock }
        refused.start(waits: false)
        clock += 31
        try require(!(await refused.checkIfDue()) && refused.fetches == 0, "--checks-for-updates no checked")
        try require(app.notified.count == notified + 2, "the switch's checks sent notifications")
        note("switch off: nothing by itself, Check Now fetched; --checks-for-updates no: nothing")
        app.notified.removeAll { $0.id == "update" }
    }

    /// A newer version installed under this copy, as the system's dpkg-query says of a stand-in
    /// for dpkg's database, and the link that stands in for /proc/self/exe, once it ends in
    /// " (deleted)": it says so, without Check Now, and the panel's entry too, with no fetch and no
    /// notification. Then a newer one still that's being installed, in dpkg's journal alone, which
    /// stays while the next upgrade unpacks, as dpkg-query then says Reqly is half-installed.
    private func checkInstalled(
        checker: () throws -> (UpdatesModel, UpdatesStandInSettings), database: URL, link: URL, feed: FeedStandIn
    ) async throws {
        try Self.writeRecord("install ok installed", "1.1.0-1", in: database)
        let (kept, _) = try checker()
        await kept.check()
        try require(kept.installed == nil, "with the program still there, it found \(kept.words)")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: "/usr/lib/reqly/reqly (deleted)")
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr/lib/reqly/reqly")
            try? Self.writeRecord(nil, in: database)
        }
        let (installed, settings) = try checker()
        var said = 0
        installed.onNewVersion = { _, _ in said += 1 }
        await installed.refresh()
        try require(installed.installed?.appVersion == "1.1.0", "as Settings opened, it found \(installed.words)")
        let requests = feed.requests.count
        await installed.check()
        try require(feed.requests.count == requests && installed.fetches == 0, "with 1.1.0 installed, it fetched")
        let words = "Reqly 1.1.0 is installed. Quit Reqly and open it again to use it."
        try require(installed.words == words, "installed, it says “\(installed.words)”")
        try require(!installed.canCheck, "installed, Check Now shows")
        try require(installed.trayWords == "Reqly 1.1.0 Is Installed…", "the panel says “\(installed.trayWords ?? "")”")
        try require(said == 0 && settings.settings.notifiedUpdate == nil, "installed, it said a new version")
        let group = UpdatesGroup(updates: installed, store: settings) { _ in }
        g_object_ref_sink(raw(group.group))
        defer { g_object_unref(raw(group.group)) }
        try require(subtitle(group.versionRow) == words && !isVisible(group.checkNow), "Settings shows Check Now")
        try require(!isVisible(group.systemRow) && !isVisible(group.offRow), "Settings shows the version as out")
        note("installed: “\(words)”, “\(installed.trayWords ?? "")”, no Check Now, fetch or notification")

        // 1.2.0 half-configured, in the journal dpkg writes as it installs, before it folds that
        // into its status file, which still says 1.1.0.
        try Self.writeJournal("install ok half-configured", "1.2.0-1", in: database)
        await installed.refresh()
        try require(
            installed.installed?.appVersion == "1.2.0", "with 1.2.0 in dpkg's journal, it found \(installed.words)")
        // 1.3.0 being unpacked over it: dpkg-query says 1.2.0 is half-installed, which says
        // nothing settled, so 1.2.0 stays.
        try Self.writeJournal("install reinstreq half-installed", "1.2.0-1", in: database)
        await installed.refresh()
        try require(
            installed.installed?.appVersion == "1.2.0", "with 1.3.0 being unpacked, it found \(installed.words)")
        note("being installed, in dpkg's journal alone: “\(installed.words)”, which stays as the next one unpacks")
    }

    /// dpkg's own database, with no stand-in, while Reqly's environment has `DPKG_ADMINDIR` and
    /// `DPKG_ROOT`, which self-check.sh points at new folders, where this puts databases with Reqly
    /// 9.9.9: dpkg-query reads each when its variable alone is in the environment it runs with,
    /// but Reqly runs it with an environment of its own, so it never reads them, and a copy of
    /// 1.0.0 whose program was replaced never finds 9.9.9 installed, only the Reqly dpkg's own has,
    /// when that's newer than 1.0.0. dpkg's own may have a Reqly, as where the package is installed
    /// for the self-check, older than 1.0.0 or newer, as CI's package is once Reqly's version is
    /// past 1.0.0, or none.
    private func checkDpkgsOwnDatabase(
        checker: () throws -> (UpdatesModel, UpdatesStandInSettings), link: URL
    ) async throws {
        for variable in try Self.dpkgVariables(in: ProcessInfo.processInfo.environment) {
            try FileManager.default.createDirectory(at: variable.database, withIntermediateDirectories: true)
            try Self.writeRecord("install ok installed", "9.9.9-1", in: variable.database)
            // As a program that passes its environment on would run it.
            let environment = DpkgQuery().environment.merging([variable.name: variable.path]) { $1 }
            let answer = await onOwnThread { () -> String? in
                guard let program = ToolRun.find("dpkg-query", in: environment) else { return nil }
                let ended = try? ToolRun(
                    path: program, arguments: InstalledVersion.query(), environment: environment, timeLimit: 5
                ).run()
                return ended.map { String(decoding: $0.output, as: UTF8.self) }
            }
            try require(
                answer.map { InstalledVersion.Answer($0) } == .settled(DebianVersion("9.9.9-1")),
                "with \(variable.name) alone, dpkg-query reads \(variable.database.path) as “\(answer ?? "nothing")”")
        }
        let own = await onOwnThread { DpkgQuery().run() }
        guard case .success(.settled(let version)) = own else {
            throw Failure("dpkg-query couldn't read dpkg's own database: \(own)")
        }
        try require(version?.appVersion != "9.9.9", "dpkg-query read DPKG_ADMINDIR's or DPKG_ROOT's database")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: "/usr/lib/reqly/reqly (deleted)")
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr/lib/reqly/reqly")
        }
        let (updates, _) = try checker()
        try require(updates.setup.dpkgQuery == DpkgQuery(), "with no stand-in, it asks \(updates.setup.dpkgQuery)")
        await updates.refresh()
        try require(updates.queryFailures.isEmpty, "dpkg-query failed: \(updates.queryFailures)")
        try require(updates.installed?.appVersion != "9.9.9", "it found 9.9.9 installed, as DPKG_ADMINDIR says")
        // What dpkg's own has counts when it's newer than 1.0.0, as CI's package is once Reqly's
        // version is past 1.0.0.
        let newer = version.flatMap { updates.setup.running < $0 ? $0 : nil }
        let found = updates.installed?.description ?? "none"
        let has = version?.description ?? "none"
        try require(updates.installed == newer, "it found \(found) installed, where dpkg's own has \(has)")
        let counts = newer == nil ? "and no newer version for 1.0.0" : "which counts as newer than 1.0.0"
        note(
            "dpkg's own database, with DPKG_ADMINDIR and DPKG_ROOT naming others with 9.9.9: "
                + "\(version.map { "reqly \($0)" } ?? "no reqly"), \(counts)")
    }

    /// The databases `DPKG_ADMINDIR` and `DPKG_ROOT`, in `environment`, point dpkg-query at, each
    /// with its variable and the path it names, where the updates part puts databases of its own.
    /// Each must be a full path that isn't there yet, as self-check.sh names in its new scratch
    /// folder, so the part writes over no database: never dpkg's own, which is always there, nor
    /// the one an empty `DPKG_ROOT`, as dpkg gives its maintainer scripts, puts in the current
    /// folder.
    nonisolated static func dpkgVariables(
        in environment: [String: String]
    ) throws -> [(name: String, path: String, database: URL)] {
        try ["DPKG_ADMINDIR", "DPKG_ROOT"].map { name in
            guard let path = environment[name] else { throw Failure("self-check.sh didn't set \(name)") }
            guard path.hasPrefix("/"), !FileManager.default.fileExists(atPath: path) else {
                throw Failure(
                    "\(name) is “\(path)”, not a new folder, so the part would write over what's there: run it "
                        + "with self-check.sh, which names new folders in its scratch folder")
            }
            let folder = URL(filePath: path)
            let database = name == "DPKG_ROOT" ? folder.appending(path: "var/lib/dpkg") : folder
            return (name: name, path: path, database: database)
        }
    }

    /// A stand-in for dpkg's database, `database`, whose status file has reqly's paragraph in
    /// `state`, such as `install ok installed`, as dpkg writes it, or no paragraph, and no journal.
    nonisolated static func writeRecord(_ state: String?, _ version: String = "", in database: URL) throws {
        try? FileManager.default.removeItem(at: database.appending(path: "updates"))
        try Data((state.map { dpkgParagraph($0, version) } ?? "").utf8).write(to: database.appending(path: "status"))
    }

    /// dpkg's journal in a stand-in for its database, `updates/`, with reqly's paragraph in
    /// `state`, as an install still under way writes it.
    nonisolated static func writeJournal(_ state: String, _ version: String, in database: URL) throws {
        let journal = database.appending(path: "updates")
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        try Data(dpkgParagraph(state, version).utf8).write(to: journal.appending(path: "0000"))
    }

    /// reqly's paragraph as dpkg keeps it, with the fields dpkg-query looks for.
    nonisolated private static func dpkgParagraph(_ state: String, _ version: String) -> String {
        """
        Package: reqly
        Status: \(state)
        Architecture: \(UpdatesSetup.arch)
        Maintainer: Reqly <hello@reqly.net>
        Version: \(version)
        Description: see what your apps send and receive

        """
    }

    /// A status other than 200, nothing listening, and a server whose certificate the system's
    /// roots don't trust, without --updates-trust: each said, with no version found.
    private func checkFailures(
        checker: (String, [String]) throws -> (UpdatesModel, UpdatesStandInSettings), given: [String],
        feed: FeedStandIn
    ) async throws {
        feed.answer = .answer(status: 503, body: "Service Unavailable")
        let (answered, settings) = try checker("1.0.0", given)
        await answered.check()
        try require(answered.status == .answered(503), "a 503 is \(answered.status)")
        try require(
            answered.words == "apt.reqly.net answered with 503. Try again later.", "it says “\(answered.words)”")
        try require(settings.settings.lastCheckedForUpdates == nil, "a 503 counted as a check")
        feed.answer = .answer(status: 200, body: Self.list(["1.1.0-1"]))

        var untrusted = given
        untrusted.removeSubrange(2...3)
        let (strange, _) = try checker("1.0.0", untrusted)
        let requests = feed.requests.count
        await strange.check()
        try require(
            strange.status == .unreachable && strange.words == UpdateWords.unreachable, "it says \(strange.words)")
        try require(feed.requests.count == requests, "a server nothing trusts was sent the request")

        let nobody = try await FeedStandIn.start(answer: .nothing, folder: scratchFolder("updates"))
        await nobody.stop()
        var closed = given
        closed[1] = nobody.address().absoluteString
        let (unreachable, _) = try checker("1.0.0", closed)
        await unreachable.check()
        try require(
            unreachable.words == UpdateWords.unreachable, "with nothing listening, it says “\(unreachable.words)”")
        try require(unreachable.available == nil && unreachable.trayWords == nil, "unreachable, it found a version")
        note("503: “\(answered.words)”; no trust and nothing listening: “\(UpdateWords.unreachable)”")
    }

    /// A list of packages with these versions of reqly, as apt.reqly.net's.
    static func list(_ versions: [String]) -> String {
        versions.map { "Package: reqly\nVersion: \($0)\nArchitecture: \(UpdatesSetup.arch)\n" }.joined(separator: "\n")
    }

    /// Reqly's source in a stand-in for /etc/apt: as its package writes it, switched off, or none.
    private func writeSource(_ state: AptSource, in folder: URL) throws {
        let file = folder.appending(path: "sources.list.d/reqly.sources")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: file)
        guard state != .missing else { return }
        let source = """
            Types: deb
            URIs: https://apt.reqly.net
            Suites: stable
            Components: main
            Architectures: \(UpdatesSetup.arch)
            Signed-By: /usr/share/keyrings/reqly-archive-keyring.pgp

            """
        try Data((source + (state == .off ? "Enabled: no\n" : "")).utf8).write(to: file)
    }

    /// Sends `signal`, which takes nothing, as a click would, to a widget the part never shows, which
    /// gtk_widget_activate leaves alone.
    private func emit(_ signal: String, _ widget: Widget) {
        let type = g_type_from_name(typeName(raw(widget)))
        var instance = GValue()
        g_value_init(&instance, type)
        defer { g_value_unset(&instance) }
        g_value_set_object(&instance, raw(widget))
        g_signal_emitv(&instance, g_signal_lookup(signal, type), 0, nil)
    }

    /// The text on the clipboard.
    private func clipboardText() -> String? {
        guard let display = gdk_display_get_default(),
            let content = gdk_clipboard_get_content(gdk_display_get_clipboard(display))
        else { return nil }
        var value = GValue()
        g_value_init(&value, g_type_from_name("gchararray"))
        defer { g_value_unset(&value) }
        guard gdk_content_provider_get_value(content, &value, nil) != 0 else { return nil }
        return string(g_value_get_string(&value))
    }

    private func title(_ row: Widget) -> String { string(adw_preferences_row_get_title(cast(row))) ?? "" }
    private func subtitle(_ row: Widget) -> String { string(adw_action_row_get_subtitle(cast(row))) ?? "" }
    private func isVisible(_ widget: Widget) -> Bool { gtk_widget_get_visible(widget) != 0 }
}

/// The toasts the part's own Updates groups would show, in order.
@MainActor
private final class UpdatesToasts {
    var words: [String] = []
}

/// Settings of the part's own checks, never saved.
@MainActor
final class UpdatesStandInSettings: UpdateSettings {
    private(set) var settings = AppSettings()

    func changeSettings(_ change: (inout AppSettings) -> Void) throws {
        change(&settings)
    }
}
