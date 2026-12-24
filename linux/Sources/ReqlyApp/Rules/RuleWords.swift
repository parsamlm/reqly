import Foundation
import Presentation
import ReqlyModel

// What the Rules window and the rule editor say, as the Mac's do, with Linux's words where the Mac
// names the Mac, its toolbar or a right click: none of it needs a window, so the unit tests read it.

extension RuleKind {
    /// One rule of the kind, as an editor's title names it: "New Breakpoint", "Edit Map Local
    /// Rule".
    var ruleTitle: String {
        switch self {
        case .breakpoint: "Breakpoint"
        case .mapLocal: "Map Local Rule"
        case .mapRemote: "Map Remote Rule"
        case .rewrite: "Rewrite Rule"
        case .block: "Block Rule"
        case .script: "Script"
        case .slowNetwork: "Slow Network"
        }
    }

    /// What the kind does, as its switch says under its name: the Mac's words, with your computer
    /// for your Mac, and the Rules menu for the toolbar's switch.
    var explanation: String {
        switch self {
        case .breakpoint:
            "Pause matching traffic so you can edit it before it continues. You can also turn this on from the Rules "
                + "menu."
        case .mapLocal: "Answer matching requests with a file on your computer. The server never sees them."
        case .mapRemote: "Send matching requests to another server, such as staging instead of production."
        case .rewrite: "Change the headers, query, body text or status of matching traffic as it passes."
        case .block: "Stop matching requests, with a status of your choice or by closing the connection."
        case .script:
            "Run JavaScript on matching traffic, to change requests and responses as they pass, or to answer requests "
                + "yourself."
        case .slowNetwork: "Slow traffic down to the speed of a slower network, to see how apps cope."
        }
    }

    /// What the list's note says about the order of the rules, as on the Mac.
    var orderNote: String {
        switch self {
        case .rewrite: "Every rule that matches makes its changes, in the order of the list."
        case .script:
            "Every script that matches runs, in the order of the list, after Rewrite rules and before breakpoints."
        case .mapLocal:
            "When several rules match a request, the first one in the list acts. Block rules act before Map Local."
        default: "When several rules match a request, the first one in the list acts."
        }
    }

    /// The kind's icon, in the Rules window's sidebar and beside a rule in a request's Overview: a
    /// pause, a document, a fork, a pencil, a no-entry sign, code and a gauge. Reqly draws its own,
    /// since no icon theme has them all: see ``RuleIcons``.
    var icon: String {
        switch self {
        case .breakpoint: "reqly-breakpoint-symbolic"
        case .mapLocal: "reqly-map-local-symbolic"
        case .mapRemote: "reqly-map-remote-symbolic"
        case .rewrite: "reqly-rewrite-symbolic"
        case .block: "reqly-block-symbolic"
        case .script: "reqly-script-symbolic"
        case .slowNetwork: "reqly-slow-network-symbolic"
        }
    }
}

extension BreakpointPhase {
    /// What a breakpoint pauses, as its editor offers it.
    var title: String {
        switch self {
        case .request: "Request"
        case .response: "Response"
        case .both: "Both"
        }
    }
}

extension RewriteDraft.Change {
    /// The change, as a Rewrite rule's editor names it, as on the Mac.
    var title: String {
        switch self {
        case .setHeader: "Set Header"
        case .removeHeader: "Remove Header"
        case .setQueryParameter: "Set Query Parameter"
        case .removeQueryParameter: "Remove Query Parameter"
        case .replaceBody: "Replace Body Text"
        case .setStatus: "Set Status"
        }
    }

    /// What its fields are called: the header's name or the parameter's, or the text to find, and
    /// the value, or the text to replace it with. A status has its own field.
    var nameTitle: String? {
        switch self {
        case .setHeader, .removeHeader: "Header"
        case .setQueryParameter, .removeQueryParameter: "Parameter"
        case .replaceBody: "Find"
        case .setStatus: nil
        }
    }

    var valueTitle: String? {
        switch self {
        case .setHeader, .setQueryParameter: "Value"
        case .replaceBody: "Replace with"
        default: nil
        }
    }
}

extension MessagePart {
    /// The part, as a Rewrite change's Part and a breakpoint's words say it.
    var title: String {
        switch self {
        case .request: "Request"
        case .response: "Response"
        }
    }
}

/// The Rules window's and the rule editor's sentences.
enum RuleWords {
    /// What the list says while a kind has no rules: Linux has an Add Rule button and a request's
    /// menu where the Mac has + and a right click.
    static let noRules = "No rules yet. Add one with the Add Rule button, or from a request's menu."

    /// The Rules group's note: how rules match, the kind's order note, and where else you add one.
    static func footer(_ kind: RuleKind) -> String {
        "Rules match a host, a path and a method. Use * to match anything. \(kind.orderNote) You can also add a rule "
            + "from a request's menu."
    }

    /// An editor's title: "New Map Local Rule" or "Edit Map Local Rule".
    static func editorTitle(_ kind: RuleKind, isNew: Bool) -> String {
        "\(isNew ? "New" : "Edit") \(kind.ruleTitle)"
    }

    /// The toast in a rule editor as another rule is asked for, which waits for it to close.
    static func waits(_ draft: RuleDraft) -> String {
        "“\(editorTitle(draft.kind, isNew: draft.isNew))” opens once you save or cancel this one."
    }

    /// How many requests captured so far a rule matches, as you edit it, as on the Mac.
    static func matchCount(_ count: Int, locale: Locale = .current) -> String {
        switch count {
        case 0: "Matches no requests captured so far"
        case 1: "Matches 1 request captured so far"
        default: "Matches \(Format.count(count, locale: locale)) requests captured so far"
        }
    }

