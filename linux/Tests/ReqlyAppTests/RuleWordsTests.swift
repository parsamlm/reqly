import Foundation
import Presentation
import ReqlyModel
import Testing

@testable import ReqlyApp

@Suite struct RuleWordsTests {
    /// The kinds' words, as the Mac's, with your computer and the Rules menu for the Mac's own.
    @Test func saysWhatEachKindDoes() {
        #expect(
            RuleKind.allCases.map(\.title) == [
                "Breakpoints", "Map Local", "Map Remote", "Rewrite", "Block", "Scripts", "Slow Network",
            ])
        #expect(
            RuleKind.mapLocal.explanation
                == "Answer matching requests with a file on your computer. The server never sees them.")
        #expect(RuleKind.breakpoint.explanation.hasSuffix("You can also turn this on from the Rules menu."))
        #expect(!RuleKind.allCases.contains { $0.explanation.contains("Mac") || $0.explanation.contains("toolbar") })
        #expect(
            RuleWords.footer(.mapLocal)
                == "Rules match a host, a path and a method. Use * to match anything. When several rules match a "
                + "request, the first one in the list acts. Block rules act before Map Local. You can also add a rule "
                + "from a request's menu.")
        #expect(RuleWords.editorTitle(.mapLocal, isNew: true) == "New Map Local Rule")
        #expect(RuleWords.editorTitle(.breakpoint, isNew: false) == "Edit Breakpoint")
        // A rule asked for while an editor shows waits for it.
        #expect(
            RuleWords.waits(RuleDraft(kind: .mapLocal, from: nil))
                == "“New Map Local Rule” opens once you save or cancel this one.")
        #expect(Set(RuleKind.allCases.map(\.icon)).count == 7)
        #expect(RuleIcons.symbolic.map(\.name).sorted() == RuleKind.allCases.map(\.icon).sorted())
    }

    /// The match count, as on the Mac, with the locale's digits, and the name a rule gets.
    @Test func countsTheMatchesAndNamesTheRule() {
        let english = Locale(identifier: "en_US")
        #expect(RuleWords.matchCount(0, locale: english) == "Matches no requests captured so far")
        #expect(RuleWords.matchCount(1, locale: english) == "Matches 1 request captured so far")
        #expect(RuleWords.matchCount(12_000, locale: english) == "Matches 12,000 requests captured so far")
        var draft = RuleDraft(kind: .block, from: nil)
        #expect(RuleWords.matchNote(defaultName: draft.defaultName).hasSuffix("Named “Any host” unless you name it."))
        draft.host = "api.weatherly.dev"
        draft.path = "/v2/forecast*"
        #expect(
            RuleWords.matchNote(defaultName: draft.defaultName)
                == "Leave Host empty for any host, and Path for any path. Use * to match anything. "
                + "Named “api.weatherly.dev/v2/forecast*” unless you name it.")
        #expect(
            RuleWords.methodChoices(for: "") == ["Any", "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"])
        #expect(RuleWords.methodChoices(for: "PROPFIND").first == "PROPFIND")
    }

    /// A Rewrite change's line under its title.
    @Test func summarizesRewritesChanges() {
        var change = RewriteDraft()
        #expect(RuleWords.changeSummary(change) == "Request")
        change.name = "X-Debug"
        change.value = "1"
        #expect(RuleWords.changeSummary(change) == "X-Debug: 1 · Request")
        change.change = .setQueryParameter
        change.name = "units"
        change.value = "metric"
        #expect(RuleWords.changeSummary(change) == "units=metric")
        change.change = .replaceBody
        change.part = .response
        change.name = "sunny"
        change.value = "rainy"
        #expect(RuleWords.changeSummary(change) == "“sunny” with “rainy” · Response")
        change.change = .setStatus
        change.status = 299
        #expect(RuleWords.changeSummary(change) == "299")
        #expect(
            RewriteDraft.Change.allCases.map(\.title) == [
                "Set Header", "Remove Header", "Set Query Parameter", "Remove Query Parameter", "Replace Body Text",
                "Set Status",
            ])
    }

    /// After a move, screen readers hear the rule's place; and a rule that's off says so.
    @Test func saysPlacesAndOff() {
        #expect(RuleWords.moved(place: 2, of: 5) == "Moved to 2 of 5")
        #expect(RuleWords.moved(place: 1, of: 1) == "Moved to 1 of 1")
        #expect(RuleWords.spokenTag("Close", isOn: true) == "Close")
        #expect(RuleWords.spokenTag("Close", isOn: false) == "Close. Off")
    }

    /// Shift+Ctrl+B, Shift+Ctrl+T and the Rules menu's switches say what's true now, with Slow
    /// Network's profile while it's on.
    @Test func saysWhatASwitchTurned() {
        let network = NetworkConditions()
        #expect(RuleWords.switched(.breakpoint, isOn: true, network: network) == "Breakpoints on")
        #expect(RuleWords.switched(.breakpoint, isOn: false, network: network) == "Breakpoints off")
        #expect(RuleWords.switched(.slowNetwork, isOn: true, network: network) == "Slow Network on, 3G")
        #expect(
            RuleWords.switched(.slowNetwork, isOn: true, network: NetworkConditions(profile: .lte))
                == "Slow Network on, LTE")
        #expect(RuleWords.switched(.slowNetwork, isOn: false, network: network) == "Slow Network off")
        #expect(RuleWords.switched(.mapLocal, isOn: true, network: network) == "Map Local on")
        #expect(RuleWords.switched(.script, isOn: false, network: network) == "Scripts off")
    }

    /// Undo puts a deleted rule back after the rule that was before it, when it's still there;
    /// else before the one that was after it; else at its old place among its kind's, or last.
    @Test func putsADeletedRuleBack() throws {
        func rule(_ name: String, _ kind: RuleKind = .block) -> Rule {
            let action: RuleAction = kind == .block ? .block(.status(403)) : .breakpoint(.both)
            return Rule(name: name, match: RequestMatch(), action: action)
        }
        let (a, b, c, pause) = (rule("A"), rule("B"), rule("C"), rule("Pause", .breakpoint))
        let set = RuleSet(rules: [a, pause, b, c])
        let place = try #require(RuleUndo.place(of: b.id, in: set))
        #expect(place == RuleUndo.Place(index: 1, after: a.id, before: c.id))
        func names(_ set: RuleSet) -> [String] { set.rules.map(\.name) }
        var now = set
        now.rules.removeAll { $0.id == b.id }
        #expect(names(RuleUndo.putBack(b, at: place, into: now)) == ["A", "Pause", "B", "C"])
        // A moved after C meanwhile: B still follows A.
        now.rules = [pause, c, a]
        #expect(names(RuleUndo.putBack(b, at: place, into: now)) == ["Pause", "C", "A", "B"])
        // A gone: B goes before C.
        now.rules = [pause, c]
        #expect(names(RuleUndo.putBack(b, at: place, into: now)) == ["Pause", "B", "C"])
        // Both gone: its old place among its kind's, or last.
        let d = rule("D")
        now.rules = [d, pause]
        #expect(names(RuleUndo.putBack(b, at: place, into: now)) == ["D", "B", "Pause"])
        now.rules = [pause]
        #expect(names(RuleUndo.putBack(b, at: place, into: now)) == ["Pause", "B"])
        // Already back: nothing changes.
        #expect(names(RuleUndo.putBack(b, at: place, into: set)) == ["A", "Pause", "B", "C"])
    }

    /// A path with your home folder in it is kept with `~`, as the Mac keeps it.
    @Test func keepsTheHomeFolderAsATilde() {
        #expect(
            RuleEditor.withTilde("/home/parsa/Responses/forecast.json", home: "/home/parsa")
                == "~/Responses/forecast.json")
        #expect(RuleEditor.withTilde("/home/parsa", home: "/home/parsa") == "~")
        #expect(
            RuleEditor.withTilde("/home/parsalm/forecast.json", home: "/home/parsa") == "/home/parsalm/forecast.json")
        #expect(RuleEditor.withTilde("/srv/forecast.json", home: "/") == "/srv/forecast.json")
    }

    /// The numbers the status rows take include the 1xx a rule an older Reqly saved has, so a row shows it, as the
    /// Mac and Windows editors do, rather than the 200 it would take it for, while the rule kept it, and the problem
    /// asks for another. This checks the numbers the rows are made with, not a row: a row needs a display, which
    /// these checks don't have.
    @Test func showsTheStatusARuleAnOlderReqlySavedHas() {
        for status in [100, 101, 103, 199, 200, 599] {
            #expect(RuleEditor.statuses.contains(Double(status)))
        }
        let older = Rule(name: "Early", match: RequestMatch(), action: .block(.status(100)))
        #expect(RuleDraft(rule: older).blockStatus == 100)
        #expect(RuleDraft(rule: older).problem == "Enter a status from 200 to 599.")
    }
}

