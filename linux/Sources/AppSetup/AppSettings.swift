import Foundation
import ReqlyModel

/// Your settings for Reqly, in `Settings.json`, with the Windows app's names
/// (windows/Reqly/Settings/AppSettings.cs). A file that's missing reads as the first settings, and
/// a setting that's missing or can't be read keeps its first value, as from another version or a
/// file edited by hand.
public struct AppSettings: Codable, Equatable, Sendable {
    /// The port Reqly listens on.
    public var proxyPort = 9090
    /// Whether capturing starts when Reqly opens. As on the Mac, it doesn't at first.
    public var startsCapturingOnLaunch = false
    /// The hosts to decrypt, each switched on or off.
    public var decryptedHosts = DecryptedHosts()
    /// Whether the sidebar's Apps, Devices and Hosts show their rows, or are folded away, with the
    /// Mac's names. They show at first.
    public var sidebarShowsApps = true
    public var sidebarShowsDevices = true
    public var sidebarShowsHosts = true
    /// Whether saved sessions leave out authorization headers and cookies. They keep them at first.
    public var hidesSecretsInSessions = false
    /// Whether HAR files leave out authorization headers and cookies, as they do at first, since
    /// they're often shared.
    public var hidesSecretsInHar = true
    /// Whether HAR files have the responses' bodies, as they do at first.
    public var harIncludesResponseBodies = true
    /// Whether phones and tablets on the network may connect, once you let each one in. They can't
    /// at first.
    public var allowsNetworkDevices = false
    /// Whether Welcome to Reqly has opened. It opens once, the first time Reqly does.
    public var hasSeenWelcome = false
    /// Whether Reqly puts its icon in your panel's notification area, where your desktop shows one,
    /// as it does at first, as on Windows and the Mac.
    public var showsNotificationIcon = true
    /// Whether Reqly has said, once, that it goes on in the panel as you close its window.
    public var hasSaidItGoesOn = false
    /// The devices folded away in the sidebar, by their rows' keys, each once. Linux's own: Windows
    /// keeps them only while it runs.
    public var sidebarFoldedDevices: [String] = []
    /// Whether Reqly asks apt.reqly.net for a newer version once a day, as it does at first, with
    /// Windows' name.
    public var checksForUpdates = true
    /// When Reqly last heard from apt.reqly.net, with Windows' name, written as Windows writes it,
    /// in ISO 8601. A check that couldn't reach it doesn't count.
    public var lastCheckedForUpdates: Date?
    /// The newest version Reqly has said is out, so it says so once for each, as a notification
    /// or in Settings. Linux's own.
    public var notifiedUpdate: String?
    /// When Reqly last looked for reports of its own crashes, so it offers each once: see
    /// ``CrashReports``. Kept as an ISO 8601 time, as Windows keeps it.
    public var crashReportsCheckedAt: Date?

    public init() {}

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let port = try? container.decodeIfPresent(Int.self, forKey: .proxyPort), (1...65535).contains(port) {
            proxyPort = port
        }
        if let starts = try? container.decodeIfPresent(Bool.self, forKey: .startsCapturingOnLaunch) {
            startsCapturingOnLaunch = starts
        }
        if let hosts = try? container.decodeIfPresent(DecryptedHosts.self, forKey: .decryptedHosts) {
            decryptedHosts = hosts
        }
        if let shows = try? container.decodeIfPresent(Bool.self, forKey: .sidebarShowsApps) {
            sidebarShowsApps = shows
        }
        if let shows = try? container.decodeIfPresent(Bool.self, forKey: .sidebarShowsDevices) {
            sidebarShowsDevices = shows
        }
        if let shows = try? container.decodeIfPresent(Bool.self, forKey: .sidebarShowsHosts) {
            sidebarShowsHosts = shows
        }
        let switches: [(CodingKeys, WritableKeyPath<AppSettings, Bool>)] = [
            (.hidesSecretsInSessions, \.hidesSecretsInSessions), (.hidesSecretsInHar, \.hidesSecretsInHar),
            (.harIncludesResponseBodies, \.harIncludesResponseBodies),
            (.allowsNetworkDevices, \.allowsNetworkDevices), (.hasSeenWelcome, \.hasSeenWelcome),
            (.showsNotificationIcon, \.showsNotificationIcon), (.hasSaidItGoesOn, \.hasSaidItGoesOn),
        ]
        for (key, setting) in switches {
            if let isOn = try? container.decodeIfPresent(Bool.self, forKey: key) {
                self[keyPath: setting] = isOn
            }
        }
        if let folded = try? container.decodeIfPresent([String].self, forKey: .sidebarFoldedDevices) {
            var seen: Set<String> = []
            sidebarFoldedDevices = folded.filter { seen.insert($0).inserted }
        }
        if let checks = try? container.decodeIfPresent(Bool.self, forKey: .checksForUpdates) {
            checksForUpdates = checks
        }
        if let text = try? container.decodeIfPresent(String.self, forKey: .lastCheckedForUpdates) {
            lastCheckedForUpdates = Self.date(text)
        }
        if let version = try? container.decodeIfPresent(String.self, forKey: .notifiedUpdate), !version.isEmpty {
            notifiedUpdate = version
        }
        if let text = try? container.decodeIfPresent(String.self, forKey: .crashReportsCheckedAt) {
            crashReportsCheckedAt = CrashReports.parseTime(text)
        } else if let seconds = try? container.decodeIfPresent(Double.self, forKey: .crashReportsCheckedAt) {
            // As JSONEncoder writes a date by itself.
            crashReportsCheckedAt = Date(timeIntervalSinceReferenceDate: seconds)
        }
    }

    /// A time in ISO 8601, as Windows writes one, with a fraction of a second or without, such as
    /// `2026-10-16T09:41:00.1234567Z` or `2026-10-16T11:41:00+02:00`.
    static func date(_ text: String) -> Date? {
        let whole = ISO8601DateFormatter()
        if let date = whole.date(from: text) {
            return date
        }
        // Foundation reads up to three digits of a second's fraction; Windows writes seven.
        let pattern = /^(.*T\d\d:\d\d:\d\d)(\.\d+)(.*)$/
        guard let match = text.wholeMatch(of: pattern) else { return nil }
        let fraction = Double("0" + match.output.2) ?? 0
        return whole.date(from: String(match.output.1 + match.output.3))?.addingTimeInterval(fraction)
    }

    /// The settings in `file`, or the first settings when there's none or it isn't JSON.
    public static func load(from file: URL) -> AppSettings {
        guard let data = try? Data(contentsOf: file) else { return AppSettings() }
        return (try? JSONDecoder().decode(AppSettings.self, from: data)) ?? AppSettings()
    }

    /// Saves the settings to `file`, which only you can read, in a new file that then takes the
    /// old one's place, so a crash never leaves half a file. Foundation's atomic write would make
    /// a file everyone can read.
    public func save(to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(CrashReports.isoTime))
        }
        let data = try encoder.encode(self)
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let draft = folder.appending(path: ".\(file.lastPathComponent).\(UUID().uuidString)")
        let fd = open(draft.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Self.failure() }
        var replaced = false
        defer {
            if !replaced { unlink(draft.path) }
        }
        let written = data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard written, fsync(fd) == 0 else {
            let failure = Self.failure()
            close(fd)
            throw failure
        }
        close(fd)
        guard rename(draft.path, file.path) == 0 else { throw Self.failure() }
        replaced = true
    }

    /// The error `errno` names.
    private static func failure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
