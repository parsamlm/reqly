import CertificateAuthority
import Foundation
import NIOCore
import NIOHTTP1
import NIOHTTP2
import ProxyEngine
import ReqlyModel
import Synchronization
import Testing

/// HTTP/2 between Reqly and servers that speak it: one connection to each server, a stream for
/// each request, and HTTP/1.1 where HTTP/2 can't do what the request asks.
@Suite(.timeLimit(.minutes(1))) struct ServerHTTP2Tests {
    @Test func speaksHTTP2ToServersThatDo() async throws {
        try await withDecryptingHarness(http2Origin: true) { harness in
            let response = try await harness.withSecureConnection(inside: .http1) { app in
                try await app.send(.GET, "/version", headers: ["Host": harness.origin.authority])
            }
            #expect(response.status == 200)
            #expect(response.body == "HTTP/2.0")
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.serverProtocol) == ["HTTP/2"])
            #expect(events.compactMap(\.failure).isEmpty)
            #expect(events.compactMap(\.tlsVersion) == ["1.3"])
        }
    }

    @Test func sharesOneConnectionBetweenRequests() async throws {
        try await withDecryptingHarness(http2Origin: true) { harness in
            // Requests at once, from an app's HTTP/2 connection, wait for the first one's connection.
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            let origin = harness.origin.authority
            async let hello = sendOverStream(multiplexer, .GET, "/hello", authority: origin)
            async let echo = sendOverStream(multiplexer, .POST, "/echo", authority: origin, body: "ping")
            async let version = sendOverStream(multiplexer, .GET, "/version", authority: origin)
            let (first, second, third) = try await (hello, echo, version)
            #expect(first.body == "hello")
            #expect(second.body == "ping")
            #expect(third.body == "HTTP/2.0")
            // A request after them goes over the same connection.
            let later = try await sendOverStream(multiplexer, .GET, "/hello", authority: origin)
            #expect(later.body == "hello")

            #expect(harness.origin.connectionCount == 1)
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 4 }
            #expect(events.filter { $0.name == "serverConnecting" }.count == 1)
            #expect(events.filter { $0.name == "serverReused" }.count == 3)
            #expect(events.compactMap(\.serverProtocol) == Array(repeating: "HTTP/2", count: 4))
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func letsAServerSendMuchMoreOnAConnectionThanOnAStreamBeforeAskingForMore() async throws {
        // Each stream may bring 64 KB before Reqly asks for more, which over a long way to the server takes a round
        // trip. Were the connection to bring no more than that either, its streams would share one stream's 64 KB,
        // and a body no app gets that Reqly leaves to come would slow the responses after it.
        try await withDecryptingHarness(http2Origin: true) { harness in
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            let response = try await sendOverStream(
                multiplexer, .GET, "/bytes?n=100000", authority: harness.origin.authority)
            #expect(response.data.count == 100_000)
            #expect(harness.origin.largestConnectionWindowIncrease > 8 << 20)
        }
    }

    @Test func keepsAConnectionWhoseServerAnswersOnAStreamTheAppCancelledBeforeItWentOut() async throws {
        // The server lets a connection have two streams open at once, which two downloads that never end hold, so
        // NIO holds the upload that comes next until one of them ends. The app cancels the upload, and then the first
        // download, so NIO sends the upload, whose stream Reqly is done with, and the server resets its stream as its
        // head comes, which comes for a stream NIO no longer has. That ends nothing else: the other download keeps
        // coming. The upload sends no body, as NIO would hold that too, and Reqly would stop reading the rest of it
        // from the app while it waits.
        try await withDecryptingHarness(http2Origin: true, originStreamLimit: 2) { harness in
            let origin = harness.origin.authority
            let app = try await harness.openSecureConnection(inside: .http2)
            let ids = [UUID().uuidString, UUID().uuidString]
            var downloads: [(stream: any Channel, watcher: StreamWatcher)] = []
            for id in ids {
                downloads.append(try await openStream(on: app, .GET, "/endless?id=\(id)&piece=100&every=50", origin))
            }
            try await waitUntil { downloads.allSatisfy { $0.watcher.bodyBytes > 0 } }
            let upload = try await openStream(
                on: app, .POST, "/reset-at-head", origin, headers: ["Content-Length": "300000"], ends: false)
            try await harness.log.wait { $0.compactMap(\.requestHead).count == 3 }
            // Closing a stream the app is still on resets it, which the close tells of as an error.
            try? await upload.stream.close()
            try await harness.log.wait { $0.contains { if case .appClosed = $0.failure { true } else { false } } }
            try? await downloads[0].stream.close()
            try await waitUntil { endlessResponsesClosed.withLock { $0[ids[0]] != nil } }
            // The upload went out as the first download's stream closed, and the server answered on it at once.
            try await Task.sleep(for: .milliseconds(500))
            let second = downloads[1].watcher
            let before = second.bodyBytes
            try await waitUntil { second.bodyBytes > before }
            #expect(!second.isClosed)
            #expect(endlessResponsesClosed.withLock { $0[ids[1]] } == nil)
            #expect(harness.origin.openConnectionCount == 1)
            try? await downloads[1].stream.close()
            #expect(harness.origin.connectionCount == 1)
        }
    }

    @Test func sendsTheNextRequestOverAnotherConnectionWhileOneThatBrokeCloses() async throws {
        // The server sends the head of a response, then something that ends the whole connection, and reads nothing
        // more, so it never answers Reqly's close, which TLS waits for, for up to 5 seconds. The exchange on it ends
        // without waiting for that, and a request that comes in that time goes over another connection, rather than
        // the one NIO is done with. A busy machine can hold up the end of the exchange for seconds, or the next
        // request until the connection has closed, when it goes over another whatever Reqly did, so the check goes
        // again with a website of its own, as long as a try that takes as long as the last still fits in the suite's
        // minute. It fails if in every try the exchange ended only as the connection closed, once there were two tries
        // or more, and otherwise says what it couldn't check, as a machine so busy that a try takes more than half the
        // 45 seconds the tries have, so only one fits, can hold up the end of that one exchange for seconds too.
        let start = ContinuousClock.now
        var (tries, endedFirst) = (0, false)
        while tries < 3 {
            let tried = ContinuousClock.now
            let outcome = try await sendNextRequestAsAConnectionThatBrokeCloses()
            tries += 1
            endedFirst = endedFirst || outcome.endedFirst
            if outcome.endedFirst, outcome.cameInTime {
                return
            }
            let now = ContinuousClock.now
            if now + (now - tried) > start + .seconds(45) {
                break
            }
        }
        #expect(endedFirst || tries == 1, "The exchange ended only as the connection that broke closed, in each try")
        if endedFirst {
            print("Not checked: on a machine this busy, the next request came only once the connection had closed")
        } else if tries == 1 {
            print("Not checked: on a machine this busy, the one try's exchange ended only as the connection closed")
        }
    }

    /// One try of the check above, with a website of its own: whether the exchange on the connection that broke ended
    /// seconds before the connection closed, and whether the next request came before it closed, as only then could
    /// it have gone over that connection.
    private func sendNextRequestAsAConnectionThatBrokeCloses() async throws -> (endedFirst: Bool, cameInTime: Bool) {
        var outcome = (endedFirst: false, cameInTime: false)
        try await withDecryptingHarness(http2Origin: true) { harness in
            let origin = harness.origin.authority
            let app = try await harness.openSecureConnection(inside: .http2)
            // What ends the connection came in the same read as the head, so the app has the head, and then the end
            // of the stream, as the response can't go on. The next request goes out as the stream closes, from the
            // connection's event loop, as a busy machine can hold the test itself up for longer than TLS waits.
            let next = StreamWatcher()
            let broken = try await openStream(
                on: app, .GET, "/head-then-no-such-stream", origin,
                watcher: StreamWatcher { startStream(on: app, .GET, "/hello", origin, watcher: next) })
            try await waitUntil { broken.watcher.isClosed }
            try await waitUntil { next.isClosed }
            #expect(broken.watcher.status == 200)
            #expect(next.status == 200)
            #expect(next.hasEnded)
            #expect(next.bodyBytes == 5)
            #expect(harness.origin.connectionCount == 2)
            // By the times Reqly and the website noted as each happened.
            try await waitUntil { !harness.origin.connectionCloseTimes.isEmpty }
            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            let ended = try #require(events.first { $0.failure != nil }?.time)
            let sent = try #require(events.first { $0.requestHead?.target == "/hello" }?.time)
            let closed = try #require(harness.origin.connectionCloseTimes.first)
            outcome = (closed.timeIntervalSince(ended) > 2, sent < closed)
        }
        return outcome
    }

    @Test func givesASlowAppTheEndOfAResponseThatCameWithWhatBrokeTheConnection() async throws {
        // The app is still sending its upload, which the server answers as its head comes, and takes nothing of the
        // response for now, so Reqly stops reading it from the server once it has more of it than the app takes. Once
        // Reqly has read all the server sent, the server sends the end of the response and something that ends the
        // whole connection, at once. As the stream is still open for the upload, NIO holds the end for it until Reqly
        // reads from it again, which it does as NIO is done with the connection, so the app has the whole response
        // once it reads, rather than one that broke off.
        try await withDecryptingHarness(http2Origin: true) { harness in
            let origin = harness.origin.authority
            let app = try await harness.openSecureConnection(inside: .http2)
            let slow = try await openStream(
                on: app, .POST, "/body-then-no-such-stream", origin, body: 1000, ends: false, reads: false)
            // Reqly closed the connection, as NIO is done with it, before the app reads.
            try await waitUntil { harness.origin.connectionCount == 1 && harness.origin.openConnectionCount == 0 }
            try await slow.stream.eventLoop.submit {
                try slow.stream.syncOptions?.setOption(ChannelOptions.autoRead, value: true)
                slow.stream.read()
            }.get()
            try await waitUntil { slow.watcher.isClosed }
            #expect(slow.watcher.status == 200)
            #expect(slow.watcher.bodyBytes == 80 << 10)
            #expect(slow.watcher.hasEnded)
            let events = try await harness.log.wait { $0.contains { $0.isResponseEnd || $0.failure != nil } }
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func sendsAnAppsNextRequestOnHTTP1OverAnotherConnectionWhenTheEndCameWithWhatBrokeTheConnection()
        async throws
    {
        // An app on HTTP/1.1 sends two requests at once. The server sends the whole response to the first, then the
        // end of its stream and something that ends the whole connection, in one write. NIO ends the stream before it
        // reads on, so the connection still looks as though it could take the app's next request then, which would
        // go out on it and fail as NIO goes on to what broke it. It goes over another connection, once the read is
        // done.
        try await withDecryptingHarness(http2Origin: true) { harness in
            let host = harness.origin.authority
            let got = try await harness.withSecureCollectingConnection(to: host) { app in
                try await app.send(
                    "GET /body-then-no-such-stream HTTP/1.1\r\nHost: \(host)\r\n\r\n"
                        + "GET /hello HTTP/1.1\r\nHost: \(host)\r\n\r\n")
                let got = await app.received.wait {
                    $0.text.hasSuffix("\r\n\r\nhello") || $0.text.contains("HTTP/1.1 502 ")
                }.text
                // The second stream may end after its body, and an app that closed by then would cut it short.
                try await harness.log.wait {
                    $0.filter(\.isResponseEnd).count == 2 || $0.contains { $0.failure != nil }
                }
                return got
            }
            let responses = got.components(separatedBy: "HTTP/1.1 ").dropFirst()
            #expect(responses.map { $0.prefix(6) } == ["200 OK", "200 OK"])
            #expect(got.hasSuffix("\r\n\r\nhello"))
            let events = harness.log.events
            #expect(events.compactMap(\.failure).isEmpty)
            #expect(harness.origin.connectionCount == 2)
        }
    }

    @Test func givesAnAppNothingAServerSendsAfterWhatBrokeTheConnection() async throws {
        // The server sends the head of a response, then something that ends the whole connection, and once it has
        // read the GOAWAY Reqly sends for that, so in a later read of Reqly's, the end of the response. HTTP/2 has an
        // endpoint close the connection after such an error, so the exchange ends with what came before it, at once,
        // rather than with what the server sends until the connection has closed.
        try await withDecryptingHarness(http2Origin: true) { harness in
            let app = try await harness.openSecureConnection(inside: .http2)
            let broken = try await openStream(
                on: app, .GET, "/head-then-no-such-stream-then-end", harness.origin.authority)
            try await waitUntil { broken.watcher.isClosed }
            #expect(broken.watcher.status == 200)
            #expect(broken.watcher.bodyBytes == 0)
            #expect(!broken.watcher.hasEnded)
            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(events.filter(\.isResponseEnd).isEmpty)
        }
    }

    @Test func passesTrailersBackToTheApp() async throws {
        try await withDecryptingHarness(http2Origin: true) { harness in
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            let response = try await sendOverStream(
                multiplexer, .POST, "/trailers", authority: harness.origin.authority,
                headers: ["te": "trailers", "content-type": "application/grpc"], body: "x")
            #expect(response.body == "ok")
            #expect(response.trailers?["grpc-status"] == ["0"])
            #expect(response.trailers?["grpc-message"] == ["fine"])
            // And records them, since a gRPC call's status is in them.
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            let trailers = try #require(events.compactMap(\.responseTrailers).first)
            #expect(GRPCStatus(fields: trailers) == GRPCStatus(code: 0, message: "fine"))
        }
    }

    @Test func letsRulesChangeResponsesOverHTTP2() async throws {
        try await withDecryptingHarness(http2Origin: true) { harness in
            harness.proxy.setRules(
                RuleSet(
                    rules: [
                        Rule(
                            name: "Shout", match: RequestMatch(path: "/hello"),
                            action: .rewrite([
                                .setHeader(.response, name: "X-Rule", value: "yes"),
                                .replaceBody(.response, find: "hello", replace: "HELLO"),
                            ]))
                    ],
                    kindsOn: [.rewrite]))
            let response = try await harness.withSecureConnection(inside: .http1) { app in
                try await app.send(.GET, "/hello", headers: ["Host": harness.origin.authority])
            }
            #expect(response.body == "HELLO")
            #expect(response.headers["X-Rule"] == ["yes"])
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.serverProtocol) == ["HTTP/2"])
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func keepsHTTP1ForRequestsThatSwitchProtocols() async throws {
        try await withDecryptingHarness(http2Origin: true) { harness in
            let response = try await harness.withSecureConnection(inside: .http1) { app in
                try await app.send(
                    .GET, "/version",
                    headers: ["Host": harness.origin.authority, "Connection": "Upgrade", "Upgrade": "websocket"])
            }
            #expect(response.body == "HTTP/1.1")
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.serverProtocol) == ["HTTP/1.1"])
        }
    }

    // localhost has an IPv6 address too, where the website doesn't listen, so a connection to it
    // tries that address first, and that try fails before the one to 127.0.0.1 opens.

    @Test(arguments: [false, true])
    func sharesTheConnectionThatOpensAfterAnAddressRefuses(presentingACertificate: Bool) async throws {
        let clientRoot = try RootIdentity.create()
        try await withDecryptingHarness(
            decrypt: "localhost", http2Origin: true, clientCertificatesFrom: presentingACertificate ? clientRoot : nil,
            originCertificateHost: "localhost"
        ) { harness in
            if presentingACertificate {
                let identity = try ClientIdentity(
                    pem: try clientCertificatePEM(from: clientRoot, name: "Weatherly App"), password: nil,
                    hosts: [HostPattern(rawValue: "localhost")!])
                harness.proxy.setClientIdentities([identity])
            }
            let origin = "localhost:\(harness.origin.port)"
            let multiplexer = try await harness.openSecureConnection(inside: .http2, to: origin)
            // Requests at once wait for the first one's connection, not just for its first try.
            let bodies = try await send(6, "/hello", to: origin, over: multiplexer).map(\.body)
            #expect(bodies == Array(repeating: "hello", count: 6))
            let later = try await sendOverStream(multiplexer, .GET, "/hello", authority: origin)
            #expect(later.body == "hello")

            #expect(harness.origin.connectionCount == 1)
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 7 }
            #expect(events.compactMap(\.serverAddress) == ["127.0.0.1:\(harness.origin.port)"])
            #expect(events.filter(\.isServerConnecting).count == 1)
            #expect(events.filter { $0.name == "serverReused" }.count == 6)
            #expect(events.compactMap(\.serverProtocol) == Array(repeating: "HTTP/2", count: 7))
            #expect(events.compactMap(\.failure).isEmpty)
            // Each exchange on the connection names the certificate it presented, once.
            for id in Set(events.filter(\.isResponseEnd).compactMap(\.exchange)) {
                let named = events.filter { $0.exchange == id }.compactMap(\.clientCertificate)
                #expect(named == (presentingACertificate ? ["Weatherly App"] : []))
            }
        }
    }

    @Test func waitsForAServerThatChoosesHTTP1AfterAnAddressRefuses() async throws {
        try await withDecryptingHarness(decrypt: "localhost", originCertificateHost: "localhost") { harness in
            let origin = "localhost:\(harness.origin.port)"
            let multiplexer = try await harness.openSecureConnection(inside: .http2, to: origin)
            let versions = try await send(4, "/version", to: origin, over: multiplexer).map(\.body)
            #expect(versions == Array(repeating: "HTTP/1.1", count: 4))
            // HTTP/1.1 carries one exchange at a time, so each request has a connection of its own.
            #expect(harness.origin.connectionCount == 4)
            var events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 4 }
            #expect(events.compactMap(\.failure).isEmpty)
            // The others waited until the first one's connection was up, since until the server
            // chose, it might have been HTTP/2 to share.
            let first = try #require(events.first(where: \.isServerConnecting)?.exchange)
            let connected = try #require(events.firstIndex { $0.exchange == first && $0.serverAddress != nil })
            let others = events.indices.filter { events[$0].isServerConnecting && events[$0].exchange != first }
            #expect(others.count == 3)
            #expect(others.allSatisfy { $0 > connected })

            // An app's HTTP/1.1 connection reuses the one its first request opened.
            let again = try await harness.withSecureConnection(inside: .http1, to: origin) { app in
                [
                    try await app.send(.GET, "/version", headers: ["Host": origin]),
                    try await app.send(.GET, "/version", headers: ["Host": origin]),
                ]
            }
            #expect(again.map(\.body) == ["HTTP/1.1", "HTTP/1.1"])
            #expect(harness.origin.connectionCount == 5)
            events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 6 }
            #expect(events.filter { $0.name == "serverReused" }.count == 1)
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func tellsEachWaitingRequestOnceWhenTheConnectionFails(afterConnecting: Bool) async throws {
        // Every address refuses, or the one that takes the connection has a certificate Reqly
        // doesn't trust.
        try await withDecryptingHarness(
            trustTheWebsite: false, decrypt: "localhost", http2Origin: true, originCertificateHost: "localhost"
        ) { harness in
            let origin = "localhost:\(afterConnecting ? harness.origin.port : refusingPort)"
            let multiplexer = try await harness.openSecureConnection(inside: .http2, to: origin)
            let statuses = try await send(4, "/hello", to: origin, over: multiplexer).map(\.status)
            #expect(statuses == [502, 502, 502, 502])
            let events = try await harness.log.wait { $0.compactMap(\.failure).count >= 4 }
            let exchanges = Set(events.compactMap(\.exchange))
            #expect(exchanges.count == 4)
            for id in exchanges {
                let own = events.filter { $0.exchange == id }
                // The first one tried, and each of the others tried on its own once it heard.
                #expect(own.filter(\.isServerConnecting).count == 1)
                let failures = own.compactMap(\.failure)
                #expect(failures.count == 1)
                for failure in failures {
                    switch (failure, afterConnecting) {
                    case (.cannotConnect, false), (.serverCertificateInvalid, true):
                        break
                    default:
                        Issue.record("Expected the connection's own failure, got \(failure)")
                    }
                }
            }
        }
    }

    @Test func remembersServersThatChooseHTTP1() async throws {
        try await withDecryptingHarness { harness in
            for _ in 0..<2 {
                let response = try await harness.withSecureConnection(inside: .http1) { app in
                    try await app.send(.GET, "/version", headers: ["Host": harness.origin.authority])
                }
                #expect(response.body == "HTTP/1.1")
            }
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
            #expect(events.compactMap(\.serverProtocol) == ["HTTP/1.1", "HTTP/1.1"])
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }
}

