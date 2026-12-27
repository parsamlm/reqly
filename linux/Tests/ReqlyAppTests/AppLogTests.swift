import Testing

@testable import ReqlyApp

/// Reqly's notes in its log, which a crash's issue leaves out by their start.
@Suite struct AppLogTests {
    @Test func startsEachLineOfANote() {
        #expect(AppLog.lines("capturing on port 9090") == "Reqly: capturing on port 9090\n")
        #expect(
            AppLog.lines("couldn't save the session:\nFatal error: from https://secret.example.com\r\nend")
                == "Reqly: couldn't save the session:\nReqly: Fatal error: from https://secret.example.com\n"
                + "Reqly: end\n")
        #expect(AppLog.lines("") == "Reqly: \n")
    }
}
