import CoreInterface
import Foundation
import ReqlyModel
import Testing

@testable import ReqlyApp

@Suite struct SessionWordsTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// 2026-11-14 at 09:41 UTC.
    private static let moment = Date(timeIntervalSince1970: 1_794_649_260)

    /// Files are named with the time as the Mac names them: "2026-11-14 at 09.41".
    @Test func stampsNamesAsTheMacDoes() {
        #expect(SessionWords.fileStamp(Self.moment, calendar: Self.utc) == "2026-11-14 at 09.41")
        #expect(
            SessionWords.sessionName(at: Self.moment, calendar: Self.utc) == "Reqly Session 2026-11-14 at 09.41.reqly")
        #expect(
            SessionWords.harName(host: "api.weatherly.dev", at: Self.moment, calendar: Self.utc)
                == "api.weatherly.dev 2026-11-14 at 09.41.har")
        #expect(SessionWords.harName(host: nil, at: Self.moment, calendar: Self.utc) == "Reqly 2026-11-14 at 09.41.har")
        #expect(SessionWords.harName(host: "", at: Self.moment, calendar: Self.utc) == "Reqly 2026-11-14 at 09.41.har")
    }

    /// A name typed without its suffix gets it, and says when a file has that name already, which
    /// GTK's dialog didn't ask about; the stamp's dots aren't a suffix.
    @Test func addsTheSuffixAsTheMacsPanelDoes() {
        let folder = URL(filePath: "/home/you/Documents")
        let none: (URL) -> Bool = { _ in false }
        let weatherly = SessionWords.named(folder.appending(path: "Weatherly"), endingIn: ".reqly", exists: none)
        #expect(weatherly.file.lastPathComponent == "Weatherly.reqly" && !weatherly.isTaken)
        let typed = SessionWords.named(folder.appending(path: "Weatherly.REQLY"), endingIn: ".reqly") { _ in true }
        #expect(typed.file.lastPathComponent == "Weatherly.REQLY" && !typed.isTaken)
        #expect(
            SessionWords.named(
                folder.appending(path: "Reqly Session 2026-11-14 at 09.41"), endingIn: ".reqly", exists: none
            ).file.lastPathComponent == "Reqly Session 2026-11-14 at 09.41.reqly")
        let taken = SessionWords.named(folder.appending(path: "Weatherly"), endingIn: ".har") {
            $0.lastPathComponent == "Weatherly.har"
        }
        #expect(taken.file.lastPathComponent == "Weatherly.har" && taken.isTaken)
        #expect(taken.file.deletingLastPathComponent().path == folder.path)
        #expect(SessionWords.replaceHeading(taken.file) == "Replace “Weatherly.har”?")
        #expect(
            SessionWords.replaceBody(taken.file)
                == "The file already exists in “Documents”. Replacing it will overwrite its contents.")
    }

    /// Copy Response Body's hex, for a picture GTK can't read: the first megabyte, as the core
    /// writes it for a body that's neither text nor a picture.
    @Test func copiesAnUnreadablePictureAsHex() {
        #expect(SessionWords.hex(Data([0x89, 0x50, 0x00, 0xFF])) == "89 50 00 FF")
        #expect(SessionWords.hex(Data()) == "")
        #expect(SessionWords.hex(Data(repeating: 0xAB, count: (1 << 20) + 3)).count == (1 << 20) * 3 - 1)
        let bytes = Data([0x00, 0x01, 0xFE, 0x7F])
        #expect(CopyableBody(bytes, headers: Headers()) == .hex(SessionWords.hex(bytes)))
    }

    /// A failed save says the core's reason under its heading, without the heading's words again.
    @Test func saysWhyASaveFailed() {
        #expect(
            SessionWords.saveProblem("Reqly couldn't save the session. You don't have permission.")
                == "You don't have permission.")
        #expect(SessionWords.saveProblem("The disk is full.") == "The disk is full.")
        #expect(SessionWords.saveProblem("Reqly couldn't save the session.") == "Reqly couldn't save the session.")
    }

    /// Export as HAR's choices, warning and progress, in the Mac's words.
    @Test func saysWhatAnExportDoes() {
        let english = Locale(identifier: "en_US")
        #expect(SessionWords.allRequests(1234, locale: english) == "All requests in this list (1,234)")
        #expect(SessionWords.allRequests(0, locale: english) == "All requests in this list (0)")
        #expect(SessionWords.warning(hidesSecrets: true).hasPrefix("Authorization headers and cookies are hidden."))
        #expect(
            SessionWords.warning(hidesSecrets: false)
                == "HAR files contain everything in the requests, including cookies and tokens. Share them with care.")
        #expect(SessionWords.progress(done: 120, total: 400, locale: english) == "120 of 400 requests")
        #expect(SessionWords.progress(done: 1200, total: 4000, locale: english) == "1,200 of 4,000 requests")
        #expect(SessionWords.progress(done: 0, total: 1, locale: english) == "0 of 1 request")
        #expect(SessionWords.fraction(done: 100, total: 400) == 0.25)
        #expect(SessionWords.fraction(done: 5, total: 0) == 0)
        #expect(SessionWords.fraction(done: 500, total: 400) == 1)
        #expect(SessionWords.openFilters.map(\.name) == ["Sessions and HAR Files", "Reqly Sessions", "HAR Files"])
        #expect(SessionWords.openFilters[0].suffixes == ["reqly", "har"])
    }

    /// An export goes to a hidden file with a short name beside its target, then takes the target's
    /// place with its mode, whatever the target's name; a new target gets the file as it is.
    @Test func replacesAFileWithOneWrittenBesideIt() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "reqly-beside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appending(path: String(repeating: "هوا", count: 39) + ".har")
        try Data("old".utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
        let copy = BesideTheFile.copy(for: target)
        #expect(copy.deletingLastPathComponent() == target.deletingLastPathComponent())
        #expect(copy.lastPathComponent.hasPrefix(".reqly-save-") && copy.lastPathComponent.utf8.count == 48)
        try BesideTheFile.make(copy, for: target)
        try Data("new".utf8).write(to: copy)
        try BesideTheFile.replace(target, with: copy)
        #expect(try Data(contentsOf: target) == Data("new".utf8))
        #expect((try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int) == 0o640)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [target.lastPathComponent])

        let fresh = folder.appending(path: "Fresh.har")
        let another = BesideTheFile.copy(for: fresh)
        try BesideTheFile.make(another, for: fresh)
        try Data("fresh".utf8).write(to: another)
        try BesideTheFile.replace(fresh, with: another)
        #expect(try Data(contentsOf: fresh) == Data("fresh".utf8))
        #expect(throws: (any Error).self) { try BesideTheFile.replace(fresh, with: another) }
    }

    /// The copy an export writes into starts empty, with the old file's mode, so it's never
    /// readable by more people than the old file while it's written, yet always yours to write,
    /// and with the old file's group when it's one you may give; a new file's copy gets the
    /// umask's, as HARWriter's own file did. A copy that's there already isn't made again. The
    /// umask may take more away, and other tests in this process change it for a moment as they
    /// run, so a mode is checked for what it mustn't have and what it must.
    @Test func makesTheCopyAsPrivateAsTheOldFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "reqly-beside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // No more than `most`, and yours to read and write.
        func hasAtMost(_ most: mode_t, _ file: URL) -> Bool {
            let mode = status(of: file).st_mode & 0o777
            return mode & ~most == 0 && mode & 0o600 == 0o600
        }
        func status(of file: URL) -> stat {
            var info = stat()
            #expect(stat(file.path, &info) == 0)
            return info
        }
        for (old, made) in [(0o640, 0o640), (0o600, 0o600), (0o444, 0o644), (0o604, 0o604)] as [(mode_t, mode_t)] {
            let target = folder.appending(path: "Old \(String(old, radix: 8)).har")
            try Data("an older HAR file".utf8).write(to: target)
            #expect(chmod(target.path, old) == 0)
            let copy = BesideTheFile.copy(for: target)
            try BesideTheFile.make(copy, for: target)
            #expect(hasAtMost(made, copy), "\(String(status(of: copy).st_mode & 0o777, radix: 8))")
            #expect(try Data(contentsOf: copy).isEmpty)
            #expect(throws: (any Error).self) { try BesideTheFile.make(copy, for: target) }
        }
        let fresh = folder.appending(path: "Fresh.har")
        let copy = BesideTheFile.copy(for: fresh)
        try BesideTheFile.make(copy, for: fresh)
        #expect(hasAtMost(0o666, copy), "\(String(status(of: copy).st_mode & 0o777, radix: 8))")

        if let group = Self.anotherGroup {
            let shared = folder.appending(path: "Shared.har")
            try Data("an older HAR file".utf8).write(to: shared)
            #expect(chown(shared.path, uid_t(bitPattern: -1), group) == 0)
            let copy = BesideTheFile.copy(for: shared)
            try BesideTheFile.make(copy, for: shared)
            #expect(status(of: copy).st_gid == group)
        }
    }

    /// A group other than yours that you may give a file: any, as root, such as Debian's and
    /// Ubuntu's nogroup, or another you're in.
    private static let anotherGroup: gid_t? = {
        if geteuid() == 0 {
            return 65534
        }
        let count = getgroups(0, nil)
        guard count > 0 else { return nil }
        var groups = [gid_t](repeating: 0, count: Int(count))
        let listed = getgroups(count, &groups)
        return groups.prefix(Int(max(listed, 0))).first { $0 != getegid() }
    }()

    /// An edited body takes the original's line ends throughout, a lone \r counting as one.
    @Test func keepsTheOriginalsLineEnds() {
        #expect(LineEnds.asIn("a\nb\n", original: "x\r\ny") == "a\r\nb\r\n")
        #expect(LineEnds.asIn("a\r\nb\nc", original: "x\r\ny") == "a\r\nb\r\nc")
        #expect(LineEnds.asIn("a\r\nb\nc\rd", original: "x\ny") == "a\nb\nc\nd")
        #expect(LineEnds.asIn("one line", original: "x\r\ny") == "one line")
        #expect(LineEnds.asIn("", original: "x\r\ny") == "")
        #expect(LineEnds.asIn("é\n🌧\n", original: "\r\n") == "é\r\n🌧\r\n")
        #expect(LineEnds.asIn("a\r\n", original: "") == "a\n")
    }

    /// The composer's methods, title and binary body, as the Mac's say them.
    @Test func saysWhatTheComposerHas() {
        let common = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]
        #expect(ComposerWords.methods(including: "GET") == common)
        #expect(ComposerWords.methods(including: "PROPFIND").first == "PROPFIND")
        #expect(ComposerWords.methods(including: "PROPFIND").count == 8)
        #expect(ComposerWords.title(method: "GET", url: "https://") == "New Request")
        #expect(ComposerWords.title(method: "GET", url: "") == "New Request")
        #expect(
            ComposerWords.title(method: "POST", url: "https://api.weatherly.dev/v2/forecast?city=Lisbon")
                == "POST /v2/forecast")
        #expect(ComposerWords.title(method: "GET", url: "https://api.weatherly.dev/") == "GET /")
        let english = Locale(identifier: "en_US")
        #expect(ComposerWords.binaryBody(4, locale: english) == "This body isn't text: 4 bytes. It's sent as it was.")
        #expect(ComposerWords.binaryBody(1, locale: english) == "This body isn't text: 1 byte. It's sent as it was.")
        #expect(ComposerWords.binaryBody(12871, locale: english).contains("12,871 bytes"))
    }

    /// The composer's window title, which Orca says each time it changes, waits while you type in
    /// the URL and follows once you stop; the header bar's follows each key; neither changes to
    /// the words it has.
    @Test func letsTheWindowsTitleWaitWhileYouType() {
        var titles = ComposerTitles()
        let opened = titles.show("New Request", typing: false)
        #expect(opened.header && opened.window && titles.window == "New Request")
        // Each key in the URL: the header bar's title follows, and the window's waits.
        let typed = titles.show("GET /d", typing: true)
        #expect(typed.header && !typed.window && titles.header == "GET /d" && titles.window == "New Request")
        let more = titles.show("GET /data", typing: true)
        #expect(more.header && !more.window)
        // A key that leaves the title as it was, as "https://a" and "https://ab" are both New
        // Request, changes neither.
        let same = titles.show("GET /data", typing: true)
        #expect(!same.header && !same.window)
        // Once you stop, the window's follows, once.
        let stopped = titles.settle()
        #expect(stopped && titles.window == "GET /data")
        let again = titles.settle()
        #expect(!again)
        // A change while you're not typing, such as the method's, shows in both at once.
        let method = titles.show("POST /data", typing: false)
        #expect(method.header && method.window && titles.window == "POST /data")
        // Typed back to the window's own title, there's nothing to follow.
        _ = titles.show("POST /dat", typing: true)
        _ = titles.show("POST /data", typing: true)
        let typedBack = titles.settle()
        #expect(!typedBack && titles.window == "POST /data")
    }

    /// A body is text to edit when it's UTF-8 without a NUL, which a text buffer would end at: a
    /// gRPC frame, all ASCII but its NULs, is kept as it came.
    @Test func editsOnlyTextATextBufferHolds() {
        #expect(ComposerWords.editableText(Data(#"{"city":"Tehran"}"#.utf8)) == #"{"city":"Tehran"}"#)
        #expect(ComposerWords.editableText(Data("é\r\n🌧".utf8)) == "é\r\n🌧")
        #expect(ComposerWords.editableText(Data()) == "")
        #expect(ComposerWords.editableText(Data([0x00, 0x01, 0xFE, 0xFF])) == nil)
        #expect(ComposerWords.editableText(Data([0x00, 0x00, 0x00, 0x00, 0x05, 0x0A, 0x03, 0x61, 0x62, 0x63])) == nil)
        #expect(ComposerWords.editableText(Data("a\u{0}b".utf8)) == nil)
    }

    /// A body past a text view's limits, a line or the lines, is too big to edit, and says how big.
    @Test func keepsABodyTooBigToEdit() {
        #expect(!ComposerWords.isTooBigToEdit(Data(repeating: 0x61, count: CodeText.byteLimit)))
        #expect(ComposerWords.isTooBigToEdit(Data(repeating: 0x61, count: CodeText.byteLimit + 1)))
        let lines = { (count: Int) in Data(String(repeating: "a\n", count: count).utf8) }
        #expect(!ComposerWords.isTooBigToEdit(lines(CodeText.lineLimit - 1)))
        #expect(ComposerWords.isTooBigToEdit(lines(CodeText.lineLimit)))
        #expect(!ComposerWords.isTooBigToEdit(Data()))
        let words = ComposerWords.bigBody(1_200_000)
        #expect(words.hasPrefix("This body is too big to edit here: ") && words.hasSuffix(". It's sent as it was."))
        #expect(words.contains(Format.size(1_200_000)) && words.contains("MB"))
    }
}
