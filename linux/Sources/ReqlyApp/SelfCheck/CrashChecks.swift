import AppSetup
import CGtk
import Foundation
import GtkBinding
import LinuxDesktop
import ReqlyBuild

extension SelfCheck {
    /// Crash reports: copies of Reqly that crash on purpose, where `--smoke-crash` says, then one
    /// that offers to report it.
    static let crashParts: [Part] = [
        Part(name: "crash", seconds: 300) { try await $0.checkCrashes() }
    ]

    /// The copy's side of crash, which runs only by name: see ``checkCrashOffer()``.
    static let crashOfferParts: [Part] = [
        Part(name: "crash-offer") { try await $0.checkCrashOffer() }
    ]

    /// How long Swift's report of a crash may take, from the crash to the program's end: the plan
    /// expects 2 to 3 s for the package's program. A development build's backtracer takes 7 s to
    /// read the program, with its debug information, even for the symbols alone.
    private var reportSeconds: Double { Build.current.isPackage ? 3 : 30 }

    /// Each of `--smoke-crash`'s kinds, in a copy of Reqly of its own, with Swift's backtracer set
    /// as the launcher sets it: each must end Reqly with a signal, and leave Swift's report in its
    /// Crashes folder, whose first image is this program and whose crashed thread names the kind's
    /// function, within the time the plan expects; and the run's file, with the run's standard
    /// error. Each report's frames are counted, and where its stack ends is noted, to see whether a
    /// system cuts stacks short, and each crash's files are kept with the pictures. Then a copy
    /// started on the last crash's folder offers to report it: see ``checkCrashOffer()``. Then GLib's
    /// crash with the journal as the standard error: see ``checkJournal(backtracer:)``. Then the
    /// launcher: once with `XDG_STATE_HOME` set, where the crash's report must go in the folder
    /// Reqly reads, and once as plain `reqly`, from a folder whose own `swift-backtrace` must not
    /// run.
    func checkCrashes() async throws {
        let program = ProxyGuard.currentExecutable
        let beside = URL(filePath: program).deletingLastPathComponent().appending(path: "swift-backtrace").path
        let backtracer = FileManager.default.isExecutableFile(atPath: beside) ? beside : nil
        note("\(program), with \(backtracer ?? "the backtracer Swift's runtime finds by itself")")
        var last: CrashedRun?
        for kind in Options.SmokeCrash.allCases {
            let files = try ChildFiles("crash-\(kind.rawValue)", in: scratch)
            try FileManager.default.createDirectory(at: files.crashes, withIntermediateDirectories: true)
            chmod(files.crashes.path, 0o700)
            let setting = Self.backtraceSetting(folder: files.crashes.path, backtracer: backtracer)
            last = try await crash(
                kind, files: files, crashes: files.crashes, environment: ["SWIFT_BACKTRACE": setting])
        }
        if let last {
            try await checkOffer(after: last)
        }
        try await checkJournal(backtracer: backtracer)
        try await checkLauncher()
    }

    /// SWIFT_BACKTRACE as the launcher sets it, for `folder`, with `backtracer` when it names one.
    /// A development build's backtracer reads only the symbols, not the debug information, which
    /// takes it 3 s more: the package's program has none.
    private static func backtraceSetting(folder: String, backtracer: String?) -> String {
        "enable=yes,interactive=no,color=no,format=json,output-to=\(folder)"
            + (backtracer.map { ",swift-backtrace=\($0)" } ?? "")
            + (Build.current.isPackage ? "" : ",symbolicate=fast")
    }

    /// A copy of Reqly that crashed on purpose, and what it left.
    private struct CrashedRun {
        var kind: Options.SmokeCrash
        var files: ChildFiles
        var crashes: URL
        var report: URL
        var runFile: URL
    }

    /// Starts a copy of Reqly that crashes as `kind` says, with `files`, and `arguments`, or else
    /// the files' own, and `environment`, through `program` from `folder` when they're given, with
    /// its standard error going to `standardError`, which it takes, or else a file, and checks
    /// what it left in `crashes`: see ``checkCrashes()``.
    private func crash(
        _ kind: Options.SmokeCrash, files: ChildFiles, crashes: URL, arguments: [String]? = nil,
        environment: [String: String], unsetting: [String] = [], program: String? = nil, folder: String? = nil,
        standardError: Int32? = nil, as name: String? = nil
    ) async throws -> CrashedRun {
        let name = name ?? kind.rawValue
        let child = try ChildRun(
            (arguments ?? files.arguments(logs: false)) + ["--smoke-crash", kind.rawValue, "--port", "0"],
            standardError: standardError == nil ? files.folder.appending(path: "Standard error.txt").path : nil,
            standardErrorDescriptor: standardError,
            environment: environment.merging(["GTK_A11Y": "none"]) { $1 }, unsetting: unsetting, program: program,
            folder: folder)
        defer { child.stop() }
        let started = monotonicMicroseconds()
        let (status, ranOut) = await ended(child, within: 90)
        let ended = Date()
        let seconds = Double(monotonicMicroseconds() - started) / 1_000_000
        let left = (try? FileManager.default.contentsOfDirectory(atPath: crashes.path)) ?? []
        let said = (try? String(contentsOf: files.folder.appending(path: "Standard error.txt"), encoding: .utf8)) ?? ""
        try require(
            !ranOut && status == nil,
            "\(name): Reqly \(ranOut ? "didn't crash in 90 s" : "ended with status \(status ?? 0)"), and left "
                + "\(left) in \(crashes.path): \(said.split(separator: "\n").suffix(5).joined(separator: " | "))")
        // The program's process: the launcher's, which runs it in its place.
        let process = child.identifier
        let runName = try present(
            left.first { $0.hasPrefix("Reqly-") && $0.hasSuffix("-\(process).txt") },
            "\(name): Reqly left no run's file in \(crashes.path), only \(left)")
        let reportName = try present(
            left.first { $0.hasSuffix(".json") && $0.contains("-\(process)-") },
            "\(name): Swift wrote no report in \(crashes.path), only \(left)")
        let runFile = crashes.appending(path: runName)
        let report = crashes.appending(path: reportName)
        let mode = ((try? FileManager.default.attributesOfItem(atPath: crashes.path))?[.posixPermissions] as? Int) ?? 0
        try require(mode & 0o777 == 0o700, "\(name): the Crashes folder's mode is \(String(mode, radix: 8))")

        // The run's file: its header, then the run's standard error, with the crash in it.
        let text = (try? String(contentsOf: runFile, encoding: .utf8)) ?? ""
        try require(
            text.hasPrefix("Reqly \(App.version)\nProgram: \(ProxyGuard.currentExecutable)\nProcess: \(process)\n"),
            "\(name): the run's file starts \(text.prefix(200))")
        let lines = text.split(separator: "\n").map(String.init)
        let crashLine = kind == .glib ? "GLib-ERROR **" : "Fatal error: smokeCrash"
        try require(
            lines.contains { $0.contains(crashLine) } && lines.contains { $0.hasPrefix("*** Signal ") },
            "\(name): the run's file doesn't have “\(crashLine)” and Swift's crash line: \(lines.suffix(6))")
        if kind == .glib {
            try require(
                lines.contains { $0.contains("Gtk-CRITICAL **") }, "\(name): the run's file has no GTK critical")
        }

        // Swift's report, which names the kind's function, from the program's own image.
        let data = try Data(contentsOf: report)
        let read = try JSONDecoder().decode(SwiftReport.self, from: data)
        let image = read.images?.first?.path ?? "none"
        try require(image == ProxyGuard.currentExecutable, "\(name): the report's first image is \(image)")
        let thread = try present(
            read.threads?.first { $0.crashed == true }, "\(name): the report has no crashed thread")
        let frames = thread.frames ?? []
        let function = "smokeCrash" + Self.functionName(kind)
        let named = try present(
            frames.firstIndex { ($0.description ?? "").hasPrefix(function) },
            "\(name): the crashed thread's \(frames.count) frames don't name \(function): "
                + frames.prefix(8).map { "\($0.image ?? "?") \($0.description ?? "?")" }.joined(separator: " | "))
        // From the crash, as the run noted it, to the program's end.
        let crashedAt = lines.first { $0.contains("crashing on purpose") }.flatMap {
            $0.components(separatedBy: " at ").last.flatMap {
                try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0)
            }
        }
        let took = crashedAt.map { ended.timeIntervalSince($0) }
        let bottom = frames.suffix(2).map { "\($0.image ?? "?") \($0.description ?? "?")" }.joined(separator: ", ")
        note(
            "\(name): \(reportName), \(format(took)) s from the crash to the end (Swift's backtracer "
                + "\(format(read.backtraceTime)) s), \(frames.count) frames on thread “\(thread.name ?? "?")”, "
                + "\(function) at frame \(named), down to \(bottom); \(String(format: "%.1f", seconds)) s in all")
        try require(
            (took ?? 0) <= reportSeconds,
            "\(name): Swift's report took \(format(took)) s, more than \(reportSeconds) s")
        // Kept with the pictures, to read.
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        for (file, suffix) in [(report, "report.json"), (runFile, "run.txt")] {
            if let kept = try? picture("crash-\(String(slug))-\(suffix)") {
                try? FileManager.default.removeItem(at: kept)
                try? FileManager.default.copyItem(at: file, to: kept)
            }
        }
        return CrashedRun(kind: kind, files: files, crashes: crashes, report: report, runFile: runFile)
    }

