import CoreInterface
import Presentation
import ReqlyModel

// The Rules window and the rules made from a request: what Show Rules, Add Rule ▸ and the rule
// kinds' switches ask.

extension MainWindow {
    /// Show Rules, with the live window shown: the Rules window.
    func showRules() {
        app.showRules()
    }

    /// Add Rule ▸ `kind`, on `summary`'s request: a new rule of that kind that matches it, in the
    /// live session, with the live window shown, from whichever window's session the request is
    /// in. A file's request gives the draft its host, path and method, but not itself, which the
    /// live session doesn't have, so Map Local can't save its response.
    func addRule(_ kind: RuleKind, for summary: ExchangeSummary) {
        guard let source = model.session else { return }
        let isLive = model.isLive
        Task { [weak self] in
            var draft: RuleDraft
            do throws(Problem) {
                draft = try await source.newRuleDraft(kind: kind, from: summary.id)
            } catch {
                self?.toast(error.message)
                return
            }
            if !isLive {
                draft.exchange = nil
            }
            // Its kind's page shows as its editor opens, which may wait for one that shows.
            guard let app = self?.app, let rules = app.showRules() else { return }
            rules.edit(draft)
        }
    }
}

extension App {
    /// The Rules window, while it's open.
    var rulesWindow: RulesWindow? {
        secondaries.lazy.compactMap { $0 as? RulesWindow }.first
    }

    /// Shows the Rules window over the live window, which shows first, made the first time, on
    /// `kind` when one is asked for, its page pushed over the kinds when they've folded into one.
    /// While Reqly quits, nothing.
    @discardableResult
    func showRules(on kind: RuleKind? = nil) -> RulesWindow? {
        guard presentLive() != nil else { return nil }
        let rules =
            rulesWindow
            ?? {
                let made = RulesWindow(app: self)
                addSecondary(made)
                return made
            }()
        if let kind {
            rules.choose(kind, showingPage: true)
        }
        rules.present()
        return rules
    }

    /// A rule kind was turned on or off from the Rules menu or its shortcut. Turning on a kind
    /// with no rules opens the Rules window on it, but for Slow Network, as on the Mac.
    func ruleKindSwitched(_ kind: RuleKind, isOn: Bool) {
        guard isOn, kind != .slowNetwork, let rules = model.rules, !rules.set.rules.contains(where: { $0.kind == kind })
        else { return }
        showRules(on: kind)?.focusPage()
    }
}
