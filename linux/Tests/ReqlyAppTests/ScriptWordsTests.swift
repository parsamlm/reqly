import Foundation
import Presentation
import ReqlyModel
import Testing

@testable import ReqlyApp

@Suite struct ScriptWordsTests {
    /// The examples as the Mac's Examples menu titles them, every one the core has.
    @Test func titlesTheExamples() {
        #expect(
            ScriptExamples.all.map(\.title) == [
                "Add a Header to Requests", "Change a JSON Response", "Answer Without the Server",
                "Send Requests to Another Server", "Remember a Token From a Sign-In", "Log What Passes",
            ])
        // An example names a script only while Name is blank.
        let example = ScriptExamples.all[0]
        #expect(ScriptWords.use(example, name: "  ") == (example.code, "Add a Header to Requests"))
        #expect(ScriptWords.use(example, name: "Mine") == (example.code, "Mine"))
    }

    /// The line under the code: the syntax's problem first, the draft's, then the check's state.
    @Test func saysWhatTheCheckFound() {
        #expect(ScriptWords.title(isNew: true) == "New Script")
        #expect(ScriptWords.title(isNew: false) == "Edit Script")
        #expect(
            ScriptWords.checkLine(
                syntaxProblem: "SyntaxError: unexpected token, on line 3.", draftProblem: "x",
                isChecking: true) == "SyntaxError: unexpected token, on line 3.")
        #expect(
            ScriptWords.checkLine(
                syntaxProblem: nil, draftProblem: "Write an onRequest or onResponse function.",
                isChecking: false) == "Write an onRequest or onResponse function.")
        #expect(ScriptWords.checkLine(syntaxProblem: nil, draftProblem: nil, isChecking: true) == "Checking…")
        #expect(ScriptWords.checkLine(syntaxProblem: nil, draftProblem: nil, isChecking: false) == "No problems")
    }

    /// The match count stops at 50, as the requests offered do, as on the Mac.
    @Test func countsMatchesUpTo50() {
        let locale = Locale(identifier: "en_US")
        #expect(ScriptWords.matchCount(0, locale: locale) == "Matches no requests captured so far")
        #expect(ScriptWords.matchCount(1, locale: locale) == "Matches 1 request captured so far")
        #expect(ScriptWords.matchCount(49, locale: locale) == "Matches 49 requests captured so far")
        #expect(ScriptWords.matchCount(50, locale: locale) == "Matches 50 or more requests captured so far")
    }

    /// Try It's words, and up to six lines of what a script logged.
    @Test func showsWhatTryItFound() {
        #expect(ScriptWords.partName(.request) == "onRequest")
        #expect(ScriptWords.partName(.response) == "onResponse")
        #expect(ScriptWords.shownLogs(["one", "two"]) == "one\ntwo")
        #expect(ScriptWords.shownLogs(["1\n2", "3", "4", "5", "6"]) == "1\n2\n3\n4\n5\n6")
        #expect(ScriptWords.shownLogs((1...8).map(String.init)) == "1\n2\n3\n4\n5\n6…")
        #expect(
            ScriptWords.beforeTrying
                == "Runs the script on a request captured earlier, and shows what it would change. Nothing is sent.")
        #expect(ScriptWords.requestGone == "The request isn't there anymore.")
    }

    /// A line a script logged, however long, shows its first 500 characters and "…", as laying
    /// out a whole body would hold the window up; a long error too.
    @Test func cutsLongLogLinesShort() {
        let long = String(repeating: "x", count: 200_000)
        #expect(ScriptWords.shownLogs([long]) == String(repeating: "x", count: 500) + "…")
        let fits = String(repeating: "y", count: 500)
        #expect(ScriptWords.shownLogs([fits]) == fits)
        // Long lines and more than six: six lines, each cut short, the sixth's "…" saying so.
        let many = ScriptWords.shownLogs(Array(repeating: long, count: 8) + ["\(long)\n\(long)"])
        let lines = many.split(separator: "\n")
        #expect(lines.count == 6)
        #expect(lines.allSatisfy { $0.count == 501 && $0.hasSuffix("…") && !$0.hasSuffix("……") })
        // A log of 200,000 lines stops at six.
        let tall = (1...200_000).map(String.init).joined(separator: "\n")
        #expect(ScriptWords.shownLogs([tall]) == "1\n2\n3\n4\n5\n6…")
        #expect(ScriptWords.shownLogs(["1\n2\n3\n4\n5\n6\n7", "8"]) == "1\n2\n3\n4\n5\n6…")
        #expect(ScriptWords.shownDetail("Failed: Error: " + long).count == 501)
        #expect(ScriptWords.shownDetail("Changed 1 header.") == "Changed 1 header.")
    }

    /// The Script Reference, the Mac's, entry by entry.
    @Test func explainsWhatScriptsCanUse() {
        #expect(
            ScriptWords.reference.map(\.name) == [
                "onRequest(request)", "onResponse(response, request)", "request.json, response.json", "headers",
                "shared", "console.log", "atob, btoa",
            ])
        #expect(
            ScriptWords.reference[3].text.hasSuffix("Go through them with forEach or for…of. Names match in any case."))
        #expect(ScriptWords.referenceNote.hasPrefix("Each run has 1 second, and can't reach files or the network."))
    }

    /// The find bar's count.
    @Test func countsWhatFindFound() {
        let locale = Locale(identifier: "en_US")
        #expect(ScriptWords.found(position: 0, count: -1, locale: locale) == "")
        #expect(ScriptWords.found(position: 0, count: 0, locale: locale) == "Not found")
        #expect(ScriptWords.found(position: 2, count: 3, locale: locale) == "2 of 3")
        #expect(ScriptWords.found(position: 0, count: 1, locale: locale) == "1 match")
        #expect(ScriptWords.found(position: 0, count: 1200, locale: locale) == "1,200 matches")
    }

    /// The window opens at the Mac's size, but within the screen, and never smaller than GNOME's
    /// smallest.
    @Test func opensWithinTheScreen() {
        #expect(ScriptWords.openingSize(within: (1920, 1048)) == (860, 720))
        let small = ScriptWords.openingSize(within: (1024, 700))
        #expect(small.width < 860 && small.height <= 700)
        #expect(Double(small.width * small.height) <= 1024 * 700 * 0.75 + 1)
        #expect(ScriptWords.openingSize(within: (300, 200)) == (360, 294))
    }

    /// Narrow, the editor keeps the desktop's window buttons but Minimize and Maximize, on
    /// whichever side they are.
    @Test func keepsOnlyCloseInANarrowWindow() {
        #expect(ScriptWords.narrowLayout("icon:minimize,maximize,close") == "icon:close")
        #expect(ScriptWords.narrowLayout("close,maximize,minimize:menu") == "close:menu")
        #expect(ScriptWords.narrowLayout("appmenu:close") == "appmenu:close")
        #expect(ScriptWords.narrowLayout(":minimize,close") == ":close")
        #expect(ScriptWords.narrowLayout("menu:") == "menu:")
    }
}
