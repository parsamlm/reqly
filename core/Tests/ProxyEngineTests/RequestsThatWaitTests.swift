import CertificateAuthority
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import ProxyEngine
import ReqlyModel
import Synchronization
import Testing

/// Requests an app sends behind one whose response hasn't all gone, which wait for it (HTTP pipelining), when the
/// app's connection closes first, by the app or by Reqly: Reqly takes none of them, over plain HTTP or inside a
/// decrypted tunnel, and records each as an exchange that failed, with what the app sent for it and nothing from a
/// server, as none reached one. It does the same with what the app sends once Reqly is done with the connection, which
/// is closing, such as a request on a new stream of an HTTP/2 connection.
@Suite(.timeLimit(.minutes(1))) struct RequestsThatWaitTests {
    /// How the app's connection closes.
    enum Close: String, CaseIterable, Sendable {
        /// The app sends something Reqly can't read.
        case garbage
        /// The app closes it.
        case app
    }

    @Test(arguments: [false, true], Close.allCases)
    func takesNoneBehindAResponseStillGoing(decrypted: Bool, close: Close) async throws {
        try await withWaitingApp(decrypted: decrypted) { app in
            let id = UUID().uuidString
            let waiting = UUID().uuidString
            try await app.connection.send(
                app.request("GET", "/held?id=\(id)") + app.request("POST", "/held?id=\(waiting)", body: "waited"))
            try await waitUntil { heldResponseCount(id) == 1 }
            try await Task.sleep(for: .milliseconds(500))
            try await app.close(close)
            let first = await failedRecord(of: "/held?id=\(id)", in: app.log)
            #expect(first.compactMap(\.failure) == [.appClosed()])
            let second = await failedRecord(of: "/held?id=\(waiting)", in: app.log)
            #expect(second.map(\.name) == ["requestHead", "requestBody", "requestEnd", "failed"])
            #expect(second.first?.requestHead?.method == "POST")
            #expect(Data(second.compactMap(\.requestData).joined()) == Data("waited".utf8))
            #expect(second.compactMap(\.failure) == [.appClosed()])
            // Its head and end have the times Reqly read them, which the app sent them at, long before it closed.
            let times = second.compactMap(\.time)
            if let failed = times.last {
                #expect(times.dropLast().allSatisfy { failed.timeIntervalSince($0) > 0.3 })
            }
            try await Task.sleep(for: .milliseconds(200))
            #expect(heldResponseCount(waiting) == 0)
            #expect(!app.connection.received.all.text.contains("400 Bad Request"))
            releaseHeldResponses(1, of: id)
        }
    }

    /// How the app's connection closes as the end of the first response comes, and which of the two comes first.
    enum Window: CaseIterable, Sendable {
        case endThenGarbage, garbageThenEnd, endThenClose, closeThenEnd

        var close: Close {
            switch self {
            case .endThenGarbage, .garbageThenEnd: .garbage
            case .endThenClose, .closeThenEnd: .app
            }
        }

        var closesFirst: Bool { self == .garbageThenEnd || self == .closeThenEnd }

        /// The order the window is for: Reqly reads first what comes first.
        var order: ForwardingTests.WindowOrder { closesFirst ? .appFirst : .endFirst }
    }

    @Test(arguments: [false, true], Window.allCases)
    func takesNoneAsAResponseEnds(decrypted: Bool, window: Window) async throws {
        // The connection closes in the same turn of Reqly's one event loop as the end of the first response comes, as
        // the test holds the loop up until both are there, the one sent before the other. Whichever Reqly reads first,
        // the end, after which the second request would wait only for Reqly to be done with that read, or what the app
        // did, Reqly doesn't take the second request, though the close of a decrypted tunnel waits for the app's
        // close_notify. Nothing says which of the two connections Reqly reads first in that turn: Windows' event loop
        // goes through its sockets in the order they came, so it reads the app's first. So the check tells from the
        // session which it read first, goes again when that isn't what came first, or what the app did came only in a
        // later turn, and says what it couldn't check if no try had the order the window is for.
        for _ in 0..<3 {
            if try await closeAsAResponseEnds(decrypted: decrypted, window: window) == window.order { return }
        }
        let first = window.closesFirst ? "what the app did" : "the end of the response"
        print("Not checked: in no try did Reqly read \(first) first, for \(window), decrypted: \(decrypted)")
    }

    /// One try of the check above: the order Reqly read the end of the first response and what the app did in.
    private func closeAsAResponseEnds(decrypted: Bool, window: Window) async throws -> ForwardingTests.WindowOrder {
        var order = ForwardingTests.WindowOrder.appLater
        try await withWaitingApp(decrypted: decrypted, oneLoop: true) { app in
            let id = UUID().uuidString
            let waiting = UUID().uuidString
            try await app.connection.send(
                app.request("GET", "/held?id=\(id)") + app.request("GET", "/held?id=\(waiting)"))
            try await waitUntil { heldResponseCount(id) == 1 }
            let held = try await HeldLoop.holding(try #require(app.loop))
            do {
                if window.closesFirst {
                    try await app.startClosing(window.close)
                    try await Task.sleep(for: .milliseconds(100))
                }
                releaseHeldResponses(1, of: id)
                try await waitUntil { heldResponsesSent(id) == 1 }
                if !window.closesFirst {
                    try await Task.sleep(for: .milliseconds(100))
                    try await app.startClosing(window.close)
                }
                // The system takes a moment to bring what was sent to Reqly's side of each connection.
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                held.letGo()
                throw error
            }
            held.letGo()
            try await waitUntil { !app.connection.channel.isActive }
            let second = await failedRecord(of: "/held?id=\(waiting)", in: app.log)
            order = ForwardingTests.order(of: app.log.events, first: "/held?id=\(id)", next: "/held?id=\(waiting)")
            let got = app.connection.received.all.text
            switch order {
            case .endFirst:
                #expect(got.hasSuffix("\r\n\r\nheld"))
            case .appFirst:
                #expect(got.isEmpty)
            case .appLater:
                // Reqly took the second request before what the app did came, and rightly sent it to the server: the
                // try missed its window.
                releaseHeldResponses(1, of: waiting)
                return
            }
            #expect(second.map(\.name) == ["requestHead", "requestEnd", "failed"])
            #expect(second.compactMap(\.failure) == [.appClosed()])
            try await Task.sleep(for: .milliseconds(200))
            #expect(heldResponseCount(waiting) == 0)
        }
        return order
    }

    /// How Reqly comes to close a decrypted tunnel itself.
    enum TunnelClose: CaseIterable, Sendable {
        /// The app sends something Reqly can't read.
        case garbage
        /// The host is no longer decrypted, so Reqly closes the tunnel, which was decrypted the old way.
        case decryptionChanges
        /// Capturing stops.
        case captureStops

        /// What the exchanges the close cuts short fail with.
        var failure: ExchangeFailure { self == .captureStops ? .captureStopped : .appClosed() }
    }

    @Test(arguments: TunnelClose.allCases)
    func takesNoneAsAResponseEndsWhileADecryptedTunnelCloses(_ close: TunnelClose) async throws {
        // Reqly's close of a decrypted tunnel waits for the app's close_notify, which an app that doesn't read yet
        // doesn't send. Reqly is done with the connection meanwhile, so the first response, which the server sends
        // now, doesn't end, as it couldn't reach the app, and the second request doesn't go.
        try await withWaitingApp(decrypted: true) { app in
            let id = UUID().uuidString
            let waiting = UUID().uuidString
            try await app.connection.send(
                app.request("GET", "/held?id=\(id)") + app.request("GET", "/held?id=\(waiting)"))
            try await waitUntil { heldResponseCount(id) == 1 }
            let channel = app.connection.channel
            try await channel.setOption(.autoRead, value: false).get()
            let stopping = try await app.startClosingTheTunnel(close)
            // Once Reqly is done with the connection, which the first exchange failing says, or after a second.
            await failedRecord(of: "/held?id=\(id)", in: app.log, waiting: .seconds(1))
            releaseHeldResponses(1, of: id)
            try await waitUntil { heldResponsesSent(id) == 1 }
            try await Task.sleep(for: .milliseconds(300))
            #expect(heldResponseCount(waiting) == 0)
            let second = await failedRecord(of: "/held?id=\(waiting)", in: app.log)
            #expect(second.map(\.name) == ["requestHead", "requestEnd", "failed"])
            #expect(second.compactMap(\.failure) == [close.failure])
            // Nor does the session show the first response whole, which the app couldn't get.
            let first = await failedRecord(of: "/held?id=\(id)", in: app.log, waiting: .zero)
            #expect(first.compactMap(\.failure) == [close.failure])
            #expect(first.filter(\.isResponseEnd).isEmpty)
            try await channel.setOption(.autoRead, value: true).get()
            channel.read()
            try await waitUntil { !channel.isActive }
            await stopping?.value
            releaseHeldResponses(1, of: waiting)
        }
    }

    @Test(arguments: [TunnelClose.decryptionChanges, .captureStops])
    func takesNoneOnHTTP2WhileReqlyClosesADecryptedTunnel(_ close: TunnelClose) async throws {
        // The same over HTTP/2, where the streams would hear of the close only once it's done, as their connection
        // does: the response on one stream doesn't end, and a request the app sends on a new stream meanwhile doesn't
        // go, and is recorded as one that waited, with its head as Reqly records any, its cookies in one header.
        try await withDecryptingHarness { harness in
            let (channel, opened) = try await harness.openTunnel(inside: .http2, trusting: harness.reqlyRoot, to: nil)
            let multiplexer = try #require(opened)
            let authority = harness.origin.authority
            let id = UUID().uuidString
            let late = UUID().uuidString
            let firstStream = Task {
                try? await sendOverStream(multiplexer, .GET, "/held?id=\(id)", authority: authority)
            }
            try await waitUntil { heldResponseCount(id) == 1 }
            try await channel.setOption(.autoRead, value: false).get()
            let stopping = startClosingTunnels(close, proxy: harness.proxy, authority: harness.authority)
            await failedRecord(of: "/held?id=\(id)", in: harness.log, waiting: .seconds(1))
            let cookies = HTTPHeaders([("cookie", "a=1"), ("cookie", "b=2")])
            let lateStream = Task {
                try? await sendOverStream(multiplexer, .GET, "/held?id=\(late)", authority: authority, headers: cookies)
            }
            // Once Reqly has read it, or a second after, well before the close gives up on the app's close_notify.
            _ = try await harness.log.wait { $0.contains { $0.requestHead?.target == "/held?id=\(late)" } }
            let second = await failedRecord(of: "/held?id=\(late)", in: harness.log, waiting: .seconds(1))
            #expect(second.map(\.name) == ["requestHead", "requestEnd", "failed"])
            #expect(second.first?.requestHead?.headers.values(named: "Cookie") == ["a=1; b=2"])
            #expect(second.compactMap(\.failure) == [close.failure])
            try await Task.sleep(for: .milliseconds(200))
            #expect(heldResponseCount(late) == 0)
            releaseHeldResponses(1, of: id)
            try await waitUntil { heldResponsesSent(id) == 1 }
            try await Task.sleep(for: .milliseconds(300))
            let first = await failedRecord(of: "/held?id=\(id)", in: harness.log, waiting: .zero)
            #expect(first.compactMap(\.failure) == [close.failure])
            #expect(first.filter(\.isResponseEnd).isEmpty)
            try await channel.setOption(.autoRead, value: true).get()
            channel.read()
            try await waitUntil { !channel.isActive }
            firstStream.cancel()
            lateStream.cancel()
            await stopping?.value
            releaseHeldResponses(1, of: late)
        }
    }

    @Test(arguments: [false, true]) func recordsOneThatWaitsWhoseEndNeverCame(decrypted: Bool) async throws {
        // The app sends half the body of a request that waits, then closes: what came is recorded, and the request
        // fails.
        try await withWaitingApp(decrypted: decrypted) { app in
            let id = UUID().uuidString
            let waiting = UUID().uuidString
            try await app.connection.send(
                app.request("GET", "/held?id=\(id)")
                    + app.request("POST", "/held?id=\(waiting)", headers: "Content-Length: 10\r\n") + "half!")
            try await waitUntil { heldResponseCount(id) == 1 }
            try await Task.sleep(for: .milliseconds(100))
            try await app.close(.app)
            let second = await failedRecord(of: "/held?id=\(waiting)", in: app.log)
            #expect(second.map(\.name) == ["requestHead", "requestBody", "failed"])
            #expect(Data(second.compactMap(\.requestData).joined()) == Data("half!".utf8))
            #expect(second.compactMap(\.failure) == [.appClosed()])
            releaseHeldResponses(1, of: id)
        }
    }

    @Test func recordsWhatCameBehindOneReqlyAnswersAndClosesTheConnectionFor() async throws {
        // A loop, as below, with nothing before it, and a request right behind it, which Reqly reads in the same read:
        // it takes it no more than one that waited, and records it the same way.
        try await withWaitingApp(decrypted: false) { app in
            let behind = UUID().uuidString
            try await app.connection.send(
                "POST http://127.0.0.1:\(app.proxyPort)/loop HTTP/1.1\r\nHost: 127.0.0.1:\(app.proxyPort)\r\n"
                    + "Content-Length: 0\r\n\r\n" + app.request("GET", "/held?id=\(behind)"))
            let loop = await failedRecord(of: "/loop", in: app.log)
            #expect(loop.compactMap(\.failure) == [.loopDetected])
            let second = await failedRecord(of: "/held?id=\(behind)", in: app.log)
            #expect(second.map(\.name) == ["requestHead", "requestEnd", "failed"])
            #expect(second.compactMap(\.failure) == [.appClosed()])
            try await Task.sleep(for: .milliseconds(200))
            #expect(heldResponseCount(behind) == 0)
            let got = await app.connection.received.wait { $0.text.contains("508 Loop Detected") }.text
            #expect(got.contains("508 Loop Detected"))
        }
    }

    @Test func recordsWhatTheAppSendsWhileADecryptedTunnelCloses() async throws {
        // Reqly closes the connection for the second request, as a Block rule says, and its close waits for the app's
        // close_notify, which an app that doesn't read yet doesn't send. What the app sends meanwhile is recorded as
        // the third request is, and goes nowhere.
        try await withWaitingApp(decrypted: true) { app in
            app.proxy.setRules(
                RuleSet(
                    rules: [
                        Rule(name: "Shut", match: RequestMatch(path: "/blocked"), action: .block(.closeConnection))
                    ],
                    kindsOn: [.block]))
            let id = UUID().uuidString
            let waiting = UUID().uuidString
            let later = UUID().uuidString
            try await app.connection.send(
                app.request("GET", "/held?id=\(id)") + app.request("GET", "/blocked")
                    + app.request("GET", "/held?id=\(waiting)"))
            try await waitUntil { heldResponseCount(id) == 1 }
            let channel = app.connection.channel
            try await channel.setOption(.autoRead, value: false).get()
            releaseHeldResponses(1, of: id)
            let blocked = await failedRecord(of: "/blocked", in: app.log)
            #expect(blocked.compactMap(\.failure) == [.blocked(rule: "Shut")])
            try await app.connection.send(app.request("GET", "/held?id=\(later)"))
            try await Task.sleep(for: .milliseconds(300))
            try await channel.setOption(.autoRead, value: true).get()
            channel.read()
            try await waitUntil { !channel.isActive }
            for target in ["/held?id=\(waiting)", "/held?id=\(later)"] {
                let record = await failedRecord(of: target, in: app.log)
                #expect(record.map(\.name) == ["requestHead", "requestEnd", "failed"])
                #expect(record.compactMap(\.failure) == [.appClosed()])
            }
            try await Task.sleep(for: .milliseconds(200))
            #expect(heldResponseCount(waiting) == 0)
            #expect(heldResponseCount(later) == 0)
        }
    }

    @Test(arguments: [false, true]) func takesNoneOnceCapturingStops(decrypted: Bool) async throws {
        try await withWaitingApp(decrypted: decrypted) { app in
            let id = UUID().uuidString
            let waiting = UUID().uuidString
            try await app.connection.send(
                app.request("GET", "/held?id=\(id)") + app.request("GET", "/held?id=\(waiting)"))
            try await waitUntil { heldResponseCount(id) == 1 }
            await app.proxy.stop()
            let first = await failedRecord(of: "/held?id=\(id)", in: app.log)
            #expect(first.compactMap(\.failure) == [.captureStopped])
            let second = await failedRecord(of: "/held?id=\(waiting)", in: app.log)
            #expect(second.map(\.name) == ["requestHead", "requestEnd", "failed"])
            #expect(second.compactMap(\.failure) == [.captureStopped])
            releaseHeldResponses(1, of: id)
            try await Task.sleep(for: .milliseconds(200))
            #expect(heldResponseCount(waiting) == 0)
        }
    }

    @Test(arguments: [false, true]) func takesNoneBehindOneABlockRuleClosesTheConnectionFor(decrypted: Bool)
        async throws
    {
        try await withWaitingApp(decrypted: decrypted) { app in
            app.proxy.setRules(
                RuleSet(
                    rules: [
                        Rule(name: "Shut", match: RequestMatch(path: "/blocked"), action: .block(.closeConnection))
                    ],
                    kindsOn: [.block]))
            let id = UUID().uuidString
            let waiting = UUID().uuidString
            try await app.connection.send(
                app.request("GET", "/held?id=\(id)") + app.request("GET", "/blocked")
                    + app.request("GET", "/held?id=\(waiting)"))
            try await waitUntil { heldResponseCount(id) == 1 }
            releaseHeldResponses(1, of: id)
            let blocked = await failedRecord(of: "/blocked", in: app.log)
            #expect(blocked.compactMap(\.failure) == [.blocked(rule: "Shut")])
            let second = await failedRecord(of: "/held?id=\(waiting)", in: app.log)
            #expect(second.map(\.name) == ["requestHead", "requestEnd", "failed"])
            #expect(second.compactMap(\.failure) == [.appClosed()])
            try await Task.sleep(for: .milliseconds(200))
            #expect(heldResponseCount(waiting) == 0)
            let got = await app.connection.received.wait { $0.text.hasSuffix("\r\n\r\nheld") }.text
            #expect(got.hasSuffix("\r\n\r\nheld"))
        }
    }

    @Test func takesNoneBehindOneReqlyAnswersAndClosesTheConnectionFor() async throws {
        // A request to Reqly's own port that isn't for its setup page is a loop, which Reqly answers with 508 and a
        // close.
        try await withWaitingApp(decrypted: false) { app in
            let id = UUID().uuidString
            let waiting = UUID().uuidString
            try await app.connection.send(
                app.request("GET", "/held?id=\(id)")
                    + "POST http://127.0.0.1:\(app.proxyPort)/loop HTTP/1.1\r\nHost: 127.0.0.1:\(app.proxyPort)\r\n"
                    + "Content-Length: 0\r\n\r\n" + app.request("GET", "/held?id=\(waiting)"))
            try await waitUntil { heldResponseCount(id) == 1 }
            releaseHeldResponses(1, of: id)
            let loop = await failedRecord(of: "/loop", in: app.log)
            #expect(loop.compactMap(\.failure) == [.loopDetected])
            let second = await failedRecord(of: "/held?id=\(waiting)", in: app.log)
            #expect(second.map(\.name) == ["requestHead", "requestEnd", "failed"])
            #expect(second.compactMap(\.failure) == [.appClosed()])
            try await Task.sleep(for: .milliseconds(200))
            #expect(heldResponseCount(waiting) == 0)
            let got = await app.connection.received.wait { $0.text.contains("508 Loop Detected") }.text
            #expect(got.contains("508 Loop Detected"))
        }
    }

    @Test(arguments: [false, true]) func takesNoneBehindAResponseThatClosesTheConnection(decrypted: Bool) async throws {
        // The server says its response is the last on its connection, so the one the app gets says so too, and the
        // app's connection closes once it has gone.
        try await withWaitingApp(decrypted: decrypted) { app in
            let waiting = UUID().uuidString
            try await app.connection.send(app.request("GET", "/close") + app.request("GET", "/held?id=\(waiting)"))
            let second = await failedRecord(of: "/held?id=\(waiting)", in: app.log)
            #expect(second.map(\.name) == ["requestHead", "requestEnd", "failed"])
            #expect(second.compactMap(\.failure) == [.appClosed()])
            try await Task.sleep(for: .milliseconds(200))
            #expect(heldResponseCount(waiting) == 0)
            let got = await app.connection.received.wait { $0.text.hasSuffix("\r\n\r\nbye") }.text
            #expect(got.hasSuffix("\r\n\r\nbye"))
        }
    }

    /// How an app says which request is its last on the connection.
    enum LastRequest: CaseIterable, Sendable {
        /// It says Connection: close.
        case close
        /// It's HTTP/1.0, which closes unless it says otherwise.
        case oldHTTP
        /// It says Connection: close, and waits for the response to the one before it.
        case behindOneThatWaits
        /// It says Connection: close, and the app sends more behind it only once it has gone, in two writes, which
        /// Reqly reads one at a time. NIO's decoder says what comes in the first read is after the last request, and
        /// in each read after that, that it came once that was said.
        case laterReads
    }

    @Test(arguments: [false, true], LastRequest.allCases)
    func answersAnAppsLastRequestAndLeavesOutWhatComesBehindIt(decrypted: Bool, last: LastRequest) async throws {
        // The app said a request was its last, then sent more, which isn't HTTP Reqly reads, as nothing after the last
        // request on a connection is. Reqly answers the requests up to that one, as a server would, leaves out the
        // rest, and closes the connection once the last response has gone.
        try await withWaitingApp(decrypted: decrypted) { app in
            let id = UUID().uuidString
            let closing = "Connection: close\r\n"
            let requests =
                switch last {
                case .close, .laterReads: app.request("GET", "/held?id=\(id)", headers: closing)
                case .oldHTTP: "GET \(app.origin ?? "")/held?id=\(id) HTTP/1.0\r\nHost: \(app.host)\r\n\r\n"
                case .behindOneThatWaits:
                    app.request("GET", "/held?id=\(id)") + app.request("GET", "/hello", headers: closing)
                }
            let behind = app.request("GET", "/hello?behind")
            if last == .laterReads {
                try await app.connection.send(requests)
                try await waitUntil { heldResponseCount(id) == 1 }
                try await app.connection.send(behind)
                try await Task.sleep(for: .milliseconds(100))
                try await app.connection.send(behind)
            } else {
                try await app.connection.send(requests + behind)
            }
            try await waitUntil { heldResponseCount(id) == 1 || !app.connection.channel.isActive }
            try await Task.sleep(for: .milliseconds(200))
            #expect(app.connection.channel.isActive)
            releaseHeldResponses(1, of: id)
            try await waitUntil { !app.connection.channel.isActive }
            let got = app.connection.received.all.text
            #expect(got.hasSuffix(last == .behindOneThatWaits ? "\r\n\r\nhello" : "\r\n\r\nheld"))
            let targets = last == .behindOneThatWaits ? ["/held?id=\(id)", "/hello"] : ["/held?id=\(id)"]
            _ = try? await app.log.wait(timeout: .seconds(5)) { $0.filter(\.isResponseEnd).count == targets.count }
            try await Task.sleep(for: .milliseconds(200))
            let events = app.log.events
            #expect(events.compactMap(\.requestHead).map(\.target) == targets)
            #expect(events.filter(\.isResponseEnd).count == targets.count)
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func recordsNoneOfTheRequestsThatWaitThatArentTraffic() async throws {
        // One for Reqly's setup page, which isn't traffic, and a CONNECT, left out on purpose: Reqly records one to a
        // host it doesn't decrypt as an exchange when it takes it, but one that waits opens no tunnel. Nothing after a
        // CONNECT is read as HTTP.
        try await withWaitingApp(decrypted: false) { app in
            let id = UUID().uuidString
            let waiting = UUID().uuidString
            try await app.connection.send(
                app.request("GET", "/held?id=\(id)") + "GET / HTTP/1.1\r\nHost: 127.0.0.1:\(app.proxyPort)\r\n\r\n"
                    + app.request("GET", "/held?id=\(waiting)")
                    + "CONNECT example.test:443 HTTP/1.1\r\nHost: example.test:443\r\n\r\n")
            try await waitUntil { heldResponseCount(id) == 1 }
            try await app.close(.app)
            let second = await failedRecord(of: "/held?id=\(waiting)", in: app.log)
            #expect(second.map(\.name) == ["requestHead", "requestEnd", "failed"])
            try await Task.sleep(for: .milliseconds(200))
            #expect(
                app.log.events.compactMap(\.requestHead).map(\.target) == ["/held?id=\(id)", "/held?id=\(waiting)"])
            releaseHeldResponses(1, of: id)
        }
    }

    @Test func switchesProtocolsForOneThatWaitedWithWhatCameBehindIt() async throws {
        // A WebSocket upgrade that waited, and the app's first message, which it sent right behind it. Nothing after
        // an upgrade is read as HTTP, so the message goes through the WebSocket once the server agrees, as it does
        // for an upgrade that didn't wait.
        let server = try await EchoingWebSocketServer.start()
        defer { Task { await server.stop() } }
        let message = frame(0x1, Array("hello".utf8))
        try await withWaitingApp(decrypted: false) { app in
            let id = UUID().uuidString
            try await app.connection.send(
                bytes: Array((app.request("GET", "/held?id=\(id)") + server.upgradeRequest).utf8) + message)
            try await waitUntil { heldResponseCount(id) == 1 }
            releaseHeldResponses(1, of: id)
            let got = await app.connection.received.wait { Array($0.suffix(message.count)) == message }
            #expect(got.text.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(got.text.contains("\r\n\r\nheldHTTP/1.1 101 Switching Protocols\r\n"))
            #expect(Array(got.suffix(message.count)) == message)
            let atServer = await server.received.wait { $0 == message }
            #expect(atServer == message)
        }
    }
}

/// An app's connection to the test website through Reqly: over plain HTTP, as to a proxy, or inside a decrypted
/// tunnel, where requests name only the path.
struct WaitingApp {
    let connection: CollectingConnection
    let log: EventLog
    let proxy: ProxyServer
    let proxyPort: Int
    /// What Reqly makes certificates with, inside a decrypted tunnel.
    let authority: CertificateAuthority?
    /// The proxy's one event loop, when it has one, for a test to hold up.
    let loop: (any EventLoop)?
    /// Where the test website is, as an absolute URL, over plain HTTP.
    let origin: String?
    let host: String

    /// A request to the test website, with `headers`, each line ending in CRLF, and `body`.
    func request(_ method: String, _ path: String, headers: String = "", body: String = "") -> String {
        let length = body.isEmpty ? "" : "Content-Length: \(body.utf8.count)\r\n"
        return "\(method) \(origin ?? "")\(path) HTTP/1.1\r\nHost: \(host)\r\n\(length)\(headers)\r\n\(body)"
    }

    /// Has the connection close, as `close` says, and waits until it has.
    func close(_ close: RequestsThatWaitTests.Close) async throws {
        try await startClosing(close)
        try await waitUntil { !connection.channel.isActive }
    }

    /// Has the connection close, as `close` says, without waiting for Reqly: once it returns, what the app sent is on
    /// its way. An app that closes closes its side, which inside a tunnel sends its close_notify first.
    func startClosing(_ close: RequestsThatWaitTests.Close) async throws {
        switch close {
        case .garbage:
            try await connection.send("\u{01}\u{02}BAD /x HTTP/1.1\r\n\r\n")
        case .app:
            try await connection.channel.close(mode: .output)
        }
    }

    /// Has Reqly close the app's decrypted tunnel, as `close` says, without waiting for the close to finish, which may
    /// wait for the app. Capturing stopping finishes in the task it gives.
    func startClosingTheTunnel(_ close: RequestsThatWaitTests.TunnelClose) async throws -> Task<Void, Never>? {
        guard close != .garbage else {
            try await startClosing(.garbage)
            return nil
        }
        return startClosingTunnels(close, proxy: proxy, authority: try #require(authority))
    }
}

/// Has `proxy` close the decrypted tunnels it has, when the host is no longer decrypted or capturing stops, as `close`
/// says, without waiting for the close to finish. Capturing stopping finishes in the task it gives.
func startClosingTunnels(
    _ close: RequestsThatWaitTests.TunnelClose, proxy: ProxyServer, authority: CertificateAuthority
) -> Task<Void, Never>? {
    switch close {
    case .garbage:
        return nil
    case .decryptionChanges:
        proxy.setDecryption(authority: authority, hosts: [HostPattern]())
        return nil
    case .captureStops:
        return Task { await proxy.stop() }
    }
}

/// Runs `body` with an app's connection through a new proxy, on one event loop of its own with `oneLoop`.
func withWaitingApp(decrypted: Bool, oneLoop: Bool = false, _ body: (WaitingApp) async throws -> Void) async throws {
    if decrypted {
        try await withDecryptingHarness(proxyOnOneLoop: oneLoop) { harness in
            let host = harness.origin.authority
            try await harness.withSecureCollectingConnection(to: host) { connection in
                try await body(
                    WaitingApp(
                        connection: connection, log: harness.log, proxy: harness.proxy, proxyPort: harness.proxyPort,
                        authority: harness.authority, loop: harness.proxyLoop, origin: nil, host: host))
            }
        }
        return
    }
    let group = oneLoop ? MultiThreadedEventLoopGroup(numberOfThreads: 1) : nil
    do {
        try await withHarness(group: group ?? MultiThreadedEventLoopGroup.singleton) { harness in
            try await withCollectingConnection(port: harness.proxyPort) { connection in
                try await body(
                    WaitingApp(
                        connection: connection, log: harness.log, proxy: harness.proxy, proxyPort: harness.proxyPort,
                        authority: nil, loop: group?.next(), origin: harness.originURL,
                        host: "127.0.0.1:\(harness.origin.port)"))
            }
        }
    } catch {
        try? await group?.shutdownGracefully()
        throw error
    }
    try? await group?.shutdownGracefully()
}

/// The events of the exchange whose request had `target`, once it has failed, waiting `waiting` at most: none if
/// Reqly didn't record it.
@discardableResult
func failedRecord(of target: String, in log: EventLog, waiting: Duration = .seconds(5)) async -> [ProxyEvent] {
    let record = { (events: [ProxyEvent]) in
        let exchange = events.first { $0.requestHead?.target == target }?.exchange
        return exchange.map { exchange in events.filter { $0.exchange == exchange } } ?? []
    }
    let events = (try? await log.wait(timeout: waiting) { record($0).contains { $0.failure != nil } }) ?? log.events
    return record(events)
}

/// One of Reqly's event loops, held up for a test, so what the app and the server send meanwhile comes to Reqly in one
/// turn of it, once the test lets go.
final class HeldLoop: Sendable {
    private let gate = DispatchSemaphore(value: 0)
    private let isHeld = Atomic<Bool>(false)

    /// Holds `loop` up, once it's done with what it's doing, for 10 seconds at most.
    static func holding(_ loop: any EventLoop) async throws -> HeldLoop {
        let held = HeldLoop()
        loop.execute {
            held.isHeld.store(true, ordering: .relaxed)
            _ = held.gate.wait(timeout: .now() + 10)
        }
        try await waitUntil { held.isHeld.load(ordering: .relaxed) }
        return held
    }

    func letGo() {
        gate.signal()
    }
}
