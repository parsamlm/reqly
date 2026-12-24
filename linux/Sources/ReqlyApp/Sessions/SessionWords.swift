import Foundation

/// What Open…, Save Session… and Export as HAR… say and suggest, as the Mac's do, with GNOME's
/// header capitals for the switches: the file dialogs' filters, the names they start from, the
/// export's choices, its warning and its progress, and why a save failed.
enum SessionWords {
    /// Open…'s filters: both kinds first, then each.
    static let openFilters = [
        FileDialogs.Filter(name: "Sessions and HAR Files", suffixes: ["reqly", "har"]),
        FileDialogs.Filter(name: "Reqly Sessions", suffixes: ["reqly"]),
        FileDialogs.Filter(name: "HAR Files", suffixes: ["har"]),
    ]
    static let sessionFilters = [FileDialogs.Filter(name: "Reqly Sessions", suffixes: ["reqly"])]
    static let harFilters = [FileDialogs.Filter(name: "HAR Files", suffixes: ["har"])]

    /// The date and time for a file's name, as the Mac's screenshots and sessions name theirs:
    /// `2026-11-14 at 09.41`.
    static func fileStamp(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%04d-%02d-%02d at %02d.%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
            parts.minute ?? 0)
    }

    /// Save Session…'s name: "Reqly Session 2026-11-14 at 09.41.reqly".
    static func sessionName(at date: Date, calendar: Calendar = .current) -> String {
        "Reqly Session \(fileStamp(date, calendar: calendar)).reqly"
    }

    /// Export as HAR…'s name: the request's host for one request, as "api.weatherly.dev 2026-11-14
    /// at 09.41.har", or else "Reqly 2026-11-14 at 09.41.har".
    static func harName(host: String?, at date: Date, calendar: Calendar = .current) -> String {
        let start = host.flatMap { $0.isEmpty ? nil : $0 } ?? "Reqly"
        return "\(start) \(fileStamp(date, calendar: calendar)).har"
    }

    /// `file`, with `suffix` added when its name doesn't end in it, such as `.reqly`, as the Mac's
    /// save panel adds it; and whether that adds the name of a file that's there already, which
    /// GTK's dialog didn't ask about, as it asked about the name you typed: Reqly asks then, as the
    /// Mac's panel does. A name's own dots, such as the stamp's "09.41", aren't a suffix.
    static func named(_ file: URL, endingIn suffix: String, exists: (URL) -> Bool) -> (file: URL, isTaken: Bool) {
        guard !file.lastPathComponent.lowercased().hasSuffix(suffix.lowercased()) else { return (file, false) }
        let suffixed = file.deletingLastPathComponent().appending(path: file.lastPathComponent + suffix)
        return (suffixed, exists(suffixed))
    }

    /// Reqly's question before it saves over a file GTK's dialog didn't ask about: "Replace
    /// “Weatherly.reqly”?", and, in GTK's own question's words, where it is.
    static func replaceHeading(_ file: URL) -> String {
        "Replace “\(file.lastPathComponent)”?"
    }

    static func replaceBody(_ file: URL) -> String {
        let folder = file.deletingLastPathComponent().lastPathComponent
        return "The file already exists in “\(folder)”. Replacing it will overwrite its contents."
    }

    /// Copy Response Body's words for a body that's neither text nor a picture GTK can read: its
    /// first megabyte in hex, such as "89 50 4E 47", as the core and the Mac write it.
    static func hex(_ data: Data) -> String {
        data.prefix(1 << 20).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    // MARK: - Save Session

    static let saveTitle = "Save Session"
    static let saveBody = "Secrets stay in the file unless you hide them."
    static let hideSecrets = "Hide Authorization Headers and Cookies"
    static let saveFailed = "Couldn't Save the Session"
    static let saved = "Session saved"

    /// Why a save failed, for the alert under "Couldn't Save the Session": the reason the core
    /// gives, without its opening words, which the heading says already.
    static func saveProblem(_ message: String) -> String {
        let opening = "Reqly couldn't save the session."
        guard message.hasPrefix(opening) else { return message }
        let reason = message.dropFirst(opening.count).trimmingCharacters(in: .whitespaces)
        return reason.isEmpty ? message : reason
    }

    // MARK: - Export as HAR

    static let exportTitle = "Export as HAR"
    static let exportIntro = "Save requests as a HAR file that you can open in browsers and other tools."
    static let selectedRequest = "Selected request"
    static let encryptedNote = "Encrypted connections are left out, since their requests can't be read."
    static let includeBodies = "Include Response Bodies"
    static let exported = "HAR file saved"

    /// The list's choice, with how many of its requests a HAR file can hold.
    static func allRequests(_ count: Int, locale: Locale = .current) -> String {
        "All requests in this list (\(count.formatted(.number.locale(locale))))"
    }

    /// The note under the switches, which follows the hide switch, as the Mac's does.
    static func warning(hidesSecrets: Bool) -> String {
        hidesSecrets
            ? "Authorization headers and cookies are hidden. Bodies can still hold personal data, so share HAR "
                + "files with care."
            : "HAR files contain everything in the requests, including cookies and tokens. Share them with care."
    }

    /// The export's progress: "120 of 400 requests", as the Mac's sheet says it.
    static func progress(done: Int, total: Int, locale: Locale = .current) -> String {
        "\(done.formatted(.number.locale(locale))) of \(ListTitle.requests(total, locale: locale))"
    }

    /// How far the bar goes, from 0 to 1.
    static func fraction(done: Int, total: Int) -> Double {
        total > 0 ? min(1, max(0, Double(done) / Double(total))) : 0
    }
}

