import Foundation
import LinuxDesktop
import ReqlyModel
import Testing

@testable import ReqlyApp

/// The notification area's menu and words, and when the live window comes back once the icon has
/// gone, without a bus.
@Suite struct TrayTests {
    /// The menu, in plain entries, as the Mac's and Windows' panel have it: the status line, Start
    /// or Stop Capturing, the traffic, the rule kinds as checkmarks, Decrypt HTTPS… and Devices…,
    /// Open Reqly and Settings…, and Quit Reqly, with separators between the groups.
    @Test func listsTheMenu() {
        var state = TrayMenu.State()
        state.capture = .capturing
        state.port = 9090
        state.sessionIsOpen = true
        state.requests = 1234
        state.bytes = 5_600_000
        state.kindsOn = [.breakpoint]
        let entries = TrayMenu.layout(state).entries
        #expect(
            entries.map { $0.isSeparator ? "—" : $0.label } == [
                "Capturing on Port 9090", "Stop Capturing", TrayMenu.traffic(requests: 1234, bytes: 5_600_000), "—",
                "Breakpoints",
                "Slow Network", "—", "Decrypt HTTPS…", "Devices…", "—", "Open Reqly", "Settings…", "—", "Quit Reqly",
            ])
        #expect(entries.filter { !$0.isEnabled }.map(\.id) == [TrayMenu.status, TrayMenu.traffic])
        #expect(entries.filter { $0.isOn != nil }.map(\.id) == [TrayMenu.breakpoints, TrayMenu.slowNetwork])
        #expect(entries.first { $0.id == TrayMenu.breakpoints }?.isOn == true)
        #expect(entries.first { $0.id == TrayMenu.slowNetwork }?.isOn == false)
        // The IDs clicks name never change, whatever the menu shows.
        #expect(
            entries.filter { !$0.isSeparator }.map(\.id) == [
                TrayMenu.status, TrayMenu.capture, TrayMenu.traffic, TrayMenu.breakpoints, TrayMenu.slowNetwork,
                TrayMenu.decryptHTTPS, TrayMenu.devices, TrayMenu.openReqly, TrayMenu.settings, TrayMenu.quit,
            ])
        #expect(Set(entries.map(\.id)).count == entries.count)
    }

    /// Start or Stop Capturing waits for the session to open, and for capturing to start or stop;
    /// the rule kinds wait for the rules.
    @Test func disablesWhatCantBeChosenYet() {
        func capture(_ state: TrayMenu.State) -> DBusMenuEntry? {
            TrayMenu.layout(state).entries.first { $0.id == TrayMenu.capture }
        }
        var state = TrayMenu.State()
        #expect(capture(state)?.label == "Start Capturing" && capture(state)?.isEnabled == false)
        #expect(TrayMenu.layout(state).entries.first { $0.id == TrayMenu.breakpoints }?.isEnabled == false)
        state.sessionIsOpen = true
        #expect(capture(state)?.isEnabled == true)
        for busy in [AppModel.Capture.starting, .stopping] {
            state.capture = busy
            #expect(capture(state)?.isEnabled == false)
        }
        state.capture = .capturing
        #expect(capture(state)?.label == "Stop Capturing" && capture(state)?.isEnabled == true)
        state.kindsOn = []
        #expect(TrayMenu.layout(state).entries.first { $0.id == TrayMenu.slowNetwork }?.isEnabled == true)
    }

    /// A click on Start or Stop Capturing starts capturing only while it's stopped, and stops it
    /// only while it captures: a click a panel sent before it heard of a start or a stop, as the
    /// entry was disabled, does nothing, so it never starts capturing again.
    @Test func switchesCapturingOnlyAsTheEntrySaid() {
        #expect(TrayMenu.startsCapturing(onClickWhile: .stopped) == true)
        #expect(TrayMenu.startsCapturing(onClickWhile: .capturing) == false)
        #expect(TrayMenu.startsCapturing(onClickWhile: .starting) == nil)
        #expect(TrayMenu.startsCapturing(onClickWhile: .stopping) == nil)
    }

    /// Changes to the menu but the traffic's go to the panels at once; the traffic's alone wait
    /// for their second.
    @Test func pacesOnlyTheTraffic() {
        var state = TrayMenu.State()
        state.sessionIsOpen = true
        let before = TrayMenu.layout(state)
        state.requests = 3
        state.bytes = 2048
        #expect(!TrayMenu.changesMoreThanTraffic(TrayMenu.layout(state), from: before))
        state.capture = .starting
        #expect(TrayMenu.changesMoreThanTraffic(TrayMenu.layout(state), from: before))
        state.capture = .stopped
        state.kindsOn = [.slowNetwork]
        #expect(TrayMenu.changesMoreThanTraffic(TrayMenu.layout(state), from: before))
        state.kindsOn = nil
        state.update = "Reqly 1.1.0 Is Available…"
        #expect(TrayMenu.changesMoreThanTraffic(TrayMenu.layout(state), from: before))
    }

    /// The status line, as menus write their entries, and the tooltip, as Windows' says it.
    @Test func saysWhetherItCaptures() {
        var state = TrayMenu.State()
        state.port = 9191
        #expect(TrayMenu.status(state) == "Not Capturing" && TrayMenu.tooltip(state) == "Not capturing")
        state.couldntStart = true
        #expect(TrayMenu.status(state) == "Couldn't Start Capturing")
        #expect(TrayMenu.tooltip(state) == "Couldn't start capturing")
        state.capture = .starting
        #expect(TrayMenu.status(state) == "Starting…" && TrayMenu.tooltip(state) == "Starting…")
        state.capture = .capturing
        #expect(TrayMenu.status(state) == "Capturing on Port 9191")
        #expect(TrayMenu.tooltip(state) == "Capturing on port 9191")
        state.capture = .stopping
        #expect(TrayMenu.status(state) == "Stopping…" && TrayMenu.tooltip(state) == "Stopping…")
    }

    /// The traffic, as Windows' panel sums it up, and the update entry's slot, before Quit.
    @Test func sumsUpTheTraffic() {
        let english = Locale(identifier: "en_US")
        #expect(TrayMenu.traffic(requests: 1234, bytes: 5_600_000, locale: english) == "1,234 requests · 5.6 MB")
        #expect(TrayMenu.traffic(requests: 1, bytes: 713) == "1 request · 713 B")
        #expect(TrayMenu.traffic(requests: 0, bytes: 0).hasPrefix("0 requests · "))
        var state = TrayMenu.State()
        state.update = "Reqly 1.1.0 Is Available…"
        let entries = TrayMenu.layout(state).entries
        #expect(entries.suffix(4).map(\.label) == ["Settings…", "Reqly 1.1.0 Is Available…", "", "Quit Reqly"])
        #expect(entries.first { $0.label == "Reqly 1.1.0 Is Available…" }?.id == TrayMenu.update)
    }

    /// The live window comes back once the icon has been gone for 10 seconds of the session
    /// unlocked: a lock stops the clock, an unlock starts it again, and an icon that comes back
    /// stops it.
    @Test func bringsTheWindowBackAfterTenUnlockedSeconds() {
        var absence = IconAbsence()
        #expect(absence.due == nil && !absence.isDue(at: 1000))
        absence.iconWent(at: 100)
        #expect(absence.due == 110 && !absence.isDue(at: 109.9) && absence.isDue(at: 110))
        // Going again changes nothing: it's been gone since 100.
        absence.iconWent(at: 105)
        #expect(absence.due == 110)
        absence.iconCame()
        #expect(absence.due == nil && !absence.isDue(at: 200))

        // Locked as it goes, as GNOME's extension goes with the lock: it waits.
        absence.lockChanged(isLocked: true, at: 300)
        absence.iconWent(at: 301)
        #expect(absence.due == nil && !absence.isDue(at: 10_000))
        // Unlocked: 10 seconds from then.
        absence.lockChanged(isLocked: false, at: 400)
        #expect(absence.due == 410)
        // Saying it's unlocked again doesn't start the clock again.
        absence.lockChanged(isLocked: false, at: 405)
        #expect(absence.due == 410)
        // Locked again partway: the clock stops, and starts from the start at the next unlock.
        absence.lockChanged(isLocked: true, at: 406)
        #expect(absence.due == nil)
        absence.lockChanged(isLocked: false, at: 500)
        #expect(absence.due == 510 && absence.isDue(at: 510))
        // A lock while the icon shows starts nothing.
        absence.iconCame()
        absence.lockChanged(isLocked: true, at: 600)
        absence.lockChanged(isLocked: false, at: 601)
        #expect(absence.due == nil)
    }

    /// The one-time notice, which says Reqly goes on capturing only while it does, and Settings'
    /// row when no notification area shows.
    @Test func saysItGoesOn() {
        #expect(
            TrayWords.goesOn(isCapturing: true)
                == "It goes on capturing. To open it again or quit it, use its icon in your panel.")
        #expect(TrayWords.goesOn(isCapturing: false) == "To open it again or quit it, use its icon in your panel.")
        #expect(
            TrayWords.noNotificationArea
                == "Your desktop shows no notification area, so closing Reqly's window quits Reqly. On GNOME, the "
                + "AppIndicator extension adds one.")
    }
}
