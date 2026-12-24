import Foundation
import ReqlyModel
import Testing

@testable import ReqlyApp

@Suite struct SharedWordsTests {
    /// The status line adds each feature's note after what capturing says, and its tooltip and
    /// screen readers have each note's sentence.
    @Test func addsTheStatusLinesNotes() {
        let plain = StatusLine(status: "Not capturing · Port 9090")
        #expect(plain.text == "Not capturing · Port 9090")
        #expect(plain.tooltip == plain.text)
        #expect(plain.description.isEmpty)
        let noted = StatusLine(
            status: "Capturing on port 9090",
            notes: [
                StatusNote(text: "Devices can connect", sentence: "Devices on this network can connect."),
                StatusNote(
                    text: "Via proxy.example.com:8080",
                    sentence: "Traffic goes through the upstream proxy at proxy.example.com:8080."),
            ])
        #expect(noted.text == "Capturing on port 9090 · Devices can connect · Via proxy.example.com:8080")
        #expect(
            noted.tooltip
                == "Capturing on port 9090 · Devices can connect · Via proxy.example.com:8080\n"
                + "Devices on this network can connect.\n"
                + "Traffic goes through the upstream proxy at proxy.example.com:8080.")
        #expect(
            noted.description
                == "Devices on this network can connect. Traffic goes through the upstream proxy at "
                + "proxy.example.com:8080.")
        // The rest of what capturing says comes last, after the notes, so a narrow window cuts it
        // first.
        let advice = "Apps keep connections they already had open, so restart Firefox to capture all of its traffic"
        let advised = StatusLine(
            status: "Capturing on port 9090",
            notes: [StatusNote(text: "Breakpoints on", sentence: "Breakpoints are on.")],
            rest: "Proxy set for GNOME · \(advice)")
        #expect(advised.text == "Capturing on port 9090 · Breakpoints on · Proxy set for GNOME · \(advice)")
        #expect(advised.tooltip == advised.text + "\nBreakpoints are on.")
        #expect(advised.description == "Breakpoints are on.")
        let stopped = StatusLine(status: "Not capturing · Port 9090", rest: advice)
        #expect(stopped.text == "Not capturing · Port 9090 · \(advice)")
    }

    /// The rules' notes: the kinds that act on requests, in the Rules menu's order, said as their
    /// names need, then Slow Network, with its profile and what it slows.
    @Test func saysWhichRuleKindsAreOn() {
        #expect(RulesNotes.notes(kindsOn: [], network: NetworkConditions()).isEmpty)
        #expect(
            RulesNotes.notes(kindsOn: [.breakpoint], network: NetworkConditions()) == [
                StatusNote(
                    text: "Breakpoints on",
                    sentence: "Breakpoints are on, so their rules act on the requests they match.")
            ])
        #expect(
            RulesNotes.notes(kindsOn: [.mapLocal], network: NetworkConditions()).map(\.sentence) == [
                "Map Local is on, so its rules act on the requests they match."
            ])
        let lte = NetworkConditions(profile: .lte, hosts: ["api.weatherly.dev", " "])
        let several = RulesNotes.notes(kindsOn: [.block, .breakpoint, .slowNetwork, .rewrite], network: lte)
        #expect(several.map(\.text) == ["Breakpoints, Rewrite and Block on", "Slow Network: LTE"])
        #expect(
            several[0].sentence
                == "Breakpoints, Rewrite and Block are on, so their rules act on the requests they match.")
        #expect(several[1].sentence == "Slow Network slows traffic to api.weatherly.dev, with the LTE profile.")
        let two = NetworkConditions(profile: .threeG, hosts: ["api.weatherly.dev", "maps.weatherly.dev"])
        #expect(
            RulesNotes.notes(kindsOn: [.slowNetwork], network: two).map(\.sentence) == [
                "Slow Network slows traffic to 2 hosts, with the 3G profile."
            ])
        #expect(
            RulesNotes.notes(kindsOn: [.slowNetwork], network: NetworkConditions()).map(\.sentence) == [
                "Slow Network slows all traffic, with the 3G profile."
            ])
    }

    /// What needs you: a held request names its breakpoint, and says what waits, by its method and
    /// host, with no URL for GNOME Shell to show as a link; a device says where it is; each has the
    /// button that shows it, and an ID of its own.
    @Test func saysWhatNeedsYou() {
        let forecast = "https://api.weatherly.dev/v2/forecast?days=3"
        #expect(Attention.request(method: "GET", url: forecast) == "GET to api.weatherly.dev")
        #expect(Attention.request(method: "POST", url: "http://127.0.0.1:8080/ok") == "POST to 127.0.0.1")
        #expect(Attention.request(method: "GET", url: "/v2/forecast") == "GET")
        #expect(Attention.request(method: "GET", url: "") == "GET")
        let request = Attention(
            .paused(ExchangeID(rawValue: 7), breakpoint: "API", message: "GET to api.weatherly.dev"))
        #expect(request.title == "Request paused by breakpoint “API”")
        #expect(request.body == "GET to api.weatherly.dev waits until you continue it.")
        #expect(!request.body.contains("://"))
        #expect(request.button == "Show")
        #expect(request.id == "paused-7")
        var response = Attention(.paused(ExchangeID(rawValue: 8), breakpoint: "Forecast", message: ""))
        response.part = .response
        #expect(response.title == "Response paused by breakpoint “Forecast”")
        #expect(response.body == "It waits until you continue it.")
        let device = Attention(deviceWaiting: "a1", address: "192.168.1.23")
        #expect(device.title == "A device wants to use Reqly")
        #expect(
            device.body == "A device at 192.168.1.23 wants to send its traffic through Reqly. Allow it only if it's "
                + "yours.")
        #expect(device.button == "Review…")
        #expect(device.id == "device-a1")
    }

    /// Before libadwaita 1.7, which says a toast and its button itself, screen readers hear a
    /// toast's words, then its button, as one.
    @Test func saysAToastsButton() {
        #expect(DetailsBlocks.spokenToast("Copied", button: nil) == "Copied")
        #expect(DetailsBlocks.spokenToast(RuleWords.deleted, button: "Undo") == "Rule deleted. Undo button")
        let request = Attention(.paused(ExchangeID(rawValue: 7), breakpoint: "API", message: "GET"))
        #expect(
            DetailsBlocks.spokenToast(request.title, button: request.button)
                == "Request paused by breakpoint “API”. Show button")
        let device = Attention(deviceWaiting: "a1", address: "192.168.1.23")
        #expect(
            DetailsBlocks.spokenToast(device.title, button: device.button)
                == "A device wants to use Reqly. Review… button")
        #expect(DetailsBlocks.spokenToast("Couldn't open it.", button: "Show") == "Couldn't open it. Show button")
        #expect(DetailsBlocks.spokenToast("", button: "Undo") == "Undo button")
    }

    /// A notification while no Reqly window is active, a toast in one that is, unless it shows what
    /// needs you already.
    @Test func getsYourAttentionWhereYouAre() {
        #expect(AttentionWay.choose(activeWindowShowsIt: nil) == .notification)
        #expect(AttentionWay.choose(activeWindowShowsIt: false) == .toast)
        #expect(AttentionWay.choose(activeWindowShowsIt: true) == .nothing)
    }

    /// Ctrl+1 to Ctrl+5 choose the pages every request has, and Ctrl+6 Messages, which is between
    /// Response and Raw in the tabs.
    @Test func keysTheDetailsPages() {
        #expect(DetailsPane.Page.allCases == [.overview, .request, .response, .messages, .raw, .timing])
        #expect(DetailsPane.Page.always == [.overview, .request, .response, .raw, .timing])
        #expect(DetailsPane.Page.allCases.map(\.key) == [1, 2, 3, 6, 4, 5])
        #expect(DetailsPane.Page.messages.title == "Messages")
    }
}
