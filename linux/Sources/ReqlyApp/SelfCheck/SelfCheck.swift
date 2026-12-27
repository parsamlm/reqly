import AppSetup
import CGtk
import CoreInterface
import Foundation
import GtkBinding
import LinuxSystem

/// The self-check, `--smoke <report>`: runs its parts one after another on the main loop, each
/// within its time limit, or only the ones `--smoke-parts` names, which may be ones that run only
/// by name, such as `speed`, and writes PASS or FAIL for each to the report, with what it found.
/// Then Reqly quits, with status 0 when every part passed and 1 when any failed.
/// linux/scripts/app.sh's `self-check` runs it headless, with stand-ins for your settings.
///
/// Each feature lists its own parts, in a file of its own beside this one; ``parts`` puts the
/// lists in order.
@MainActor
final class SelfCheck {
    /// One check, by name.
    struct Part {
        var name: String
        /// How long it may take before it fails, in seconds.
        var seconds = 30
        var run: @MainActor (SelfCheck) async throws -> Void
    }

    /// Why a part failed.
    struct Failure: Error, CustomStringConvertible {
        var description: String

        init(_ description: String) {
            self.description = description
        }
    }

    /// Every part, in the order they run. Step 5's parts each have a list of their own: files,
    /// open-files, composer and resend (opening, saving and sending); breakpoints, rules and
    /// slow-network; scripts; connections and protobuf; devices and emulators; messages, welcome
    /// and frame. Step 6's Your Android App…, android-app, follows the emulators', build, the
    /// names and folders of the build this is, the window's, tray, the notification area's icon,
    /// the frame's, and updates, the update check, the tray's.
    static var parts: [Part] {
        windowParts + buildParts + captureParts + httpsParts + findParts + toolParts + trafficParts + detailsParts
            + bodyParts + inspectParts + filesParts + composerParts + resendParts + breakpointsParts + rulesParts
            + scriptsParts + slowNetworkParts + connectionsParts + protobufParts + devicesParts + emulatorsParts
            + androidAppParts + messagesParts + welcomeParts + frameParts + trayParts + updatesParts + openFilesParts
            + crashParts
    }

    /// Parts that run only when `--smoke-parts` names them, never in the whole self-check.
    static var partsByName: [Part] {
        speedParts + notificationProbeParts + toastSlidesParts + standInParts + emulatorsStandInParts + trayCopyParts
            + crashOfferParts
    }

    let app: App
    let report: URL
    private let names: [String]?
    private var output: FileHandle?
    /// What the part found so far.
    private var notes: [String] = []
    /// What the part waits for now, for the line a part that runs out of time writes.
    private var waitingFor: String?
    /// When the part runs out of time, in monotonic microseconds.
    private var deadline = 0
    /// How many frames the window has painted, and when it painted the latest.
    private var paints = 0
    private var lastPaint = 0
    /// Whether the report is written, and who waits for it, such as quitting.
    private var isFinished = false
    private var waitingForTheReport: [CheckedContinuation<Void, Never>] = []

    init(app: App, report: URL, names: [String]?) {
        self.app = app
        self.report = report
        self.names = names
    }

    /// The live window. A run started with files has none until it shows.
    var window: MainWindow { app.liveWindow! }
    var model: AppModel { app.model }
    /// The files' windows, in the order they opened.
    var fileWindows: [MainWindow] { app.fileWindows }

    /// The windows of `type` that belong to the live window, such as the Rules window or the
    /// composers, in the order they opened.
    func secondaries<Window: SecondaryWindow>(_ type: Window.Type) -> [Window] {
        app.secondaries.compactMap { $0 as? Window }
    }

    /// Whether `window` belongs to `owner`, as the live window's windows do, and the script editor
    /// to the Rules window, without being transient for it or anything else, which would keep it
    /// above `owner` as `owner` comes forward.
    func belongs(_ window: Widget, to owner: Widget) -> Bool {
        app.owners[window] == owner && gtk_window_get_transient_for(cast(window)) == nil
    }
    /// The window whose frames ``settle()`` and ``atFrameEnd(_:)`` count: the live window, or the
    /// first file's in a run started with files.
    private var paintedWindow: MainWindow? { app.liveWindow ?? app.fileWindows.first }

