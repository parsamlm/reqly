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

    /// What waits for a menu's key runs in order, what comes once the key is up but before what
    /// waits has run too, and with no key down, at once.
    @MainActor @Test func runsWhatWaitsForAMenusKeyInOrder() {
        var ran: [String] = []
        ActivationToken.keyWentDown(36)
        ActivationToken.whenMenuKeyIsUp { ran.append("the Rules window") }
        ActivationToken.keyWentUp(36)
        ActivationToken.whenMenuKeyIsUp { ran.append("the script editor") }
        #expect(ran.isEmpty)
        // As the idle the key's going up asked for does.
        ActivationToken.runWaitingForMenuKey()
        #expect(ran == ["the Rules window", "the script editor"])
        ActivationToken.whenMenuKeyIsUp { ran.append("at once") }
        #expect(ran.last == "at once")
    }

    /// A window chosen by a menu's key comes forward once the key is up when another Reqly window
    /// is active, or none is while the key is down, as GTK says for a moment as a menu closes;
    /// and otherwise at once. The self-check's Add Rule ▸ Script… chosen by Enter checks that
    /// bringForward goes by it.
    @MainActor @Test func bringsAWindowForwardOnceAMenusKeyIsUp() {
        #expect(App.waitsToBringForward(shows: true, activeIsAnother: true, menuKeyIsDown: false))
        #expect(App.waitsToBringForward(shows: true, activeIsAnother: true, menuKeyIsDown: true))
        #expect(App.waitsToBringForward(shows: true, activeIsAnother: nil, menuKeyIsDown: true))
        #expect(!App.waitsToBringForward(shows: true, activeIsAnother: nil, menuKeyIsDown: false))
        #expect(!App.waitsToBringForward(shows: true, activeIsAnother: false, menuKeyIsDown: true))
        #expect(!App.waitsToBringForward(shows: false, activeIsAnother: true, menuKeyIsDown: true))
        ActivationToken.keyWentDown(36)
        #expect(ActivationToken.isMenuKeyDown)
        ActivationToken.keyWentUp(36)
        #expect(!ActivationToken.isMenuKeyDown)
    }
}