    /// The part of the kind's function's name after `smokeCrash`.
    private static func functionName(_ kind: Options.SmokeCrash) -> String {
        switch kind {
        case .core: "InCore"
        case .mainThread: "OnMainThread"
        case .signal: "InSignal"
        case .idle: "InIdle"
        case .event: "InEvent"
        case .glib: "InGLib"
        }
    }

    private func format(_ seconds: Double?) -> String {
        seconds.map { String(format: "%.2f", $0) } ?? "?"
    }

    /// Waits for `child` to end, at most `seconds`: its exit status, or `nil` when a signal ended
    /// it, and whether it ran out of time.
    private func ended(_ child: ChildRun, within seconds: Int) async -> (Int32?, Bool) {
        let limit = TimeLimit()
        let source = timeout(UInt32(seconds * 1000)) {
            limit.passed = true
            child.stop()
            return false
        }
        let status = await child.wait()
        if !limit.passed {
            g_source_remove(source)
        }
        return (status, limit.passed)
    }

    /// A copy started on the crashed run's Crashes folder, with settings of its own, as the next
    /// launch: it offers to report the crash, and its part says what the offer says: see
    /// ``checkCrashOffer()``.
    private func checkOffer(after crashed: CrashedRun) async throws {
        let lines = try await runInCopy(["crash-offer"], options: ["--crash-reports-folder", crashed.crashes.path])
        for line in lines {
            note("the next launch: \(line.trimmingCharacters(in: .whitespaces))")
        }
    }