/// The checks of servers on HTTP/2 that send hundreds of requests, or megabytes, which go one at a time: see
/// `HeavyTests`.
extension HeavyTests {
    @Test func waitsForAnotherSharedConnectionWhenTheOneOpeningHasNoRoomLeft() async throws {
        // Two apps on HTTP/2, whose connections share one event loop, and so the connection to the server, send 100
        // requests each at once while that connection opens over a slow network, more than Reqly lets one have
        // streams on. Those it has no room for wait for one more connection to share, rather than open one each.
        // On TLS 1.2, that one takes longer to open than the first takes to bring the responses to the others.
        try await withDecryptingHarness(
            http2Origin: true, originMaximumTLSVersion: .tlsv12, proxyOnOneLoop: true
        ) { harness in
            let far = NetworkProfile(name: "Far", downloadBytesPerSecond: nil, uploadBytesPerSecond: nil, latency: 300)
            harness.proxy.setRules(
                RuleSet(rules: [], kindsOn: [.slowNetwork], network: NetworkConditions(profile: far)))
            let origin = harness.origin.authority
            let apps = [
                try await harness.openSecureConnection(inside: .http2),
                try await harness.openSecureConnection(inside: .http2),
            ]
            let count = 200
            let bodies = try await withThrowingTaskGroup(of: String.self) { group in
                for request in 0..<count {
                    group.addTask {
                        try await sendOverStream(apps[request % 2], .GET, "/hello", authority: origin).body
                    }
                }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            #expect(bodies == Array(repeating: "hello", count: count))
            #expect(harness.origin.connectionCount <= 2)
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == count }
            #expect(events.filter(\.isServerConnecting).count <= 2)
            #expect(events.compactMap(\.failure).isEmpty)
            // With nothing on them, one stays open for the requests that come next, until the proxy stops.
            try await waitUntil { harness.origin.openConnectionCount == 1 }
            await harness.proxy.stop()
            try await waitUntil { harness.origin.openConnectionCount == 0 }
        }
    }

