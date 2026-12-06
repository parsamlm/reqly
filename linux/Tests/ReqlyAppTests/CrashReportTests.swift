import Testing

@testable import ReqlyApp

/// A copy of Reqly's crash, as the self-check reports it: from Swift's report in its log, why it
/// crashed and the crashed thread's frames, rather than the libraries' list the log ends with.
@Suite struct CrashReportTests {
    static func log(
        reason: String = "*** Program crashed: Bad pointer dereference at 0x0000000000000008 ***",
        frames: Int = 3
    ) -> String {
        let crashed = (0..<frames).map { "\($0) [ra] 0x00005555555\($0) in frame\($0)() at /work/Reqly.swift:\($0)" }
        return
            ([
                "Reqly: capturing on port 40123", "", "(ReqlyApp:1): Gtk-CRITICAL **: gtk_widget_get_parent: assertion",
                "", reason, "", "Platform: x86_64 Linux (Ubuntu 24.04.3 LTS)", "", "Thread 0 \"reqly\":",
                "0      0x00007f0000000001 in g_main_context_iteration", "", "Thread 3 \"gmain\" crashed:", "",
            ] + crashed + [
                "", "Thread 4:", "0 0x00007f0000000002 in futex_wait", "", "Registers:", "rax 0x0000000000000000", "",
                "Images (31 omitted):", "",
                "0x00007fbd6e93b000–0x00007fbd6ee110d8 ec5f28a4 libFoundation.so /usr/lib/swift/linux/libFoundation.so",
                "", "Backtrace took 13.68s", "",
            ]).joined(separator: "\n")
    }

    @Test func keepsTheReasonAndTheCrashedThreadsFrames() throws {
        let crash = try #require(CrashReport(log: Self.log()))
        #expect(crash.reason == "*** Program crashed: Bad pointer dereference at 0x0000000000000008 ***")
        #expect(
            crash.before == [
                "Reqly: capturing on port 40123", "(ReqlyApp:1): Gtk-CRITICAL **: gtk_widget_get_parent: assertion",
            ])
        #expect(
            crash.thread == [
                "Thread 3 \"gmain\" crashed:", "0 [ra] 0x000055555550 in frame0() at /work/Reqly.swift:0",
                "1 [ra] 0x000055555551 in frame1() at /work/Reqly.swift:1",
                "2 [ra] 0x000055555552 in frame2() at /work/Reqly.swift:2",
            ])
        #expect(crash.lines.count == 2 + 1 + 4)
    }

    @Test func keepsOnlyTheFirstFrames() throws {
        let crash = try #require(CrashReport(log: Self.log(frames: 60), frames: 40))
        #expect(crash.thread.count == 1 + 40 + 1)
        #expect(crash.thread[40] == "39 [ra] 0x0000555555539 in frame39() at /work/Reqly.swift:39")
        #expect(crash.thread.last == "…")
    }

    @Test func readsTheColoredReason() throws {
        let crash = try #require(CrashReport(log: Self.log(reason: "💣 Program crashed: System trap at 0x00005555")))
        #expect(crash.reason == "💣 Program crashed: System trap at 0x00005555")
        #expect(crash.thread.first == "Thread 3 \"gmain\" crashed:")
    }

    @Test func findsNothingWithoutAReport() {
        #expect(CrashReport(log: "") == nil)
        #expect(CrashReport(log: "Reqly: capturing on port 40123\nBacktrace took 13.68s\n") == nil)
    }

    @Test func keepsTheReasonWithoutAThread() throws {
        let crash = try #require(CrashReport(log: "Fatal error: gone\n*** Program crashed: System trap ***\n"))
        #expect(crash.lines == ["Fatal error: gone", "*** Program crashed: System trap ***"])
    }
}
