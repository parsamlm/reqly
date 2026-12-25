import Foundation
import ReqlyModel
import Testing

@testable import ReqlyApp

@Suite struct FrameWordsTests {
    /// The Rules button says which kinds are on, in the menu's order, as its icon shows one is.
    @Test func namesTheRulesButtonByTheKindsOn() {
        #expect(RulesMenu.name(kindsOn: []) == "Rules")
        #expect(RulesMenu.name(kindsOn: [.breakpoint]) == "Rules, Breakpoints on")
        #expect(RulesMenu.name(kindsOn: [.slowNetwork, .breakpoint]) == "Rules, Breakpoints and Slow Network on")
        #expect(
            RulesMenu.name(kindsOn: [.script, .mapLocal, .slowNetwork])
                == "Rules, Map Local, Scripts and Slow Network on")
    }

    /// An encrypted connection has only Copy URL and a Block rule, as on the Mac; Copy Response
    /// Body needs a response; Slow Network isn't a rule Add Rule makes.
    @Test func offersTheRequestMenusCommandsAsTheMacDoes() {
        let readable = RowTextTests.summary()
        #expect(RequestCommand.rowCommands.allSatisfy { $0.isAvailable(for: readable) })
        let waiting = RowTextTests.summary(status: nil, state: .waiting)
        #expect(!RequestCommand.copyResponseBody.isAvailable(for: waiting))
        #expect(RequestCommand.resend.isAvailable(for: waiting) && RequestCommand.copyCurl.isAvailable(for: waiting))
        let tunnel = RowTextTests.summary(kind: .tunnel, scheme: "https", status: nil)
        #expect(RequestCommand.rowCommands.filter { $0.isAvailable(for: tunnel) } == [.copyURL, .addRule(.block)])
        #expect(!RequestCommand.addRule(.slowNetwork).isAvailable(for: readable))
        #expect(!RequestCommand.ruleKinds.contains(.slowNetwork))
        #expect(!RequestCommand.detailsCommands.contains(.exportHAR))
        #expect(
            RequestCommand.rowCommands.map(\.title).prefix(6) == [
                "Copy URL", "Copy as cURL", "Copy Response Body", "Export as HAR…", "Resend", "Edit and Resend…",
            ])
        let names = RequestCommand.rowCommands.map(\.actionName)
        #expect(Set(names).count == names.count)
        #expect(names.contains("add-breakpoints") && names.contains("add-scripts"))
    }

    /// Keyboard Shortcuts lists every key once, the plan's among them, each with a name, in its
    /// sections, in order.
    @Test func listsEachShortcutOnce() {
        let items = ShortcutList.sections.flatMap(\.items)
        let keys = items.flatMap { $0.keys.split(separator: " ").map(String.init) }
        #expect(Set(keys).count == keys.count)
        #expect(items.allSatisfy { !$0.title.isEmpty })
        for planned in [
            "<Control>n", "<Control>o", "<Control>s", "<Shift><Control>e", "<Control>w", "<Shift><Control>c",
            "<Control><Alt>c", "<Shift><Control>b", "<Shift><Control>t", "<Control><Alt>Return", "<Control><Alt>r",
            "<Shift><Control>d", "<Control>question", "<Control>q", "<Control>comma", "<Control>Return",
            "<Control>l", "<Control>g", "<Shift><Control>g", "Delete",
        ] {
            #expect(keys.contains(planned), "Keyboard Shortcuts has no \(planned)")
        }
        #expect(RuleKind.allCases.compactMap(\.accelerator) == ["<Shift><Control>b", "<Shift><Control>t"])
        // One key for each item, which its row shows after its name: a range is a key each.
        #expect(items.allSatisfy { !$0.keys.contains(" ") })
        #expect(
            ShortcutList.sections.map(\.title) == [
                "General", "Sessions", "Traffic", "Requests", "Rules and Devices", "Editors",
            ])
    }

    /// Keyboard Shortcuts names each key that's a punctuation mark, such as Ctrl+?'s, for screen
    /// readers, which leave the mark out. GDK's names for marks are words in lowercase, such as
    /// `question`, unlike a letter's, `n`, or a named key's, `Return`.
    @Test func namesEachMarkInShortcuts() {
        #expect(ShortcutList.markName(in: "<Control>question") == "Question Mark")
        #expect(ShortcutList.markName(in: "<Control>comma") == "Comma")
        #expect(ShortcutList.markName(in: "<Control>n") == nil)
        #expect(ShortcutList.markName(in: "Escape") == nil)
        for item in ShortcutList.sections.flatMap(\.items) {
            let key = item.keys.split(separator: ">").last.map(String.init) ?? item.keys
            if key.count > 1, key.first?.isLowercase == true {
                #expect(ShortcutList.markName(in: item.keys) != nil, "\(item.title)'s key, \(key), has no name")
            }
        }
    }
}
