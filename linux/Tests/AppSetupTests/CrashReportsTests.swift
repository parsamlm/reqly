import Foundation
import Testing

@testable import AppSetup

/// Crash reports, from files real crashes left: Reqly's package, crashed on purpose by the
/// self-check's crash part on Ubuntu 24.04 arm64, in GLib and in the core, each with its run's
/// file and Swift's report, in Crashes/. The run's files have Swift's runtime saying it can't
/// stop GLib's threads, which take no signals, as it does at each crash.
@Suite struct CrashReportsTests {
    static let program = "/usr/lib/reqly/reqly"
    static let details = CrashReports.Details(
        version: "1.0.0-dev", program: program, system: "Ubuntu 24.04.5 LTS, arm64", desktop: "ubuntu:GNOME on Wayland",
        libraries: "GTK 4.14.5, libadwaita 1.5.0, GtkSourceView 5.12.0, GLib 2.80.0")
    static let home = "/home/tester"

    /// A crash's files, as it left them in its Crashes folder: the run's and Swift's.
    struct Left {
        var run: URL
        var report: URL
        var process: Int32
        var boot: String
        var started: Date
        var crashed: Date
    }

    /// Copies a crash's files, `glib` or `core`, into `folder`, with their names.
    static func copy(_ name: String, to folder: URL) throws -> Left {
        let from = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Crashes/\(name)")
        var run: URL?
        var report: URL?
        for file in try FileManager.default.contentsOfDirectory(atPath: from.path) {
            let to = folder.appending(path: file)
            try FileManager.default.copyItem(at: from.appending(path: file), to: to)
            if file.hasSuffix(".txt") { run = to } else { report = to }
        }
        let runFile = try #require(run)
        let reportURL = try #require(report)
        let read = try #require(CrashReports.readRun(runFile))
        let reportFile = try #require(CrashReports.ReportFile(name: reportURL.lastPathComponent, in: folder))
        let boot = try #require(read.boot)
        let started = try #require(read.started)
        return Left(
            run: runFile, report: reportURL, process: read.process, boot: boot, started: started,
            crashed: reportFile.time)
    }

    /// The computer the crash was on, booted an hour before its run started, where nothing runs.
    static func machine(_ left: Left, boot: String? = nil, running: Bool = false) -> CrashReports.Machine {
        CrashReports.Machine(
            bootID: boot ?? left.boot, bootTime: left.started.addingTimeInterval(-3600), home: home
        ) { _, _ in running }
    }

