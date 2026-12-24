import CoreInterface
import GtkBinding
import Presentation
import ReqlyModel

// The Rules window and the rules made from a request: what Show Rules, Add Rule ▸ and the rule
// kinds' switches ask.

extension MainWindow {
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

    /// Shows the Rules window, on `kind` when one is asked for, its page pushed over the kinds
    /// when they've folded into one: brought to the front while it's open, which it is only while
    /// the live window shows, or else made, with the live window shown first. Not both brought
    /// forward: GNOME lets a window take the focus only with a token from the window that has it,
    /// which, once the live window has come forward, the Rules window couldn't get. While Reqly
    /// quits, nothing.
    @discardableResult
    func showRules(on kind: RuleKind? = nil) -> RulesWindow? {
        guard !isQuitting else { return nil }
        let rules: RulesWindow
        if let open = rulesWindow {
            rules = open
        } else {
            guard presentLive() != nil else { return nil }
            rules = RulesWindow(app: self)
            addSecondary(rules)
        }
        if let kind {
            rules.choose(kind, showingPage: true)
        }
        rules.present()
        return rules
    }

    /// A rule kind was turned on or off from the Rules menu or its shortcut. Turning on a kind
    /// with no rules opens the Rules window on it, but for Slow Network, as on the Mac, with the
    /// focus on the kind's switch, which says it's on. Otherwise screen readers hear what's true
    /// now from the Reqly window you're in, as nothing where the focus is says so, but while the
    /// Rules menu stays open, as Space on its entry leaves it, which says it's checked, or while
    /// the focus is on the kind's switch in the Rules window, which says it's on or off. The
    /// window you're in is the one you were in last when GTK says none is active, as GTK 4.14 and
    /// 4.18 do for a moment as the Rules menu closes, which may be as the session answers.
    func ruleKindSwitched(_ kind: RuleKind, isOn: Bool) {
        guard let rules = model.rules else { return }
        if isOn, kind != .slowNetwork, !rules.set.rules.contains(where: { $0.kind == kind }) {
            showRules(on: kind)?.focusPage()
            return
        }
        if liveWindow?.showsRulesMenu != true, rulesWindow?.hasFocus(onSwitchOf: kind) != true,
            let window = activeReqlyWindow ?? lastActiveWindow
        {
            let words = RuleWords.switched(kind, isOn: rules.set.kindsOn.contains(kind), network: rules.set.network)
            announce(window, words)
        }
    }
}
