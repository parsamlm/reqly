import Foundation

/// Swift's report of a crash, as its backtracer writes it to a copy of Reqly's log: why it
/// crashed, what the log said just before, and the crashed thread's frames, without the other
/// threads, the registers and the libraries' list that follow, which would bury them.
struct CrashReport: Equatable {
    /// The log's last lines before the report, such as Swift's "Fatal error" or GLib's criticals.
    var before: [String]
    /// Why it crashed, such as "*** Program crashed: Bad pointer dereference at 0x0000000000000008 ***".
    var reason: String
    /// The crashed thread's line, such as `Thread 0 "reqly" crashed:`, and its first frames.
    var thread: [String]

    /// The lines, in the log's order, for a part's notes.
    var lines: [String] { before + [reason] + thread }

    /// The last crash's report in `log`, keeping up to `frames` of the crashed thread's frames and
    /// `linesBefore` lines from before it, or `nil` when the log has none.
    init?(log: String, frames: Int = 40, linesBefore: Int = 3) {
        let lines = log.split(separator: "\n", omittingEmptySubsequences: false).map {
            String($0.trimmingCharacters(in: .whitespaces))
        }
        // The reason's line, "*** Program crashed: … ***", or "💣 Program crashed: …" in color.
        guard let start = lines.lastIndex(where: { $0.contains("Program crashed:") }) else { return nil }
        reason = lines[start]
        before = Array(lines[..<start].filter { !$0.isEmpty }.suffix(linesBefore))
        guard let crashed = lines[start...].firstIndex(where: Self.isCrashedThread) else {
            thread = []
            return
        }
        thread = [lines[crashed]]
        var kept = 0
        for line in lines[(crashed + 1)...] {
            if line.isEmpty { continue }
            if Self.endsTheThread(line) { break }
            guard kept < frames else {
                thread.append("…")
                break
            }
            thread.append(line)
            kept += 1
        }
    }

    /// `Thread 0 crashed:` or `Thread 3 "gdbus" crashed:`.
    private static func isCrashedThread(_ line: String) -> Bool {
        line.hasPrefix("Thread ") && line.hasSuffix("crashed:")
    }

    /// The next thread's line, or the registers', the libraries' or the backtracer's own last line.
    private static func endsTheThread(_ line: String) -> Bool {
        (line.hasPrefix("Thread ") && line.hasSuffix(":")) || line.hasPrefix("Registers")
            || line.hasPrefix("Images") || line.hasPrefix("Backtrace took")
    }
}