@Suite struct SlowNetworkWordsTests {
    /// Speeds in kbit/s for bytes a second, 0 for no limit, and back; loss in % for a share.
    @Test func showsTheNumbersInTheirUnits() {
        #expect(SlowNetworkWords.kilobits(NetworkProfile.threeG.downloadBytesPerSecond) == 780)
        #expect(SlowNetworkWords.kilobits(NetworkProfile.lte.uploadBytesPerSecond) == 4000)
        #expect(SlowNetworkWords.kilobits(nil) == 0)
        #expect(SlowNetworkWords.bytesPerSecond(kilobits: 500) == 62_500)
        #expect(SlowNetworkWords.bytesPerSecond(kilobits: 0) == nil)
        for kilobits in [1, 333, 780, 12_000] {
            #expect(SlowNetworkWords.kilobits(SlowNetworkWords.bytesPerSecond(kilobits: kilobits)) == kilobits)
        }
        #expect(SlowNetworkWords.percent(0.05) == 5)
        #expect(SlowNetworkWords.packetLoss(percent: 2.5) == 0.025)
        #expect(SlowNetworkWords.packetLoss(percent: 250) == 1)
    }

    /// Choosing a preset sets its numbers; Custom keeps them; a number changed makes it Custom.
    @Test func picksProfiles() {
        let presets = NetworkProfile.presets
        #expect(SlowNetworkWords.profileNames(presets) == ["3G", "LTE", "Lossy", "Custom"])
        #expect(SlowNetworkWords.profileIndex(.lte, presets: presets) == 1)
        #expect(SlowNetworkWords.choosing(2, from: presets, current: .threeG) == .lossy)
        let custom = SlowNetworkWords.choosing(3, from: presets, current: .lte)
        #expect(custom.name == "Custom" && custom.latency == 50)
        #expect(SlowNetworkWords.profileIndex(custom, presets: presets) == 3)
        #expect(SlowNetworkWords.changing(.threeG) { $0.latency = 100 } == .threeG)
        let slower = SlowNetworkWords.changing(.threeG) { $0.latency = 400 }
        #expect(slower.name == "Custom" && slower.latency == 400)
    }

