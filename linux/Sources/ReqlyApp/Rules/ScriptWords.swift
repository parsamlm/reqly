import Foundation
import Presentation
import ReqlyModel

// What the script editor says, as the Mac's does: its examples' titles, the Script Reference, the
// check's words under the code, Try It's words and results, and the match count. None of it needs
// a window, so the unit tests read it.

extension ScriptExamples.Example {
    /// The example, as the Examples menu titles it, as on the Mac.
    var title: String {
        switch id {
        case "addHeader": "Add a Header to Requests"
        case "changeJSON": "Change a JSON Response"
        case "answer": "Answer Without the Server"
        case "sendElsewhere": "Send Requests to Another Server"
        case "rememberToken": "Remember a Token From a Sign-In"
        case "log": "Log What Passes"
        default: id
        }
    }
}

/// The script editor's sentences.
enum ScriptWords {
    /// The desktop's window buttons, its GtkSettings' `gtk-decoration-layout` such as
    /// "icon:minimize,maximize,close", with no Minimize, Maximize or window icon, ":close": up to
    /// 600 sp, the title, Cancel, Save and the two menus leave no room for them beside Close, as
    /// the window had none while it was transient.
    static func narrowLayout(_ layout: String) -> String {
        layout.split(separator: ":", omittingEmptySubsequences: false).map { side in
            side.split(separator: ",").filter { !["minimize", "maximize", "icon"].contains($0) }.joined(separator: ",")
        }.joined(separator: ":")
    }

    /// The window's title: "New Script" or "Edit Script".
    static func title(isNew: Bool) -> String {
        isNew ? "New Script" : "Edit Script"
    }

    /// Host's and Path's placeholders, as on the Mac.
    static let anyHost = "Any host"
    static let anyPath = "Any path"

    /// The check's words under the code, while it waits for typing to stop and checks, and when
    /// it found nothing.
    static let checking = "Checking…"
    static let noProblems = "No problems"
    /// The button that puts the caret on the line a problem names.
    static let showTheLine = "Show the Line"

    /// What the line under the code says: the script's syntax problem first, then the draft's,
    /// such as "Write an onRequest or onResponse function.", else "Checking…" while a check is
    /// due, else "No problems".
    static func checkLine(syntaxProblem: String?, draftProblem: String?, isChecking: Bool) -> String {
        if let problem = syntaxProblem ?? draftProblem {
            return problem
        }
        return isChecking ? checking : noProblems
    }

    /// Try It On's words.
    static let tryItOn = "Try it on"
    static let tryIt = "Try It"
    static let trying = "Trying…"
    static let noMatchingRequests = "No matching requests yet"
    static let beforeTrying =
        "Runs the script on a request captured earlier, and shows what it would change. Nothing is sent."
    static let requestGone = "The request isn't there anymore."

    /// A trial's part, as the results name it.
    static func partName(_ part: MessagePart) -> String {
        part == .request ? "onRequest" : "onResponse"
    }

    /// The most lines of `console.log` a trial's result shows, as on the Mac.
    static let logLines = 6

    /// The most characters a line of a trial's result shows: a script may log a whole body, and
    /// laying out megabytes would hold the window up.
    static let lineCharacters = 500

    /// The lines a trial printed, as its result shows them: up to six, the sixth ending in "…"
    /// when there were more, each cut short with "…" after 500 characters.
    static func shownLogs(_ logs: [String]) -> String {
        var lines: [String] = []
        for log in logs where lines.count <= logLines {
            for line in log.split(separator: "\n", maxSplits: logLines, omittingEmptySubsequences: false)
            where lines.count <= logLines {
                lines.append(shortened(line))
            }
        }
        guard lines.count > logLines else { return lines.joined(separator: "\n") }
        let last = lines[logLines - 1]
        return (lines.prefix(logLines - 1) + [last.hasSuffix("…") ? last : last + "…"]).joined(separator: "\n")
    }

    /// What a trial found, as its result shows it, cut short with "…" after 500 characters, as a
    /// script's error may carry a whole body.
    static func shownDetail(_ detail: String) -> String {
        shortened(detail[...])
    }

    private static func shortened(_ line: Substring) -> String {
        guard line.count > lineCharacters else { return String(line) }
        return String(line.prefix(lineCharacters)) + "…"
    }

    /// How many captured requests the script matches, from the requests offered to try it on,
    /// which stop at 50: "Matches 50 or more requests captured so far" there, as on the Mac.
    static func matchCount(_ count: Int, locale: Locale = .current) -> String {
        count >= 50 ? "Matches 50 or more requests captured so far" : RuleWords.matchCount(count, locale: locale)
    }

    /// The Script Reference, as the Mac's popover has it: what scripts can use, each with what it
    /// does, then the note on the limits.
    static let referenceTitle = "Scripts"
    static let reference: [(name: String, text: String)] = [
        (
            "onRequest(request)",
            "Runs before a matching request goes to the server. Change its method, url, headers or body, or return "
                + "respond(status, body, headers) to answer it yourself."
        ),
        (
            "onResponse(response, request)",
            "Runs before a matching response goes back to the app. Change its status, reason, headers or body."
        ),
        ("request.json, response.json", "A JSON body, parsed. Change it, and the body changes too."),
        (
            "headers",
            "Work as in the Fetch API: get, getAll, set, append, delete and has. Go through them with forEach or "
                + "for…of. Names match in any case."
        ),
        ("shared", "Keeps what you put in it from one run of the script to the next, while Reqly runs."),
        ("console.log", "Writes to the Overview of the request the script ran on."),
        ("atob, btoa", "Decode and encode Base64."),
    ]
    static let referenceNote =
        "Each run has 1 second, and can't reach files or the network. A script that fails leaves the traffic as it "
        + "was."

    /// The find bar's close button's name.
    static let closeFind = "Close Find"

    /// The find bar's words: where the match the caret is on is among them all, or that there's
    /// none, or nothing while there's nothing to find or the count isn't known yet.
    static func found(position: Int, count: Int, locale: Locale = .current) -> String {
        if count == 0 {
            return "Not found"
        }
        guard count > 0 else { return "" }
        let all = Format.count(count, locale: locale)
        if position > 0 {
            return "\(Format.count(position, locale: locale)) of \(all)"
        }
        return count == 1 ? "1 match" : "\(all) matches"
    }

    /// The window's size as it opens: 860 by 720, as the Mac's sheet, but never more than `area`,
    /// the monitor's work area, nor more than three quarters of it, in the same shape, as the
    /// main window opens. At least GNOME's smallest, 360 by 294.
    static func openingSize(within area: (width: Int, height: Int)) -> (width: Int, height: Int) {
        var width = min(860, area.width)
        var height = min(720, area.height)
        let most = Double(area.width) * Double(area.height) * 3 / 4
        if Double(width * height) > most {
            let scale = (most / Double(width * height)).squareRoot()
            width = Int(Double(width) * scale)
            height = Int(Double(height) * scale)
        }
        return (max(360, width), max(294, height))
    }

    /// The text a new example puts in the editor, and the name it gets: the example's title when
    /// Name is blank, else Name as it is, as on the Mac.
    static func use(_ example: ScriptExamples.Example, name: String) -> (code: String, name: String) {
        (example.code, name.trimmingCharacters(in: .whitespaces).isEmpty ? example.title : name)
    }
}