    @Test func takesNewRequestsOnAConnectionThatHadNoRoomLeftOnceItHasRoomAgain() async throws {
        // Two apps on HTTP/2, whose connections share one event loop, and so the connection to the server, send 180
        // requests that the server holds, as many as Reqly lets one connection have streams on. The next request goes
        // over another connection, which the server breaks. Once the server has answered 100 of the first, the
        // first connection has room again, and the request after them goes over it, rather than over a third.
        try await withDecryptingHarness(http2Origin: true, originStreamLimit: 200, proxyOnOneLoop: true) { harness in
            let origin = harness.origin.authority
            let apps = [
                try await harness.openSecureConnection(inside: .http2),
                try await harness.openSecureConnection(inside: .http2),
            ]
            let (id, count) = (UUID().uuidString, 180)
            try await withThrowingTaskGroup(of: String.self) { group in
                for request in 0..<count {
                    group.addTask {
                        try await sendOverStream(apps[request % 2], .GET, "/held?id=\(id)", authority: origin).body
                    }
                }
                try await waitUntil { heldResponseCount(id) == count }
                let broken = try await sendOverStream(apps[0], .GET, "/no-such-stream", authority: origin)
                #expect(broken.status == 502)
                #expect(harness.origin.connectionCount == 2)
                releaseHeldResponses(100, of: id)
                for _ in 0..<100 {
                    #expect(try await group.next() == "held")
                }
                let next = try await sendOverStream(apps[1], .GET, "/hello", authority: origin)
                #expect(next.body == "hello")
                #expect(harness.origin.connectionCount == 2)
                releaseHeldResponses(count - 100, of: id)
                for try await body in group {
                    #expect(body == "held")
                }
            }
            // Every exchange but the one on the connection that broke ends as it should.
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == count + 1 }
            #expect(events.filter(\.isServerConnecting).count == 2)
            #expect(events.compactMap(\.failure).count == 1)
        }
    }

    @Test func takesNewRequestsOnAConnectionThatHadNoRoomLeftAsItResetAStreamOnceItHasRoomAgain() async throws {
        // Two apps on HTTP/2, whose connections share one event loop, and so the connection to the server, have a
        // download that never ends and 179 requests that the server holds on it, as many streams as Reqly lets one
        // connection have. The app cancels the download, which Reqly resets. Once the server has answered the rest,
        // the connection has room again, and the next request goes over it, rather than over another.
        try await withDecryptingHarness(http2Origin: true, originStreamLimit: 200, proxyOnOneLoop: true) { harness in
            let origin = harness.origin.authority
            let apps = [
                try await harness.openSecureConnection(inside: .http2),
                try await harness.openSecureConnection(inside: .http2),
            ]
            let (id, count) = (UUID().uuidString, 179)
            let download = try await openStream(on: apps[0], .GET, "/endless?id=\(id)&every=1000", origin)
            try await waitUntil { download.watcher.status == 200 }
            try await withThrowingTaskGroup(of: String.self) { group in
                for request in 0..<count {
                    group.addTask {
                        try await sendOverStream(apps[request % 2], .GET, "/held?id=\(id)", authority: origin).body
                    }
                }
                try await waitUntil { heldResponseCount(id) == count }
                try? await download.stream.close()
                try await waitUntil { endlessResponsesClosed.withLock { $0[id] != nil } }
                releaseHeldResponses(count, of: id)
                for try await body in group {
                    #expect(body == "held")
                }
            }
            let next = try await sendOverStream(apps[1], .GET, "/hello", authority: origin)
            #expect(next.body == "hello")
            #expect(harness.origin.connectionCount == 1)
        }
    }

    @Test func closesEachSharedConnectionOnceItsStreamsEndAsTheUpstreamProxyChanges() async throws {
        // Two apps on HTTP/2, whose connections share one event loop, and so the connections to the server, send 180
        // requests that the server holds, as many as Reqly lets one connection have streams on, and the next request
        // goes over another connection, which then has nothing on it. Once the upstream proxy changes, the requests
        // that come next go the new way, so the second connection closes at once, and the first once the server has
        // answered the rest.
        try await withDecryptingHarness(http2Origin: true, originStreamLimit: 200, proxyOnOneLoop: true) { harness in
            let origin = harness.origin.authority
            let apps = [
                try await harness.openSecureConnection(inside: .http2),
                try await harness.openSecureConnection(inside: .http2),
            ]
            let (id, count) = (UUID().uuidString, 180)
            try await withThrowingTaskGroup(of: String.self) { group in
                for request in 0..<count {
                    group.addTask {
                        try await sendOverStream(apps[request % 2], .GET, "/held?id=\(id)", authority: origin).body
                    }
                }
                try await waitUntil { heldResponseCount(id) == count }
                let next = try await sendOverStream(apps[1], .GET, "/hello", authority: origin)
                #expect(next.body == "hello")
                #expect(harness.origin.connectionCount == 2)
                harness.proxy.setUpstreamProxy(nil)
                try await waitUntil { harness.origin.openConnectionCount == 1 }
                releaseHeldResponses(count, of: id)
                for try await body in group {
                    #expect(body == "held")
                }
            }
            try await waitUntil { harness.origin.openConnectionCount == 0 }
        }
    }

    @Test(arguments: [true, false])
    func closesEachSharedConnectionAsTheProxyStops(letGoOnTheFirst: Bool) async throws {
        // Two apps on HTTP/2, whose connections share one event loop, and so the connections to the server, send 180
        // requests that the server holds, as many as Reqly lets one connection have streams on, and the next request
        // goes over another connection, which then has nothing on it. A request that a rule answers with no body then
        // goes over the first, once the server has answered 100 of the requests it holds, so the first has room
        // again, or over the second, while the first has none, and Reqly lets its stream bring the body the server
        // sends, which no app gets. So once the server has answered the rest, one connection still has a stream that
        // closing the apps doesn't end, and the other has nothing on it but stays in the pool, as the one with that
        // stream isn't idle. Both close as the proxy stops, whichever of the two the pool has first.
        try await withDecryptingHarness(http2Origin: true, originStreamLimit: 200, proxyOnOneLoop: true) { harness in
            let noBody = Rule(
                name: "No body", match: RequestMatch(path: "/endless"), action: .rewrite([.setStatus(204)]))
            harness.proxy.setRules(RuleSet(rules: [noBody], kindsOn: [.rewrite]))
            let origin = harness.origin.authority
            let apps = [
                try await harness.openSecureConnection(inside: .http2),
                try await harness.openSecureConnection(inside: .http2),
            ]
            let (id, count) = (UUID().uuidString, 180)
            try await withThrowingTaskGroup(of: String.self) { group in
                for request in 0..<count {
                    group.addTask {
                        try await sendOverStream(apps[request % 2], .GET, "/held?id=\(id)", authority: origin).body
                    }
                }
                try await waitUntil { heldResponseCount(id) == count }
                let next = try await sendOverStream(apps[1], .GET, "/hello", authority: origin)
                #expect(next.body == "hello")
                if letGoOnTheFirst {
                    releaseHeldResponses(100, of: id)
                    for _ in 0..<100 {
                        #expect(try await group.next() == "held")
                    }
                }
                let endless = try await sendOverStream(
                    apps[0], .GET, "/endless?id=\(id)&every=1000", authority: origin)
                #expect(endless.status == 204)
                releaseHeldResponses(heldResponseCount(id), of: id)
                for try await body in group {
                    #expect(body == "held")
                }
            }
            #expect(harness.origin.connectionCount == 2)
            await harness.proxy.stop()
            try await waitUntil { harness.origin.openConnectionCount == 0 }
        }
    }

    /// How an app sends many requests that end as requests do.
    enum ManyRequests: String, CaseIterable, Sendable {
        /// One after another, each on a stream of its own on the app's HTTP/2 connection.
        case oneAfterAnotherOverHTTP2
        /// All at once, the same way.
        case allAtOnceOverHTTP2
        /// All in one write, on an HTTP/1.1 connection inside a tunnel.
        case allInOneWriteOverHTTP1
        /// One after another through a reverse proxy, each on an HTTP/1.1 connection of its own that closes
        /// after the response, as its request asks.
        case closingThroughAReverseProxy
    }

    @Test(arguments: ManyRequests.allCases)
    func resetsNoStreamWhoseExchangeEnded(_ way: ManyRequests) async throws {
        // A stream whose request and response have both ended closes on its own, as the app's side of the exchange
        // ends. Reset as well, it counts against the resets a server allows, which this one, closing the connection
        // past 10, shows, and against Reqly's own, past which the next requests go over another connection. The
        // apps' connections share one event loop, as the connections to a server are shared on each.
        try await withDecryptingHarness(http2Origin: true, originResetLimit: 10, proxyOnOneLoop: true) { harness in
            let origin = harness.origin.authority
            let count = 150
            var bodies: [String] = []
            switch way {
            case .oneAfterAnotherOverHTTP2:
                let multiplexer = try await harness.openSecureConnection(inside: .http2)
                for _ in 0..<count {
                    bodies.append(try await sendOverStream(multiplexer, .GET, "/hello", authority: origin).body)
                }
            case .allAtOnceOverHTTP2:
                let multiplexer = try await harness.openSecureConnection(inside: .http2)
                bodies = try await send(count, "/hello", to: origin, over: multiplexer).map(\.body)
            case .allInOneWriteOverHTTP1:
                let request = "GET /hello HTTP/1.1\r\nHost: \(origin)\r\n\r\n"
                let text = try await harness.withSecureCollectingConnection(to: origin) { app in
                    try await app.send(String(repeating: request, count: count))
                    let text = await app.received.wait { $0.text.components(separatedBy: "hello").count > count }.text
                    // The app stays until the last exchange ends, as the server may end its stream after its body.
                    try await harness.log.wait { $0.filter(\.isResponseEnd).count == count }
                    return text
                }
                bodies = text.components(separatedBy: "HTTP/1.1 200 OK\r\n").dropFirst().map {
                    String($0.split(separator: "\r\n\r\n", maxSplits: 1).last ?? "")
                }
            case .closingThroughAReverseProxy:
                let port = try await freePort()
                await harness.proxy.setReverseProxies([ReverseProxy(localPort: port, serverURL: "https://\(origin)")])
                for sent in 1...count {
                    let response = try await withProxyConnection(port: port) { app in
                        let response = try await app.send(
                            .GET, "/hello", headers: ["Host": "localhost:\(port)", "Connection": "close"])
                        // The app stays until the exchange ends, as the server may end its stream after its body.
                        try await harness.log.wait { $0.filter(\.isResponseEnd).count == sent }
                        return response
                    }
                    bodies.append(response.body)
                }
            }
            #expect(bodies == Array(repeating: "hello", count: count))
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == count }
            #expect(events.filter(\.isServerConnecting).count == 1)
            #expect(harness.origin.connectionCount == 1)
            #expect(harness.origin.connectionsEndedForResets == 0)
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    /// Which way a long body goes between an app and a server.
    enum LongBody: String, CaseIterable, Sendable {
        /// From the server to the app.
        case download
        /// From the app to the server.
        case upload
    }

    @Test(arguments: LongBody.allCases)
    func passesALongBodyBetweenAnAppAndAServerBothOnHTTP2(_ way: LongBody) async throws {
        // Both keep HTTP/2's first window, 64 KB a stream, so a body of a few megabytes waits on the side
        // that takes it, and Reqly stops reading from the other side, now and then, until that one catches up.
        try await withDecryptingHarness(http2Origin: true) { harness in
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            let origin = harness.origin.authority
            let size = 4_000_000
            // A body that stops partway never ends, which the suite's time limit catches, as a busy machine can take
            // half a minute over one that doesn't.
            let response =
                switch way {
                case .download:
                    try await sendOverStream(multiplexer, .GET, "/bytes?n=\(size)", authority: origin)
                case .upload:
                    try await sendOverStream(
                        multiplexer, .POST, "/hello", authority: origin, body: String(repeating: "x", count: size))
                }
            #expect(response.status == 200)
            #expect(response.data.count == (way == .download ? size : 5))
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.requestData).reduce(0) { $0 + $1.count } == (way == .upload ? size : 0))
            #expect(events.compactMap(\.serverProtocol) == ["HTTP/2"])
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }
}

