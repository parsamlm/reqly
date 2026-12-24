import CoreInterface
import Foundation

/// What Welcome to Reqly says, and where each of its steps stands, from what the app knows, in the
/// Mac's words (M/Features/Welcome/WelcomeWindow.swift), with Linux's for the Mac's own:
/// "computer" for "Mac", and Set Up HTTPS… for the certificate's step.
struct WelcomeFacts: Equatable, Sendable {
    enum Capture: Equatable, Sendable {
        case stopped, starting, stopping, capturing
    }

    var capture = Capture.stopped
    /// Why capturing didn't start, while that's so.
    var captureProblem: String?
    /// Whether the live session has opened, which capturing waits for.
    var isSessionOpen = true
    /// Whether the session is still opening: once it isn't, and it isn't open, it couldn't open,
    /// and ``captureProblem`` says why.
    var isOpening = false
    /// Whether capturing points a proxy setting of your desktop at Reqly: this copy of Reqly sets
    /// your proxy, and GNOME's or KDE's settings are there to set.
    var changesDesktopProxy = true
    var port = 9090
    /// Whether HTTPS is set up, as the session last said, or `nil` until it says.
    var https: HTTPSState.Status?
    /// Whether Reqly is setting up, trusting or removing its certificate.
    var isHTTPSWorking = false
    /// Why the certificate couldn't be read, such as a keyring you didn't unlock.
    var httpsProblem: String?
    var decryptsEveryHost = false
    /// How many hosts on the list are switched on.
    var hostsOn = 0

    var isTrusted: Bool { https == .trusted }
    /// Whether the live session couldn't open, so none of the steps can be done.
    var sessionFailed: Bool { !isSessionOpen && !isOpening }
    var hasHosts: Bool { decryptsEveryHost || hostsOn > 0 }
}

/// Where a step stands: done, the next one to do, or one for later.
enum WelcomeProgress: String, Equatable, Sendable {
    case done, next, later
}

/// What a step offers beside its words.
enum WelcomeAction: Equatable, Sendable {
    /// A button, the suggested one on the next step.
    case button(String)
    /// A spinner, while it changes, with its name: "Starting", "Stopping" or "Checking".
    case working(String)
    /// A word for a step that's done, such as "Capturing".
    case tag(String)
    /// A link, such as "1 host", which opens the hosts in Settings.
    case link(String)
    /// Nothing yet, as for hosts while HTTPS isn't set up.
    case none

    /// The spinner's name, as screen readers hear it.
    static let starting = WelcomeAction.working("Starting")
    static let stopping = WelcomeAction.working("Stopping")
    static let checking = WelcomeAction.working("Checking")
}

/// One of Welcome's steps, as it stands.
struct WelcomeStep: Equatable, Sendable {
    enum Kind: Int, CaseIterable, Sendable {
        case capture = 1, https, hosts
    }

    var kind: Kind
    var progress: WelcomeProgress
    var title: String
    var detail: String
    var problem: String?
    var action: WelcomeAction

    /// The step as screen readers hear its row: "Step 1, next: Capture your computer's traffic.
    /// While capturing, …", with its problem after.
    var spoken: String {
        "Step \(kind.rawValue), \(progress.rawValue): \(title). \(detail)" + (problem.map { " \($0)" } ?? "")
    }
}

enum WelcomeWords {
    static let title = "Welcome to Reqly"
    static let description = "See what your apps send and receive."
    static let footer = "You can change all of this later in Settings."
    static let hostsTooltip = "Shows the hosts in Settings"

    /// The first step that isn't done, which Welcome points at: capturing, then HTTPS, then the
    /// hosts; `nil` once every one is.
    static func next(_ facts: WelcomeFacts) -> WelcomeStep.Kind? {
        if facts.capture != .capturing { return .capture }
        if !facts.isTrusted { return .https }
        if !facts.hasHosts { return .hosts }
        return nil
    }

