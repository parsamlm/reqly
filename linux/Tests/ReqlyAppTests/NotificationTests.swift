import Foundation
import ReqlyModel
import Testing

@testable import ReqlyApp

@Suite struct NotificationTests {
    private let paused = Attention(.paused(ExchangeID(rawValue: 7), breakpoint: "API", message: "GET to example.com"))
    private let device = Attention(deviceWaiting: "a1", address: "192.168.1.23")

    /// GLib's way where GNOME serves GTK's notifications, in a sandbox, or where GLib is told
    /// which way, and Reqly's own to the desktop's server everywhere else, as on Plasma.
    @Test func choosesWhoSendsTheNotifications() {
        #expect(NotificationServer.choose(gtkServerRuns: true, environment: [:], isSandboxed: false) == .glib)
        #expect(NotificationServer.choose(gtkServerRuns: false, environment: [:], isSandboxed: false) == .freedesktop)
        #expect(NotificationServer.choose(gtkServerRuns: false, environment: [:], isSandboxed: true) == .glib)
        let named = ["GNOTIFICATION_BACKEND": "freedesktop"]
        #expect(NotificationServer.choose(gtkServerRuns: false, environment: named, isSandboxed: false) == .glib)
        let portal = ["GIO_USE_PORTALS": "1"]
        #expect(NotificationServer.choose(gtkServerRuns: false, environment: portal, isSandboxed: false) == .glib)
        let neither = ["GNOTIFICATION_BACKEND": "", "GIO_USE_PORTALS": "0"]
        #expect(
            NotificationServer.choose(gtkServerRuns: false, environment: neither, isSandboxed: false) == .freedesktop)
        #expect(NotificationServer.isSandboxed(environment: ["SNAP": "/snap/reqly/1"]))
    }

    /// A paused request's notification stays until it's answered, a device's and the one-time
    /// notice's as long as the desktop's others, and each runs the action that shows it, the
    /// notice's its own, not the main menu's Show Live Traffic, which waits for dialogs.
    @Test func showsEachNotificationForItsTime() {
        let notice = Attention(.stillRunning(isCapturing: true))
        #expect(paused.notificationTimeout == 0)
        #expect(device.notificationTimeout == -1 && notice.notificationTimeout == -1)
        #expect(paused.action == "show-paused")
        #expect(device.action == "review-device")
        #expect(notice.action == "show-live" && notice.actionTarget() == nil)
    }

    /// The server's ID is kept from its answer, a click finds what it's about with the token that
    /// came before it, and a withdrawn notification is closed by the server's ID.
    @Test func followsANotificationFromSentToClosed() {
        var sent = SentNotifications()
        let (call, replaces) = sent.send(paused)
        #expect(replaces == 0)
        let unwanted = sent.answered(paused.id, call: call, serverID: 41)
        #expect(unwanted == nil)
        #expect(sent.notifications[paused.id]?.serverID == 41)
        // Another app's token and click, and a click with no token, as Cinnamon's.
        sent.tokenCame(99, "theirs")
        let theirs = sent.clicked(99)
        #expect(theirs?.attention == nil)
        let withoutToken = sent.clicked(41)
        #expect(withoutToken?.attention == paused)
        #expect(withoutToken?.token == nil)
        // An empty token is none.
        sent.tokenCame(41, "")
        let emptyToken = sent.clicked(41)
        #expect(emptyToken?.attention == paused)
        #expect(emptyToken?.token == nil)
        sent.tokenCame(41, "plasma-token")
        let click = sent.clicked(41)
        #expect(click?.attention == paused)
        #expect(click?.token == "plasma-token")
        // The token goes with its click.
        let again = sent.clicked(41)
        #expect(again?.token == nil)
        let closes = sent.withdraw(paused.id)
        #expect(closes == 41)
        let twice = sent.withdraw(paused.id)
        #expect(twice == nil)
        let afterwards = sent.clicked(41)
        #expect(afterwards?.attention == nil)
    }

    /// One that expired stays, so it's closed as it's withdrawn, as Plasma's list keeps it; one
    /// you dismissed, or that the server closed, goes.
    @Test func closesAnExpiredNotificationButNotADismissedOne() {
        var sent = SentNotifications()
        let pausedCall = sent.send(paused).call
        _ = sent.answered(paused.id, call: pausedCall, serverID: 5)
        let deviceCall = sent.send(device).call
        _ = sent.answered(device.id, call: deviceCall, serverID: 6)
        sent.tokenCame(5, "token")
        sent.closed(5, reason: 1)
        let expiredClick = sent.clicked(5)
        #expect(expiredClick?.token == nil)
        let expired = sent.withdraw(paused.id)
        #expect(expired == 5)
        sent.closed(6, reason: 2)
        let dismissed = sent.withdraw(device.id)
        #expect(dismissed == nil)
        let call = sent.send(paused).call
        _ = sent.answered(paused.id, call: call, serverID: 7)
        sent.closed(7, reason: 3)
        let closed = sent.withdraw(paused.id)
        #expect(closed == nil)
    }

    /// A notification withdrawn before the server answers is closed once it does; one sent again
    /// takes the place of the one before, which is closed if the server shows both.
    @Test func closesWhatTheServerShowsThatReqlyNoLongerWants() {
        var sent = SentNotifications()
        let early = sent.send(paused).call
        let notYet = sent.withdraw(paused.id)
        #expect(notYet == nil)
        let late = sent.answered(paused.id, call: early, serverID: 10)
        #expect(late == 10)

        // Sent twice before the first answer: the first one's is closed.
        let first = sent.send(paused).call
        let second = sent.send(paused)
        #expect(second.replaces == 0)
        let firstAnswer = sent.answered(paused.id, call: first, serverID: 11)
        #expect(firstAnswer == 11)
        let secondAnswer = sent.answered(paused.id, call: second.call, serverID: 12)
        #expect(secondAnswer == nil)

        // Sent again once answered: in its place, or, where the server shows a new one, closed.
        let third = sent.send(paused)
        #expect(third.replaces == 12)
        let inPlace = sent.answered(paused.id, call: third.call, serverID: 12)
        #expect(inPlace == nil)
        let fourth = sent.send(paused)
        let beside = sent.answered(paused.id, call: fourth.call, serverID: 13)
        #expect(beside == 12)
        let last = sent.withdraw(paused.id)
        #expect(last == 13)
    }

    /// A notification the server didn't take is forgotten, unless it took the place of one the
    /// server still shows, which is closed as it's withdrawn.
    @Test func forgetsANotificationTheServerDidntTake() {
        var sent = SentNotifications()
        let call = sent.send(device).call
        sent.failed(device.id, call: call)
        #expect(sent.notifications[device.id] == nil)
        let shown = sent.send(device).call
        _ = sent.answered(device.id, call: shown, serverID: 20)
        let replacing = sent.send(device).call
        sent.failed(device.id, call: replacing)
        let closes = sent.withdraw(device.id)
        #expect(closes == 20)
    }

    /// Once the server goes, its IDs mean nothing, as the next gives them out again, to other
    /// apps' too: nothing is closed or clicked by them, and a notification sent again takes the
    /// place of none. The next one's answer to a call the first didn't answer is kept.
    @Test func forgetsTheIDsOfAServerThatWent() {
        var sent = SentNotifications()
        sent.serverIs(":1.1")
        let shown = sent.send(paused).call
        _ = sent.answered(paused.id, call: shown, serverID: 7, from: ":1.1")
        sent.tokenCame(7, "plasma-token")
        let unanswered = sent.send(device).call
        sent.serverIs(nil)
        let click = sent.clicked(7)
        #expect(click == nil)
        // The next server, which the call it didn't answer started, answers it.
        sent.serverIs(":1.2")
        let answer = sent.answered(device.id, call: unanswered, serverID: 1, from: ":1.2")
        #expect(answer == nil)
        #expect(sent.notifications[device.id]?.serverID == 1)
        let again = sent.send(paused)
        #expect(again.replaces == 0)
        let closes = sent.withdraw(device.id)
        #expect(closes == 1)
    }

    /// A server that gave up the name to another while it still ran answers a call it took
    /// before: what it shows is closed there, and forgotten, as the one there now may give its ID
    /// to another app's.
    @Test func closesWhatAServerThatGaveUpTheNameShows() {
        var sent = SentNotifications()
        sent.serverIs(":1.1")
        let call = sent.send(paused).call
        sent.serverIs(":1.2")
        let closes = sent.answered(paused.id, call: call, serverID: 9, from: ":1.1")
        #expect(closes == 9)
        #expect(sent.notifications[paused.id] == nil)
        let click = sent.clicked(9)
        #expect(click == nil)
        // One that let the name go, with no other to take it, the same.
        var released = SentNotifications()
        released.serverIs(":1.3")
        let held = released.send(device).call
        released.serverIs(nil)
        let closesThere = released.answered(device.id, call: held, serverID: 4, from: ":1.3")
        #expect(closesThere == 4)
        released.serverIs(":1.4")
        let none = released.withdraw(device.id)
        #expect(none == nil)
        // Before the bus has said who has the name, the answer is the server's there.
        var early = SentNotifications()
        let first = early.send(device).call
        let kept = early.answered(device.id, call: first, serverID: 3, from: ":1.5")
        #expect(kept == nil)
        #expect(early.notifications[device.id]?.serverID == 3)
    }
}