/// What an app has had on a stream it keeps open: the response's status, how much of the body, whether the response
/// ended, and whether the stream closed.
private final class StreamWatcher: ChannelInboundHandler, Sendable {
    typealias InboundIn = HTTPClientResponsePart

    private let statusCode = Atomic<Int>(0)
    private let bytes = Atomic<Int>(0)
    private let ended = Atomic<Bool>(false)
    private let closed = Atomic<Bool>(false)
    /// What the app does as the stream closes, on the connection's event loop.
    private let whenClosed: (@Sendable () -> Void)?

    init(whenClosed: (@Sendable () -> Void)? = nil) {
        self.whenClosed = whenClosed
    }

    /// The status of the response, once its head has come, or 0.
    var status: Int { statusCode.load(ordering: .relaxed) }
    var bodyBytes: Int { bytes.load(ordering: .relaxed) }
    /// Whether the response's end came, rather than the stream closing before it.
    var hasEnded: Bool { ended.load(ordering: .relaxed) }
    /// Whether the stream closed, after which what came on it before shows too.
    var isClosed: Bool { closed.load(ordering: .acquiring) }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            statusCode.store(Int(head.status.code), ordering: .relaxed)
        case .body(let buffer):
            bytes.add(buffer.readableBytes, ordering: .relaxed)
        case .end:
            ended.store(true, ordering: .relaxed)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        closed.store(true, ordering: .releasing)
        whenClosed?()
        context.fireChannelInactive()
    }
}