    /// The offer, in the copy that ``checkOffer(after:)`` starts, after a crash in GLib: its
    /// heading and text, and what the issue says, which has the crash's log lines and the kind's
    /// function, and no Reqly note or home folder; its link, under 7,500 bytes, strictly encoded;
    /// Copy Details, which copies it, Show in Files and Report on GitHub…, which a test run only
    /// notes, and which closes it. Then the crash's files are kept, renamed, without the run's
    /// others, and your settings say when Reqly looked.
    func checkCrashOffer() async throws {
        try await until("the offer to report the crash", seconds: 30) { CrashOffer.current != nil }
        let offer = try present(CrashOffer.current, "the offer closed")
        await settle()
        let heading = string(adw_alert_dialog_get_heading(cast(offer.alert))) ?? ""
        let text = string(adw_alert_dialog_get_body(cast(offer.alert))) ?? ""
        try require(heading == CrashOffer.heading, "the offer's heading is “\(heading)”")
        try require(text == CrashOffer.body(offer.crash.date), "the offer says “\(text)”")
        let crash = offer.crash
        note("“\(heading)”: “\(text)”")
        note(
            "\(crash.title) · \(crash.body.split(separator: "\n").count) lines · \(crash.frames) frames · "
                + "the issue's link \(crash.link.utf8.count) bytes · the full report \(crash.file.lastPathComponent)")
        for line in crash.body.split(separator: "\n", omittingEmptySubsequences: false) {
            note("  | \(line)")
        }
        try require(
            crash.title == "Crash: GLib error in Reqly \(App.version)", "the issue's title is “\(crash.title)”")
        for expected in ["smokeCrashInGLib", "Gtk-CRITICAL **", "GLib-ERROR **", "- Reqly \(App.version), build "] {
            try require(crash.body.contains(expected), "the issue doesn't have “\(expected)”")
        }
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        try require(!crash.body.contains("Reqly: ") && !crash.body.contains(home), "the issue has a note or \(home)")
        let link = crash.link
        let start = CrashReports.newIssue + "?title=Crash%3A%20GLib%20error%20in%20Reqly%20"
        try require(link.hasPrefix(start) && link.utf8.count <= 7_500, "the issue's link is \(link.prefix(120))…")
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~%")
        let query = link.dropFirst(CrashReports.newIssue.count + 1)
        let values = query.split(separator: "&").map { $0.split(separator: "=", maxSplits: 1).last ?? "" }
        try require(
            values.allSatisfy { $0.allSatisfy(allowed.contains) }, "the issue's link has characters it should encode")
        let body = query.components(separatedBy: "&body=").last?.removingPercentEncoding ?? ""
        try require(body == crash.body, "the issue's link doesn't have its text, or cuts it short")

        // Copy Details, then Show in Files and Report on GitHub…, which are only noted.
        // A button that's activated says it's clicked a moment later, as it shows the press.
        gtk_widget_activate(offer.copyButton)
        let copied = { string(gtk_button_get_label(cast(offer.copyButton))) ?? "" }
        try await until("Copy Details to say it copied") { copied() == CrashOffer.copied }
        let clipboard = clipboardText(of: offer.copyButton)
        try require(clipboard == crash.body, "Copy Details copied \(clipboard.prefix(60))")
        let tooltip = string(gtk_widget_get_tooltip_text(offer.showButton)) ?? ""
        try require(tooltip == CrashOffer.showHelp, "Show in Files' tooltip is “\(tooltip)”")
        gtk_widget_activate(offer.showButton)
        try await until("Show in Files to be noted") { Links.opened.last == crash.file.path }
        let report = try present(
            button(saying: CrashOffer.report, under: offer.alert), "the offer has no Report on GitHub…")
        gtk_widget_activate(report)
        try await until("Report on GitHub… to be noted, and the offer to close", seconds: 10) {
            Links.opened.last == link && CrashOffer.current == nil
        }
        note("Copy Details copied it, Show in Files and Report on GitHub… were noted, and the offer closed")

        // The crash's files, renamed, and nothing else of its run.
        let folder = model.folders.crashReportsFolder
        let left = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        let own = "-\(getpid()).txt"
        let kept = left.filter { !($0.hasPrefix("Reqly-") && $0.hasSuffix(own)) }
        let stem = crash.file.deletingPathExtension().lastPathComponent
        try require(
            kept == ["\(stem).json", "\(stem).txt"] && crash.file.pathExtension == "json",
            "the Crashes folder has \(left), and the offer's report is \(crash.file.lastPathComponent)")
        let saved = (try? Data(contentsOf: crash.file)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        try require(
            (saved as? [String: Any]).map { $0["threads"] != nil && $0["capturedMemory"] == nil } ?? false,
            "the kept report isn't Swift's, without its captured memory")
        try require(
            model.settings.crashReportsCheckedAt != nil, "your settings don't say when Reqly looked for crashes")
        note("kept: \(kept.joined(separator: ", ")), and your settings say when Reqly looked")
    }

    /// The text `widget`'s clipboard holds, as Reqly set it.
    private func clipboardText(of widget: Widget) -> String {
        guard let provider = gdk_clipboard_get_content(gtk_widget_get_clipboard(widget)) else { return "" }
        var value = GValue()
        g_value_init(&value, g_type_from_name("gchararray"))
        defer { g_value_unset(&value) }
        guard gdk_content_provider_get_value(provider, &value, nil) != 0 else { return "" }
        return string(g_value_get_string(&value)) ?? ""
    }

    /// GLib's crash once more, as a desktop's launch starts Reqly, with a stand-in for the systemd
    /// journal as its standard error, and GTK's settings.ini asking for the dark style the old way,
    /// so libadwaita warns as it starts, before the run's file takes the standard error. GLib's
    /// writer then takes the standard error for the journal's, for good, and the stand-in must get
    /// that warning, and the run's file GTK's critical and GLib's error after it. GLib's journal is
    /// at fixed paths, in /run/systemd/journal, so this runs only where that's a folder this account
    /// may write in, with no journal in it, as CI makes it for the self-check; not on a desktop.
    private func checkJournal(backtracer: String?) async throws {
        let journal = "/run/systemd/journal"
        let paths = (socket: "\(journal)/socket", stream: "\(journal)/stdout")
        var folder = stat()
        guard stat(journal, &folder) == 0, folder.st_mode & S_IFMT == S_IFDIR, access(journal, W_OK) == 0,
            !FileManager.default.fileExists(atPath: paths.socket), !FileManager.default.fileExists(atPath: paths.stream)
        else {
            note(
                "GLib's crash with the journal as its standard error: not checked, as \(journal) isn't a folder this "
                    + "account may write in, with no journal in it")
            return
        }
        // The journal's two sockets: for GLib's messages, and for a program's standard error.
        let messages = Self.unixSocket(Int32(SOCK_DGRAM.rawValue) | Int32(SOCK_NONBLOCK.rawValue), at: paths.socket)
        let stream = Self.unixSocket(Int32(SOCK_STREAM.rawValue), at: paths.stream)
        defer {
            for (fd, path) in [(messages, paths.socket), (stream, paths.stream)] where fd >= 0 {
                close(fd)
                unlink(path)
            }
        }
        try require(messages >= 0 && stream >= 0 && listen(stream, 1) == 0, "couldn't make the journal's stand-in")
        let standardError = Self.unixSocket(Int32(SOCK_STREAM.rawValue), connectingTo: paths.stream)
        try require(
            standardError >= 0, "couldn't connect to the journal's stand-in: \(String(cString: strerror(errno)))")

        let files = try ChildFiles("crash-journal", in: scratch)
        try FileManager.default.createDirectory(at: files.crashes, withIntermediateDirectories: true)
        chmod(files.crashes.path, 0o700)
        let config = files.folder.appending(path: "config")
        let settings = config.appending(path: "gtk-4.0/settings.ini")
        try FileManager.default.createDirectory(
            at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[Settings]\ngtk-application-prefer-dark-theme=true\n".utf8).write(to: settings)
        // What GLib sends the journal, each message as the journal's fields, one to a line, read as
        // it comes: a socket of a container's own holds only 10 messages, and GLib then waits.
        let sent = Box(Messages())
        let reading = timeout(20) {
            sent.value.read(messages)
            return true
        }
        defer { g_source_remove(reading) }
        let setting = Self.backtraceSetting(folder: files.crashes.path, backtracer: backtracer)
        let crashed = try await crash(
            .glib, files: files, crashes: files.crashes,
            environment: ["SWIFT_BACKTRACE": setting, "XDG_CONFIG_HOME": config.path], standardError: standardError,
            as: "GLib's crash with the journal as its standard error")
        sent.value.read(messages)
        let warning = try present(
            sent.value.texts.first { $0.contains("gtk-application-prefer-dark-theme") },
            "the journal's stand-in didn't get libadwaita's warning as Reqly started, so GLib didn't take the "
                + "standard error for the journal's: it got \(sent.value.texts)")
        note(
            "GLib's crash with the journal as its standard error: the journal got \(sent.value.texts.count) "
                + "message(s) as Reqly started, “\(warning.prefix(80))…”, and \(crashed.runFile.lastPathComponent) "
                + "GLib's after them")
    }

    /// The messages GLib sent the journal's stand-in: their text.
    private final class Messages {
        var texts: [String] = []

        /// Reads what's waiting at `fd`.
        func read(_ fd: Int32) {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = recv(fd, &buffer, buffer.count, Int32(MSG_DONTWAIT))
                guard count > 0 else { return }
                let fields = String(decoding: buffer[..<count], as: UTF8.self).split(separator: "\n")
                texts.append(fields.first { $0.hasPrefix("MESSAGE=") }.map { String($0.dropFirst(8)) } ?? "")
            }
        }
    }

    /// A Unix socket of `type`, bound at `path`, or -1.
    private static func unixSocket(_ type: Int32, at path: String) -> Int32 {
        let fd = socket(AF_UNIX, type | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard fd >= 0 else { return -1 }
        guard withAddress(path, { bind(fd, $0, $1) }) == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    /// A Unix socket of `type`, connected to the one at `path`, or -1.
    private static func unixSocket(_ type: Int32, connectingTo path: String) -> Int32 {
        let fd = socket(AF_UNIX, type | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard fd >= 0 else { return -1 }
        guard withAddress(path, { connect(fd, $0, $1) }) == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    /// Calls `body` with the Unix socket address of `path`.
    private static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// The launcher, as the package installs it, /usr/bin/reqly, or for any other build, a copy of
    /// linux/packaging/reqly that starts this program, with the backtracer Swift's toolchain has,
    /// reading only the symbols, and this build's folder: first with `XDG_STATE_HOME` set, where
    /// the report must go in the folder Reqly itself reads, and where Reqly makes its run's file,
    /// then started as plain `reqly` from another folder, which holds a `swift-backtrace` of its
    /// own, and must not run it.
    private func checkLauncher() async throws {
        let program = ProxyGuard.currentExecutable
        let own = Build.current.folderName
        let launcher: String
        var bin: String?
        if program == "/usr/lib/reqly/reqly", FileManager.default.isExecutableFile(atPath: "/usr/bin/reqly") {
            launcher = "/usr/bin/reqly"
        } else {
            let folder = try scratchFolder("launcher")
            var text = try String(contentsOf: Self.checkoutFile("linux/packaging/reqly"), encoding: .utf8)
            let toolchains = "/usr/libexec/swift/linux/swift-backtrace"
            for (from, to) in [
                ("exec /usr/lib/reqly/reqly ", "exec \(program) "), ("/reqly/Crashes", "/\(own)/Crashes"),
                ("swift-backtrace=/usr/lib/reqly/swift-backtrace", "swift-backtrace=\(toolchains),symbolicate=fast"),
            ] {
                try require(text.contains(from), "linux/packaging/reqly has no “\(from)”")
                text = text.replacingOccurrences(of: from, with: to)
            }
            let file = folder.appending(path: "reqly")
            try Data(text.utf8).write(to: file)
            chmod(file.path, 0o755)
            launcher = file.path
            bin = folder.path
        }

        let set = try ChildFiles("crash-launcher", in: scratch)
        let state = set.folder.appending(path: "state")
        let setFolder = state.appending(path: "\(own)/Crashes")
        let first = try await crash(
            .core, files: set, crashes: setFolder, arguments: set.arguments(logs: false, namesCrashes: false),
            environment: ["XDG_STATE_HOME": state.path], program: launcher, as: "the launcher with XDG_STATE_HOME")
        note(
            "the launcher, \(launcher), with XDG_STATE_HOME set: \(first.report.lastPathComponent) and the run's "
                + "file in \(setFolder.path)")

        let plain = try ChildFiles("crash-plain", in: scratch)
        let home = plain.folder.appending(path: "home")
        let plainFolder = home.appending(path: ".local/state/\(own)/Crashes")
        let elsewhere = plain.folder.appending(path: "elsewhere")
        let marker = plain.folder.appending(path: "The folder's backtracer ran")
        let decoy = "#!/bin/sh\necho \"$0\" > '\(marker.path)'\nexit 1\n"
        for path in ["swift-backtrace", "libexec/swift/linux/swift-backtrace", "bin/swift-backtrace"] {
            let file = elsewhere.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(decoy.utf8).write(to: file)
            chmod(file.path, 0o755)
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let second = try await crash(
            .core, files: plain, crashes: plainFolder, arguments: plain.arguments(logs: false, namesCrashes: false),
            environment: ["HOME": home.path, "PATH": bin.map { "\($0):\(path)" } ?? path],
            unsetting: ["XDG_STATE_HOME"], program: "reqly", folder: elsewhere.path,
            as: "plain reqly from another folder")
        try require(
            !FileManager.default.fileExists(atPath: marker.path),
            "plain reqly ran \((try? String(contentsOf: marker, encoding: .utf8)) ?? "the folder's swift-backtrace")")
        note(
            "plain reqly, from \(elsewhere.lastPathComponent), with XDG_STATE_HOME unset: "
                + "\(second.report.lastPathComponent) in \(plainFolder.path), and the folder's own "
                + "swift-backtrace didn't run")
    }
}

/// Swift's report of a crash, in its JSON, as far as the crash part reads it.
private struct SwiftReport: Decodable {
    var threads: [Thread]?
    var images: [Image]?
    var backtraceTime: Double?

    struct Thread: Decodable {
        var name: String?
        var crashed: Bool?
        var frames: [Frame]?
    }

    struct Frame: Decodable {
        var description: String?
        var image: String?
    }

    struct Image: Decodable {
        var path: String?
    }
}
