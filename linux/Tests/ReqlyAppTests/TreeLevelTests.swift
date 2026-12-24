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

    /// The description says it only where GTK hands screen readers no level: before 4.15.1, as
    /// on Ubuntu 24.04's 4.14, and not on Debian 13's 4.18 or Ubuntu 26.04's 4.22, where Orca said
    /// it twice.
    @Test func describesTheLevelOnlyWhereGTKDoesNot() {
        #expect(TreeRows.describesLevel(gtk: 4, 14, 5))
        #expect(TreeRows.describesLevel(gtk: 4, 15, 0))
        #expect(!TreeRows.describesLevel(gtk: 4, 15, 1))
        #expect(!TreeRows.describesLevel(gtk: 4, 18, 6))
        #expect(!TreeRows.describesLevel(gtk: 4, 22, 0))
    }
}