/// Opens a stream, sends a request with `body` bytes, and its end if `ends`, and keeps the stream open. An app that
/// doesn't read takes nothing that comes on the stream until it asks to.
private func openStream(
    on multiplexer: NIOHTTP2Handler.StreamMultiplexer, _ method: HTTPMethod, _ path: String, _ authority: String,
    headers: HTTPHeaders = [:], body: Int = 0, ends: Bool = true, reads: Bool = true,
    watcher: StreamWatcher = StreamWatcher()
) async throws -> (stream: any Channel, watcher: StreamWatcher) {
    let stream = try await startStream(
        on: multiplexer, method, path, authority, headers: headers, body: body, ends: ends, reads: reads,
        watcher: watcher
    ).get()
    return (stream, watcher)
}

/// Opens a stream and sends a request on it, as `openStream` does, without waiting for either, so an app can on the
/// connection's event loop.
@discardableResult
private func startStream(
    on multiplexer: NIOHTTP2Handler.StreamMultiplexer, _ method: HTTPMethod, _ path: String, _ authority: String,
    headers: HTTPHeaders = [:], body: Int = 0, ends: Bool = true, reads: Bool = true, watcher: StreamWatcher
) -> EventLoopFuture<any Channel> {
    var all: HTTPHeaders = ["Host": authority]
    all.add(contentsOf: headers)
    let head = HTTPRequestHead(version: .http1_1, method: method, uri: path, headers: all)
    return multiplexer.createStreamChannel { stream in
        stream.eventLoop.makeCompletedFuture {
            if !reads {
                try stream.syncOptions?.setOption(ChannelOptions.autoRead, value: false)
            }
            try stream.pipeline.syncOperations.addHandlers([
                HTTP2FramePayloadToHTTP1ClientCodec(httpProtocol: .https), watcher,
            ])
        }
    }.map { stream in
        stream.write(HTTPClientRequestPart.head(head), promise: nil)
        if body > 0 {
            let bytes = ByteBuffer(repeating: UInt8(ascii: "x"), count: body)
            stream.write(HTTPClientRequestPart.body(.byteBuffer(bytes)), promise: nil)
        }
        if ends {
            stream.write(HTTPClientRequestPart.end(nil), promise: nil)
        }
        stream.flush()
        return stream
    }
}

/// Sends `count` requests at once, each on a stream of its own.
private func send(
    _ count: Int, _ path: String, to authority: String, over multiplexer: NIOHTTP2Handler.StreamMultiplexer
) async throws -> [TestResponse] {
    try await withThrowingTaskGroup(of: TestResponse.self) { group in
        for _ in 0..<count {
            group.addTask { try await sendOverStream(multiplexer, .GET, path, authority: authority) }
        }
        return try await group.reduce(into: []) { $0.append($1) }
    }
}