    static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    @Test func offersACrashInGLib() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        #expect(crash.title == "Crash: GLib error in Reqly 1.0.0-dev")
        #expect(crash.date == left.crashed)
        let lines = crash.body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(
            Array(lines.prefix(5)) == [
                "### What happened",
                "<!-- What were you doing when Reqly quit? For example: I opened a large JSON response. -->", "", "",
                "### Crash details",
            ])
        #expect(
            lines[5].hasPrefix("- Reqly 1.0.0-dev, build ") && lines[5].count == "- Reqly 1.0.0-dev, build ".count + 40)
        #expect(lines[6] == "- Ubuntu 24.04.5 LTS, arm64")
        #expect(lines[7] == "- X11, GTK 4.14.5, libadwaita 1.5.0, GtkSourceView 5.12.0, GLib 2.80.0")
        #expect(lines[8] == "- System trap")
        // The log's lines: GTK's critical, then GLib's error, which stopped Reqly.
        let log = try #require(lines.firstIndex(of: "Its log said:"))
        #expect(lines[log + 1] == "```" && lines[log + 4] == "```")
        #expect(lines[log + 2].contains("Gtk-CRITICAL **") && lines[log + 2].contains("gtk_widget_get_parent"))
        #expect(lines[log + 3].contains("GLib-ERROR **") && lines[log + 3].contains("failed to allocate"))
        #expect(!crash.body.contains("Reqly: "))
        // The crashed thread's frames: from GLib's abort, through Reqly's own function.
        let thread = try #require(lines.firstIndex { $0.hasPrefix("Thread ") && $0.hasSuffix(" crashed:") })
        #expect(lines[thread + 1] == "```")
        let frames = lines[(thread + 2)...].prefix { $0 != "```" }
        #expect(frames.first?.hasPrefix("0  libc.so.6  +0x") == true)
        #expect(frames.contains { $0.contains("  reqly  +0x") && $0.contains("smokeCrashInGLib()") })
        #expect(frames.allSatisfy { $0.firstMatch(of: #/^\d+  \S+  (\+0x[0-9a-f]+|0x[0-9a-f]{16})/#) != nil })
        #expect(crash.frames >= frames.count && crash.frames > 5)
        #expect(lines.last == "<sub>From \(crash.file.lastPathComponent).</sub>")

        // Offered once: its files renamed, Swift's without the memory it captured, which only you
        // can read.
        let stem = "Crash-\(CrashReports.stamp(left.crashed))"
        #expect(Self.names(in: folder) == ["\(stem).json", "\(stem).txt"])
        #expect(crash.file == folder.appending(path: "\(stem).json"))
        let kept = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: crash.file)) as? [String: Any])
        #expect(kept["threads"] != nil && kept["images"] != nil && kept["capturedMemory"] == nil)
        #expect(try mode(of: crash.file) == 0o600)
        let original = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: Self.fixtureFile("glib", ".json")))
                as? [String: Any])
        #expect(original["capturedMemory"] != nil)
        #expect(CrashReports.find(in: folder, since: Date(), details: Self.details, machine: Self.machine(left)) == nil)
        #expect(Self.names(in: folder) == ["\(stem).json", "\(stem).txt"])
    }

    @Test func offersAFatalErrorInTheCore() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("core", to: folder)
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        #expect(crash.title == "Crash: Fatal error in Reqly 1.0.0-dev")
        let lines = crash.body.split(separator: "\n").map(String.init)
        let fatal = try #require(lines.first { $0.contains("Fatal error") })
        #expect(fatal.contains("smokeCrashInCore: Reqly crashed on purpose"))
        #expect(lines.contains { $0.hasPrefix("Thread ") && $0.contains("crashed:") })
        #expect(lines.contains { $0.contains("  reqly  +0x") && $0.contains("smokeCrashInCore()") })
    }

    /// A Reqly that still runs, in this boot, is left alone, and its process's report with it.
    @Test func leavesARunningReqlyAlone() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        let before = Self.names(in: folder)
        #expect(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left, running: true))
                == nil)
        #expect(Self.names(in: folder) == before)
        // In another boot, the process is someone else's.
        #expect(
            CrashReports.find(
                in: folder, since: nil, details: Self.details,
                machine: Self.machine(left, boot: "another", running: true)) != nil)
    }

    /// Another build's runs, such as a build of your own, are left alone; reports of another
    /// program go.
    @Test func onlyReqlysOwn() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        var other = Self.details
        other.program = "/home/tester/reqly/linux/.build/debug/reqly"
        #expect(CrashReports.find(in: folder, since: nil, details: other, machine: Self.machine(left)) == nil)
        #expect(Self.names(in: folder).contains(left.run.lastPathComponent))
        #expect(!Self.names(in: folder).contains(left.report.lastPathComponent))
    }

    /// A report whose first image isn't Reqly's program goes; the run's file still says it
    /// crashed, so it's offered without frames.
    @Test func aReportOfAnotherProgramGoes() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        var text = try String(contentsOf: left.report, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"\(Self.program)\"", with: "\"/usr/bin/gnome-text-editor\"")
        try Data(text.utf8).write(to: left.report)
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        #expect(crash.file.pathExtension == "txt")
        #expect(!crash.body.contains("crashed:") && crash.body.contains("GLib-ERROR **"))
        #expect(crash.title == "Crash: GLib error in Reqly 1.0.0-dev")
        #expect(Self.names(in: folder) == [crash.file.lastPathComponent])
    }

    /// A run that ended without a crash, as when the computer went off, leaves only its file,
    /// which goes.
    @Test func aRunWithoutACrashGoes() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        try FileManager.default.removeItem(at: left.report)
        let text = try String(contentsOf: left.run, encoding: .utf8)
        try Data(text.components(separatedBy: "\n\n")[0].appending("\n\nReqly: capturing on port 9090\n").utf8)
            .write(to: left.run)
        #expect(CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)) == nil)
        #expect(Self.names(in: folder).isEmpty)
    }

    /// A report without a run's file, as from a launch that crashed before it made one, counts
    /// only when it's newer than when Reqly last looked, and never the first time.
    @Test func aReportAloneCountsAfterTheLastLook() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var left = try Self.copy("core", to: folder)
        try FileManager.default.removeItem(at: left.run)
        #expect(CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)) == nil)
        #expect(Self.names(in: folder).isEmpty)

        left = try Self.copy("core", to: folder)
        try FileManager.default.removeItem(at: left.run)
        let since = left.crashed.addingTimeInterval(-60)
        let crash = try #require(
            CrashReports.find(in: folder, since: since, details: Self.details, machine: Self.machine(left)))
        #expect(crash.title == "Crash: System trap in Reqly 1.0.0-dev")
        #expect(crash.body.contains("smokeCrashInCore()"))
        #expect(Self.names(in: folder) == [crash.file.lastPathComponent])

        left = try Self.copy("core", to: folder)
        try FileManager.default.removeItem(at: left.run)
        let after = left.crashed.addingTimeInterval(60)
        #expect(CrashReports.find(in: folder, since: after, details: Self.details, machine: Self.machine(left)) == nil)
    }

    /// A report pairs with a run by its process and its boot: a run from an earlier boot pairs
    /// only with a report from before this boot started, as a process's number comes again.
    @Test func pairsByTheProcessAndTheBoot() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        let run = try #require(CrashReports.readRun(left.run))
        let report = try #require(CrashReports.ReportFile(name: left.report.lastPathComponent, in: folder))
        #expect(report.process == left.process)
        #expect(report.pairs(with: run, machine: Self.machine(left)))
        let later = CrashReports.Machine(
            bootID: "another", bootTime: left.crashed.addingTimeInterval(600), home: Self.home
        ) { _, _ in false }
        #expect(report.pairs(with: run, machine: later))
        let before = CrashReports.Machine(
            bootID: "another", bootTime: left.crashed.addingTimeInterval(-600), home: Self.home
        ) { _, _ in false }
        #expect(!report.pairs(with: run, machine: before))
        var other = run
        other.process += 1
        #expect(!report.pairs(with: other, machine: Self.machine(left)))
        other = run
        other.started = left.crashed.addingTimeInterval(5)
        #expect(!report.pairs(with: other, machine: Self.machine(left)))
    }

    /// The 5 newest crashes' files are kept, to attach later.
    @Test func keepsTheNewestFive() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for day in 1...7 {
            for suffix in [".txt", ".json"] {
                try Data("{}".utf8).write(to: folder.appending(path: "Crash-2026120\(day)-080000\(suffix)"))
            }
        }
        try Data("{}".utf8).write(to: folder.appending(path: "Crash-20261201-080000-2.json"))
        CrashReports.prune(folder)
        #expect(
            Self.names(in: folder)
                == (3...7).flatMap { ["Crash-2026120\($0)-080000.json", "Crash-2026120\($0)-080000.txt"] })
    }

    /// Pointer authentication sets the top bits of arm64 return addresses; an issue leaves them
    /// out, so offsets stay offsets.
    @Test func masksArm64Addresses() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("core", to: folder)
        let plain = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        let file = try Self.fixtureFile("core", ".json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var threads = try #require(object["threads"] as? [[String: Any]])
        for index in threads.indices {
            threads[index]["frames"] = (threads[index]["frames"] as? [[String: Any]])?.map { frame in
                var frame = frame
                if let address = (frame["address"] as? String).flatMap(CrashReports.number) {
                    frame["address"] = CrashReports.hex(address | 0x002A_0000_0000_0000)
                }
                return frame
            }
        }
        object["threads"] = threads
        object["description"] = "Bad pointer dereference"
        object["faultAddress"] = "0x00f5000000000010"
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let signed = try Self.copy("core", to: folder)
        try JSONSerialization.data(withJSONObject: object).write(to: signed.report)
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(signed)))
        let frames = { (body: String) in body.split(separator: "\n").filter { $0.contains("  reqly  +0x") } }
        #expect(!frames(plain.body).isEmpty && frames(crash.body) == frames(plain.body))
        #expect(crash.body.contains("- Bad pointer dereference, at 0x0000000000000010"))
        #expect(!crash.body.contains("0x002a"))
    }

    /// Your home folder's path becomes ~, and anyone else's in /home is left out.
    @Test func takesOutHomePaths() {
        let home = "/home/tester"
        #expect(
            CrashReports.sanitized("Fatal error: at /home/tester/Projects/a.swift:3", home: home)
                == "Fatal error: at ~/Projects/a.swift:3")
        #expect(CrashReports.sanitized("opened /home/tester", home: home + "/") == "opened ~")
        #expect(
            CrashReports.sanitized("'/home/tester2/x' and /home/bob/y", home: home)
                == "'/home/…/x' and /home/…/y")
        #expect(CrashReports.sanitized("/srv/home/tester/z", home: "/srv/home/tester") == "~/z")
        #expect(CrashReports.sanitized("nothing here", home: "/") == "nothing here")

        var details = Self.details
        details.program = "/home/tester/reqly/linux/.build/release/reqly"
        #expect(
            details.summary(appID: "net.reqly.Reqly.Devel", home: home).split(separator: "\n") == [
                "Reqly 1.0.0-dev (net.reqly.Reqly.Devel)", "Program: ~/reqly/linux/.build/release/reqly",
                "System: Ubuntu 24.04.5 LTS, arm64", "Desktop: ubuntu:GNOME on Wayland",
                "Libraries: GTK 4.14.5, libadwaita 1.5.0, GtkSourceView 5.12.0, GLib 2.80.0",
            ])
    }

    /// Of the log, only Swift's Fatal error lines, GLib's error and the last warning before the
    /// crash go into an issue: Reqly's own notes, which can name a host you captured, and earlier
    /// warnings don't.
    @Test func takesOnlyTheCrashsLogLines() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("core", to: folder)
        let text = try String(contentsOf: left.run, encoding: .utf8)
        var parts = text.components(separatedBy: "\n\n")
        parts[1] =
            "Reqly: capturing GET https://secret.example.com/api/v1/account for /home/tester/Saved.reqly\n"
            + "(reqly:83): Gtk-WARNING **: 08:00:00.000: an early warning about private.example.com\n"
            + "(reqly:83): Gtk-CRITICAL **: 08:00:01.000: gtk_widget_get_parent: assertion failed\n" + parts[1]
            + "\n(reqly:83): Gtk-WARNING **: 08:00:09.000: a warning after the crash\n"
        try Data(parts.joined(separator: "\n\n").utf8).write(to: left.run)
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        #expect(!crash.body.contains("secret.example.com") && !crash.body.contains("Saved.reqly"))
        #expect(!crash.body.contains("private.example.com") && !crash.body.contains("after the crash"))
        let lines = crash.body.split(separator: "\n").map(String.init)
        let log = try #require(lines.firstIndex(of: "Its log said:"))
        #expect(lines[log + 2].hasSuffix("gtk_widget_get_parent: assertion failed"))
        #expect(lines[log + 3].contains("Fatal error"))

        let read = CrashReports.LogLines(
            "Reqly: Fatal error: not this\nFatal error: one\nFatal error: one\n"
                + "*** Signal 5: Backtracing from 0x1234... done ***\n")
        #expect(read.fatalErrors == ["Fatal error: one"] && read.signal == "Signal 5" && read.saysItCrashed)
        #expect(!CrashReports.LogLines("Reqly: Fatal error: a note\n").saysItCrashed)
        let crashed = CrashReports.LogLines("*** Program crashed: Bad pointer dereference at 0x0000000000000010 ***\n")
        #expect(crashed.programCrashed == "Bad pointer dereference")
    }

    /// A link to a new issue encodes every character but letters, digits and -._~, and a text too
    /// long for 7,500 bytes is cut short a line at a time, closing the block it cuts into.
    @Test func makesLinksThatFit() throws {
        #expect(CrashReports.encoded("a+b & c#d é/~._-") == "a%2Bb%20%26%20c%23d%20%C3%A9%2F~._-")
        let short = CrashReports.issueLink(title: "Crash: Fatal error in Reqly 1.0.0", body: "### Crash details\n- é")
        #expect(
            short == "https://github.com/parsamlm/reqly/issues/new?title=Crash%3A%20Fatal%20error%20in%20Reqly%201.0.0"
                + "&body=%23%23%23%20Crash%20details%0A-%20%C3%A9")

        let frames = (0..<400).map { "\($0)  reqly  +0x\(String(0x10_0000 + $0 * 64, radix: 16))  frame\($0)() + 12" }
        let body =
            (["### Crash details", "", "Thread 0 crashed:", "```"] + frames + ["```", "", "<sub>From x.</sub>"])
            .joined(separator: "\n")
        let link = CrashReports.issueLink(title: "Crash", body: body)
        #expect(link.utf8.count <= 7_500 && link.utf8.count > 7_000)
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~%")
        let query = try #require(link.split(separator: "?", maxSplits: 1).last)
        #expect(query.split(separator: "&").allSatisfy { $0.split(separator: "=").last!.allSatisfy(allowed.contains) })
        let text = try #require(link.components(separatedBy: "&body=").last?.removingPercentEncoding)
        #expect(text.hasPrefix("### Crash details\n\nThread 0 crashed:\n```\n0  reqly  +0x100000  frame0() + 12\n"))
        #expect(text.hasSuffix("\n…\n```\n\n<sub>Cut short to fit in a link.</sub>"))
        #expect(text.components(separatedBy: "```").count == 3)

        let problem = CrashReports.problemLink(Self.details)
        #expect(problem.hasPrefix(CrashReports.newIssue + "?title=&body=%23%23%23%20What%20happened"))
        #expect(
            problem.components(separatedBy: "&body=").last?.removingPercentEncoding?.hasSuffix(
                "### Details\n- Reqly 1.0.0-dev\n- Ubuntu 24.04.5 LTS, arm64\n"
                    + "- ubuntu:GNOME on Wayland, GTK 4.14.5, libadwaita 1.5.0, GtkSourceView 5.12.0, GLib 2.80.0")
                == true)
    }

    /// A run's own file: made in a folder only you can open, which only you can read, with its
    /// header, and read back.
    @Test func makesARunsFile() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let crashes = folder.appending(path: "state/reqly/Crashes")
        let now = Date(timeIntervalSince1970: 1_798_360_000.25)
        let machine = CrashReports.Machine(bootID: "boot-1", bootTime: nil, home: Self.home) { _, _ in false }
        let run = try CrashReports.RunFile.make(
            in: crashes, details: Self.details, takesStandardError: false, machine: machine, now: now, process: 4242)
        #expect(run.url.lastPathComponent == "Reqly-\(CrashReports.stamp(now))-4242.txt")
        #expect(try mode(of: crashes) == 0o700 && mode(of: run.url) == 0o600)
        let text = try String(contentsOf: run.url, encoding: .utf8)
        #expect(
            text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) == [
                "Reqly 1.0.0-dev", "Program: /usr/lib/reqly/reqly", "Process: 4242", "Boot: boot-1",
                "Started: \(now.formatted(CrashReports.isoTime))", "System: Ubuntu 24.04.5 LTS, arm64",
                "Desktop: ubuntu:GNOME on Wayland",
                "Libraries: GTK 4.14.5, libadwaita 1.5.0, GtkSourceView 5.12.0, GLib 2.80.0", "", "",
            ])
        let read = try #require(CrashReports.readRun(run.url))
        #expect(read.details == Self.details && read.process == 4242 && read.boot == "boot-1")
        #expect(abs((read.started ?? .distantPast).timeIntervalSince(now)) < 0.001 && read.log.isEmpty)
        #expect(throws: (any Error).self) {
            try CrashReports.RunFile.make(
                in: crashes, details: Self.details, takesStandardError: false, machine: machine, now: now, process: 4242
            )
        }
        run.delete()
        #expect(Self.names(in: crashes).isEmpty)
    }

    /// The run's file takes its standard error only when nothing else has it.
    @Test func takesTheStandardErrorWhenNothingElseHasIt() throws {
        let takes = CrashReports.RunFile.takesStandardError
        #expect(try takes(Options([]), false))
        #expect(try !takes(Options([]), true))
        #expect(try !takes(Options(["--log-file", "/t/reqly.log"]), false))
        #expect(try !takes(Options(["--settings-file", "/t/Settings.json"]), false))
        #expect(try takes(Options(["--settings-file", "/t/Settings.json", "--smoke-crash", "core"]), false))
    }

    /// A run's file over a megabyte is read as its start, with the header, and its end, with the
    /// crash.
    @Test func readsALongRunsEnds() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Reqly-20261227-080000-7.txt")
        let header = CrashReports.header(details: Self.details, process: 7, boot: nil, started: Date())
        let noise = String(repeating: "Reqly: a note that goes on and on, as a long run's do\n", count: 40_000)
        try Data((header + noise + "Fatal error: at the end\n").utf8).write(to: file)
        let run = try #require(CrashReports.readRun(file))
        #expect(run.process == 7 && run.boot == nil && run.details.version == "1.0.0-dev")
        #expect(run.log.utf8.count < 600_000 && run.log.hasSuffix("Fatal error: at the end\n"))
        #expect(CrashReports.LogLines(run.log).fatalErrors == ["Fatal error: at the end"])
    }

    @Test func readsTheSystemsName() {
        #expect(
            CrashReports.prettyName(osRelease: "NAME=\"Ubuntu\"\nPRETTY_NAME=\"Ubuntu 24.04.5 LTS\"\n")
                == "Ubuntu 24.04.5 LTS")
        #expect(
            CrashReports.prettyName(osRelease: "PRETTY_NAME='Debian GNU/Linux 13 (trixie)'")
                == "Debian GNU/Linux 13 (trixie)")
        #expect(CrashReports.prettyName(osRelease: "PRETTY_NAME=\n") == nil)
        #expect(CrashReports.systemName.hasSuffix(", arm64") || CrashReports.systemName.hasSuffix(", x64"))
        #expect(CrashReports.withoutDeleted("/usr/lib/reqly/reqly (deleted)") == "/usr/lib/reqly/reqly")
    }

    static func fixtureFile(_ name: String, _ suffix: String) throws -> URL {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Crashes/\(name)")
        let file = try #require(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasSuffix(suffix) })
        return folder.appending(path: file)
    }
}