    /// The button that closes Welcome: Get Started once every step is done, or Skip for Now.
    static func finish(_ facts: WelcomeFacts) -> String {
        next(facts) == nil ? "Get Started" : "Skip for Now"
    }

    static func steps(_ facts: WelcomeFacts) -> [WelcomeStep] {
        WelcomeStep.Kind.allCases.map { step($0, facts) }
    }

    static func step(_ kind: WelcomeStep.Kind, _ facts: WelcomeFacts) -> WelcomeStep {
        let pending: WelcomeProgress = next(facts) == kind ? .next : .later
        switch kind {
        case .capture:
            let detail =
                facts.changesDesktopProxy
                ? "While capturing, Reqly is your computer's proxy. Your proxy settings come back when you stop."
                : "This copy of Reqly captures the apps you point at 127.0.0.1, port \(facts.port)."
            var step = WelcomeStep(
                kind: kind, progress: pending, title: "Capture your computer's traffic", detail: detail,
                action: .button("Start Capturing"))
            if facts.capture == .capturing {
                step.progress = .done
                step.action = .tag("Capturing")
            } else if facts.capture == .starting || (facts.isOpening && !facts.isSessionOpen) {
                step.action = .starting
            } else if facts.capture == .stopping {
                step.action = .stopping
            } else if facts.sessionFailed {
                // Why the session didn't open, with no button: capturing needs it.
                step.problem = facts.captureProblem
                step.action = .none
            } else if let problem = facts.captureProblem {
                step.problem = problem
                step.action = .button("Try Again")
            }
            return step
        case .https:
            var step = WelcomeStep(
                kind: kind, progress: pending, title: "Set up HTTPS",
                detail: "To read HTTPS traffic, your computer needs to trust a certificate that Reqly creates just "
                    + "for you. It never leaves this computer.",
                problem: facts.isTrusted ? nil : facts.httpsProblem, action: .button("Set Up HTTPS…"))
            if facts.isTrusted {
                step.progress = .done
                step.action = .tag("Installed")
            } else if facts.sessionFailed {
                // Setting HTTPS up needs the session.
                step.action = .none
            } else if facts.isHTTPSWorking || (facts.https == nil && facts.httpsProblem == nil) {
                step.action = .checking
            }
            return step
        case .hosts:
            var step = WelcomeStep(
                kind: kind, progress: pending, title: "Choose hosts to decrypt",
                detail: "Decrypt only the hosts you care about. Everything else stays encrypted.",
                action: .button("Choose Hosts…"))
            if !facts.isTrusted {
                // Hosts are decrypted only once HTTPS is set up, so this waits for step 2.
                step.progress = .later
                step.action = .none
            } else if facts.hasHosts {
                step.progress = .done
                step.action = .link(hostCount(facts))
            }
            return step
        }
    }

    /// "All hosts", "1 host" or "3 hosts".
    static func hostCount(_ facts: WelcomeFacts, locale: Locale = .current) -> String {
        if facts.decryptsEveryHost { return "All hosts" }
        return facts.hostsOn == 1 ? "1 host" : "\(facts.hostsOn.formatted(.number.locale(locale))) hosts"
    }
}

/// Where the keys that go up and down a list go among Welcome's steps, as GtkListBox's would go
/// among rows: each step is one stop, its button or, with none, its row.
enum WelcomeKeys {
    enum Move: Equatable, Sendable {
        /// Up, and Down.
        case previous, next
        /// Home and Page Up, and End and Page Down: the list is shorter than a page.
        case first, last
    }

    /// The step `move` goes to from step `step` of `count`, counted from 0. It's `step` itself
    /// past the first or last, where GtkListBox stays too.
    static func step(_ move: Move, from step: Int, of count: Int) -> Int {
        switch move {
        case .previous: max(step - 1, 0)
        case .next: min(step + 1, count - 1)
        case .first: 0
        case .last: count - 1
        }
    }
}
