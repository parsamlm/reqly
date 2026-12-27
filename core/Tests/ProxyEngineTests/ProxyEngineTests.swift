import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import ReqlyModel
import Testing

@testable import ProxyEngine

@Suite(.timeLimit(.minutes(1))) struct ForwardingTests {
    @Test func forwardsAGetAndReportsIt() async throws {
        try await withHarness { harness in
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/hello?lang=en")
            }
            #expect(response.status == 200)
            #expect(response.body == "hello")

            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            let request = try #require(events.compactMap(\.requestHead).first)
            #expect(request.method == "GET")
            #expect(request.scheme == "http")
            #expect(request.host == "127.0.0.1")
            #expect(request.port == harness.origin.port)
            #expect(request.target == "/hello?lang=en")
            #expect(events.compactMap(\.responseHead).first?.status == response.status)
            // An IP address needs no lookup.
            #expect(!events.contains { $0.name == "serverResolved" })
            #expect(events.compactMap(\.serverAddress) == ["127.0.0.1:\(harness.origin.port)"])
        }
    }

    @Test func timesEachStep() async throws {
        try await withHarness { harness in
            // A name, so there's a lookup to time.
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "http://localhost:\(harness.origin.port)/hello")
            }
            #expect(response.body == "hello")

            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            let steps = [
                "requestHead", "serverConnecting", "serverResolved", "serverConnected", "requestSent", "responseHead",
                "responseEnd",
            ]
            let timed = events.filter { steps.contains($0.name) }
            #expect(timed.map(\.name) == steps)
            let times = timed.compactMap(\.time)
            #expect(times == times.sorted())
            // localhost may try ::1 first, which the website doesn't listen on.
            #expect(events.compactMap(\.serverAddress) == ["127.0.0.1:\(harness.origin.port)"])
        }
    }

    @Test func relaysBodiesBothWays() async throws {
        try await withHarness { harness in
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.POST, "\(harness.originURL)/echo", body: "ping")
            }
            #expect(response.status == 200)
            #expect(response.body == "ping")
            #expect(response.headers["X-Method"] == ["POST"])

            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.requestData) == [Data("ping".utf8)])
            #expect(events.compactMap(\.responseData).reduce(Data(), +) == Data("ping".utf8))
        }
    }

    @Test func reusesTheServerConnection() async throws {
        try await withHarness { harness in
            let bodies = try await withProxyConnection(port: harness.proxyPort) { app in
                let first = try await app.send(.GET, "\(harness.originURL)/hello")
                let second = try await app.send(.POST, "\(harness.originURL)/echo", body: "again")
                return [first.body, second.body]
            }
            #expect(bodies == ["hello", "again"])

            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
            #expect(events.filter(\.isServerConnecting).count == 1)
            #expect(events.compactMap(\.reusedAddress) == ["127.0.0.1:\(harness.origin.port)"])
            #expect(events.filter { $0.name == "requestSent" }.count == 2)
        }
    }

    @Test func answersPipelinedRequestsInOrderWhenOneComesAsAResponseEnds() async throws {
        // The app sends two requests at once, and a third that Reqly reads in the same turn of its event loop as the
        // end of the first response. Reqly takes the second request once it's done with that read, and the third
        // after it, so the app gets the responses in the order it asked. On one loop, which the test holds up until
        // both are there, the end sent first, Reqly reads both in one turn.
        //
        // What it checks is what Reqly does with the third request when it reads the end first, as macOS' and Linux's
        // event loops do, which go through their sockets in the order they had something to read. Windows' goes
        // through them in the order they came, so it reads the app's first, which came before Reqly's connection to
        // the server, and the third request then waits behind the second, as it was read while a response went on.
        // The app gets the same either way, so the check can't tell from it which Reqly read first, and on Windows it
        // says what it couldn't check.
        #if os(Windows)
            print("Not checked: Windows' event loop reads the app's connection first, not the end of the response")
        #endif
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        do {
            try await withHarness(group: group) { harness in
                let id = UUID().uuidString
                let got = try await withCollectingConnection(port: harness.proxyPort) { app in
                    try await app.send(
                        proxyRequest("GET", harness.originURL, "/held?id=\(id)")
                            + proxyRequest("GET", harness.originURL, "/hello"))
                    try await waitUntil { heldResponseCount(id) == 1 }
                    let held = try await HeldLoop.holding(group.next())
                    do {
                        releaseHeldResponses(1, of: id)
                        try await waitUntil { heldResponsesSent(id) == 1 }
                        try await app.send(proxyRequest("GET", harness.originURL, "/chunked"))
                        // The system takes a moment to bring what was sent to Reqly's side of each connection.
                        try await Task.sleep(for: .milliseconds(200))
                    } catch {
                        held.letGo()
                        throw error
                    }
                    held.letGo()
                    return await app.received.wait {
                        $0.text.contains("\r\n\r\nhello") && $0.text.contains("\r\n0\r\n\r\n")
                    }.text
                }
                let held = try #require(got.range(of: "\r\n\r\nheld")).lowerBound
                let hello = try #require(got.range(of: "\r\n\r\nhello")).lowerBound
                let chunked = try #require(got.range(of: "\r\n0\r\n\r\n")).lowerBound
                #expect(held < hello)
                #expect(hello < chunked)
            }
        } catch {
            try await group.shutdownGracefully()
            throw error
        }
        try await group.shutdownGracefully()
    }

    @Test func closesWithoutAnsweringWhatItCantReadBehindRequestsThatWait() async throws {
        // As above, but what the app sends in the same turn as the end of the first response is something Reqly
        // can't read. An answer to it would go ahead of the second request's, and the app would take it for that
        // one's, so the connection closes after the first response, as it does while a response goes on. Nothing
        // says which of the two connections Reqly reads first in that turn: Windows' event loop goes through its
        // sockets in the order they came, so it reads the app's first, and the app then gets nothing before the
        // close, as the response is still going. So the check goes again, a few times, and says what it couldn't
        // check if no try had the end read first.
        for _ in 0..<3 {
            let window = try await sendWhatItCantRead()
            switch window.order {
            case .endFirst:
                #expect(window.got.hasPrefix("HTTP/1.1 200 OK\r\n"))
                #expect(window.got.hasSuffix("\r\n\r\nheld"))
                #expect(!window.got.contains("400 Bad Request"))
                return
            case .appFirst:
                #expect(window.got.isEmpty)
            case .appLater:
                // What the app sent didn't come in that turn, so Reqly took the second request and answered it, and
                // then rightly answered what it couldn't read: the try missed its window.
                continue
            }
        }
        print("Not checked: in no try did Reqly read the end of the response first in the turn the app's bytes came in")
    }

    /// Which Reqly read first in the turn of its event loop the test holds up: the end of the response from the server,
    /// or what the app sent. Or what the app sent came only in a later turn, once Reqly had taken the next request.
    enum WindowOrder: Sendable { case endFirst, appFirst, appLater }

    /// One try of the check above, on an event loop of its own: what the app got, and the order the turn had.
    private func sendWhatItCantRead() async throws -> (got: String, order: WindowOrder) {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        var window = (got: "", order: WindowOrder.appLater)
        do {
            try await withHarness(group: group) { harness in
                let id = UUID().uuidString
                let got = try await withCollectingConnection(port: harness.proxyPort) { app in
                    try await app.send(
                        proxyRequest("GET", harness.originURL, "/held?id=\(id)")
                            + proxyRequest("GET", harness.originURL, "/hello"))
                    try await waitUntil { heldResponseCount(id) == 1 }
                    // Held until both are there, the end of the response sent first.
                    let held = try await HeldLoop.holding(group.next())
                    do {
                        releaseHeldResponses(1, of: id)
                        try await waitUntil { heldResponsesSent(id) == 1 }
                        try await app.send("\u{01}\u{02}BAD /x HTTP/1.1\r\n\r\n")
                        // The system takes a moment to bring what was sent to Reqly's side of each connection.
                        try await Task.sleep(for: .milliseconds(200))
                    } catch {
                        held.letGo()
                        throw error
                    }
                    held.letGo()
                    try await waitUntil { !app.channel.isActive }
                    return app.received.all.text
                }
                let events = try await harness.log.wait { $0.contains { $0.isResponseEnd || $0.failure != nil } }
                window = (got, ForwardingTests.order(of: events, first: "/held?id=\(id)", next: "/hello"))
            }
        } catch {
            try await group.shutdownGracefully()
            throw error
        }
        try await group.shutdownGracefully()
        return window
    }

    /// The order a try had, from its events: the first exchange, to `first`, ended, or failed as the app's connection
    /// closed, and the next, to `next`, went to the server, or didn't.
    static func order(of events: [ProxyEvent], first: String, next: String) -> WindowOrder {
        let exchange = { (target: String) in events.first { $0.requestHead?.target == target }?.exchange }
        guard let ended = exchange(first), events.contains(where: { $0.isResponseEnd && $0.exchange == ended }) else {
            return .appFirst
        }
        guard let taken = exchange(next) else { return .endFirst }
        let wentOn = events.contains { $0.exchange == taken && ($0.isServerConnecting || $0.reusedAddress != nil) }
        return wentOn ? .appLater : .endFirst
    }

    @Test func relaysChunkedResponses() async throws {
        try await withHarness { harness in
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/chunked")
            }
            #expect(response.body == "abc")
        }
    }

    @Test func answersHeadRequestsWithoutABody() async throws {
        try await withHarness { harness in
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.HEAD, "\(harness.originURL)/hello")
            }
            #expect(response.status == 200)
            #expect(response.headers["Content-Length"] == ["5"])
            #expect(response.body.isEmpty)
        }
    }

    @Test func finishesAChunkedResponseThatEndsWithTheConnection() async throws {
        try await withHarness { harness in
            try await withProxyConnection(port: harness.proxyPort) { app in
                let response = try await app.send(
                    .GET, "\(harness.originURL)/chunked-close", headers: ["Connection": "close"])
                #expect(response.body == "bye")
            }
            _ = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            // A failure reported after the end would mark the finished exchange as failed.
            try await Task.sleep(for: .milliseconds(200))
            let events = try await harness.log.wait { _ in true }
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func closesTheAppConnectionWhenTheServerCloses() async throws {
        try await withHarness { harness in
            try await withProxyConnection(port: harness.proxyPort) { app in
                let response = try await app.send(.GET, "\(harness.originURL)/close")
                #expect(response.body == "bye")
                await #expect(throws: TestError.self) { try await app.readResponse() }
            }
            try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
        }
    }

    @Test func explainsWhenTheServerIsUnreachable() async throws {
        let port = refusingPort
        try await withHarness { harness in
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "http://127.0.0.1:\(port)/")
            }
            #expect(response.status == 502)
            #expect(response.body.contains("refused the connection"))

            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(events.compactMap(\.failure).first == .cannotConnect("127.0.0.1 refused the connection."))
        }
    }

    @Test func refusesToLoopIntoItself() async throws {
        try await withHarness { harness in
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.POST, "http://127.0.0.1:\(harness.proxyPort)/", body: "again")
            }
            #expect(response.status == 508)
            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(events.compactMap(\.failure) == [.loopDetected])
        }
    }

    @Test func answersDirectVisitsWithTheSetupPage() async throws {
        try await withHarness { harness in
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "/", headers: ["Host": "192.168.1.125:\(harness.proxyPort)"])
            }
            #expect(response.status == 200)
            #expect(response.headers["Content-Type"] == ["text/html; charset=utf-8"])
            #expect(response.body.contains("Set up this device"))
            #expect(response.body.contains("<code>192.168.1.125</code> and port <code>\(harness.proxyPort)</code>"))
            // Without HTTPS set up, there's no certificate to offer.
            #expect(response.body.contains("first set up HTTPS"))
            #expect(response.body.contains("Capture › Decrypt HTTPS"))
            // It's Reqly's own page, not traffic.
            #expect(!harness.log.events.contains { $0.requestHead != nil })
        }
    }

    @Test func stoppingClosesOpenConnections() async throws {
        try await withHarness { harness in
            try await withProxyConnection(port: harness.proxyPort) { app in
                _ = try await app.send(.GET, "\(harness.originURL)/hello")
                await harness.proxy.stop()
                await #expect(throws: TestError.self) { try await app.readResponse() }
            }
        }
    }
}

