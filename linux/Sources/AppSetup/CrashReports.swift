import Foundation

/// Reqly's reports of its own crashes, in the shape Windows' have (windows/Reqly/CrashReports),
/// with Swift's backtracer for the stack. Each run of the window's Reqly makes a file of its own in
/// the Crashes folder as it starts, a ``RunFile``, `Reqly-<time>-<process>.txt`: a header that says
/// which Reqly ran, on what, since when and in which boot, then the run's standard error, when
/// nothing else has it. A clean quit deletes it. The launcher, /usr/bin/reqly, has Swift's
/// backtracer write a crash's report beside it, `reqly-<process>-<seconds>.<nanoseconds>.json`.
/// At the next launch, ``find(in:since:details:machine:)`` pairs what the runs left with those
/// reports, by the process and the boot, and describes the newest crash for an issue on GitHub,
/// without your home folder's path, which Reqly offers to open in your browser, filled in. You read
/// it there and submit it yourself: nothing is sent by itself.
public enum CrashReports {
    /// Where a new issue starts.
    public static let newIssue = "https://github.com/parsamlm/reqly/issues/new"
    /// How long a link to a new issue may be, in bytes, as the Mac's and Windows' are: GitHub turns
    /// away links much longer than this.
    public static let linkLimit = 7_500
    /// How many crashes' files are kept, to attach to an issue later.
    static let kept = 5
    /// How many of the crashed thread's frames an issue shows.
    static let framesShown = 30
    /// What a crash's files are called once it was offered.
    static let offered = "Crash-"
    /// What a run's file is called, before its time and process.
    static let runPrefix = "Reqly-"

    // MARK: - What a run says of itself

    /// What a run says of itself, in its file's header and in an issue: Reqly's version, the
    /// program, the system, the desktop and the libraries.
    public struct Details: Sendable, Equatable {
        public var version: String
        /// The program, as the kernel knows it, such as /usr/lib/reqly/reqly.
        public var program: String
        /// Such as "Ubuntu 24.04.5 LTS, arm64".
        public var system: String
        /// Such as "ubuntu:GNOME on Wayland".
        public var desktop: String
        /// Such as "GTK 4.14.5, libadwaita 1.5.0, GtkSourceView 5.12.0, GLib 2.80.0".
        public var libraries: String

        public init(version: String, program: String, system: String, desktop: String, libraries: String) {
            self.version = version
            self.program = program
            self.system = system
            self.desktop = desktop
            self.libraries = libraries
        }

        /// What About's Troubleshooting page shows, to attach to an issue, with `appID`: one line
        /// for each, without your home folder's path, which a build of your own may be in, or
        /// your name.
        public func summary(appID: String, yours: Yours = .current) -> String {
            [
                "Reqly \(version) (\(appID))", "Program: \(program)", "System: \(system)", "Desktop: \(desktop)",
                "Libraries: \(libraries)",
            ].map { CrashReports.sanitized($0, yours: yours) }.joined(separator: "\n")
        }
    }

    /// What of yours an issue leaves out: your home folder, by each path it goes by, and your
    /// account's name, which other folders can have, such as /media/<name>, where a USB drive is.
    public struct Yours: Sendable, Equatable {
        /// Your home folder's paths, without a slash at the end, the longest first.
        public var homes: [String]
        /// Your account's name, and its home folder's own name when it's another.
        public var names: [String]

        public init(homes: [String], names: [String]) {
            var seen: Set<String> = []
            self.homes = homes.map { path in
                var path = path
                while path.count > 1, path.hasSuffix("/") {
                    path.removeLast()
                }
                return path
            }.filter { $0.count > 1 && seen.insert($0).inserted }.sorted { $0.count > $1.count }
            seen = []
            self.names = names.filter {
                !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && seen.insert($0).inserted
            }
        }

        /// Yours, from `home`, with the folder it is once links are followed, and `account`'s home
        /// and name, as your computer's list of accounts has them, or else `home`'s own name.
        public init(home: String, account: (home: String, name: String)? = nil) {
            let homes = [home, account?.home].compactMap { $0 }
            let names = account.map { [$0.name, URL(filePath: $0.home).lastPathComponent] }
            self.init(
                homes: homes + homes.compactMap(CrashReports.realPath),
                names: names ?? [URL(filePath: home).lastPathComponent])
        }

        /// Yours on this computer: HOME, and your account's home and name.
        public static var current: Yours {
            let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
            guard let account = getpwuid(getuid())?.pointee else { return Yours(home: home) }
            return Yours(home: home, account: (String(cString: account.pw_dir), String(cString: account.pw_name)))
        }
    }