/// A file written beside the one it replaces, then renamed over it, so the old file stays whole
/// until the new one is: HARWriter empties its file first, and a failed or cancelled export
/// deletes it. The copy has a short name of its own, whatever the target's, so a long name still
/// fits the folder's limit: hidden, and saying it's Reqly's, as the core's copy is named when a
/// session is saved over a file.
enum BesideTheFile {
    /// Where the new file is written, beside `target`.
    static func copy(for target: URL) -> URL {
        target.deletingLastPathComponent().appending(path: ".reqly-save-\(UUID().uuidString)")
    }

    /// Makes `copy`, empty, for the export to write into, as the core makes its copy when a
    /// session is saved over a file: with the old file's permissions from the start, so a private
    /// file stays private while it's written, rather than readable by others with the umask's, as
    /// HARWriter would make a file of its own. You can always read and write it. It takes the old
    /// file's group too, rather than yours, when it's one you're in, the only ones Linux lets you
    /// give. A new file gets the umask's, as before. Throws with the system's words.
    static func make(_ copy: URL, for target: URL) throws {
        var old = stat()
        let exists = stat(target.path, &old) == 0
        let mode = exists ? (old.st_mode & 0o777) | 0o600 : 0o666
        let made = open(copy.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard made >= 0 else {
            throw failure("couldn't export")
        }
        if exists {
            // -1 leaves the owner as it is.
            _ = fchown(made, uid_t(bitPattern: -1), old.st_gid)
        }
        close(made)
    }

    /// Puts `copy` in `target`'s place, with the old file's mode when there was one, in one
    /// rename, so `target` is the old file or the new one, never half of either. Throws with the
    /// system's words.
    static func replace(_ target: URL, with copy: URL) throws {
        var old = stat()
        if stat(target.path, &old) == 0, chmod(copy.path, old.st_mode & 0o7777) != 0 {
            throw failure("couldn't give the new file the old one's permissions")
        }
        guard rename(copy.path, target.path) == 0 else {
            throw failure("couldn't put the new file in the old one's place")
        }
    }

    /// The system's error, as words.
    private static func failure(_ what: String) -> NSError {
        let reason = String(cString: strerror(errno))
        return NSError(
            domain: "Reqly", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Reqly \(what): \(reason)."])
    }
}

/// Line ends in a body you edit: GTK's text buffer keeps a body's `\r\n` as it came, but Enter
/// types `\n`. An edited body takes the original's line ends throughout, as Windows' composer
/// does, so it doesn't go out with both.
enum LineEnds {
    /// `text` with each line ended as `original`'s are: `\r\n` when the original has one, `\n`
    /// otherwise. A lone `\r` counts as a line's end too.
    static func asIn(_ text: String, original: String) -> String {
        let bytes = Array(text.utf8)
        var lines: [UInt8] = []
        lines.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == 13 {
                lines.append(10)
                if index + 1 < bytes.count, bytes[index + 1] == 10 {
                    index += 1
                }
            } else {
                lines.append(bytes[index])
            }
            index += 1
        }
        let original = Array(original.utf8)
        let usesCRLF = zip(original, original.dropFirst()).contains { $0 == 13 && $1 == 10 }
        guard usesCRLF else { return String(decoding: lines, as: UTF8.self) }
        var ended: [UInt8] = []
        ended.reserveCapacity(lines.count + lines.count / 16)
        for byte in lines {
            if byte == 10 {
                ended.append(13)
            }
            ended.append(byte)
        }
        return String(decoding: ended, as: UTF8.self)
    }
}

/// What the composer says, as the Mac's does.
enum ComposerWords {
    /// The methods the composer offers: the common ones, and the draft's own first when it's
    /// another.
    static let commonMethods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