@Suite(.timeLimit(.minutes(1))) struct TunnelTests {
    @Test func relaysBytesUntouchedAndCountsThem() async throws {
        try await withHarness { harness in
            let origin = "127.0.0.1:\(harness.origin.port)"
            let (reply, response) = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT \(origin) HTTP/1.1\r\nHost: \(origin)\r\n\r\n")
                let reply = try await app.read(through: "\r\n\r\n")
                // Inside the tunnel, speak HTTP to the website directly.
                try await app.send("GET /hello HTTP/1.1\r\nHost: \(origin)\r\nConnection: close\r\n\r\n")
                return (reply, try await app.readToEnd())
            }
            #expect(reply.hasPrefix("HTTP/1.1 200"))
            #expect(response.hasPrefix("HTTP/1.1 200 OK"))
            #expect(response.hasSuffix("hello"))

            let events = try await harness.log.wait { $0.contains { $0.tunnelBytes != nil } }
            #expect(events.contains { $0.isTunnelOpened })
            let request = try #require(events.compactMap(\.requestHead).first)
            #expect(request.method == "CONNECT")
            #expect(request.target == origin)
            let bytes = try #require(events.compactMap(\.tunnelBytes).first)
            #expect(bytes.sent > 0)
            #expect(bytes.received == Int64(response.utf8.count))
        }
    }

    /// An app that speaks to the server without waiting for the proxy's answer, in the same
    /// write as its CONNECT.
    @Test func passesOnWhatTheAppSendsWithItsConnect() async throws {
        try await withHarness { harness in
            let origin = "127.0.0.1:\(harness.origin.port)"
            let received = try await withCollectingConnection(port: harness.proxyPort) { app in
                try await app.send(
                    "CONNECT \(origin) HTTP/1.1\r\nHost: \(origin)\r\n\r\n"
                        + "GET /hello HTTP/1.1\r\nHost: \(origin)\r\nConnection: close\r\n\r\n")
                return await app.received.wait { $0.text.hasSuffix("hello") }
            }
            #expect(received.text.hasPrefix("HTTP/1.1 200 Connection Established\r\n\r\nHTTP/1.1 200 OK"))
            #expect(received.text.hasSuffix("hello"))
        }
    }

    /// A server that speaks first, as mail and SSH servers do: the app gets the proxy's answer,
    /// then the server's greeting.
    @Test func passesOnWhatTheServerSendsFirst() async throws {
        let server = try await GreetingServer.start(greeting: "220 ready\r\n")
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            let received = try await withCollectingConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT \(server.authority) HTTP/1.1\r\nHost: \(server.authority)\r\n\r\n")
                return await app.received.wait { $0.text.hasSuffix("220 ready\r\n") }
            }
            #expect(received.text == "HTTP/1.1 200 Connection Established\r\n\r\n220 ready\r\n")
        }
    }

    /// A server that greets and hangs up at once: the app gets the answer, the greeting and the
    /// close, and the tunnel ends.
    @Test func passesOnWhatTheServerSaidBeforeItClosed() async throws {
        let server = try await GreetingServer.start(greeting: "554 go away\r\n", closes: true)
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            let received = try await withCollectingConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT \(server.authority) HTTP/1.1\r\nHost: \(server.authority)\r\n\r\n")
                return await app.received.wait { $0.text.hasSuffix("554 go away\r\n") }
            }
            #expect(received.text == "HTTP/1.1 200 Connection Established\r\n\r\n554 go away\r\n")
            let events = try await harness.log.wait { $0.contains { $0.tunnelBytes != nil } }
            #expect(events.contains { $0.isTunnelOpened })
            #expect(events.compactMap(\.tunnelBytes).first?.received == 13)
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func explainsWhenTheServerIsUnreachable() async throws {
        let port = refusingPort
        try await withHarness { harness in
            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT 127.0.0.1:\(port) HTTP/1.1\r\n\r\n")
                return try await app.readToEnd()
            }
            #expect(reply.hasPrefix("HTTP/1.1 502"))
            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(events.compactMap(\.failure).first == .cannotConnect("127.0.0.1 refused the connection."))
        }
    }
}

