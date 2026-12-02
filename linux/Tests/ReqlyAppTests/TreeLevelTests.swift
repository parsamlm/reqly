import Foundation
import Testing

@testable import ReqlyApp

@Suite struct TreeLevelTests {
    /// A tree row's description says how deep it is, the root at 1, as screen readers hear it
    /// after the row's words.
    @Test func saysHowDeepARowIs() {
        let english = Locale(identifier: "en_US")
        #expect(TreeRows.level(1, locale: english) == "Level 1")
        #expect(TreeRows.level(3, locale: english) == "Level 3")
        #expect(TreeRows.level(1_200, locale: english) == "Level 1,200")
    }
}