    /// The folder `path` is once links are followed, or `nil` when it isn't there.
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// This system's name and version, as os-release gives them, and its processor, such as
    /// "Ubuntu 24.04.5 LTS, arm64".
    public static var systemName: String {
        let release =
            ["/etc/os-release", "/usr/lib/os-release"].lazy.compactMap {
                try? String(contentsOfFile: $0, encoding: .utf8)
            }.first ?? ""
        return "\(prettyName(osRelease: release) ?? "Linux"), \(processor)"
    }

    /// PRETTY_NAME in os-release's text, without its quotes.
    static func prettyName(osRelease: String) -> String? {
        for line in osRelease.split(separator: "\n") where line.hasPrefix("PRETTY_NAME=") {
            var value = line.dropFirst("PRETTY_NAME=".count)
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = value.dropFirst().dropLast()
            }
            return value.isEmpty ? nil : String(value)
        }
        return nil
    }

    /// The processor, by the names Reqly's downloads use: x64 or arm64.
    static var processor: String {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        switch machine {
        case "x86_64": return "x64"
        case "aarch64": return "arm64"
        default: return machine
        }
    }

    // MARK: - This computer

    /// What Reqly asks of the computer as it pairs runs with reports: which boot this is and when
    /// it started, what of yours an issue leaves out, and whether a process still runs a program.
    public struct Machine: Sendable {
        public var bootID: String?
        public var bootTime: Date?
        public var yours: Yours
        public var isRunning: @Sendable (_ process: Int32, _ program: String) -> Bool

        public init(
            bootID: String?, bootTime: Date?, yours: Yours,
            isRunning: @escaping @Sendable (_ process: Int32, _ program: String) -> Bool
        ) {
            self.bootID = bootID
            self.bootTime = bootTime
            self.yours = yours
            self.isRunning = isRunning
        }

        /// This computer, as Linux tells it: the boot's ID, which changes at each boot, the time it
        /// booted, and what each process runs, from /proc.
        public static var current: Machine {
            let bootID = (try? String(contentsOfFile: "/proc/sys/kernel/random/boot_id", encoding: .utf8))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let stat = (try? String(contentsOfFile: "/proc/stat", encoding: .utf8)) ?? ""
            let bootTime = stat.split(separator: "\n").first { $0.hasPrefix("btime ") }
                .flatMap { Double($0.dropFirst("btime ".count)) }.map { Date(timeIntervalSince1970: $0) }
            return Machine(bootID: bootID, bootTime: bootTime, yours: .current) { process, program in
                CrashReports.program(of: process) == program
            }
        }
    }

    /// The program a process runs, as the kernel knows it. Once an upgrade replaces the file, the
    /// kernel adds " (deleted)" to its name, and the new file has the same path.
    public static func program(of process: Int32) -> String? {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(process)/exe")).map(withoutDeleted)
    }

    static func withoutDeleted(_ path: String) -> String {
        path.hasSuffix(" (deleted)") ? String(path.dropLast(" (deleted)".count)) : path
    }

    // MARK: - A run's own file

    /// A run's own file, `Reqly-<time>-<process>.txt` in the Crashes folder, which only you can
    /// open: its header says which Reqly ran, on what, since when and in which boot, and the rest
    /// is the run's standard error, when it takes it. A clean quit deletes it, so one that's left
    /// is from a run that crashed, or that ended some other way, as when the computer went off.
    public struct RunFile: Sendable {
        public let url: URL
        /// The run's process, and when it started.
        let process: Int32
        let started: Date

        /// Makes the run's file in `folder`, with `details` in its header, and sends the run's
        /// standard error there when `takesStandardError`.
        public static func make(
            in folder: URL, details: Details, takesStandardError: Bool, machine: Machine = .current,
            now: Date = Date(), process: Int32 = getpid()
        ) throws -> RunFile {
            try CrashReports.makeFolder(folder)
            let url = folder.appending(path: "\(runPrefix)\(stamp(now))-\(process).txt")
            let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(fd) }
            let header = CrashReports.header(details: details, process: process, boot: machine.bootID, started: now)
            let written = header.utf8CString.withUnsafeBytes { bytes in
                write(fd, bytes.baseAddress, bytes.count - 1) == bytes.count - 1
            }
            guard written else {
                unlink(url.path)
                throw POSIXError(.EIO)
            }
            if takesStandardError {
                dup2(fd, STDERR_FILENO)
            }
            return RunFile(url: url, process: process, started: now)
        }

        /// Whether a run's file takes its standard error: not when `--log-file` has it, nor when
        /// it's a terminal, where you're reading it, nor in a test run, whose log a check reads,
        /// unless it's one that crashes on purpose.
        public static func takesStandardError(options: Options, isTerminal: Bool) -> Bool {
            options.logFile == nil && !isTerminal && (!options.isTestRun || options.smokeCrash != nil)
        }

        /// Deletes it, as Reqly quits cleanly, with any report Swift wrote of this run: a fatal
        /// signal another program sends, as `kill -ABRT` does, has Swift's runtime write one and
        /// then go on, so a run that quits cleanly didn't crash.
        public func delete() {
            unlink(url.path)
            let folder = url.deletingLastPathComponent()
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                if let report = ReportFile(name: name, in: folder), report.process == process,
                    report.time >= started.addingTimeInterval(-1)
                {
                    unlink(report.url.path)
                }
            }
        }
    }

    /// A run's header: Reqly and its version, then a line for each of the rest, and a blank line.
    static func header(details: Details, process: Int32, boot: String?, started: Date) -> String {
        [
            "Reqly \(details.version)", "Program: \(details.program)", "Process: \(process)",
            "Boot: \(boot ?? "unknown")", "Started: \(started.formatted(isoTime))", "System: \(details.system)",
            "Desktop: \(details.desktop)", "Libraries: \(details.libraries)", "", "",
        ].joined(separator: "\n")
    }

    /// A run's file as it was left: its header, and what its standard error had.
    struct Run {
        var file: URL
        /// Its header's lines, as they were written.
        var head: String
        var details: Details
        var process: Int32
        var boot: String?
        var started: Date?
        /// When it was last written to.
        var modified: Date
        var log: String
    }

    /// The run's file at `file`, or `nil` when it can't be read or isn't one.
    static func readRun(_ file: URL) -> Run? {
        guard let text = readLeavingOutTheMiddle(file), text.hasPrefix("Reqly ") else { return nil }
        let parts = text.components(separatedBy: "\n\n")
        let head = parts[0].split(separator: "\n").map(String.init)
        var fields: [String: String] = [:]
        for line in head.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let program = fields["Program"], let process = fields["Process"].flatMap({ Int32($0) }) else {
            return nil
        }
        let details = Details(
            version: String(head[0].dropFirst("Reqly ".count)), program: program, system: fields["System"] ?? "",
            desktop: fields["Desktop"] ?? "", libraries: fields["Libraries"] ?? "")
        let modified =
            (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? Date()
        return Run(
            file: file, head: parts[0], details: details, process: process,
            boot: fields["Boot"].flatMap { $0 == "unknown" ? nil : $0 },
            started: fields["Started"].flatMap(parseTime), modified: modified,
            log: parts.dropFirst().joined(separator: "\n\n"))
    }

    /// A file's text, or for one over a megabyte, its first 16 KB and its last 512 KB, from a
    /// line's start: a long run's standard error can grow, and its end is what tells how it ended.
    static func readLeavingOutTheMiddle(_ file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        try? handle.seek(toOffset: 0)
        guard size > 1 << 20 else {
            return (try? handle.readToEnd()).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        let head = (try? handle.read(upToCount: 16 << 10)) ?? Data()
        try? handle.seek(toOffset: size - (512 << 10))
        var tail = (try? handle.readToEnd()) ?? Data()
        if let newline = tail.firstIndex(of: 10) {
            tail = tail[tail.index(after: newline)...]
        }
        return String(decoding: head, as: UTF8.self) + "\n…\n" + String(decoding: tail, as: UTF8.self)
    }

    // MARK: - What the run's standard error says

    /// What a run's standard error says of how it ended: Swift's `Fatal error` lines, the last
    /// warning or critical from GLib or GTK before the crash, a GLib error, which stops Reqly, and
    /// the lines Swift's runtime and its backtracer write as a crash starts. Nothing else of it
    /// goes into an issue: Reqly's own notes can name what you captured or opened, and the apps
    /// Reqly opens through GTK, such as your browser, may write there too, so of GLib's lines only
    /// those that name the run's own process count, and of the rest, only Swift's own, which start
    /// the line, as `Fatal error: …` or `ReqlyApp/App.swift:12: Fatal error: …`.
    struct LogLines: Equatable {
        var fatalErrors: [String] = []
        var lastWarning: String?
        var glibError: String?
        /// The signal Swift's runtime caught, such as "Signal 5".
        var signal: String?
        /// Why the program crashed, when Swift's backtracer wrote its report to the standard error.
        var programCrashed: String?

        /// The lines of `log`, the standard error of the run of `process`, an issue may show.
        init(_ log: String, process: Int32) {
            // At any line's end, a carriage return's too, which Swift's String takes as part of
            // one character with the line feed after it.
            let lines = log.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            var warning: Int?
            var error: Int?
            var crashedAt: Int?
            var runtime: [Int] = []
            for (index, line) in lines.enumerated() where !line.hasPrefix("Reqly: ") {
                let glib = line.firstMatch(of: Self.glibPrefix)
                // Another process's, such as your browser's.
                if let glib, Int32(glib.1) != process {
                    continue
                }
                let isOwn = glib != nil
                if line.firstMatch(of: Self.fatalErrorLine) != nil {
                    if !fatalErrors.contains(line) {
                        fatalErrors.append(line)
                    }
                    runtime.append(index)
                    crashedAt = crashedAt ?? index
                } else if isOwn, line.contains("-ERROR **") || line.contains(": ERROR **") {
                    error = index
                    crashedAt = crashedAt ?? index
                } else if isOwn,
                    line.contains("-WARNING **") || line.contains("-CRITICAL **") || line.contains(": WARNING **")
                        || line.contains(": CRITICAL **")
                {
                    if crashedAt == nil {
                        warning = index
                    }
                } else if let match = line.firstMatch(of: #/^\*\*\* (Signal \d+): Backtracing/#) {
                    signal = signal ?? String(match.1)
                    runtime.append(index)
                    crashedAt = crashedAt ?? index
                } else if let match = line.firstMatch(of: Self.programCrashed) {
                    programCrashed = programCrashed ?? String(match.1)
                    runtime.append(index)
                    crashedAt = crashedAt ?? index
                } else if line.hasPrefix("swift-runtime: ") {
                    runtime.append(index)
                }
            }
            lastWarning = warning.map { lines[$0] }
            glibError = error.map { lines[$0] }
            // The lines in the order they came, for an issue, and for the crash's kept file.
            let shown = fatalErrors.compactMap { lines.firstIndex(of: $0) } + [warning, error].compactMap { $0 }
            chosen = shown.sorted().map { lines[$0] }
            kept = Set(shown + runtime).sorted().map { lines[$0] }
        }

        /// What GLib writes before a warning, a critical or an error: the program's name and its
        /// process, as `(net.reqly.Reqly:4943): `, after `** ` when the message has no domain.
        nonisolated(unsafe) private static let glibPrefix = #/^(?:\*\* )?\([^()]*:(\d+)\): /#

        /// What Swift's runtime writes as a fatal error stops the program: `Fatal error`, after the
        /// Swift file and line when it says them, then `: ` and why, unless there's no why.
        nonisolated(unsafe) private static let fatalErrorLine = #/^(?:[^\s:]+\.swift:\d+: )?Fatal error(?:: |$)/#

        /// The line Swift's backtracer writes as a crash starts, when it writes its report to the
        /// standard error.
        nonisolated(unsafe) private static let programCrashed =
            #/^\*\*\* Program crashed: (.+?)( at 0x[0-9a-fA-F]+)? \*\*\*$/#

        /// The lines an issue shows, in the order they came.
        private(set) var chosen: [String] = []
        /// Those, and the rest of what Swift's runtime wrote, in the order they came: what the
        /// crash's kept file has of the log.
        private(set) var kept: [String] = []

        /// Whether the log says the run crashed.
        var saysItCrashed: Bool { !fatalErrors.isEmpty || glibError != nil || signal != nil || programCrashed != nil }
    }

    // MARK: - Swift's report

    /// Swift's report of a crash, in its JSON, as far as an issue needs it.
    struct Report: Decodable, Equatable {
        var timestamp: String?
        var description: String?
        var faultAddress: String?
        var architecture: String?
        var threads: [Thread]?
        var images: [Image]?

        struct Thread: Decodable, Equatable {
            var name: String?
            var crashed: Bool?
            var frames: [Frame]?
        }

        struct Frame: Decodable, Equatable {
            var kind: String?
            var address: String?
            var description: String?
            var image: String?
            var sourceLocation: SourceLocation?
            var thunk: Bool?
        }

        struct SourceLocation: Decodable, Equatable {
            var file: String?
            var line: Int?
        }

        struct Image: Decodable, Equatable {
            var name: String?
            var buildId: String?
            var path: String?
            var baseAddress: String?
        }

        /// The crashed thread, and where it is in the report's list.
        var crashedThread: (index: Int, thread: Thread)? {
            guard let threads, !threads.isEmpty else { return nil }
            let index = threads.firstIndex { $0.crashed == true } ?? 0
            return (index, threads[index])
        }

        /// Whether Reqly's own program crashed, at `program`: the report's first image is the
        /// program that crashed.
        func isFrom(_ program: String) -> Bool {
            images?.first?.path.map(CrashReports.withoutDeleted) == program
        }
    }

    /// A report Swift's backtracer wrote in the Crashes folder, by its name: the program's, the
    /// process's and the time, in seconds and nanoseconds.
    struct ReportFile {
        var url: URL
        var process: Int32
        var time: Date

        init?(name: String, in folder: URL) {
            guard !name.hasPrefix(CrashReports.offered),
                let match = name.wholeMatch(of: #/.+-(\d+)-(\d+)\.(\d{1,9})\.json/#),
                let process = Int32(match.1), let seconds = Double(match.2), let fraction = Double("0.\(match.3)")
            else { return nil }
            url = folder.appending(path: name)
            self.process = process
            time = Date(timeIntervalSince1970: seconds + fraction)
        }

        /// What it says, or `nil` when it can't be read, as when the backtracer stopped partway.
        var report: Report? {
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Report.self, from: $0) }
        }

        /// Whether it's the report of `run`'s crash: the same process, after the run started, and
        /// in the run's boot, which ended before this one started.
        func pairs(with run: Run, machine: Machine) -> Bool {
            guard process == run.process else { return false }
            if let started = run.started, time < started.addingTimeInterval(-1) {
                return false
            }
            guard let boot = run.boot, let thisBoot = machine.bootID, let booted = machine.bootTime else { return true }
            return boot == thisBoot ? time >= booted.addingTimeInterval(-1) : time < booted.addingTimeInterval(1)
        }
    }

    // MARK: - Finding a crash

    /// A crash to offer to report.
    public struct Crash: Sendable, Equatable {
        /// The full report, to attach to the issue: Swift's, or the run's own file when Swift
        /// wrote none.
        public var file: URL
        public var date: Date
        /// The issue's title and text, in Markdown, as it opens on GitHub.
        public var title: String
        public var body: String
        /// How many frames the crashed thread has in Swift's report.
        public var frames: Int

        /// The new issue, filled in.
        public var link: String { CrashReports.issueLink(title: title, body: body) }
    }

    /// The newest crash of this Reqly, `details.program`, to offer: a run that left its file with
    /// a crash in it, or with Swift's report of one, or a report Swift wrote after `since` without a
    /// run's file, such as from a launch that never got as far as making one. The first time, with
    /// no `since`, only the runs' files count. Each crash is offered once: its files are kept as
    /// `Crash-<time>.txt` and `.json`, the newest 5 crashes', to attach to an issue, and the
    /// files of runs that ended without one, as when the computer went off, go, as do reports of
    /// another program, which aren't Reqly's. Another Reqly's runs, such as a build of your own,
    /// and a Reqly's that still runs, are left alone, with their reports.
    public static func find(in folder: URL, since: Date?, details: Details, machine: Machine = .current) -> Crash? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        var runs: [Run] = []
        var leftAlone: [Run] = []
        for name in names.sorted() where name.hasPrefix(runPrefix) && name.hasSuffix(".txt") {
            guard let run = readRun(folder.appending(path: name)) else { continue }
            if run.details.program != details.program
                || run.boot == machine.bootID && machine.isRunning(run.process, run.details.program)
            {
                leftAlone.append(run)
            } else {
                runs.append(run)
            }
        }
        // Each report is the latest run's of its process that started before it, in its boot, as
        // a process's number comes again after a reboot.
        var reports: [ReportFile] = []
        var runsReports: [URL: [ReportFile]] = [:]
        let candidates = runs.map { (run: $0, isLeftAlone: false) } + leftAlone.map { (run: $0, isLeftAlone: true) }
        for report in names.sorted().compactMap({ ReportFile(name: $0, in: folder) }) {
            let owner = candidates.filter { report.pairs(with: $0.run, machine: machine) }.max {
                ($0.run.started ?? .distantPast) < ($1.run.started ?? .distantPast)
            }
            if let owner {
                if !owner.isLeftAlone {
                    runsReports[owner.run.file, default: []].append(report)
                }
            } else {
                reports.append(report)
            }
        }
        var crashes: [Found] = []
        for run in runs {
            // The run's newest, which ended it: Swift's runtime reports a fatal signal another
            // program sends, and goes on.
            let ownReports = (runsReports[run.file] ?? []).sorted { $0.time > $1.time }
            var report: (file: ReportFile, report: Report)?
            if let newest = ownReports.first, let read = newest.report, read.isFrom(run.details.program) {
                report = (newest, read)
            }
            for file in ownReports where file.url != report?.file.url {
                unlink(file.url.path)
            }
            let lines = LogLines(run.log, process: run.process)
            guard report != nil || lines.saysItCrashed else {
                unlink(run.file.path)
                continue
            }
            crashes.append(
                Found(run: run, report: report, lines: lines, date: report?.file.time ?? run.modified))
        }
        for file in reports {
            if let since, file.time > since, let report = file.report, report.isFrom(details.program) {
                crashes.append(
                    Found(run: nil, report: (file, report), lines: LogLines("", process: file.process), date: file.time)
                )
            } else {
                unlink(file.url.path)
            }
        }
        guard let newest = crashes.max(by: { $0.date < $1.date }) else { return nil }
        var offered: Crash?
        for crash in crashes {
            let file = keep(crash, in: folder, yours: machine.yours)
            if crash.date == newest.date, offered == nil {
                offered = describe(crash, file: file, current: details, yours: machine.yours)
            }
        }
        prune(folder)
        return offered
    }

    /// A crash found: the run's file, Swift's report, or both.
    struct Found {
        var run: Run?
        var report: (file: ReportFile, report: Report)?
        var lines: LogLines
        var date: Date
    }

    /// Keeps a crash's files as `Crash-<time>.txt` and `.json`, so it's offered once, to attach to
    /// an issue, and returns the full report's: Swift's, without the memory it captured or the
    /// crashed thread's registers, which can hold what you captured, or else the run's. Of the
    /// run's file, only its header and the lines ``LogLines`` keeps stay, without your home
    /// folder's path or your name, as Reqly's notes and other apps' lines can name what you
    /// captured, opened or browsed. A file that can't be written so, as when the disk is full,
    /// goes, as it was: what the issue says was read from it already. `writing` writes each.
    static func keep(_ crash: Found, in folder: URL, yours: Yours, writing: (Int32, Data) -> Bool = writeAll) -> URL {
        var stem = "\(offered)\(stamp(crash.date))"
        var number = 1
        let taken = { (stem: String) in
            ["txt", "json"].contains {
                FileManager.default.fileExists(atPath: folder.appending(path: "\(stem).\($0)").path)
            }
        }
        while taken(stem) {
            number += 1
            stem = "\(offered)\(stamp(crash.date))-\(number)"
        }
        let run = folder.appending(path: "\(stem).txt")
        let report = folder.appending(path: "\(stem).json")
        var kept: URL?
        if let left = crash.run {
            let text = sanitized(([left.head, ""] + crash.lines.kept).joined(separator: "\n") + "\n", yours: yours)
            if rewrite(left.file, with: Data(text.utf8), as: run, writing: writing) {
                kept = run
            }
        }
        if let file = crash.report?.file {
            if let data = withoutMemory(file.url), rewrite(file.url, with: data, as: report, writing: writing) {
                kept = report
            } else {
                unlink(file.url.path)
            }
        }
        return kept ?? (crash.report == nil ? run : report)
    }

    /// Swift's report at `url`, without its captured memory and its threads' registers, or `nil`
    /// when it can't be read. On one line, as Swift writes it, so it's always smaller than what
    /// Swift wrote, and fits in the room the file it replaces frees on a full disk: laid out, it
    /// takes more.
    private static func withoutMemory(_ url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url),
            var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        object["capturedMemory"] = nil
        object["threads"] = (object["threads"] as? [[String: Any]])?.map { thread in
            var thread = thread
            thread["registers"] = nil
            return thread
        }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Writes `data` over the file at `url`, never through a link, emptying it first, which frees
    /// its room on a full disk, with `writing`, and renames it `kept`, which only you can read.
    /// Whether it did: when it didn't, the file goes.
    private static func rewrite(_ url: URL, with data: Data, as kept: URL, writing: (Int32, Data) -> Bool) -> Bool {
        let fd = open(url.path, O_WRONLY | O_TRUNC | O_CLOEXEC | O_NOFOLLOW)
        var written = false
        if fd >= 0 {
            written = fchmod(fd, 0o600) == 0 && writing(fd, data)
            close(fd)
        }
        guard written, rename(url.path, kept.path) == 0 else {
            unlink(url.path)
            return false
        }
        return true
    }

    /// Writes all of `data` to `fd`. Whether it did.
    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }

    /// Keeps the newest crashes' files only, by their names, which start with their time.
    static func prune(_ folder: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let crashes = names.filter { $0.hasPrefix(offered) && ($0.hasSuffix(".txt") || $0.hasSuffix(".json")) }
        let stems = Set(crashes.map { String($0[..<$0.lastIndex(of: ".")!]) }).sorted(by: >)
        let old = Set(stems.dropFirst(kept))
        for name in crashes where old.contains(String(name[..<name.lastIndex(of: ".")!])) {
            unlink(folder.appending(path: name).path)
        }
    }

    // MARK: - Describing a crash

    /// A crash's facts, in words for an issue, without your home folder's path, or anyone else's,
    /// or your name.
    static func describe(_ crash: Found, file: URL, current: Details, yours: Yours) -> Crash {
        let details = crash.run?.details ?? current
        let report = crash.report?.report
        let lines = crash.lines
        var body = [
            "### What happened",
            "<!-- What were you doing when Reqly quit? For example: I opened a large JSON response. -->",
            "",
            "",
            "### Crash details",
        ]
        let build = report?.images?.first?.buildId.map { ", build \($0)" } ?? ""
        body.append("- Reqly \(details.version)\(build)")
        body.append("- \(details.system.isEmpty ? current.system : details.system)")
        let desktop = [details.desktop, details.libraries].filter { !$0.isEmpty }
        if !desktop.isEmpty {
            body.append("- \(desktop.joined(separator: ", "))")
        }
        let masks = ["arm64", "aarch64"].contains(report?.architecture ?? "")
        if let description = report?.description {
            // Where memory was read or written; for the other kinds, the address is the first
            // frame's, or nothing, from a signal a program sent.
            let isMemory = description == "Bad pointer dereference" || description.hasPrefix("Bus error")
            let place = report?.faultAddress.flatMap(number).map { ", at \(hex(masks ? $0 & addressMask : $0))" }
            body.append("- \(description)\(isMemory ? place ?? "" : "")")
        }
        if !lines.chosen.isEmpty {
            body += ["", "Its log said:", "```"] + lines.chosen + ["```"]
        }
        var count = 0
        if let report, let thread = frameLines(report, masks: masks) {
            body += ["", thread.heading, "```"] + thread.frames + ["```"]
            count = thread.count
        }
        body += ["", "<sub>From \(file.lastPathComponent).</sub>"]
        let kind: String
        if !lines.fatalErrors.isEmpty {
            kind = "Fatal error"
        } else if let glibError = lines.glibError,
            let domain = glibError.firstMatch(of: #/([A-Za-z][\w.]*)-ERROR \*\*/#)?.1
        {
            kind = "\(domain) error"
        } else if let description = report?.description {
            kind = description
        } else {
            kind = lines.programCrashed ?? lines.signal ?? "Reqly quit unexpectedly"
        }
        return Crash(
            file: file, date: crash.date, title: "Crash: \(kind) in Reqly \(details.version)",
            body: body.map { sanitized($0, yours: yours) }.joined(separator: "\n"), frames: count)
    }

    /// The top 16 bits of an arm64 address, which pointer authentication sets in return addresses,
    /// are left out: what's left is the address itself.
    static let addressMask: UInt64 = 0x0000_FFFF_FFFF_FFFF

    /// The crashed thread's heading and its frames, as an issue shows them, with how many frames
    /// it has: each frame's number, its image, where in the image it is and, when Swift named it,
    /// its function, as `1  reqly  +0x1c7868  smokeCrashInCore() + 83`, with the file and line in a
    /// build that has them. Swift's compiler-made thunks are left out, and frames after the 30th.
    static func frameLines(_ report: Report, masks: Bool) -> (heading: String, frames: [String], count: Int)? {
        guard let crashed = report.crashedThread, let frames = crashed.thread.frames, !frames.isEmpty else {
            return nil
        }
        var bases: [String: UInt64] = [:]
        for image in report.images ?? [] {
            if let name = image.name, let base = image.baseAddress.flatMap(number), bases[name] == nil {
                bases[name] = base
            }
        }
        var shown: [String] = []
        for (number, frame) in frames.enumerated() where frame.thunk != true {
            let address = frame.address.flatMap(CrashReports.number).map { masks ? $0 & addressMask : $0 }
            let image = frame.image ?? "?"
            var line = "\(number)  \(image)"
            if let address, let base = bases[image], address >= base {
                line += "  +0x\(String(address - base, radix: 16))"
            } else if let address {
                line += "  \(hex(address))"
            }
            if frame.kind == "asyncResumePoint" {
                line += "  [async]"
            }
            if let name = frame.description, name != "<unknown>", !name.isEmpty {
                line += "  \(name)"
            }
            if let location = frame.sourceLocation, let path = location.file, let row = location.line, row > 0,
                !path.hasPrefix("//<")
            {
                line += " at \(URL(filePath: path).lastPathComponent):\(row)"
            }
            shown.append(line)
        }
        let all = shown.count
        if shown.count > framesShown {
            shown = Array(shown.prefix(framesShown)) + ["… \(all - framesShown) more"]
        }
        let name = crashed.thread.name.map { " \"\($0)\"" } ?? ""
        return ("Thread \(crashed.index)\(name) crashed:", shown, all)
    }

    // MARK: - Issues

    /// A new issue on GitHub, filled in, with every character but letters, digits and `-._~`
    /// encoded, so a `+` stays a `+`. A text too long for a link is cut short, a line at a time,
    /// closing a block of frames it cuts into.
    public static func issueLink(title: String, body: String) -> String {
        let all = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var count = all.count
        while true {
            let kept = all.prefix(count)
            var text = kept.joined(separator: "\n")
            if count < all.count {
                if kept.filter({ $0.hasPrefix("```") }).count % 2 == 1 {
                    text += "\n…\n```"
                }
                text += "\n\n<sub>Cut short to fit in a link.</sub>"
            }
            let link = "\(newIssue)?title=\(encoded(title))&body=\(encoded(text))"
            if link.utf8.count <= linkLimit || count <= 1 {
                return link
            }
            count -= 1
        }
    }

    /// An issue for a problem that isn't a crash, as the menu's Report a Problem… opens, with
    /// which Reqly and on what.
    public static func problemLink(_ details: Details) -> String {
        issueLink(
            title: "",
            body: [
                "### What happened",
                "<!-- What did you do, what did you expect, and what did Reqly do instead? -->",
                "",
                "",
                "### Details",
                "- Reqly \(details.version)",
                "- \(details.system)",
                "- \(details.desktop), \(details.libraries)",
            ].joined(separator: "\n"))
    }

    /// `text` for a link's query, with every byte but the letters, digits and `-._~` encoded.
    static func encoded(_ text: String) -> String {
        var result = ""
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"),
                UInt8(ascii: "~"):
                result.unicodeScalars.append(Unicode.Scalar(byte))
            default:
                result += "%" + String(byte, radix: 16, uppercase: true).leftPadded(to: 2)
            }
        }
        return result
    }

    /// The text without your home folder's path, by any of its paths, which becomes `~` wherever
    /// it is, as on the Mac, with any other folder in /home, /media or /run/media, where a USB
    /// drive is, as `/home/…`, and your name, wherever a folder's name is it or starts with it
    /// and `-`, as `/tmp/…` or `/var/tmp/…-1234`.
    public static func sanitized(_ text: String, yours: Yours) -> String {
        var text = text
        for home in yours.homes {
            text = text.replacingOccurrences(of: home, with: "~")
        }
        text = text.replacing(#/\/(home|media|run\/media)\/[^\/\s"':,)]+/#) { "/\($0.1)/…" }
        for name in yours.names {
            var result = ""
            var rest = text[...]
            while let range = rest.range(of: "/" + name) {
                result += rest[..<range.lowerBound]
                // Where the folder's name goes on, it's another's.
                let goesOn = rest[range.upperBound...].first.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
                result += goesOn ? rest[range] : "/…"
                rest = rest[range.upperBound...]
            }
            text = result + rest
        }
        return text
    }

    // MARK: - Small things

    /// A time in a file's name, as your clock shows it: 20261227-080132.
    static func stamp(_ date: Date) -> String {
        var seconds = time_t(date.timeIntervalSince1970.rounded(.down))
        var parts = tm()
        localtime_r(&seconds, &parts)
        return String(
            format: "%04d%02d%02d-%02d%02d%02d", parts.tm_year + 1900, parts.tm_mon + 1, parts.tm_mday, parts.tm_hour,
            parts.tm_min, parts.tm_sec)
    }

    static let isoTime = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func parseTime(_ text: String) -> Date? {
        (try? isoTime.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }

    /// A number Swift's report writes as hexadecimal, such as 0x0000b3033dad5b44.
    static func number(_ text: String) -> UInt64? {
        text.hasPrefix("0x") ? UInt64(text.dropFirst(2), radix: 16) : nil
    }

    static func hex(_ value: UInt64) -> String {
        "0x" + String(value, radix: 16).leftPadded(to: 16)
    }

    /// Makes the Crashes folder, which only you can open, as the launcher makes it.
    static func makeFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        chmod(folder.path, 0o700)
    }
}

extension String {
    fileprivate func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}