    /// Why the self-check can't run with `options`, or `nil` when it can. Its parts change what
    /// they find, such as the files in your applications folder and the clipboard, so it runs
    /// only as linux/scripts/self-check.sh runs it: with a stand-in for each of your settings it
    /// could change, and with your home and XDG folders in the report's folder, a scratch folder.
    nonisolated static func refusal(
        options: Options, report: URL, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let missing = [
            ("--proxy-settings-stand-in", options.proxySettingsStandIn), ("--root-stand-in", options.rootStandIn),
            ("--secrets-stand-in", options.secretsStandIn),
        ].filter { $0.1 == nil }.map(\.0)
        guard missing.isEmpty else {
            return "The self-check needs \(missing.joined(separator: ", ")), so it changes nothing of yours. Run it "
                + "with linux/scripts/self-check.sh."
        }
        let scratch = report.deletingLastPathComponent().standardizedFileURL.path + "/"
        let folders = LinuxFolders(environment: environment)
        let outside = [
            ("HOME", environment["HOME"] ?? NSHomeDirectory()), ("XDG_CONFIG_HOME", folders.config.path),
            ("XDG_DATA_HOME", folders.data.path), ("XDG_STATE_HOME", folders.state.path),
        ].filter { !URL(filePath: $0.1).standardizedFileURL.path.hasPrefix(scratch) }.map(\.0)
        guard outside.isEmpty else {
            return "The self-check runs only with \(outside.joined(separator: ", ")) in the report's folder, "
                + "\(scratch), so it changes nothing of yours. Run it with linux/scripts/self-check.sh."
        }
        return nil
    }

    // MARK: - Running

    func run() async {
        try? FileManager.default.createDirectory(
            at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: report.path, contents: nil),
            let output = FileHandle(forWritingAtPath: report.path)
        else {
            AppLog.write("couldn't write the self-check's report to \(report.path)")
            app.exitStatus = 1
            finish()
            app.quit()
            return
        }
        self.output = output
        if let window = paintedWindow?.window, let clock = gtk_widget_get_frame_clock(window) {
            connect(clock, "after-paint") { [weak self] in
                self?.paints += 1
                self?.lastPaint = monotonicMicroseconds()
            }
        }
        let display = gdk_display_get_default().map { typeName(raw($0)) } ?? "no display"
        let libraries = "GTK \(LibraryVersion.gtk), libadwaita \(LibraryVersion.adwaita)"
        say("Reqly \(App.version), \(App.id), \(libraries), \(display)")
        let named = Self.parts + Self.partsByName
        let chosen: [(name: String, part: Part?)] =
            names.map { names in names.map { name in (name, named.first { $0.name == name }) } }
            ?? Self.parts.map { ($0.name, $0) }
        var passed = 0
        for (name, part) in chosen {
            guard let part else {
                say("FAIL \(name): there's no such part")
                continue
            }
            let started = monotonicMicroseconds()
            let failure = await outcome(of: part)
            let seconds = String(format: "%.1f", Double(monotonicMicroseconds() - started) / 1_000_000)
            if let failure {
                say("FAIL \(name) (\(seconds) s): \(failure)")
            } else {
                say("PASS \(name) (\(seconds) s)")
                passed += 1
            }
            for note in notes {
                say("    \(note)")
            }
        }
        say("\(passed) of \(chosen.count) parts passed")
        try? output.close()
        app.exitStatus = passed == chosen.count ? 0 : 1
        finish()
        app.quit()
    }

    /// The report is written: quitting, which a part may have started, can end Reqly.
    private func finish() {
        isFinished = true
        for waiting in waitingForTheReport {
            waiting.resume()
        }
        waitingForTheReport = []
    }

    /// Returns once the report is written.
    func finished() async {
        guard !isFinished else { return }
        await withCheckedContinuation { waitingForTheReport.append($0) }
    }

    /// Runs a part, and says why it failed, or `nil` when it passed.
    private func outcome(of part: Part) async -> String? {
        notes = []
        waitingFor = nil
        deadline = monotonicMicroseconds() + part.seconds * 1_000_000
        let result = Outcome()
        let running = Task {
            do {
                try await part.run(self)
                result.give(nil)
            } catch {
                result.give("\(error)")
            }
        }
        let limit = timeout(UInt32(part.seconds * 1000)) { [weak self] in
            result.limitPassed = true
            running.cancel()
            let waiting = self?.waitingFor.map { ", waiting for \($0)" } ?? ""
            result.give("gave up after \(part.seconds) s\(waiting)")
            return false
        }
        let failure = await result.failure()
        if !result.limitPassed {
            g_source_remove(limit)
        }
        return failure
    }

    private func say(_ line: String) {
        output?.write(Data((line + "\n").utf8))
    }

    // MARK: - What parts use

    /// The self-check's scratch folder, which self-check.sh deletes.
    var scratch: URL { report.deletingLastPathComponent() }

