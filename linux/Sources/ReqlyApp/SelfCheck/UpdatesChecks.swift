import AppSetup
import CGtk
import Foundation
import GtkBinding
import LinuxUpdates

extension SelfCheck {
    /// Updates: the update check, against a stand-in for apt.reqly.net.
    static let updatesParts: [Part] = [
        Part(name: "updates", seconds: 60) { try await $0.checkUpdates() }
    ]

    /// The update check, against a stand-in for apt.reqly.net over HTTPS on 127.0.0.1, whose
    /// throwaway authority only these checks trust, as `--updates-trust` names it, with stand-ins
    /// for apt's sources and dpkg's record. This run's own check never checks, as a test run's:
    /// its Settings › General says so, for the build this is, and Check for Updates… fetches
    /// nothing. Then checks of the part's own, each from a command line, as a package's build's,
    /// whatever this build is: up to date; a newer version, with its words, the panel's entry and
    /// the notification, once; a beta that sees betas and a release that ignores them; the three
    /// states of apt's source, and what Settings shows for each; a newer version installed under
    /// this copy; the schedule, and nothing fetched with the switch off or `--checks-for-updates
    /// no`; a status other than 200, a feed nobody answers at, and a certificate nothing but the
    /// throwaway authority trusts. Never apt.reqly.net itself.
    func checkUpdates() async throws {
        try await checkOwnUpdates()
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
        try require(model.updates.fetches == 0, "this run's own check fetched \(model.updates.fetches) times")
        note("this run's own check fetched nothing, and the stand-in heard \(feed.requests.count) requests")
    }

    /// This run's own: a test run with no feed, which never checks, nor shows Check Now, with the
    /// words of a development build, or a test run's, for the package's build. Check for
    /// Updates… opens Settings on General, and checks nothing.
    private func checkOwnUpdates() async throws {
        let own = model.updates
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
        await settle()
        try require(own.fetches == 0 && !own.isChecking, "Check for Updates… checked in a test run")
        adw_dialog_close(cast(settings.dialog))
        try await until("Settings to close") { !settings.isShowing }
        note(
            "this run: “\(words)”, with no Check Now; Check for Updates… opened Settings on General and fetched nothing"
        )
    }

    private func checkUpdates(feed: FeedStandIn, folder: URL) async throws {
        let sources = folder.appending(path: "apt")
        let record = folder.appending(path: "status")
        let link = folder.appending(path: "exe")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr/lib/reqly/reqly")
        let given = [
            "--updates-feed", feed.address().absoluteString, "--updates-trust", feed.authorityFile,
            "--apt-sources-stand-in", sources.path, "--dpkg-status-stand-in", record.path,
        ]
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
        try await checkInstalled(checker: { try checker("1.0.0", given) }, record: record, link: link, feed: feed)
        try await checkFailures(checker: checker, given: given, feed: feed)
    }