    /// The match's note, in place of the Mac's prompts, which libadwaita's entry rows can't show:
    /// what an empty Host or Path matches, the wildcard, and the name a rule gets when Name is
    /// empty, which follows the match.
    static func matchNote(defaultName: String) -> String {
        "Leave Host empty for any host, and Path for any path. Use * to match anything. "
            + "Named “\(defaultName)” unless you name it."
    }

    /// The methods the editor offers: Any, the common ones, and the draft's own first when it's
    /// another.
    static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

    static func methodChoices(for method: String) -> [String] {
        let common = ["Any"] + methods
        return method.isEmpty || methods.contains(method) ? common : [method] + common
    }

    /// Map Local's notes: the file's, as the Mac's prompt is, and the content type's.
    static let fileNote = "The file Reqly answers with, such as ~/Responses/forecast.json."
    static let contentTypeNote = "Leave Content type empty to take it from the file's extension."
    /// Map Remote's note, with the Mac's prompt as its example.
    static let sendToNote =
        "A path here replaces the request's path. The query stays. Such as https://staging.weatherly.dev."
    /// Rewrite's note while a change replaces body text.
    static let compressionNote = "Reqly asks servers not to compress the bodies it changes."
    /// Block's note on HTTPS paths.
    static let blockNote =
        "HTTPS paths show only for hosts Reqly decrypts. Elsewhere, a rule for any path blocks the host."
    /// Block's two answers.
    static let withAStatus = "With a status"
    static let byClosing = "By closing the connection, as a failing network would"

    /// A Rewrite change's line under its title, such as "X-Debug: 1 · Request", or "Set Status"'s
    /// "299".
    static func changeSummary(_ change: RewriteDraft) -> String {
        let name = change.name.trimmingCharacters(in: .whitespaces)
        let what: String =
            switch change.change {
            case .setHeader: name.isEmpty ? "" : "\(name): \(change.value)"
            case .removeHeader, .removeQueryParameter: name
            case .setQueryParameter: name.isEmpty ? "" : "\(name)=\(change.value)"
            case .replaceBody: change.name.isEmpty ? "" : "“\(change.name)” with “\(change.value)”"
            case .setStatus: String(change.status)
            }
        let part = change.change.hasPart ? change.part.title : ""
        return [what, part].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The toast after Delete.
    static let deleted = "Rule deleted"

    /// Save the Response as a File…'s tooltip, as the Mac's save panel says it.
    static let saveResponseNote = "Save the response. Change the file to change what Reqly answers with."

    /// What screen readers hear after Move Up or Move Down, as the row they're on says the same as
    /// before: its place among its kind's rules now, “Moved to 2 of 5”.
    static func moved(place: Int, of count: Int) -> String {
        "Moved to \(place) of \(count)"
    }

    /// What a rule's tag says to screen readers: what it does, then “Off” while it's off, as the
    /// row only looks dim then.
    static func spokenTag(_ tag: String, isOn: Bool) -> String {
        isOn ? tag : "\(tag). Off"
    }

    /// What screen readers hear once a kind's switch in the Rules menu, or Shift+Ctrl+B or
    /// Shift+Ctrl+T, has turned it on or off, as only the Rules button and the status line show it,
    /// away from the focus: what's true now, “Breakpoints off”, or “Slow Network on, 3G”, with the
    /// profile it slows traffic with.
    static func switched(_ kind: RuleKind, isOn: Bool, network: NetworkConditions) -> String {
        guard isOn else { return "\(kind.title) off" }
        return kind == .slowNetwork ? "\(kind.title) on, \(network.profile.name)" : "\(kind.title) on"
    }
}

/// Where a deleted rule goes back to with Undo: after the rule that was before it among its kind's,
/// when that one's still there; else before the one that was after it; else at its old place, or
/// last. Changes made meanwhile stay.
enum RuleUndo {
    struct Place: Equatable, Sendable {
        /// Its place among its kind's rules.
        var index: Int
        /// The rules of its kind that were just before and after it.
        var after: UUID?
        var before: UUID?
    }

    /// Where the rule `id` is in `set`, among its kind's rules.
    static func place(of id: UUID, in set: RuleSet) -> Place? {
        guard let rule = set.rules.first(where: { $0.id == id }) else { return nil }
        let kind = set.rules.filter { $0.kind == rule.kind }
        guard let index = kind.firstIndex(where: { $0.id == id }) else { return nil }
        return Place(
            index: index, after: index > 0 ? kind[index - 1].id : nil,
            before: index + 1 < kind.count ? kind[index + 1].id : nil)
    }

    /// `set` with `rule` back at `place`, among its kind's rules as they are now. A rule that's
    /// there already stays where it is.
    static func putBack(_ rule: Rule, at place: Place, into set: RuleSet) -> RuleSet {
        guard !set.rules.contains(where: { $0.id == rule.id }) else { return set }
        var set = set
        let kind = set.rules.filter { $0.kind == rule.kind }
        let index: Int =
            if let after = place.after, let found = kind.firstIndex(where: { $0.id == after }) {
                found + 1
            } else if let before = place.before, let found = kind.firstIndex(where: { $0.id == before }) {
                found
            } else {
                min(max(place.index, 0), kind.count)
            }
        if index < kind.count, let at = set.rules.firstIndex(where: { $0.id == kind[index].id }) {
            set.rules.insert(rule, at: at)
        } else if let last = kind.last, let at = set.rules.firstIndex(where: { $0.id == last.id }) {
            set.rules.insert(rule, at: at + 1)
        } else {
            set.rules.append(rule)
        }
        return set
    }
}