    static func methods(including method: String) -> [String] {
        commonMethods.contains(method) ? commonMethods : [method] + commonMethods
    }

    /// The window's title: "New Request", or the method and path once the URL has a path, such as
    /// "GET /v2/forecast".
    static func title(method: String, url: String) -> String {
        let path = URL(string: url)?.path() ?? ""
        return path.isEmpty ? "New Request" : "\(method) \(path)"
    }

    /// A draft's body as text to edit, or `nil` for one the composer keeps as it came, to send as
    /// it was: bytes that aren't UTF-8, or text with a NUL character in it, which a GTK text
    /// buffer can't hold, as it ends the text there. A gRPC body starts with one, so it would show
    /// empty, and go empty.
    static func editableText(_ body: Data) -> String? {
        guard !body.contains(0) else { return nil }
        return String(data: body, encoding: .utf8)
    }

    /// A body that isn't text: "This body isn't text: 4 bytes. It's sent as it was."
    static func binaryBody(_ count: Int, locale: Locale = .current) -> String {
        "This body isn't text: \(BodyWords.bytes(count, locale: locale)). It's sent as it was."
    }

    /// Whether a body's text is more than the composer's editor holds without keeping the window
    /// waiting, as JSON sent on one line often is: a text view lays out every line it holds, and
    /// the speed part found more than ``CodeText/lineLimit`` lines, or a line longer than
    /// ``CodeText/byteLimit``, keeps the window waiting past the Mac's 70 ms. The composer keeps
    /// such a body as it came, to send as it was.
    static func isTooBigToEdit(_ body: Data) -> Bool {
        body.count > CodeText.byteLimit || body.lazy.filter { $0 == 0x0A }.count >= CodeText.lineLimit
    }

    /// A body too big to edit: "This body is too big to edit here: 1.2 MB. It's sent as it was."
    static func bigBody(_ count: Int) -> String {
        "This body is too big to edit here: \(Format.size(Int64(count))). It's sent as it was."
    }

    static let headersNote = "Reqly sets Host and Content-Length from the URL and the body."
    static let nothingSent = "Nothing Sent Yet"
    static let nothingSentBody = "Send the request to see its response here. Reqly records it in the list too."
    static let urlPlaceholder = "https://api.example.com/path"
}

/// The composer's two titles: the header bar's, which follows the request at once, and the
/// window's own, which the desktop's window switcher lists and Orca says each time it changes
/// while the window is active. While you type in the URL, the window's waits, so Orca doesn't say
/// it at every key, and follows once you stop: as the focus leaves the URL, the window stops being
/// active, or you send. Each changes only when its words do, as Orca says the same title again.
struct ComposerTitles: Equatable {
    private(set) var header = ""
    private(set) var window = ""

    /// The request is now titled `title`: the header bar's title follows, and the window's too
    /// unless you're `typing` in the URL. Which of them changed.
    mutating func show(_ title: String, typing: Bool) -> (header: Bool, window: Bool) {
        let headerChanged = header != title
        header = title
        let windowChanged = typing ? false : settle()
        return (headerChanged, windowChanged)
    }

    /// You've stopped typing: the window's title follows the header bar's. Whether it changed.
    mutating func settle() -> Bool {
        guard window != header else { return false }
        window = header
        return true
    }
}
