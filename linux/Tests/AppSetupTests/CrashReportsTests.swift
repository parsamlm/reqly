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
    static let yours = CrashReports.Yours(homes: [home], names: ["tester"])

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
            bootID: boot ?? left.boot, bootTime: left.started.addingTimeInterval(-3600), yours: yours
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

        // Offered once: its files kept, which only you can read, Swift's without the memory it
        // captured or the crashed thread's registers, which hold pieces of what it was handling.
        let stem = "Crash-\(CrashReports.stamp(left.crashed))"
        #expect(Self.names(in: folder) == ["\(stem).json", "\(stem).txt"])
        #expect(crash.file == folder.appending(path: "\(stem).json"))
        let kept = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: crash.file)) as? [String: Any])
        #expect(kept["threads"] != nil && kept["images"] != nil && kept["capturedMemory"] == nil)
        let threads = try #require(kept["threads"] as? [[String: Any]])
        #expect(threads.allSatisfy { $0["registers"] == nil } && threads.allSatisfy { $0["frames"] != nil })
        #expect(try mode(of: crash.file) == 0o600)
        let original = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: Self.fixtureFile("glib", ".json")))
                as? [String: Any])
        #expect(original["capturedMemory"] != nil)
        #expect((original["threads"] as? [[String: Any]])?.contains { $0["registers"] != nil } == true)
        // The run's, with its header, and of its log only GLib's lines an issue shows and Swift's
        // runtime's: not Reqly's notes.
        let run = folder.appending(path: "\(stem).txt")
        let text = try String(contentsOf: run, encoding: .utf8)
        #expect(text.hasPrefix("Reqly 1.0.0-dev\nProgram: /usr/lib/reqly/reqly\nProcess: \(left.process)\nBoot: "))
        #expect(text.contains("\nLibraries: GTK 4.14.5, libadwaita 1.5.0, GtkSourceView 5.12.0, GLib 2.80.0\n\n"))
        let keptLog = text.split(separator: "\n").drop { !$0.hasPrefix("Libraries: ") }.dropFirst()
        #expect(
            keptLog.first?.contains("Gtk-CRITICAL **") == true && keptLog.contains { $0.contains("GLib-ERROR **") })
        #expect(keptLog.contains("*** Signal 5: Backtracing from 0xede9ca4274d8... done ***"))
        #expect(
            keptLog.allSatisfy {
                $0.hasPrefix("(net.reqly.Reqly:\(left.process)): ") || $0.hasPrefix("swift-runtime: ")
                    || $0.hasPrefix("*** ")
            })
        #expect(!text.contains("Reqly: ") && text.hasSuffix("***\n"))
        #expect(try mode(of: run) == 0o600)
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

    /// Another build's runs, such as a build of your own, are left alone, with their reports, so
    /// that build offers them as it next starts.
    @Test func onlyReqlysOwn() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        var other = Self.details
        other.program = "/home/tester/reqly/linux/.build/debug/reqly"
        #expect(CrashReports.find(in: folder, since: nil, details: other, machine: Self.machine(left)) == nil)
        #expect(Self.names(in: folder) == [left.run.lastPathComponent, left.report.lastPathComponent].sorted())
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        #expect(crash.file.pathExtension == "json" && crash.body.contains("smokeCrashInGLib()"))
    }

    /// A report alone, of another program, goes, and isn't offered.
    @Test func aReportAloneOfAnotherProgramGoes() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("core", to: folder)
        try FileManager.default.removeItem(at: left.run)
        try Self.change(left.report) { $0["images"] = Self.firstImage(of: $0, path: "/usr/bin/gnome-text-editor") }
        let since = left.crashed.addingTimeInterval(-60)
        #expect(CrashReports.find(in: folder, since: since, details: Self.details, machine: Self.machine(left)) == nil)
        #expect(Self.names(in: folder).isEmpty)
    }

    /// Once apt upgrades Reqly as it runs, the kernel names its program with " (deleted)" at the
    /// end, and so does Swift's report of a crash then: it's still Reqly's.
    @Test func offersACrashOfAReqlyThatWasUpgraded() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("core", to: folder)
        try Self.change(left.report) { $0["images"] = Self.firstImage(of: $0, path: Self.program + " (deleted)") }
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        #expect(crash.file.pathExtension == "json" && crash.body.contains("smokeCrashInCore()"))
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
            bootID: "another", bootTime: left.crashed.addingTimeInterval(600), yours: Self.yours
        ) { _, _ in false }
        #expect(report.pairs(with: run, machine: later))
        let before = CrashReports.Machine(
            bootID: "another", bootTime: left.crashed.addingTimeInterval(-600), yours: Self.yours
        ) { _, _ in false }
        #expect(!report.pairs(with: run, machine: before))
        var other = run
        other.process += 1
        #expect(!report.pairs(with: other, machine: Self.machine(left)))
        other = run
        other.started = left.crashed.addingTimeInterval(5)
        #expect(!report.pairs(with: other, machine: Self.machine(left)))
    }

    /// A process's number comes again after a reboot: a Reqly that runs now, as the process an
    /// earlier boot's crashed run was, leaves that run's report to it, which is offered with its
    /// frames, and kept.
    @Test func pairsAReportWhoseProcessRunsAgainInThisBoot() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        let booted = left.crashed.addingTimeInterval(600)
        let machine = CrashReports.Machine(bootID: "this boot", bootTime: booted, yours: Self.yours) { process, _ in
            process == left.process
        }
        let running = try CrashReports.RunFile.make(
            in: folder, details: Self.details, takesStandardError: false, machine: machine,
            now: booted.addingTimeInterval(30), process: left.process)
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: machine))
        #expect(crash.file.pathExtension == "json" && crash.frames > 5)
        let stem = "Crash-\(CrashReports.stamp(left.crashed))"
        let kept = ["\(stem).json", "\(stem).txt", running.url.lastPathComponent].sorted()
        #expect(Self.names(in: folder) == kept)
        #expect(CrashReports.find(in: folder, since: Date(), details: Self.details, machine: machine) == nil)
        #expect(Self.names(in: folder) == kept)
    }

    /// A process's number comes again in a later boot: the crash's report is the latest run's of
    /// that process before it, not an earlier boot's run's, which ended without a crash and goes.
    @Test func givesAReportToTheLatestRunOfItsProcess() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        let earlier = CrashReports.Machine(bootID: "an earlier boot", bootTime: nil, yours: Self.yours) { _, _ in
            false
        }
        _ = try CrashReports.RunFile.make(
            in: folder, details: Self.details, takesStandardError: false, machine: earlier,
            now: left.started.addingTimeInterval(-86_400), process: left.process)
        let machine = CrashReports.Machine(
            bootID: "this boot", bootTime: left.crashed.addingTimeInterval(600), yours: Self.yours
        ) { _, _ in false }
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: machine))
        #expect(crash.file.pathExtension == "json" && crash.frames > 5)
        let stem = "Crash-\(CrashReports.stamp(left.crashed))"
        #expect(Self.names(in: folder) == ["\(stem).json", "\(stem).txt"])
        let run = try String(contentsOf: folder.appending(path: "\(stem).txt"), encoding: .utf8)
        #expect(run.contains("\nBoot: \(left.boot)\n"))
    }

    /// When the files to keep can't be written, as when the disk is full, neither of the crash's
    /// files stays as it was: Swift's report with the memory it captured, and the run's file with
    /// Reqly's notes. What the issue says was read before.
    @Test func keepsNothingPrivateWhenWritesFail() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        try Self.addToTheLog(of: left, before: "Reqly: couldn't save the session to /home/tester/Clients/login.reqly\n")
        let run = try #require(CrashReports.readRun(left.run))
        let file = try #require(CrashReports.ReportFile(name: left.report.lastPathComponent, in: folder))
        let crash = CrashReports.Found(
            run: run, report: (file, try #require(file.report)),
            lines: CrashReports.LogLines(run.log, process: run.process), date: file.time)
        // Each write stops short, as with no room left.
        _ = CrashReports.keep(crash, in: folder, yours: Self.yours) { fd, data in
            _ = data.prefix(1_024).withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            return false
        }
        for name in Self.names(in: folder) {
            let text = try String(contentsOf: folder.appending(path: name), encoding: .utf8)
            #expect(!text.contains("capturedMemory") && !text.contains("\"registers\""), "\(name)")
            #expect(!text.contains("Reqly: ") && !text.contains("Clients"), "\(name)")
        }
        #expect(Self.names(in: folder).isEmpty)
    }

    /// On a full disk, where each file has only the room it frees as it's emptied, both of a
    /// crash's files are still kept, as each is smaller than what it replaces: Swift's report
    /// without the memory it captured, and the run's file with only its header and the issue's
    /// lines.
    @Test func keepsBothFilesOnAFullDisk() throws {
        for name in ["glib", "core"] {
            let folder = try scratchFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let left = try Self.copy(name, to: folder)
            // The room each file frees, by its name.
            var room: [String: Int] = [:]
            for file in [left.run, left.report] {
                room[file.lastPathComponent] = try #require(
                    try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
            }
            let run = try #require(CrashReports.readRun(left.run))
            let file = try #require(CrashReports.ReportFile(name: left.report.lastPathComponent, in: folder))
            let crash = CrashReports.Found(
                run: run, report: (file, try #require(file.report)),
                lines: CrashReports.LogLines(run.log, process: run.process), date: file.time)
            var refused: [String] = []
            let kept = CrashReports.keep(crash, in: folder, yours: Self.yours) { fd, data in
                let path = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/fd/\(fd)")) ?? ""
                let file = URL(filePath: path).lastPathComponent
                guard let free = room[file], data.count <= free else {
                    refused.append("\(data.count) bytes for \(file), with room for \(room[file] ?? 0)")
                    return false
                }
                return CrashReports.writeAll(fd, data)
            }
            #expect(refused.isEmpty, "\(name): \(refused)")
            let stem = "Crash-\(CrashReports.stamp(left.crashed))"
            #expect(Self.names(in: folder) == ["\(stem).json", "\(stem).txt"], "\(name)")
            #expect(kept == folder.appending(path: "\(stem).json"), "\(name)")
            let report = try #require(
                try JSONSerialization.jsonObject(with: Data(contentsOf: kept)) as? [String: Any])
            #expect(report["threads"] != nil && report["capturedMemory"] == nil, "\(name)")
        }
    }

    /// A run whose process Swift's runtime reported once and went on from, as after a kill -ABRT,
    /// and which then crashed: the newer report, which ended it, is offered and kept, and the
    /// earlier one goes.
    @Test func offersTheReportThatEndedTheRun() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        let at = left.started.timeIntervalSince1970 + 0.2
        let seconds = at.rounded(.down)
        let earlier = "reqly-\(left.process)-\(Int(seconds)).\(String(format: "%09d", Int((at - seconds) * 1e9))).json"
        try FileManager.default.copyItem(at: try Self.fixtureFile("core", ".json"), to: folder.appending(path: earlier))
        let earlierFile = try #require(CrashReports.ReportFile(name: earlier, in: folder))
        #expect(earlierFile.time > left.started && earlierFile.time < left.crashed)
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        #expect(crash.title == "Crash: GLib error in Reqly 1.0.0-dev" && crash.date == left.crashed)
        #expect(crash.body.contains("smokeCrashInGLib()") && !crash.body.contains("smokeCrashInCore"))
        let stem = "Crash-\(CrashReports.stamp(left.crashed))"
        #expect(Self.names(in: folder) == ["\(stem).json", "\(stem).txt"])
        let kept = try String(contentsOf: crash.file, encoding: .utf8)
        #expect(kept.contains("smokeCrashInGLib") && !kept.contains("smokeCrashInCore"))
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

    /// Your home folder's path becomes ~ wherever it is, by any path it goes by; anyone else's in
    /// /home, and anything in /media or /run/media, where USB drives are, is left out, and so is
    /// your name wherever a folder has it.
    @Test func takesOutHomePaths() throws {
        let yours = CrashReports.Yours(home: "/home/tester")
        #expect(yours == CrashReports.Yours(homes: ["/home/tester"], names: ["tester"]))
        let sanitized = { (text: String) in CrashReports.sanitized(text, yours: yours) }
        #expect(sanitized("Fatal error: at /home/tester/Projects/a.swift:3") == "Fatal error: at ~/Projects/a.swift:3")
        #expect(CrashReports.sanitized("opened /home/tester", yours: .init(home: "/home/tester/")) == "opened ~")
        #expect(sanitized("'/home/tester2/x' and /home/bob/y") == "'~2/x' and /home/…/y")
        // Wherever it is: GLib's quotes, the end of a sentence, a link's encoded slash.
        let srv = CrashReports.Yours(home: "/srv/users/alice")
        for (text, without) in [
            ("Error opening file “/srv/users/alice”: Permission denied", "Error opening file “~”: Permission denied"),
            ("Couldn't open /srv/users/alice.", "Couldn't open ~."), ("in /srv/users/alice; then", "in ~; then"),
            ("[/srv/users/alice] </srv/users/alice> `/srv/users/alice`", "[~] <~> `~`"),
            ("/srv/users/alice|x /srv/users/alice%2Fx /srv/users/alice/z", "~|x ~%2Fx ~/z"),
        ] {
            #expect(CrashReports.sanitized(text, yours: srv) == without)
        }
        let spaced = CrashReports.Yours(homes: ["/home/alice smith"], names: ["alice"])
        #expect(CrashReports.sanitized("Couldn't open /home/alice smith.", yours: spaced) == "Couldn't open ~.")
        // USB drives, and your name in other folders.
        for (text, without) in [
            (
                "Error opening file “/media/tester/Backup USB/clients/acme.reqly”",
                "Error opening file “/media/…/Backup USB/clients/acme.reqly”"
            ),
            ("/run/media/tester/USB/x", "/run/media/…/USB/x"), ("/tmp/tester/x", "/tmp/…/x"),
            ("/var/tmp/tester-1234/x", "/var/tmp/…-1234/x"), ("/mnt/tester", "/mnt/…"),
            ("/tmp/testers/x /usr/share/tester_y", "/tmp/testers/x /usr/share/tester_y"),
        ] {
            #expect(sanitized(text) == without)
        }
        #expect(CrashReports.sanitized("nothing here", yours: .init(homes: ["/"], names: [""])) == "nothing here")

        // HOME through a link: the folder it is once the link is followed, and your account's.
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = folder.appending(path: "data/alice")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = folder.appending(path: "alice")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let resolved = try #require(CrashReports.realPath(link.path))
        let linked = CrashReports.Yours(home: link.path, account: (home: "/home/alice", name: "alice"))
        #expect(resolved.hasSuffix("/data/alice") && linked.names == ["alice"])
        #expect(Set(linked.homes) == [link.path, resolved, "/home/alice"])
        #expect(
            CrashReports.sanitized("Program: \(resolved)/Projects/reqly", yours: linked) == "Program: ~/Projects/reqly")

        var details = Self.details
        details.program = "/home/tester/reqly/linux/.build/release/reqly"
        #expect(
            details.summary(appID: "net.reqly.Reqly.Devel", yours: yours).split(separator: "\n") == [
                "Reqly 1.0.0-dev (net.reqly.Reqly.Devel)", "Program: ~/reqly/linux/.build/release/reqly",
                "System: Ubuntu 24.04.5 LTS, arm64", "Desktop: ubuntu:GNOME on Wayland",
                "Libraries: GTK 4.14.5, libadwaita 1.5.0, GtkSourceView 5.12.0, GLib 2.80.0",
            ])
        let current = CrashReports.Yours.current
        #expect(current.homes.contains(ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()))
        #expect(!current.names.isEmpty)
    }

    /// The issue's text has no home folder's path, in any of the log's lines it shows.
    @Test func takesHomePathsOutOfTheIssue() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("core", to: folder)
        try Self.addToTheLog(
            of: left,
            before: "(net.reqly.Reqly:\(left.process)): Gtk-WARNING **: 08:53:06.600: Error opening file "
                + "“/home/tester/Clients/acme.reqly”: No such file or directory\n")
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        #expect(crash.body.contains("Error opening file “~/Clients/acme.reqly”"))
        #expect(!crash.body.contains("/home/tester") && !crash.body.contains("tester"))
    }

    /// Of the log, only Swift's Fatal error lines, GLib's error and the last warning before the
    /// crash go into an issue: Reqly's own notes, which can name a host you captured, and earlier
    /// warnings don't.
    @Test func takesOnlyTheCrashsLogLines() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("core", to: folder)
        let own = "(net.reqly.Reqly:\(left.process))"
        // Firefox, started by Reqly through GTK where there's no portal, writes to Reqly's
        // standard error too.
        try Self.addToTheLog(
            of: left,
            before: "Reqly: capturing GET https://secret.example.com/api/v1/account for /home/tester/Saved.reqly\n"
                + "\(own): Gtk-WARNING **: 08:00:00.000: an early warning about private.example.com\n"
                + "\(own): Gtk-CRITICAL **: 08:00:01.000: gtk_widget_get_parent: assertion failed\n"
                + "(firefox:5120): Gtk-WARNING **: 08:00:02.000: about https://browsed.example.com/account\n"
                + "(firefox:5120): GLib-ERROR **: 08:00:02.500: a child's error\n",
            after: "\(own): Gtk-WARNING **: 08:00:09.000: a warning after the crash\n")
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        for word in ["secret.example.com", "Saved.reqly", "private.example.com", "after the crash", "browsed", "child"]
        {
            #expect(!crash.body.contains(word))
        }
        #expect(crash.title == "Crash: Fatal error in Reqly 1.0.0-dev")
        let lines = crash.body.split(separator: "\n").map(String.init)
        let log = try #require(lines.firstIndex(of: "Its log said:"))
        #expect(lines[log + 2].hasSuffix("gtk_widget_get_parent: assertion failed"))
        #expect(lines[log + 3].contains("Fatal error"))
        // Nor in the file kept to attach.
        let kept = try String(
            contentsOf: folder.appending(path: "Crash-\(CrashReports.stamp(left.crashed)).txt"), encoding: .utf8)
        for word in ["secret.example.com", "Saved.reqly", "private.example.com", "after the crash", "browsed", "child"]
        {
            #expect(!kept.contains(word))
        }
        #expect(
            kept.contains("gtk_widget_get_parent: assertion failed") && kept.contains("Fatal error: smokeCrashInCore"))

        let read = CrashReports.LogLines(
            "Reqly: Fatal error: not this\nFatal error: one\nFatal error: one\n"
                + "*** Signal 5: Backtracing from 0x1234... done ***\n", process: 1)
        #expect(read.fatalErrors == ["Fatal error: one"] && read.signal == "Signal 5" && read.saysItCrashed)
        #expect(!CrashReports.LogLines("Reqly: Fatal error: a note\n", process: 1).saysItCrashed)
        let crashed = CrashReports.LogLines(
            "*** Program crashed: Bad pointer dereference at 0x0000000000000010 ***\n", process: 1)
        #expect(crashed.programCrashed == "Bad pointer dereference")
        // A line that ends with a carriage return still ends there, so Reqly's note after it
        // stays out.
        let crlf = CrashReports.LogLines(
            "(reqly:1): Gtk-WARNING **: 10:00:00.000: a warning\r\nReqly: capturing https://secret.example.com for "
                + "/home/alice\r\nFatal error: boom\r\n", process: 1)
        #expect(crlf.chosen == ["(reqly:1): Gtk-WARNING **: 10:00:00.000: a warning", "Fatal error: boom"])
        // GLib's lines without a domain, of this process or another.
        let plain = CrashReports.LogLines(
            "** (reqly:7): WARNING **: 10:00:00.000: mine\n** (other:8): CRITICAL **: 10:00:01.000: not mine\n"
                + "** (reqly:7): ERROR **: 10:00:02.000: stopped\n", process: 7)
        #expect(plain.lastWarning == "** (reqly:7): WARNING **: 10:00:00.000: mine")
        #expect(plain.glibError == "** (reqly:7): ERROR **: 10:00:02.000: stopped")
        // Only Swift's own Fatal error lines, which start the line: not another process's, though
        // its line says "Fatal error", as a browser Reqly opened may write.
        let children = CrashReports.LogLines(
            "(firefox:5120): Gtk-WARNING **: 10:00:00.000: Fatal error loading https://secret.example.com/account\n"
                + "(firefox:5120): Gtk-WARNING **: 10:00:00.100: https://secret.example.com/a: Fatal error: gone\n"
                + "(firefox:5120): Fatal error: in a child, https://secret.example.com/x?token=abc\n"
                + "[5120:5120:1227/100000.000000:ERROR:render_frame.cc(1)] Fatal error for https://secret.example.com\n"
                + "nautilus: Fatal error: https://secret.example.com/y\n", process: 7)
        #expect(children.chosen.isEmpty && children.fatalErrors.isEmpty && !children.saysItCrashed)
        let swift = CrashReports.LogLines(
            "ReqlyApp/SmokeCrash.swift:79: Fatal error: smokeCrashInCore: on purpose\n"
                + "Swift/ContiguousArrayBuffer.swift:600: Fatal error: Index out of range\n"
                + "ReqlyApp/App.swift:12: Fatal error\nFatal error: Unexpectedly found nil\n", process: 7)
        #expect(swift.fatalErrors.count == 4 && swift.saysItCrashed)
    }

    /// A run that ended without a report, as when the computer went off, whose only Fatal error
    /// line is another process's, such as a browser Reqly opened, didn't crash: it goes, and isn't
    /// offered.
    @Test func aRunWithAChildsFatalErrorGoes() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("glib", to: folder)
        try FileManager.default.removeItem(at: left.report)
        let text = try String(contentsOf: left.run, encoding: .utf8)
        let log =
            "Reqly: capturing on port 9090\n"
            + "(firefox:5120): Gtk-WARNING **: 10:00:00.000: Fatal error loading https://bank.example.com/account\n"
        try Data(text.components(separatedBy: "\n\n")[0].appending("\n\n\(log)").utf8).write(to: left.run)
        #expect(CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)) == nil)
        #expect(Self.names(in: folder).isEmpty)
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
        let machine = CrashReports.Machine(bootID: "boot-1", bootTime: nil, yours: Self.yours) { _, _ in false }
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

    /// A run's file is never made through a link left in its place.
    @Test func refusesALinkInARunsPlace() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(timeIntervalSince1970: 1_798_360_000)
        let target = folder.appending(path: "elsewhere.txt")
        try Data("yours\n".utf8).write(to: target)
        let link = folder.appending(path: "Reqly-\(CrashReports.stamp(now))-4242.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let machine = CrashReports.Machine(bootID: nil, bootTime: nil, yours: Self.yours) { _, _ in false }
        #expect(throws: (any Error).self) {
            try CrashReports.RunFile.make(
                in: folder, details: Self.details, takesStandardError: false, machine: machine, now: now, process: 4242)
        }
        #expect(try String(contentsOf: target, encoding: .utf8) == "yours\n")
    }

    /// A run that quits cleanly deletes its file, and any report Swift wrote of it, as for a fatal
    /// signal another program sent, which Swift's runtime reports and goes on from; another
    /// process's, and an earlier one's, stay.
    @Test func aCleanQuitDeletesTheRunsReport() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(timeIntervalSince1970: 1_798_360_000)
        let machine = CrashReports.Machine(bootID: "boot-1", bootTime: nil, yours: Self.yours) { _, _ in false }
        let run = try CrashReports.RunFile.make(
            in: folder, details: Self.details, takesStandardError: false, machine: machine, now: now, process: 4242)
        let reports = [
            "reqly-4242-1798360005.25.json", "reqly-4243-1798360005.25.json", "reqly-4242-1798350000.5.json",
        ]
        for name in reports {
            try Data("{}".utf8).write(to: folder.appending(path: name))
        }
        run.delete()
        #expect(Self.names(in: folder) == Array(reports.dropFirst()).sorted())
    }

    /// The crashed thread's frames, as an issue shows them: Swift's thunks left out, and only the
    /// first 30 of the rest, with how many more there are.
    @Test func showsThirtyFrames() throws {
        var frames = (0..<41).map { index in
            CrashReports.Report.Frame(
                kind: "return", address: CrashReports.hex(0x10_0000 + UInt64(index) * 16),
                description: "frame\(index)()",
                image: "reqly")
        }
        frames[3].thunk = true
        frames[3].description = "thunk for @escaping @callee_guaranteed () -> ()"
        let report = CrashReports.Report(
            threads: [.init(name: "reqly", crashed: true, frames: frames)],
            images: [.init(name: "reqly", path: Self.program, baseAddress: "0x0000000000100000")])
        let shown = try #require(CrashReports.frameLines(report, masks: false))
        #expect(shown.heading == "Thread 0 \"reqly\" crashed:" && shown.count == 40)
        #expect(shown.frames.count == 31 && shown.frames.last == "… 10 more")
        #expect(shown.frames.first == "0  reqly  +0x0  frame0()" && shown.frames[3] == "4  reqly  +0x40  frame4()")
        #expect(!shown.frames.contains { $0.contains("thunk") })
    }

    /// Two crashes in the same second each keep their files, the second with -2.
    @Test func keepsTwoCrashesOfOneSecond() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("core", to: folder)
        let stem = "Crash-\(CrashReports.stamp(left.crashed))"
        try Data("{}".utf8).write(to: folder.appending(path: "\(stem).json"))
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        #expect(crash.file.lastPathComponent == "\(stem)-2.json" && crash.body.contains("<sub>From \(stem)-2.json."))
        #expect(Self.names(in: folder) == ["\(stem)-2.json", "\(stem)-2.txt", "\(stem).json"])
    }

    /// A bus error, like a bad pointer, says where memory was read or written.
    @Test func saysWhereABusErrorWas() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = try Self.copy("core", to: folder)
        try Self.change(left.report) {
            $0["description"] = "Bus error"
            $0["faultAddress"] = "0x0000000000001234"
        }
        let crash = try #require(
            CrashReports.find(in: folder, since: nil, details: Self.details, machine: Self.machine(left)))
        #expect(crash.body.contains("\n- Bus error, at 0x0000000000001234\n"))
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
        #expect(CrashReports.LogLines(run.log, process: 7).fatalErrors == ["Fatal error: at the end"])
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

    /// Changes Swift's report at `file` as `change` says.
    static func change(_ file: URL, _ change: (inout [String: Any]) -> Void) throws {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        change(&object)
        try JSONSerialization.data(withJSONObject: object).write(to: file)
    }

    /// A report's images, with the first, the program that crashed, at `path`.
    static func firstImage(of report: [String: Any], path: String) -> [[String: Any]] {
        var images = report["images"] as? [[String: Any]] ?? []
        images[0]["path"] = path
        return images
    }

    /// Adds `before` to the start of a crash's run's log, and `after` to its end.
    static func addToTheLog(of left: Left, before: String, after: String = "") throws {
        var parts = try String(contentsOf: left.run, encoding: .utf8).components(separatedBy: "\n\n")
        parts[1] = before + parts[1]
        parts[parts.count - 1] += after
        try Data(parts.joined(separator: "\n\n").utf8).write(to: left.run)
    }

    static func fixtureFile(_ name: String, _ suffix: String) throws -> URL {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Crashes/\(name)")
        let file = try #require(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasSuffix(suffix) })
        return folder.appending(path: file)
    }
}