/// A server that greets every connection as it opens, then sends back what it gets, or hangs up.
final class GreetingServer: Sendable {
    let port: Int
    private let channel: any Channel

    private init(channel: any Channel) {
        self.channel = channel
        port = channel.localAddress!.port!
    }

    var authority: String { "127.0.0.1:\(port)" }

    /// - Parameter closes: Closes each connection right after greeting it.
    static func start(greeting: String, closes: Bool = false) async throws -> GreetingServer {
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(GreetingHandler(greeting: greeting, closes: closes))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        return GreetingServer(channel: channel)
    }

    func stop() async {
        try? await channel.close()
    }
}

private final class GreetingHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let greeting: String
    private let closes: Bool

    init(greeting: String, closes: Bool) {
        self.greeting = greeting
        self.closes = closes
    }

    func channelActive(context: ChannelHandlerContext) {
        let greeted = context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: greeting)))
        if closes {
            greeted.assumeIsolated().whenComplete { _ in context.close(promise: nil) }
        }
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        context.writeAndFlush(data, promise: nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct ServerTests {
    @Test func reportsABusyPort() async throws {
        let first = ProxyServer()
        let port = try await first.start(ProxyServer.Configuration(port: 0))
        let second = ProxyServer()
        await #expect(throws: ProxyServer.ServerError.portInUse(port)) {
            try await second.start(ProxyServer.Configuration(port: port))
        }
        await first.stop()
    }

    @Test func startsAgainAfterStopping() async throws {
        let server = ProxyServer()
        // Not a port the system picked: while it's free, another test's connection could take that.
        let port = try await freePort()
        #expect(try await server.start(ProxyServer.Configuration(port: port)) == port)
        await server.stop()
        #expect(try await server.start(ProxyServer.Configuration(port: port)) == port)
        await server.stop()
    }

    /// A port in use only for a moment, as while a program that's starting holds a copy of the
    /// socket that had it, is waited for.
    @Test func waitsForAPortInUseForAMoment() async throws {
        let port = try await freePort()
        let holder = try await holdPort(port)
        let server = ProxyServer()
        let refused = PortsRefused()
        // Long enough for this test to let go of the port, however busy the computer is.
        await server.waitForPortsInUse(.seconds(10), telling: refused.tell)
        async let started = server.start(ProxyServer.Configuration(port: port))
        try await refused.wait(for: port)
        try await holder.close()
        #expect(try await started == port)
        await server.stop()
    }

    /// A move asked for while the proxy waits for its port to start comes once it has started,
    /// as turning devices on as capturing starts does.
    @Test func movesOnceItHasStarted() async throws {
        let server = ProxyServer()
        let refused = PortsRefused()
        await server.waitForPortsInUse(.seconds(10), telling: refused.tell)
        let port = try await freePort()
        let holder = try await holdPort(port)
        async let started = server.start(ProxyServer.Configuration(port: port))
        try await refused.wait(for: port)
        let moved = Task { try await server.listen(on: Self.elsewhere) }
        try await waitUntil { await server.changesAsked == 2 }
        try await holder.close()
        #expect(try await started == port)
        try await moved.value
        // Moved: nothing listens where it started.
        await #expect(throws: (any Error).self) {
            try await withProxyConnection(port: port) { app in try await app.send(.GET, "/") }
        }
        await server.stop()
    }

    /// Another address on this computer's loopback, to move to without listening on the network.
    #if os(Linux)
        static let elsewhere = "127.0.0.2"
    #else
        // The Mac's loopback has no other IPv4 address.
        static let elsewhere = "::1"
    #endif

    /// Stopping while the proxy moves to another address, and waits for its port there, stops it
    /// once it's moved, or gone back, so it doesn't go on listening.
    @Test func stopsAfterAMove() async throws {
        let server = ProxyServer()
        let port = try await server.start(ProxyServer.Configuration(port: try await freePort()))
        let holder = try await holdPort(port, on: Self.elsewhere)
        defer { holder.close(promise: nil) }
        // Long enough for stop() to come while the move waits, however busy the computer is, and
        // only once it has started, so only the move is heard of.
        let refused = PortsRefused()
        await server.waitForPortsInUse(.seconds(1), telling: refused.tell)
        let moved = Task { try await server.listen(on: Self.elsewhere) }
        try await refused.wait(for: port)
        // Still running as it moves.
        #expect(await server.isRunning)
        await server.stop()
        // The port stayed in use there, so it went back first.
        await #expect(throws: ProxyServer.ServerError.portInUse(port)) { try await moved.value }
        #expect(await !server.isRunning)
        await #expect(throws: (any Error).self) {
            try await withProxyConnection(port: port) { app in try await app.send(.GET, "/") }
        }
    }

    /// A move that can listen neither where it was to go nor back where it was has stopped the
    /// proxy, so it closes all that stop() closes: its reverse proxies and its connections.
    @Test func stopsWhenAMoveCantListenAnywhere() async throws {
        try await withHarness { harness in
            let port = harness.proxyPort
            let reverse = ReverseProxy(localPort: try await freePort(), serverURL: harness.originURL)
            #expect(await harness.proxy.setReverseProxies([reverse]).isEmpty)
            let there = try await holdPort(port, on: Self.elsewhere)
            defer { there.close(promise: nil) }
            // Where it was, let go of as it moved, another app takes as it goes back.
            let back = HeldPort()
            defer { back.close() }
            await harness.proxy.waitForPortsInUse(.milliseconds(100))
            await harness.proxy.whenGoingBack { await back.hold(port) }
            await #expect(throws: ProxyServer.ServerError.portInUse(port)) {
                try await harness.proxy.listen(on: Self.elsewhere)
            }
            #expect(back.channel != nil)
            #expect(await !harness.proxy.isRunning)
            #expect(await harness.proxy.reverseProxyProblems.isEmpty)
            await #expect(throws: (any Error).self) {
                try await withProxyConnection(port: reverse.localPort) { app in try await app.send(.GET, "/hello") }
            }
        }
    }
}