    /// The three states of apt's source, as Settings › General shows each with the version found:
    /// on, with the commands and Copy; off or missing, with the download and the install page,
    /// which a test run notes rather than opens.
    private func checkSources(_ updates: UpdatesModel, sources: URL) async throws {
        let settings = UpdatesStandInSettings()
        let group = UpdatesGroup(updates: updates, store: settings, opensLinks: false) { _ in }
        g_object_ref_sink(raw(group.group))
        defer {
            g_object_unref(raw(group.group))
            withExtendedLifetime(settings) {}
        }
        try writeSource(.on, in: sources)
        updates.refresh()
        group.show()
        try require(updates.source == .on, "with Reqly's source, apt's sources read \(updates.source)")
        try require(isVisible(group.systemRow) && !isVisible(group.offRow), "with the source on, the rows are wrong")
        try require(
            title(group.systemRow) == UpdateWords.systemInstalls && subtitle(group.systemRow) == UpdateWords.orRun,
            "with the source on, it says “\(title(group.systemRow)) \(subtitle(group.systemRow))”")
        emit("clicked", group.copyButton)
        try require(clipboardText() == UpdateWords.command, "Copy copied “\(clipboardText() ?? "")”")
        let updater = updates.softwareUpdater
        try require(isVisible(group.updaterButton) == (updater != nil), "Open Software Updater shows wrongly")
        if let updater {
            emit("clicked", group.updaterButton)
            try require(group.opened.last == updater.joined(separator: " "), "it opened \(group.opened)")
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
            let shown = UpdatesGroup(updates: found, store: settings, opensLinks: false) { _ in }
            g_object_ref_sink(raw(shown.group))
            defer { g_object_unref(raw(shown.group)) }
            try require(isVisible(shown.updaterButton), "with \(name), there's no Open Software Updater")
            emit("clicked", shown.updaterButton)
            try require(shown.opened == [command.joined(separator: " ")], "the button opened \(shown.opened)")
        }
        note(
            "source on: “\(UpdateWords.systemInstalls) \(UpdateWords.orRun)”, Copy, and "
                + "\(updater?.first ?? "no updater"); Open Software Updater starts update-manager, or else "
                + "gnome-software --mode=updates")

        for state in [AptSource.off, .missing] {
            try writeSource(state, in: sources)
            updates.refresh()
            group.show()
            try require(updates.source == state, "apt's sources read \(updates.source), not \(state)")
            try require(
                !isVisible(group.systemRow) && isVisible(group.offRow) && isVisible(group.linkRow),
                "with the source \(state), the rows are wrong")
            try require(title(group.offRow) == UpdateWords.sourceIsOff, "it says “\(title(group.offRow))”")
            let download = string(gtk_button_get_label(cast(group.downloadButton))) ?? ""
            try require(download == "Download Reqly 1.1.0", "the button says “\(download)”")
        }
        let before = group.opened.count
        emit("clicked", group.downloadButton)
        emit("activated", group.linkRow)
        let opened = Array(group.opened.dropFirst(before))
        try require(
            opened == ["https://github.com/parsamlm/reqly/releases/tag/linux-v1.1.0", UpdateWords.installPage],
            "the download and the install page opened \(opened)")
        note(
            "source off and missing: “\(UpdateWords.sourceIsOff)”, Download Reqly 1.1.0 and \(UpdateWords.howToTurnOn)")
        try writeSource(.on, in: sources)
        updates.refresh()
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

    /// A newer version installed under this copy, as a stand-in for dpkg's record says, and the
    /// link that stands in for /proc/self/exe, once it ends in " (deleted)": it says so, without
    /// Check Now, and the panel's entry too, with no fetch and no notification.
    private func checkInstalled(
        checker: () throws -> (UpdatesModel, UpdatesStandInSettings), record: URL, link: URL, feed: FeedStandIn
    ) async throws {
        try Data("Package: reqly\nStatus: install ok installed\nVersion: 1.1.0-1\n".utf8).write(to: record)
        let (kept, _) = try checker()
        await kept.check()
        try require(kept.installed == nil, "with the program still there, it found \(kept.words)")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: "/usr/lib/reqly/reqly (deleted)")
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr/lib/reqly/reqly")
            try? FileManager.default.removeItem(at: record)
        }
        let (installed, settings) = try checker()
        var said = 0
        installed.onNewVersion = { _, _ in said += 1 }
        installed.refresh()
        try require(installed.installed?.appVersion == "1.1.0", "as Settings opened, it found \(installed.words)")
        let requests = feed.requests.count
        await installed.check()
        try require(feed.requests.count == requests && installed.fetches == 0, "with 1.1.0 installed, it fetched")
        let words = "Reqly 1.1.0 is installed. Quit Reqly and open it again to use it."
        try require(installed.words == words, "installed, it says “\(installed.words)”")
        try require(!installed.canCheck, "installed, Check Now shows")
        try require(installed.trayWords == "Reqly 1.1.0 Is Installed…", "the panel says “\(installed.trayWords ?? "")”")
        try require(said == 0 && settings.settings.notifiedUpdate == nil, "installed, it said a new version")
        let group = UpdatesGroup(updates: installed, store: settings, opensLinks: false) { _ in }
        g_object_ref_sink(raw(group.group))
        defer { g_object_unref(raw(group.group)) }
        try require(subtitle(group.versionRow) == words && !isVisible(group.checkNow), "Settings shows Check Now")
        try require(!isVisible(group.systemRow) && !isVisible(group.offRow), "Settings shows the version as out")
        note("installed: “\(words)”, “\(installed.trayWords ?? "")”, no Check Now, fetch or notification")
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

/// Settings of the part's own checks, never saved.
@MainActor
final class UpdatesStandInSettings: UpdateSettings {
    private(set) var settings = AppSettings()

    func changeSettings(_ change: (inout AppSettings) -> Void) throws {
        change(&settings)
    }
}
