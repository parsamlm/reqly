import AppSetup
import Foundation
import ReqlyModel
import Testing

@Suite struct AppSettingsTests {
    @Test func startsAsTheMacAndWindowsDo() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = AppSettings.load(from: folder.appending(path: "Settings.json"))
        #expect(settings == AppSettings())
        #expect(settings.proxyPort == 9090)
        #expect(!settings.startsCapturingOnLaunch)
        #expect(settings.decryptedHosts == DecryptedHosts())
    }

    @Test func readsTheWindowsAppsFile() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Settings.json")
        try Data(
            """
            {
              "proxyPort": 9191,
              "startsCapturingOnLaunch": true,
              "decryptedHosts": {
                "entries": [{"pattern": "api.example.com", "isOn": true}, {"pattern": "*.test", "isOn": false}],
                "includesEveryHost": false
              },
              "sidebarIsOpen": true,
              "showsNotificationIcon": false
            }
            """.utf8
        ).write(to: file)
        let settings = AppSettings.load(from: file)
        #expect(settings.proxyPort == 9191)
        #expect(settings.startsCapturingOnLaunch)
        #expect(settings.decryptedHosts.entries.map(\.pattern.rawValue) == ["api.example.com", "*.test"])
        #expect(settings.decryptedHosts.entries.map(\.isOn) == [true, false])
        #expect(!settings.showsNotificationIcon)
    }

    /// Each setting on its own: one that's missing or wrong keeps its first value, and the
    /// others still count.
    @Test func readsLeniently() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Settings.json")
        try Data(#"{"proxyPort": "9191", "startsCapturingOnLaunch": true, "decryptedHosts": 3}"#.utf8).write(to: file)
        var settings = AppSettings.load(from: file)
        #expect(settings.proxyPort == 9090)
        #expect(settings.startsCapturingOnLaunch)
        #expect(settings.decryptedHosts == DecryptedHosts())

        try Data(#"{"proxyPort": 0}"#.utf8).write(to: file)
        #expect(AppSettings.load(from: file).proxyPort == 9090)
        try Data("not JSON".utf8).write(to: file)
        settings = AppSettings.load(from: file)
        #expect(settings == AppSettings())
    }

    /// The sidebar's sections show at first, and each remembers being folded away by itself.
    @Test func remembersTheSidebarsSections() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Settings.json")
        let first = AppSettings()
        #expect(first.sidebarShowsApps && first.sidebarShowsDevices && first.sidebarShowsHosts)
        var settings = first
        settings.sidebarShowsHosts = false
        try settings.save(to: file)
        let saved = AppSettings.load(from: file)
        #expect(saved.sidebarShowsApps && saved.sidebarShowsDevices && !saved.sidebarShowsHosts)

        try Data(#"{"proxyPort": 9191, "sidebarShowsApps": false, "sidebarShowsDevices": "no"}"#.utf8).write(to: file)
        let read = AppSettings.load(from: file)
        #expect(read.proxyPort == 9191 && !read.sidebarShowsApps && read.sidebarShowsDevices && read.sidebarShowsHosts)
    }

    /// Saving and exporting, devices on the network, Welcome and the folded devices start as on
    /// Windows, are read with Windows' names, and keep their first values when they can't be read.
    @Test func remembersSavingDevicesAndWelcome() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Settings.json")
        let first = AppSettings()
        #expect(!first.hidesSecretsInSessions && first.hidesSecretsInHar && first.harIncludesResponseBodies)
        #expect(!first.allowsNetworkDevices && !first.hasSeenWelcome && first.sidebarFoldedDevices.isEmpty)

        try Data(
            """
            {"hidesSecretsInSessions": true, "hidesSecretsInHar": false, "harIncludesResponseBodies": false,
             "allowsNetworkDevices": true, "hasSeenWelcome": true,
             "sidebarFoldedDevices": ["device:a", "device:b", "device:a"]}
            """.utf8
        ).write(to: file)
        let read = AppSettings.load(from: file)
        #expect(read.hidesSecretsInSessions && !read.hidesSecretsInHar && !read.harIncludesResponseBodies)
        #expect(read.allowsNetworkDevices && read.hasSeenWelcome)
        #expect(read.sidebarFoldedDevices == ["device:a", "device:b"])

        try Data(#"{"hidesSecretsInHar": "no", "hasSeenWelcome": "yes", "sidebarFoldedDevices": "device:a"}"#.utf8)
            .write(to: file)
        #expect(AppSettings.load(from: file) == AppSettings())

        var settings = AppSettings()
        settings.hasSeenWelcome = true
        settings.sidebarFoldedDevices = ["device:Pixel"]
        try settings.save(to: file)
        #expect(AppSettings.load(from: file) == settings)
    }

    /// The notification area's icon shows at first, and Reqly hasn't yet said that it goes on in
    /// the panel, with Windows' names.
    @Test func remembersTheNotificationIcon() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Settings.json")
        let first = AppSettings()
        #expect(first.showsNotificationIcon && !first.hasSaidItGoesOn)

        try Data(#"{"showsNotificationIcon": false, "hasSaidItGoesOn": true}"#.utf8).write(to: file)
        let read = AppSettings.load(from: file)
        #expect(!read.showsNotificationIcon && read.hasSaidItGoesOn)

        try Data(#"{"showsNotificationIcon": "no", "hasSaidItGoesOn": 1, "proxyPort": 9191}"#.utf8).write(to: file)
        let lenient = AppSettings.load(from: file)
        #expect(lenient.showsNotificationIcon && !lenient.hasSaidItGoesOn && lenient.proxyPort == 9191)

        var settings = AppSettings()
        settings.showsNotificationIcon = false
        settings.hasSaidItGoesOn = true
        try settings.save(to: file)
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(saved.contains(#""showsNotificationIcon" : false"#) && saved.contains(#""hasSaidItGoesOn" : true"#))
        #expect(AppSettings.load(from: file) == settings)
    }

    /// The update check's switch is on at first, as on Windows and the Mac, and its last time is
    /// read as Windows writes it, with seven digits of a second's fraction or none, and written in
    /// ISO 8601 too, to the millisecond, as Settings writes every time.
    @Test func remembersTheUpdateCheck() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Settings.json")
        let first = AppSettings()
        #expect(first.checksForUpdates && first.lastCheckedForUpdates == nil && first.notifiedUpdate == nil)

        let asWindowsSaves =
            #"{"checksForUpdates": false, "lastCheckedForUpdates": "2026-10-16T09:41:00.1234567Z", "#
            + #""notifiedUpdate": "1.1.0"}"#
        try Data(asWindowsSaves.utf8).write(to: file)
        let read = AppSettings.load(from: file)
        #expect(!read.checksForUpdates && read.notifiedUpdate == "1.1.0")
        let windows = try #require(read.lastCheckedForUpdates)
        #expect(abs(windows.timeIntervalSince1970 - 1_792_143_660.1234567) < 0.001)
        try Data(#"{"lastCheckedForUpdates": "2026-10-16T11:41:00+02:00"}"#.utf8).write(to: file)
        #expect(AppSettings.load(from: file).lastCheckedForUpdates == Date(timeIntervalSince1970: 1_792_143_660))

        try Data(#"{"checksForUpdates": "no", "lastCheckedForUpdates": "yesterday", "notifiedUpdate": 1}"#.utf8)
            .write(to: file)
        #expect(AppSettings.load(from: file) == AppSettings())

        var settings = AppSettings()
        settings.checksForUpdates = false
        settings.lastCheckedForUpdates = Date(timeIntervalSince1970: 1_792_143_660)
        settings.notifiedUpdate = "1.1.0-beta.1"
        try settings.save(to: file)
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(saved.contains(#""lastCheckedForUpdates" : "2026-10-16T09:41:00.000Z""#))
        #expect(saved.contains(#""checksForUpdates" : false"#) && saved.contains(#""notifiedUpdate" : "1.1.0-beta.1""#))
        #expect(AppSettings.load(from: file) == settings)
    }

    /// When Reqly last looked for crash reports: an ISO 8601 time, as Windows keeps it, or the
    /// seconds JSONEncoder writes by itself.
    @Test func keepsWhenItLookedForCrashes() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Settings.json")
        #expect(AppSettings().crashReportsCheckedAt == nil)
        var settings = AppSettings()
        settings.crashReportsCheckedAt = Date(timeIntervalSince1970: 1_798_361_590.5)
        try settings.save(to: file)
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(saved.contains(#""crashReportsCheckedAt" : "2026-12-27T08:53:10.500Z""#))
        let read = AppSettings.load(from: file).crashReportsCheckedAt
        #expect(abs((read ?? .distantPast).timeIntervalSince(settings.crashReportsCheckedAt!)) < 0.001)

        try Data(#"{"crashReportsCheckedAt": "2026-12-27T08:53:10Z", "proxyPort": 9191}"#.utf8).write(to: file)
        #expect(AppSettings.load(from: file).crashReportsCheckedAt == Date(timeIntervalSince1970: 1_798_361_590))
        try Data(#"{"crashReportsCheckedAt": 820053190}"#.utf8).write(to: file)
        #expect(AppSettings.load(from: file).crashReportsCheckedAt == Date(timeIntervalSinceReferenceDate: 820_053_190))
        try Data(#"{"crashReportsCheckedAt": "yesterday", "proxyPort": 9191}"#.utf8).write(to: file)
        settings = AppSettings.load(from: file)
        #expect(settings.crashReportsCheckedAt == nil && settings.proxyPort == 9191)
    }

    @Test func savesAFileOnlyYouCanRead() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "reqly/Settings.json")
        var settings = AppSettings()
        settings.proxyPort = 9292
        settings.decryptedHosts.decrypt("api.example.com")
        try settings.save(to: file)
        #expect(AppSettings.load(from: file) == settings)
        #expect(try mode(of: file) == 0o600)
        #expect(try mode(of: file.deletingLastPathComponent()) == 0o700)

        // Saved again over the first, with nothing left beside it.
        settings.startsCapturingOnLaunch = true
        try settings.save(to: file)
        #expect(AppSettings.load(from: file) == settings)
        let left = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        #expect(left == ["Settings.json"])
    }
}

/// A file's or folder's permissions, such as 0o600.
func mode(of url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
}

/// A new empty folder for a test, which the test deletes.
func scratchFolder() throws -> URL {
    let folder = URL(filePath: NSTemporaryDirectory()).appending(path: "reqly-app-setup-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