    /// A file in the checkout self-check.sh runs from, `$REQLY_CHECKOUT`, such as a script or a
    /// saved session a part uses.
    static func checkoutFile(_ path: String) throws -> URL {
        guard let checkout = ProcessInfo.processInfo.environment["REQLY_CHECKOUT"] else {
            throw Failure("there's no checkout to find \(path) in: run the self-check with self-check.sh")
        }
        let file = URL(filePath: checkout, directoryHint: .isDirectory).appending(path: path)
        guard FileManager.default.fileExists(atPath: file.path) else { throw Failure("the checkout has no \(path)") }
        return file
    }

    /// A new folder in the scratch folder.
    func scratchFolder(_ name: String) throws -> URL {
        let folder = scratch.appending(path: "\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Notes what the part found, for the report.
    func note(_ line: String) {
        notes.append(line)
    }

    /// `value`, or the part fails, saying `failure`.
    func present<Value>(_ value: Value?, _ failure: @autoclosure () -> String) throws -> Value {
        guard let value else { throw Failure(failure()) }
        return value
    }

    /// Fails the part, saying `failure`, unless `condition` holds.
    func require(_ condition: Bool, _ failure: @autoclosure () -> String) throws {
        if !condition {
            throw Failure(failure())
        }
    }

    /// Waits until `condition` holds, looking every 10 ms, for at most `seconds`, or as long as
    /// the part has left.
    func until(_ what: String, seconds: Int? = nil, _ condition: () -> Bool) async throws {
        waitingFor = what
        defer { waitingFor = nil }
        let limit = min(deadline, seconds.map { monotonicMicroseconds() + $0 * 1_000_000 } ?? deadline)
        while !condition() {
            if Task.isCancelled || monotonicMicroseconds() >= limit {
                throw Failure("gave up waiting for \(what)")
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Waits for the window to settle, as a dialog's opening ends: for its next frame, then for
    /// 300 ms with none. At most 5 s.
    func settle() async {
        let start = monotonicMicroseconds()
        let paintsBefore = paints
        while monotonicMicroseconds() - start < 5_000_000 {
            let now = monotonicMicroseconds()
            if paints > paintsBefore || now - start > 1_000_000, now - lastPaint >= 300_000 {
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Waits for `window`, such as a composer or the Rules window, to settle, as ``settle()`` does
    /// for the live window: for its next frame, then for 300 ms with none. At most 5 s.
    func settle(_ window: Widget) async {
        guard let clock = gtk_widget_get_frame_clock(window) else {
            try? await Task.sleep(for: .milliseconds(300))
            return
        }
        let frames = FrameCount()
        let handler = connect(clock, "after-paint") {
            frames.count += 1
            frames.last = monotonicMicroseconds()
        }
        defer { g_signal_handler_disconnect(raw(clock), handler) }
        gtk_widget_queue_draw(window)
        let start = monotonicMicroseconds()
        while monotonicMicroseconds() - start < 5_000_000 {
            let now = monotonicMicroseconds()
            if frames.count > 0 || now - start > 1_000_000, now - max(frames.last, start) >= 300_000 {
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Runs `body` once, as the window's next frame ends, once it's drawn: as far as can be from the
    /// frame after, which lays out what `body` shows.
    func atFrameEnd(_ body: @escaping @MainActor () -> Void) {
        guard let window = paintedWindow?.window, let clock = gtk_widget_get_frame_clock(window) else { return }
        let handler = SignalHandler()
        handler.id = connect(clock, "after-paint") {
            g_signal_handler_disconnect(raw(clock), handler.id)
            body()
        }
        gtk_widget_queue_draw(window)
    }

    /// The live session, once it's open.
    func session() async throws -> SessionHost {
        try await until("the session to open") { model.session != nil || model.problem != nil }
        guard let session = model.session else { throw Failure(model.problem ?? "the session didn't open") }
        return session
    }

    /// Runs one of the app's actions, as its menu entry does.
    func activate(_ action: String) {
        g_action_group_activate_action(cast(app.application), action, nil)
    }
}

/// How many frames a window has painted, and when it painted the latest.
@MainActor
private final class FrameCount {
    var count = 0
    var last = 0
}

/// A signal handler's ID, for a handler that disconnects itself.
@MainActor
private final class SignalHandler {
    var id: UInt = 0
}

/// How a part went: passed, or why it failed, from the part or from its time limit, whichever
/// says first.
@MainActor
private final class Outcome {
    private var given: String??
    private var waiting: CheckedContinuation<String?, Never>?
    /// Whether the part's time limit has passed, and its source has gone.
    var limitPassed = false

    func give(_ failure: String?) {
        guard given == nil else { return }
        given = failure
        waiting?.resume(returning: failure)
        waiting = nil
    }

    func failure() async -> String? {
        if let given {
            return given
        }
        return await withCheckedContinuation { waiting = $0 }
    }
}
