import Testing

@testable import ReqlyApp

@Suite struct ActivationTokenTests {
    /// A main menu's entry chosen by a key waits for it to go up for half a second from when it
    /// went down, and no longer.
    @Test func waitsHalfASecondForAMenusKey() {
        #expect(ActivationToken.menuKeyWait(since: 1_000_000, now: 1_000_000) == 500_000)
        #expect(ActivationToken.menuKeyWait(since: 1_000_000, now: 1_120_000) == 380_000)
        #expect(ActivationToken.menuKeyWait(since: 1_000_000, now: 1_500_000) == nil)
        #expect(ActivationToken.menuKeyWait(since: 1_000_000, now: 9_000_000) == nil)
    }
}