    /// Hosts are lowercased, trimmed and kept once.
    @Test func keepsHostsOnce() {
        #expect(SlowNetworkWords.adding("  API.Weatherly.dev ", to: []) == ["api.weatherly.dev"])
        #expect(SlowNetworkWords.adding("api.weatherly.dev", to: ["api.weatherly.dev"]) == ["api.weatherly.dev"])
        #expect(SlowNetworkWords.adding("   ", to: ["a"]) == ["a"])
    }
}

@Suite struct PausedWordsTests {
    /// The paused editor's words, as the Mac's, with Linux's key.
    @Test func saysWhatsHeld() {
        #expect(PausedWords.title(.request, breakpoint: "API") == "Request paused by breakpoint “API”")
        #expect(PausedWords.title(.response, breakpoint: "API") == "Response paused by breakpoint “API”")
        #expect(PausedWords.waiting(.request, others: 0) == "The request is waiting. Edit it, then continue.")
        #expect(
            PausedWords.waiting(.response, others: 1)
                == "The response is waiting. Edit it, then continue. 1 more is paused.")
        #expect(PausedWords.waiting(.request, others: 2).hasSuffix(" 2 more are paused."))
        #expect(PausedWords.cancel(.request) == "Cancel Request")
        #expect(PausedWords.cancel(.response) == "Cancel Response")
        #expect(PausedWords.hint == "Ctrl+Return to continue")
        // Its exact size, as on the Mac.
        let english = Locale(identifier: "en_US")
        #expect(PausedWords.binary(2_000, locale: english) == "This body isn't text: 2,000 bytes. It goes on as it is.")
        #expect(PausedWords.binary(1, locale: english) == "This body isn't text: 1 byte. It goes on as it is.")
        #expect(PausedWords.origin(host: "api.weatherly.dev", app: "Weatherly") == "api.weatherly.dev · Weatherly")
        #expect(PausedWords.origin(host: "api.weatherly.dev", app: nil) == "api.weatherly.dev")
    }

    /// A header you added, or whose name or value changed, is changed; one moved by a removal
    /// above it isn't.
    @Test func marksTheChangedHeaders() {
        let originals = [PausedEdit.Header(name: "Host", value: "a"), PausedEdit.Header(name: "Accept", value: "*/*")]
        #expect(!PausedWords.isChanged(originals[1], origin: 1, in: originals))
        #expect(PausedWords.isChanged(PausedEdit.Header(name: "Accept", value: "text/html"), origin: 1, in: originals))
        #expect(PausedWords.isChanged(PausedEdit.Header(name: "X-New", value: ""), origin: nil, in: originals))
        let request = RequestHead(
            method: "GET", scheme: "http", host: "a", port: 80, target: "/",
            headers: Headers([HeaderField(name: "Host", value: "a"), HeaderField(name: "Accept", value: "*/*")]))
        var draft = PausedEdits.Draft(PausedEdit(.request(request, body: Data()), breakpoint: "API"))
        draft.edit.headers.remove(at: 0)
        draft.origins.remove(at: 0)
        #expect(!draft.isChanged(0))
        draft.edit.headers.append(PausedEdit.Header(name: "X-New", value: "1"))
        draft.origins.append(nil)
        #expect(draft.isChanged(1))
    }
}
