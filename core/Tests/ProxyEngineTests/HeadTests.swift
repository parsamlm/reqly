import Foundation
import NIOCore
import NIOHTTP1
import NIOHTTP2
import NIOPosix
import ReqlyModel
import Testing

@testable import ProxyEngine

/// Responses to HEAD, on every way Reqly answers an app: the head alone, with nothing after it, so
/// the app's next request on the connection gets its own response. The apps here read raw bytes,
/// or speak HTTP/2, so a stray byte shows.
@Suite(.timeLimit(.minutes(1))) struct HeadTests {
    // MARK: - Responses from the server

    @Test func passesOnAChunkedResponseToHeadWithNothingAfterIt() async throws {
        try await withHarness { harness in
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("HEAD", harness.originURL, "/chunked"),
                get: proxyRequest("GET", harness.originURL, "/hello"))
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(head.lowercased().contains("transfer-encoding: chunked"))
            // The GET's response comes right after the head, with no last chunk ahead of it.
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            // Sent together, the GET waits for the HEAD's response, which still ends with its head.
            let pipelined = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send(
                    proxyRequest("HEAD", harness.originURL, "/chunked")
                        + proxyRequest("GET", harness.originURL, "/hello"))
                return try await app.read(through: "hello")
            }
            let heads = pipelined.components(separatedBy: "\r\n\r\n")
            #expect(heads.count == 3)
            #expect(heads.dropFirst().first?.hasPrefix("HTTP/1.1 200 OK\r\n") == true)
            #expect(heads.last == "hello")
        }
    }

    @Test func passesOnAResponseToHeadWithNoLengthWithNothingAfterIt() async throws {
        let server = try await CannedOriginServer.start { method, path in
            switch (method, path) {
            case ("HEAD", "/no-length"):
                ("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n", false)
            case ("HEAD", "/no-length-close"):
                ("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\n", true)
            default:
                ("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", false)
            }
        }
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            let origin = "http://127.0.0.1:\(server.port)"
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("HEAD", origin, "/no-length"),
                get: proxyRequest("GET", origin, "/hello"))
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            // A server that closes after the head: the app gets the head, then the close.
            let closed = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("HEAD", origin, "/no-length-close"))
                return try await app.readToEnd()
            }
            #expect(closed.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(closed.hasSuffix("\r\n\r\n"))
            #expect(closed.components(separatedBy: "\r\n\r\n").count == 2)
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 3 }
            #expect(events.compactMap(\.responseData).reduce(Data(), +) == Data("hello".utf8))
            #expect(events.compactMap(\.failure).isEmpty)
            // The server's connection stays open after its response to HEAD too, and the GET goes over it.
            #expect(events.compactMap(\.reusedAddress).count == 1)
        }
    }

    @Test func passesOnAResponseToHeadWithALength() async throws {
        try await withHarness { harness in
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("HEAD", harness.originURL, "/hello"),
                get: proxyRequest("GET", harness.originURL, "/hello"))
            #expect(head.contains("Content-Length: 5\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
        }
    }

    @Test func passesOnAResponseToHeadInsideADecryptedTunnel() async throws {
        try await withDecryptingHarness { harness in
            let host = harness.origin.authority
            let (head, rest) = try await harness.withSecureCollectingConnection(to: host) { app in
                try await headThenGet(
                    on: app, head: "HEAD /chunked HTTP/1.1\r\nHost: \(host)\r\n\r\n",
                    get: "GET /hello HTTP/1.1\r\nHost: \(host)\r\n\r\n")
            }
            #expect(head.lowercased().contains("transfer-encoding: chunked"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
        }
    }

    @Test func passesOnAnHTTP2ServersResponseToHeadToAnAppOnHTTP1() async throws {
        // The server's HTTP/2 response to HEAD has no length, nor anything to say a GET's would be chunked.
        try await withDecryptingHarness(http2Origin: true) { harness in
            let host = harness.origin.authority
            let (head, rest) = try await harness.withSecureCollectingConnection(to: host) { app in
                let both = try await headThenGet(
                    on: app, head: "HEAD /chunked HTTP/1.1\r\nHost: \(host)\r\n\r\n",
                    get: "GET /hello HTTP/1.1\r\nHost: \(host)\r\n\r\n")
                // The server may end the GET's stream after its body, and an app that closed by then would
                // cut the exchange short.
                try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
                return both
            }
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            let events = harness.log.events
            #expect(events.compactMap(\.serverProtocol) == ["HTTP/2", "HTTP/2"])
        }
    }

    @Test func passesOnAResponseToHeadOverHTTP2() async throws {
        try await withDecryptingHarness { harness in
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            let host = harness.origin.authority
            let chunked = try await sendOverStream(multiplexer, .HEAD, "/chunked", authority: host)
            let hello = try await sendOverStream(multiplexer, .HEAD, "/hello", authority: host)
            let get = try await sendOverStream(multiplexer, .GET, "/hello", authority: host)
            #expect(chunked.status == 200 && chunked.data.isEmpty)
            #expect(hello.headers["Content-Length"] == ["5"])
            #expect(hello.data.isEmpty)
            #expect(get.body == "hello")
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 3 }
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func passesOnAResponseToHeadThroughAReverseProxy() async throws {
        try await withHarness { harness in
            let port = try await freePort()
            await harness.proxy.setReverseProxies([ReverseProxy(localPort: port, serverURL: harness.originURL)])
            let host = "localhost:\(port)"
            let (head, rest) = try await headThenGet(
                port: port, head: "HEAD /chunked HTTP/1.1\r\nHost: \(host)\r\n\r\n",
                get: "GET /hello HTTP/1.1\r\nHost: \(host)\r\n\r\n")
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
        }
    }

    @Test func leavesResponsesToHeadInATunnelAsTheServerSentThem() async throws {
        try await withHarness { harness in
            let origin = "127.0.0.1:\(harness.origin.port)"
            let inside = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT \(origin) HTTP/1.1\r\nHost: \(origin)\r\n\r\n")
                _ = try await app.read(through: "\r\n\r\n")
                try await app.send(
                    "HEAD /chunked HTTP/1.1\r\nHost: \(origin)\r\n\r\nGET /hello HTTP/1.1\r\nHost: \(origin)\r\n\r\n")
                return try await app.read(through: "hello")
            }
            let heads = inside.components(separatedBy: "\r\n\r\n")
            #expect(heads.count == 3)
            #expect(heads.dropFirst().first?.hasPrefix("HTTP/1.1 200 OK\r\n") == true)
        }
    }

    @Test func sendsNoBodyToAHeadAScriptSendsAsAGet() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "As GET", match: RequestMatch(path: "/hello"),
                        action: .script(Script(code: "function onRequest(r) { r.method = 'GET' }")))))
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("HEAD", harness.originURL, "/hello"),
                get: proxyRequest("GET", harness.originURL, "/chunked"), through: "\r\n0\r\n\r\n")
            // The server sent a body, which the app that asked with HEAD doesn't get.
            #expect(head.contains("Content-Length: 5\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            // Nor does the exchange show it: what's recorded is what the app got.
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.first?.body == Data())
        }
    }

    @Test func givesAGetAScriptSendsAsAHeadAnEmptyBody() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "As HEAD", match: RequestMatch(path: "/hello"),
                        action: .script(Script(code: "function onRequest(r) { r.method = 'HEAD' }")))))
            // The server's response to HEAD has a GET's length, and the app that asked with GET
            // would wait for a body that never comes.
            let both = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("GET", harness.originURL, "/hello"))
                let first = try await app.read(through: "\r\n\r\n")
                try await app.send(proxyRequest("GET", harness.originURL, "/chunked"))
                return (first, try await app.read(through: "\r\n0\r\n\r\n"))
            }
            #expect(both.0.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(both.0.contains("Content-Length: 0\r\n"))
            #expect(both.1.hasPrefix("HTTP/1.1 200 OK\r\n"))
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.first?.head.headers["Content-Length"] == "0")
        }
    }

    @Test func givesAGetAScriptSendsAsAHeadAnEmptyBodyWhenTheServerGivesNoLength() async throws {
        let server = try await CannedOriginServer.start { method, path in
            switch (method, path) {
            case ("HEAD", "/no-length"):
                ("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n", false)
            default:
                ("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", false)
            }
        }
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "As HEAD", match: RequestMatch(path: "/no-length"),
                        action: .script(Script(code: "function onRequest(r) { r.method = 'HEAD' }")))))
            let origin = "http://127.0.0.1:\(server.port)"
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("GET", origin, "/no-length"),
                get: proxyRequest("GET", origin, "/hello"))
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(head.contains("Content-Length: 0\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            // The server's response to HEAD ends with its head, though it has no length, so the server's
            // connection stays open, and the app's next request goes over it.
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
            #expect(events.compactMap(\.reusedAddress).count == 1)
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func keepsTheConnectionAfterAHeadAScriptSendsAsAGetThatTheServerEndsByClosing(held: Bool) async throws {
        let server = try await CannedOriginServer.start { method, path in
            switch (method, path) {
            case ("GET", "/until-close"):
                ("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nall of this, until the close", true)
            default:
                ("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", false)
            }
        }
        defer { Task { await server.stop() } }
        // With an onResponse too, the response is held whole before the app gets it.
        let code = "function onRequest(r) { r.method = 'GET' }" + (held ? " function onResponse(r) { }" : "")
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "As GET", match: RequestMatch(path: "/until-close"),
                        action: .script(Script(code: code)))))
            let origin = "http://127.0.0.1:\(server.port)"
            // The server's connection ends with the GET's body, but the app's response to HEAD ends
            // with its head, which doesn't say to close, so the app's next request gets its response.
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("HEAD", origin, "/until-close"),
                get: proxyRequest("GET", origin, "/hello"))
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(!head.lowercased().contains("connection: close"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.body) == [Data(), Data("hello".utf8)])
        }
    }

    /// How the app's response comes to end with its head while the server's body is still coming.
    enum BodyTheAppDoesntGet: String, CaseIterable, Sendable {
        /// The app asked with HEAD, which a script sends as a GET.
        case headSentAsGet
        /// A rule gives the server's response to a GET the status 204.
        case rewrittenTo204
        /// The same, with 304.
        case rewrittenTo304

        var method: HTTPMethod { self == .headSentAsGet ? .HEAD : .GET }

        var status: Int {
            switch self {
            case .headSentAsGet: 200
            case .rewrittenTo204: 204
            case .rewrittenTo304: 304
            }
        }

        var action: RuleAction {
            switch self {
            case .headSentAsGet: .script(Script(code: "function onRequest(r) { r.method = 'GET' }"))
            case .rewrittenTo204: .rewrite([.setStatus(204)])
            case .rewrittenTo304: .rewrite([.setStatus(304)])
            }
        }
    }

    /// A website whose response to `GET /stream` keeps coming, as a stream of events does: its last
    /// chunk never comes.
    static func startEndlessServer() async throws -> CannedOriginServer {
        try await CannedOriginServer.start { method, path in
            switch (method, path) {
            case ("GET", "/stream"):
                ("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n", false)
            default:
                ("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", false)
            }
        }
    }

    @Test(arguments: BodyTheAppDoesntGet.allCases)
    func endsTheResponseAtItsHeadWhenTheServersBodyDoesntEnd(_ way: BodyTheAppDoesntGet) async throws {
        let server = try await Self.startEndlessServer()
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "No body", match: RequestMatch(path: "/stream"), action: way.action)))
            let origin = "http://127.0.0.1:\(server.port)"
            // The app's response is whole at its head, so its next request on the connection gets its
            // response then, not once the server's body ends, which it never does.
            let got = try await withCollectingConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest(way.method.rawValue, origin, "/stream"))
                await app.received.wait { $0.text.contains("\r\n\r\n") }
                try await app.send(proxyRequest("GET", origin, "/hello"))
                return await app.received.wait { $0.text.hasSuffix("hello") }.text
            }
            let parts = got.components(separatedBy: "\r\n\r\n")
            #expect(parts.first?.hasPrefix("HTTP/1.1 \(way.status) ") == true)
            #expect(parts.dropFirst().first?.hasPrefix("HTTP/1.1 200 OK\r\n") == true)
            #expect(parts.count == 3 && parts.last == "hello")
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.head.status) == [way.status, 200])
            #expect(recorded.map(\.body) == [Data(), Data("hello".utf8)])
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func endsTheResponseWithTheRequestWhenTheServersBodyDoesntEnd() async throws {
        // The server answers an upload as soon as it has the head, with a body that never ends, and a rule
        // gives its response the status 204, so the app's response is whole at its head while the app is
        // still sending.
        let server = try await CannedOriginServer.start { method, path in
            switch (method, path) {
            case ("POST", "/upload"):
                ("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n", false)
            default:
                ("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", false)
            }
        }
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "No body", match: RequestMatch(path: "/upload"), action: .rewrite([.setStatus(204)]))))
            let origin = "http://127.0.0.1:\(server.port)"
            // Once the request ends, so does the exchange, and the app's next request gets its response.
            let got = try await withCollectingConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("POST", origin, "/upload", headers: "Content-Length: 10\r\n") + "12345")
                await app.received.wait { $0.text.contains("\r\n\r\n") }
                try await app.send("67890")
                try await app.send(proxyRequest("GET", origin, "/hello"))
                return await app.received.wait { $0.text.hasSuffix("hello") }.text
            }
            let parts = got.components(separatedBy: "\r\n\r\n")
            #expect(parts.first == "HTTP/1.1 204 No Content")
            #expect(parts.dropFirst().first?.hasPrefix("HTTP/1.1 200 OK\r\n") == true)
            #expect(parts.count == 3 && parts.last == "hello")
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.body) == [Data(), Data("hello".utf8)])
            #expect(harness.log.events.compactMap(\.requestData).reduce(Data(), +) == Data("1234567890".utf8))
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
        }
    }

    @Test(arguments: BodyTheAppDoesntGet.allCases)
    func endsTheStreamAtItsHeadWhenTheServersBodyDoesntEnd(_ way: BodyTheAppDoesntGet) async throws {
        let server = try await Self.startEndlessServer()
        defer { Task { await server.stop() } }
        try await withDecryptingHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "Endless", match: RequestMatch(path: "/stream"),
                        action: .mapRemote(MapRemote(destination: "http://127.0.0.1:\(server.port)"))),
                    Rule(name: "No body", match: RequestMatch(path: "/stream"), action: way.action)))
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            let host = harness.origin.authority
            // The stream ends with the head, not once the server's body ends, which it never does.
            let response = try await within(waitLimit) {
                try await sendOverStream(multiplexer, way.method, "/stream", authority: host)
            }
            #expect(response?.status == way.status)
            #expect(response?.data.isEmpty == true)
            let next = try await sendOverStream(multiplexer, .GET, "/hello", authority: host)
            #expect(next.body == "hello")
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.body) == [Data(), Data("hello".utf8)])
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
        }
    }

    /// Where an app's requests go.
    enum Route: String, CaseIterable, Sendable {
        /// Through the proxy, over plain HTTP.
        case plain
        /// Through a decrypted tunnel, to a server on HTTP/1.1.
        case decrypted
        /// Through a decrypted tunnel, to a server on HTTP/2, which gives each exchange a stream of its own
        /// on a connection they share.
        case decryptedToHTTP2
    }

    @Test(arguments: Route.allCases)
    func givesTheNextResponseNothingOfABodyTheAppDoesntGet(_ route: Route) async throws {
        // The server's connection closes with much of the body still to come, or a stream is left to bring
        // the rest. What it had read by then, and over TLS what comes until the server hears of the close,
        // mustn't go to the exchange after, which here has no server of its own yet, as a script holds it
        // for 300 ms, longer than the rest takes to come, and well within the second a script may take.
        let hold = "function onRequest(r) { var start = Date.now(); while (Date.now() - start < 300) {} }"
        let set = rules(
            Rule(
                name: "As GET", match: RequestMatch(path: "/bytes"),
                action: .script(Script(code: "function onRequest(r) { r.method = 'GET' }"))),
            Rule(name: "Held", match: RequestMatch(path: "/hello"), action: .script(Script(code: hold))))
        /// A HEAD for a long body, which the script sends as a GET, and a GET sent with it.
        func both(_ host: String, origin: String) -> String {
            "HEAD \(origin)/bytes?n=400000 HTTP/1.1\r\nHost: \(host)\r\n\r\n"
                + "GET \(origin)/hello HTTP/1.1\r\nHost: \(host)\r\n\r\n"
        }
        /// Sends both on `app`, and stays until both exchanges end, as a server on HTTP/2 may end the
        /// second's stream after its body, which an app that closed once it had the body would cut short.
        func sendBoth(on app: CollectingConnection, _ host: String, origin: String, _ log: EventLog) async throws
            -> String
        {
            try await app.send(both(host, origin: origin))
            let got = await app.received.wait { $0.text.hasSuffix("hello") }.text
            try await log.wait { $0.filter(\.isResponseEnd).count == 2 }
            return got
        }
        func check(_ got: String, _ log: EventLog) async throws {
            let parts = got.components(separatedBy: "\r\n\r\n")
            #expect(parts.first?.lowercased().contains("content-length: 400000") == true)
            #expect(parts.dropFirst().first?.hasPrefix("HTTP/1.1 200 OK\r\n") == true)
            #expect(parts.count == 3 && parts.last == "hello")
            let recorded = try await recordedResponses(log, count: 2)
            #expect(recorded.map(\.body) == [Data(), Data("hello".utf8)])
            #expect(log.events.compactMap(\.failure).isEmpty)
        }
        if route != .plain {
            try await withDecryptingHarness(http2Origin: route == .decryptedToHTTP2) { harness in
                harness.proxy.setRules(set)
                let host = harness.origin.authority
                let got = try await harness.withSecureCollectingConnection(to: host) { app in
                    try await sendBoth(on: app, host, origin: "", harness.log)
                }
                try await check(got, harness.log)
                if route == .decryptedToHTTP2 {
                    // The next exchange gets a stream of its own on the connection the first one opened.
                    let events = harness.log.events
                    #expect(events.compactMap(\.serverProtocol) == ["HTTP/2", "HTTP/2"])
                    #expect(events.compactMap(\.reusedAddress).count == 1)
                    #expect(harness.origin.connectionCount == 1)
                }
            }
        } else {
            try await withHarness { harness in
                harness.proxy.setRules(set)
                let got = try await withCollectingConnection(port: harness.proxyPort) { app in
                    try await sendBoth(
                        on: app, "127.0.0.1:\(harness.origin.port)", origin: harness.originURL, harness.log)
                }
                try await check(got, harness.log)
            }
        }
    }

    /// What a server on HTTP/2 sends that ends the whole connection, and with it every exchange on it.
    enum Break: String, CaseIterable, Sendable {
        /// A frame for a stream Reqly never opened, and no answer.
        case frameForAStreamNeverOpened = "/no-such-stream"
        /// A WINDOW_UPDATE for the connection that adds nothing, then the answer, which comes too late.
        case windowUpdateOfNothing = "/window-update-of-nothing"
    }

    @Test(arguments: Break.allCases)
    func endsTheExchangesOnAnHTTP2ConnectionThatBreaks(_ way: Break) async throws {
        try await withDecryptingHarness(http2Origin: true) { harness in
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            let origin = harness.origin.authority
            let broken = try await sendOverStream(multiplexer, .GET, way.rawValue, authority: origin)
            #expect(broken.status == 502)
            // The next request goes over another connection, and the one that broke closes.
            let next = try await sendOverStream(multiplexer, .GET, "/hello", authority: origin)
            #expect(next.body == "hello")
            #expect(harness.origin.connectionCount == 2)
            try await waitUntil { harness.origin.openConnectionCount == 1 }
        }
    }

    /// Why Reqly resets a stream whose body the app doesn't get at once, rather than leave it to bring the body.
    enum ResetAtOnce: String, CaseIterable, Sendable {
        /// The server's connection goes over a slow network, where the body would take some of its speed from
        /// the responses that come next.
        case slowNetwork
        /// The server lets a connection have two streams open at once, and the stream would hold one of them.
        case fewStreams
    }

    @Test(arguments: ResetAtOnce.allCases)
    func resetsAnHTTP2StreamWhoseBodyTheAppDoesntGetAtOnce(_ why: ResetAtOnce) async throws {
        try await withDecryptingHarness(http2Origin: true, originStreamLimit: why == .fewStreams ? 2 : 100) {
            harness in
            let asGet = Rule(
                name: "As GET", match: RequestMatch(path: "/endless"),
                action: .script(Script(code: "function onRequest(r) { r.method = 'GET' }")))
            let slow = NetworkProfile(
                name: "Slow", downloadBytesPerSecond: 200_000, uploadBytesPerSecond: nil, latency: 40)
            let network = NetworkConditions(profile: slow)
            harness.proxy.setRules(
                why == .slowNetwork
                    ? RuleSet(rules: [asGet], kindsOn: [.script, .slowNetwork], network: network) : rules(asGet))
            let host = harness.origin.authority
            let id = UUID().uuidString
            let (head, rest) = try await harness.withSecureCollectingConnection(to: host) { app in
                let both = try await headThenGet(
                    on: app, head: "HEAD /endless?id=\(id) HTTP/1.1\r\nHost: \(host)\r\n\r\n",
                    get: "GET /hello HTTP/1.1\r\nHost: \(host)\r\n\r\n")
                try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
                return both
            }
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            // Reset at once, the stream brings little more than the server could send before Reqly asked for
            // more, while one left to bring the body brings much more before Reqly resets it: a megabyte, or
            // what the slow network lets through in two seconds.
            try await waitUntil { endlessResponsesClosed.withLock { $0[id] != nil } }
            let sent = try #require(endlessResponsesClosed.withLock { $0[id] })
            #expect(sent < 256 << 10)
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
        }
    }

    /// How a body the app doesn't get keeps coming on a stream.
    enum EndlessBody: String, CaseIterable, Sendable {
        /// As fast as the stream lets it.
        case fast
        /// A little at a time.
        case slow

        var query: String { self == .fast ? "" : "&piece=1024&every=50" }
    }

    @Test(arguments: EndlessBody.allCases)
    func resetsAnHTTP2StreamWhoseBodyTheAppDoesntGetIfItKeepsComing(_ body: EndlessBody) async throws {
        try await withDecryptingHarness(http2Origin: true) { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "As GET", match: RequestMatch(path: "/endless"),
                        action: .script(Script(code: "function onRequest(r) { r.method = 'GET' }")))))
            let host = harness.origin.authority
            let id = UUID().uuidString
            let (head, rest) = try await harness.withSecureCollectingConnection(to: host) { app in
                let both = try await headThenGet(
                    on: app, head: "HEAD /endless?id=\(id)\(body.query) HTTP/1.1\r\nHost: \(host)\r\n\r\n",
                    get: "GET /hello HTTP/1.1\r\nHost: \(host)\r\n\r\n")
                // The server may end the second's stream after its body, which closing first would cut short.
                try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
                return both
            }
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            // The stream is left to end on its own, which this one never does, so it's reset once more of the
            // body has come than Reqly lets come, or it has gone on for longer than Reqly lets it, as this slow
            // one does long before it has brought that much.
            try await waitUntil { endlessResponsesClosed.withLock { $0[id] != nil } }
            let sent = try #require(endlessResponsesClosed.withLock { $0[id] })
            #expect(sent < 2 << 20)
            let events = harness.log.events
            #expect(events.compactMap(\.serverProtocol) == ["HTTP/2", "HTTP/2"])
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    /// How the app comes to get no body of a server's response whose body arrives with its head.
    enum BodyThatComesWithTheHead: String, CaseIterable, Sendable {
        /// A rule gives the server's 200, with a Content-Length of 0, the status 204.
        case emptyRewrittenTo204
        /// A rule gives the server's 200, with a short body, the status 204.
        case shortRewrittenTo204
        /// The app asked with HEAD, which a script sends as a GET whose response has a short body.
        case headSentAsGet

        var request: (method: String, path: String) {
            switch self {
            case .emptyRewrittenTo204: ("GET", "/empty")
            case .shortRewrittenTo204: ("GET", "/short")
            case .headSentAsGet: ("HEAD", "/short")
            }
        }

        var action: RuleAction {
            switch self {
            case .emptyRewrittenTo204, .shortRewrittenTo204: .rewrite([.setStatus(204)])
            case .headSentAsGet: .script(Script(code: "function onRequest(r) { r.method = 'GET' }"))
            }
        }
    }

    @Test(arguments: BodyThatComesWithTheHead.allCases)
    func usesTheServersConnectionAgainWhenABodyTheAppDoesntGetComesWithTheHead(_ way: BodyThatComesWithTheHead)
        async throws
    {
        // Each response is in one write, so it's read at once.
        let server = try await CannedOriginServer.start { _, path in
            switch path {
            case "/empty": ("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n", false)
            default: ("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", false)
            }
        }
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "No body", match: RequestMatch(path: way.request.path), action: way.action)))
            let origin = "http://127.0.0.1:\(server.port)"
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest(way.request.method, origin, way.request.path),
                get: proxyRequest("GET", origin, "/hello"))
            #expect(head.hasPrefix(way == .headSentAsGet ? "HTTP/1.1 200 OK\r\n" : "HTTP/1.1 204 No Content\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            // The server's body had all come by the end of the read its head came in, so its connection
            // stays open, and the app's next request goes over it.
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
            #expect(events.filter(\.isServerConnecting).count == 1)
            #expect(events.compactMap(\.reusedAddress).count == 1)
            #expect(events.compactMap(\.failure).isEmpty)
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.body) == [Data(), Data("hello".utf8)])
        }
    }

    @Test func recordsNoTrailersForAHeadAScriptSendsAsAGet() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "As GET", match: RequestMatch(path: "/trailers"),
                        action: .script(Script(code: "function onRequest(r) { r.method = 'GET' }")))))
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("HEAD", harness.originURL, "/trailers"),
                get: proxyRequest("GET", harness.originURL, "/hello"))
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            // The trailers come after the GET's body, which the app that asked with HEAD doesn't get,
            // so the exchange doesn't show them either.
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
            #expect(events.compactMap(\.responseTrailers).isEmpty)
        }
    }

    @Test(arguments: [
        RuleAction.script(Script(code: "function onResponse(r) { }")),
        .rewrite([.replaceBody(.response, find: "a", replace: "z")]),
    ])
    func keepsTheFramingOfAHeldResponseToHeadThatHasNoLength(_ action: RuleAction) async throws {
        // A response script, or a rule that changes the body, holds the response whole. The server's
        // response to HEAD has no length, and has no body to give the length of.
        try await withHarness { harness in
            harness.proxy.setRules(rules(Rule(name: "Hold", match: RequestMatch(path: "/chunked"), action: action)))
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("HEAD", harness.originURL, "/chunked"),
                get: proxyRequest("GET", harness.originURL, "/hello"))
            // As the same response passed on unheld: what a GET's framing would be, and no length.
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(!head.lowercased().contains("content-length"))
            #expect(head.lowercased().contains("transfer-encoding: chunked"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.first?.head.headers["Content-Length"] == nil)
            #expect(recorded.first?.body == Data())
        }
    }

    // MARK: - Statuses with no body

    @Test func sendsNoBodyAfterAStatusARuleGivesThatHasNone() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(name: "Empty", match: RequestMatch(path: "/hello"), action: .rewrite([.setStatus(204)])),
                    Rule(name: "Same", match: RequestMatch(path: "/version"), action: .rewrite([.setStatus(304)])),
                    Rule(name: "Fresh", match: RequestMatch(path: "/gzipped"), action: .rewrite([.setStatus(200)]))))
            // The server's body doesn't go after a 204 or a 304.
            for (path, status) in [("/hello", "204 No Content"), ("/version", "304 Not Modified")] {
                let (head, rest) = try await headThenGet(
                    port: harness.proxyPort, head: proxyRequest("GET", harness.originURL, path),
                    get: proxyRequest("GET", harness.originURL, "/chunked"), through: "\r\n0\r\n\r\n")
                #expect(head.hasPrefix("HTTP/1.1 \(status)\r\n"))
                #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            }
            // A 304 that goes on as a 200 has no body either, and the server's length and encoding
            // are for the body a GET would get, so the app gets the empty body Reqly has.
            let (fresh, afterFresh) = try await headThenGet(
                port: harness.proxyPort,
                head: proxyRequest("GET", harness.originURL, "/gzipped", headers: "If-None-Match: \"hello\"\r\n"),
                get: proxyRequest("GET", harness.originURL, "/chunked"), through: "\r\n0\r\n\r\n")
            #expect(fresh.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(fresh.contains("Content-Length: 0\r\n"))
            #expect(!fresh.contains("Content-Encoding"))
            #expect(afterFresh.hasPrefix("HTTP/1.1 200 OK\r\n"))
            // The exchanges show what the app got. A 204 never has a length.
            let recorded = try await recordedResponses(harness.log, count: 6)
            #expect(recorded.map(\.head.status) == [204, 200, 304, 200, 200, 200])
            let abc = Data("abc".utf8)
            #expect(recorded.map(\.body) == [Data(), abc, Data(), abc, Data(), abc])
            #expect(recorded[0].head.headers["Content-Length"] == nil)
            #expect(recorded[4].head.headers["Content-Length"] == "0")
            #expect(recorded[4].head.headers["Content-Encoding"] == nil)
        }
    }

    @Test(arguments: [204, 304])
    func sendsNoBodyAfterAStatusARuleGivesThatHasNoneWhileTheAppIsSending(_ status: Int) async throws {
        // A server that answers as soon as it has a request's head, as one that turns a request down may,
        // before the app has sent all of the body.
        let server = try await CannedOriginServer.start { _, _ in
            ("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", false)
        }
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "No body", match: RequestMatch(path: "/upload"), action: .rewrite([.setStatus(status)]))))
            let origin = "http://127.0.0.1:\(server.port)"
            // The response ends before the request does, so the connection closes after it, and the
            // server's body, which the app doesn't get, goes nowhere in between.
            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("POST", origin, "/upload", headers: "Content-Length: 10\r\n") + "12345")
                return try await app.readToEnd()
            }
            #expect(reply.hasPrefix("HTTP/1.1 \(status) "))
            #expect(reply.hasSuffix("\r\n\r\n"))
            #expect(reply.components(separatedBy: "\r\n\r\n").count == 2)
            let recorded = try await recordedResponses(harness.log, count: 1)
            #expect(recorded.map(\.body) == [Data()])
        }
    }

    /// How the response an app gets comes to end without the connection, though the server's ends with it.
    enum OwnFraming: String, CaseIterable, Sendable {
        /// A rule gives it the status 204, so it has no body.
        case rewrittenTo204
        /// The same, with 304.
        case rewrittenTo304
        /// A response script holds it whole, and it goes on with its length.
        case held
        /// A response script gives it the status 204.
        case heldAs204

        var action: RuleAction {
            switch self {
            case .rewrittenTo204: .rewrite([.setStatus(204)])
            case .rewrittenTo304: .rewrite([.setStatus(304)])
            case .held: .script(Script(code: "function onResponse(r) { }"))
            case .heldAs204: .script(Script(code: "function onResponse(r) { r.status = 204 }"))
            }
        }
    }

    @Test(arguments: OwnFraming.allCases)
    func keepsTheConnectionAfterAResponseThatEndsOnItsOwnFromAServerThatEndsByClosing(_ way: OwnFraming)
        async throws
    {
        let body = "all of this, until the close"
        let server = try await CannedOriginServer.start { method, path in
            switch (method, path) {
            case ("GET", "/until-close"):
                ("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n" + body, true)
            default:
                ("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello", false)
            }
        }
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Framed", match: RequestMatch(path: "/until-close"), action: way.action)))
            let origin = "http://127.0.0.1:\(server.port)"
            // The app's response ends with its head, or with the length Reqly gives it, and the head doesn't
            // say to close, so the app's next request on the connection gets its response.
            let (head, rest) = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("GET", origin, "/until-close"))
                var head = try await app.read(through: "\r\n\r\n")
                if way == .held {
                    head += try await app.read(through: body)
                }
                try await app.send(proxyRequest("GET", origin, "/hello"))
                return (head, try await app.read(through: "hello"))
            }
            let status = way == .held ? "200 OK" : way == .rewrittenTo304 ? "304 Not Modified" : "204 No Content"
            #expect(head.hasPrefix("HTTP/1.1 \(status)\r\n"))
            #expect(!head.lowercased().contains("connection: close"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.body) == [way == .held ? Data(body.utf8) : Data(), Data("hello".utf8)])
        }
    }

    @Test(arguments: [false, true], [false, true])
    func closesTheConnectionAfterAHeldResponseWhoseHeadSaysToClose(as204: Bool, serverCloses: Bool) async throws {
        // A response script holds the response whole, so it goes on with its length, or as a 204 with none,
        // and ends on its own, but its head says the connection closes after it, which the app goes by: a
        // request it sent after this one, it sends again on another connection.
        let server = try await CannedOriginServer.start { _, _ in
            ("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 5\r\n\r\nhello", serverCloses)
        }
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            let code = as204 ? "function onResponse(r) { r.status = 204 }" : "function onResponse(r) { }"
            harness.proxy.setRules(
                rules(Rule(name: "Held", match: RequestMatch(path: "/held"), action: .script(Script(code: code)))))
            let origin = "http://127.0.0.1:\(server.port)"
            let (got, closed) = try await withCollectingConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("GET", origin, "/held"))
                let got = await app.received.wait { $0.text.hasSuffix(as204 ? "\r\n\r\n" : "\r\n\r\nhello") }.text
                let channel = app.channel
                let closed = (try? await waitUntil(timeout: .seconds(10)) { !channel.isActive }) != nil
                return (got, closed)
            }
            #expect(got.hasPrefix(as204 ? "HTTP/1.1 204 No Content\r\n" : "HTTP/1.1 200 OK\r\n"))
            #expect(got.lowercased().contains("connection: close"))
            #expect(closed)
            let recorded = try await recordedResponses(harness.log, count: 1)
            #expect(recorded.map(\.body) == [as204 ? Data() : Data("hello".utf8)])
        }
    }

    @Test(arguments: [false, true]) func recordsNoTrailersAfterAStatusThatHasNoBody(held: Bool) async throws {
        try await withHarness { harness in
            // A rule gives the server's response the status 204, or a script does, once it's held whole.
            let action: RuleAction =
                held
                ? .script(Script(code: "function onResponse(r) { r.status = 204 }")) : .rewrite([.setStatus(204)])
            harness.proxy.setRules(rules(Rule(name: "Empty", match: RequestMatch(path: "/trailers"), action: action)))
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("GET", harness.originURL, "/trailers"),
                get: proxyRequest("GET", harness.originURL, "/hello"))
            #expect(head.hasPrefix("HTTP/1.1 204 No Content\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            // Trailers come after a body, which a 204 doesn't have. The app gets none, and the exchange
            // shows none.
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.body) == [Data(), Data("hello".utf8)])
            #expect(harness.log.events.compactMap(\.responseTrailers).isEmpty)
        }
    }

    @Test func recordsNoTrailersAfterAStatusARuleGivesThatHasNoBodyWhileTheAppIsSending() async throws {
        // The server answers an upload as soon as it has the head, with a body, then trailers, as gRPC does,
        // and a rule gives its response the status 204, so the whole response comes while the app is sending.
        let server = try await CannedOriginServer.start { _, _ in
            ("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nok\r\n0\r\ngrpc-status: 0\r\n\r\n", false)
        }
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "No body", match: RequestMatch(path: "/upload"), action: .rewrite([.setStatus(204)]))))
            let origin = "http://127.0.0.1:\(server.port)"
            // The response ends before the request does, so the connection closes after it.
            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("POST", origin, "/upload", headers: "Content-Length: 10\r\n") + "12345")
                return try await app.readToEnd()
            }
            #expect(reply == "HTTP/1.1 204 No Content\r\n\r\n")
            // Trailers come after a body, which a 204 doesn't have. The app gets none, and the exchange
            // shows none.
            let recorded = try await recordedResponses(harness.log, count: 1)
            #expect(recorded.map(\.body) == [Data()])
            #expect(harness.log.events.compactMap(\.responseTrailers).isEmpty)
        }
    }

    @Test func answersWithTheHeadAloneWhenALocalAnswersStatusHasNoBody() async throws {
        let file = URL.temporaryDirectory.appending(path: "ReqlyTests-\(UUID().uuidString).json")
        try Data(#"{"forecast":"sunny"}"#.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(name: "Quiet", match: RequestMatch(path: "/hello"), action: .block(.status(204))),
                    Rule(
                        name: "Cached", match: RequestMatch(path: "/v2/forecast"),
                        action: .mapLocal(MapLocal(path: file.path(percentEncoded: false), status: 304)))))
            for (path, status) in [("/hello", "204 No Content"), ("/v2/forecast", "304 Not Modified")] {
                let (head, rest) = try await headThenGet(
                    port: harness.proxyPort, head: proxyRequest("GET", harness.originURL, path),
                    get: proxyRequest("GET", harness.originURL, "/chunked"), through: "\r\n0\r\n\r\n")
                #expect(head.hasPrefix("HTTP/1.1 \(status)\r\n"))
                // The next response comes right after the head, with no note or file ahead of it.
                #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            }
            let recorded = try await recordedResponses(harness.log, count: 4)
            #expect(recorded.map(\.head.status) == [204, 200, 304, 200])
            #expect(recorded[0].head.headers["Content-Length"] == nil)
            #expect(recorded[2].head.headers["Content-Length"] == nil)
            #expect(recorded.map(\.body) == [Data(), Data("abc".utf8), Data(), Data("abc".utf8)])
        }
    }

    @Test func answersWithABlockRulesResetContentWithoutTheNote() async throws {
        // A 205 has no content (RFC 9110, section 15.3.6), so an app may read what comes after its head as the next
        // response, whatever its length says. It gets a length of 0 and no note, from the proxy and from Reqly
        // itself.
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Reset", match: RequestMatch(path: "/hello"), action: .block(.status(205)))))
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("GET", harness.originURL, "/hello"),
                get: proxyRequest("GET", harness.originURL, "/chunked"), through: "\r\n0\r\n\r\n")
            #expect(head.hasPrefix("HTTP/1.1 205 Reset Content\r\n"))
            #expect(head.contains("Content-Length: 0\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            let url = try #require(URL(string: "\(harness.originURL)/hello"))
            _ = harness.proxy.send(OutgoingRequest(method: "GET", url: url))
            let recorded = try await recordedResponses(harness.log, count: 3)
            #expect(recorded.map(\.head.status) == [205, 200, 205])
            #expect(recorded.map { $0.head.headers["Content-Length"] } == ["0", nil, "0"])
            #expect(recorded.map(\.body) == [Data(), Data("abc".utf8), Data()])
        }
    }

    @Test(arguments: [200, 204, 304, 403])
    func blocksATunnelWithTheHeadAloneWhenItsStatusHasNoBodyOrOpensTheTunnel(_ code: Int) async throws {
        try await withHarness { harness in
            let origin = "127.0.0.1:\(harness.origin.port)"
            harness.proxy.setRules(
                rules(Rule(name: "Quiet", match: RequestMatch(host: "127.0.0.1"), action: .block(.status(code)))))
            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT \(origin) HTTP/1.1\r\nHost: \(origin)\r\n\r\n")
                return try await app.readToEnd()
            }
            let note = "Reqly blocked this connection with the rule “Quiet”.\n"
            let reason = HTTPResponseStatus(statusCode: code).reasonPhrase
            let recorded = try await recordedResponses(harness.log, count: 1)
            switch code {
            case 200, 204:
                // A 2xx answer to CONNECT opens the tunnel, so it has no content, and no length either (RFC 9110,
                // section 9.3.6), and the connection closes after it, as a server's would.
                #expect(reply == "HTTP/1.1 \(code) \(reason)\r\n\r\n")
                #expect(recorded.first?.head.headers.isEmpty == true)
            case 304:
                #expect(reply.hasPrefix("HTTP/1.1 304 Not Modified\r\n"))
                #expect(reply.hasSuffix("\r\n\r\n"))
                #expect(reply.components(separatedBy: "\r\n\r\n").count == 2)
                #expect(!reply.lowercased().contains("content-length"))
                #expect(recorded.first?.head.headers["Content-Length"] == nil)
            default:
                #expect(reply.hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
                #expect(reply.contains("Content-Length: \(note.utf8.count)\r\n"))
                #expect(reply.hasSuffix("\r\n\r\n" + note))
            }
            // The exchange shows what the app got.
            #expect(recorded.map(\.head.status) == [code])
            #expect(recorded.map(\.body) == [code == 403 ? Data(note.utf8) : Data()])
        }
    }

    /// The ways Reqly gives an app on HTTP/2 a response without a body, other than a server's to HEAD.
    enum NoBodyOverHTTP2: String, CaseIterable, Sendable {
        /// A 502 to HEAD, for a server Reqly can't reach.
        case unreachable
        /// A HEAD a script sends as a GET.
        case headSentAsGet
        /// The same, to a server that sends trailers after the GET's body.
        case headSentAsGetWithTrailers
        /// A GET a script sends as a HEAD.
        case getSentAsHead
        /// A Block rule's 204.
        case blockedWith204
        /// A rule that gives the server's response the status 204.
        case rewrittenTo204
        /// The same, for a response with trailers.
        case rewrittenTo204WithTrailers
        /// A script that gives the response with trailers the status 204, once it's held whole.
        case heldAs204WithTrailers

        var request: (method: HTTPMethod, path: String) {
            switch self {
            case .unreachable: (.HEAD, "/away")
            case .headSentAsGet: (.HEAD, "/hello")
            case .headSentAsGetWithTrailers: (.HEAD, "/trailers")
            case .getSentAsHead: (.GET, "/hello")
            case .blockedWith204: (.GET, "/quiet")
            case .rewrittenTo204: (.GET, "/version")
            case .rewrittenTo204WithTrailers: (.GET, "/trailers?empty")
            case .heldAs204WithTrailers: (.GET, "/trailers?held")
            }
        }
    }

    @Test(arguments: NoBodyOverHTTP2.allCases) func givesNoBodyOverHTTP2(_ way: NoBodyOverHTTP2) async throws {
        try await withDecryptingHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "Away", match: RequestMatch(path: "/away"),
                        action: .mapRemote(MapRemote(destination: "https://127.0.0.1:\(refusingPort)/"))),
                    Rule(
                        name: "Other method", match: RequestMatch(path: "/hello"),
                        action: .script(
                            Script(code: "function onRequest(r) { r.method = r.method == 'HEAD' ? 'GET' : 'HEAD' }"))),
                    Rule(
                        name: "As GET", match: RequestMatch(path: "/trailers", method: "HEAD"),
                        action: .script(Script(code: "function onRequest(r) { r.method = 'GET' }"))),
                    Rule(name: "Quiet", match: RequestMatch(path: "/quiet"), action: .block(.status(204))),
                    Rule(name: "Empty", match: RequestMatch(path: "/version"), action: .rewrite([.setStatus(204)])),
                    Rule(
                        name: "Empty with trailers", match: RequestMatch(path: "/trailers?empty"),
                        action: .rewrite([.setStatus(204)])),
                    Rule(
                        name: "Held with trailers", match: RequestMatch(path: "/trailers?held"),
                        action: .script(Script(code: "function onResponse(r) { r.status = 204 }")))))
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            let host = harness.origin.authority
            let response = try await sendOverStream(multiplexer, way.request.method, way.request.path, authority: host)
            // HTTP/2 resets a stream whose DATA a response to HEAD or a 204 can't have, or that ends
            // short of its length.
            #expect(response.data.isEmpty)
            #expect(response.trailers == nil)
            let length = response.headers["Content-Length"]
            switch way {
            case .unreachable:
                #expect(response.status == 502)
                #expect((length.first.flatMap(Int.init) ?? 0) > 0)
            case .headSentAsGet:
                #expect(response.status == 200 && length == ["5"])
            case .headSentAsGetWithTrailers:
                #expect(response.status == 200)
            case .getSentAsHead:
                #expect(response.status == 200 && length == ["0"])
            case .blockedWith204, .rewrittenTo204, .rewrittenTo204WithTrailers, .heldAs204WithTrailers:
                #expect(response.status == 204 && length.isEmpty)
            }
            // The stream ended as it should, so the next one on the connection works.
            let next = try await sendOverStream(multiplexer, .GET, "/chunked", authority: host)
            #expect(next.body == "abc")
            // A 502 isn't recorded as a response, only as the failure it explains.
            let recorded = try await recordedResponses(harness.log, count: way == .unreachable ? 1 : 2)
            #expect(recorded.dropLast().allSatisfy { $0.body.isEmpty })
            #expect(harness.log.events.compactMap(\.responseTrailers).isEmpty)
            #expect(harness.log.events.compactMap(\.failure).count == (way == .unreachable ? 1 : 0))
        }
    }

    // MARK: - Reqly's own answers

    @Test func answersHeadWithTheHeadOfABlockRulesAnswer() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "No hello", match: RequestMatch(path: "/hello"), action: .block(.status(403)))))
            let note = "Reqly blocked this request with the rule “No hello”.\n"
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("HEAD", harness.originURL, "/hello"),
                get: proxyRequest("GET", harness.originURL, "/hello"), through: note)
            // The head a GET gets, with the length of the body a GET gets.
            #expect(head.hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
            #expect(head.contains("Content-Type: text/plain; charset=utf-8\r\n"))
            #expect(head.contains("Content-Length: \(note.utf8.count)\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
            #expect(rest.hasSuffix("\r\n\r\n" + note))
            // The exchange shows what the app got: the head, and no body.
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.head.status) == [403, 403])
            #expect(recorded.map { $0.head.headers["Content-Length"] } == ["\(note.utf8.count)", "\(note.utf8.count)"])
            #expect(recorded.map(\.body) == [Data(), Data(note.utf8)])
        }
    }

    @Test func answersHeadWithTheHeadOfAMapLocalFile() async throws {
        let file = URL.temporaryDirectory.appending(path: "ReqlyTests-\(UUID().uuidString).json")
        let json = #"{"forecast":"sunny"}"#
        try Data(json.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "Sunny", match: RequestMatch(path: "/v2/forecast"),
                        action: .mapLocal(MapLocal(path: file.path(percentEncoded: false))))))
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("HEAD", harness.originURL, "/v2/forecast"),
                get: proxyRequest("GET", harness.originURL, "/v2/forecast"), through: json)
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(head.contains("Content-Type: application/json\r\n"))
            #expect(head.contains("Content-Length: \(json.utf8.count)\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\n" + json))
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map { $0.head.headers["Content-Type"] } == ["application/json", "application/json"])
            #expect(recorded.map { $0.head.headers["Content-Length"] } == ["\(json.utf8.count)", "\(json.utf8.count)"])
            #expect(recorded.map(\.body) == [Data(), Data(json.utf8)])
        }
    }

    @Test func answersHeadOverHTTP2WithTheHeadOfALocalAnswer() async throws {
        let file = URL.temporaryDirectory.appending(path: "ReqlyTests-\(UUID().uuidString).json")
        let json = #"{"forecast":"sunny"}"#
        try Data(json.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await withDecryptingHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(name: "No hello", match: RequestMatch(path: "/hello"), action: .block(.status(403))),
                    Rule(
                        name: "Sunny", match: RequestMatch(path: "/v2/forecast"),
                        action: .mapLocal(MapLocal(path: file.path(percentEncoded: false))))))
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            let host = harness.origin.authority
            // HTTP/2 lets a response to HEAD carry no body, and resets a stream that sends one.
            let blocked = try await sendOverStream(multiplexer, .HEAD, "/hello", authority: host)
            let mapped = try await sendOverStream(multiplexer, .HEAD, "/v2/forecast", authority: host)
            let get = try await sendOverStream(multiplexer, .GET, "/v2/forecast", authority: host)
            #expect(blocked.status == 403)
            #expect(blocked.data.isEmpty)
            #expect(mapped.headers["Content-Length"] == ["\(json.utf8.count)"])
            #expect(mapped.data.isEmpty)
            #expect(get.body == json)
            let recorded = try await recordedResponses(harness.log, count: 3)
            #expect(recorded.map(\.body) == [Data(), Data(), Data(json.utf8)])
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func answersHeadWithTheHeadOfAScriptsAnswer() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "Teapot", match: RequestMatch(path: "/hello"),
                        action: .script(
                            Script(
                                code:
                                    "function onRequest(r) { return respond(418, 'teapot', { 'Content-Type': 'text/plain' }) }"
                            )))))
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("HEAD", harness.originURL, "/hello"),
                get: proxyRequest("GET", harness.originURL, "/hello"), through: "\r\n\r\nteapot")
            #expect(head.hasPrefix("HTTP/1.1 418 I'm a teapot\r\n"))
            #expect(head.contains("Content-Length: 6\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 418 I'm a teapot\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nteapot"))
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.body) == [Data(), Data("teapot".utf8)])
        }
    }

    @Test func answersHeadForTheSetupPageAndTheCertificate() async throws {
        try await withDecryptingHarness { harness in
            let host = "Host: 192.168.1.125:\(harness.proxyPort)\r\n\r\n"
            let (page, afterPage) = try await headThenGet(
                port: harness.proxyPort, head: "HEAD / HTTP/1.1\r\n" + host, get: "GET / HTTP/1.1\r\n" + host,
                through: "</html>")
            #expect(page.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(page.contains("Content-Type: text/html; charset=utf-8\r\n"))
            #expect(afterPage.hasPrefix("HTTP/1.1 200 OK\r\n"))
            let (certificate, afterCertificate) = try await headThenGet(
                port: harness.proxyPort, head: "HEAD \(SetupPage.certificatePath) HTTP/1.1\r\n" + host,
                get: "HEAD / HTTP/1.1\r\n" + host, through: "\r\n\r\n")
            let length = try harness.reqlyRoot.certificateDER.count
            #expect(certificate.contains("Content-Length: \(length)\r\n"))
            // The next response's head comes right after the certificate's.
            #expect(afterCertificate.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(afterCertificate.contains("Content-Type: text/html; charset=utf-8\r\n"))
        }
    }

    @Test func answersHeadWithTheHeadAloneWhenTheServerCantBeReached() async throws {
        try await withHarness { harness in
            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("HEAD", "http://127.0.0.1:\(refusingPort)", "/"))
                return try await app.readToEnd()
            }
            #expect(reply.hasPrefix("HTTP/1.1 502 Bad Gateway\r\n"))
            #expect(reply.hasSuffix("\r\n\r\n"))
            #expect(reply.components(separatedBy: "\r\n\r\n").count == 2)
        }
    }

    /// How a request comes to be on its way back to Reqly.
    enum Loop: String, CaseIterable, Sendable {
        /// The app sends it to one of Reqly's ports.
        case asked
        /// A Map Remote rule sends it there.
        case mapRemote
        /// A request script sends it there.
        case script
    }

    @Test(arguments: Loop.allCases) func answersHeadWithTheHeadAloneWhenItWouldLoop(_ way: Loop) async throws {
        try await withHarness { harness in
            let port = try await freePort()
            await harness.proxy.setReverseProxies([ReverseProxy(localPort: port, serverURL: harness.originURL)])
            let reverse = "http://127.0.0.1:\(port)"
            switch way {
            case .asked:
                break
            case .mapRemote:
                harness.proxy.setRules(
                    rules(
                        Rule(
                            name: "Back", match: RequestMatch(path: "/hello"),
                            action: .mapRemote(MapRemote(destination: reverse)))))
            case .script:
                harness.proxy.setRules(
                    rules(
                        Rule(
                            name: "Back", match: RequestMatch(path: "/hello"),
                            action: .script(Script(code: "function onRequest(r) { r.url = '\(reverse)/hello' }")))))
            }
            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("HEAD", way == .asked ? reverse : harness.originURL, "/hello"))
                return try await app.readToEnd()
            }
            #expect(reply.hasPrefix("HTTP/1.1 508 Loop Detected\r\n"))
            #expect(reply.hasSuffix("\r\n\r\n"))
            #expect(reply.components(separatedBy: "\r\n\r\n").count == 2)
        }
    }

    // MARK: - Requests Reqly sends

    @Test func recordsAnAnswerToAHeadReqlySendsWithNoBody() async throws {
        try await withHarness { harness in
            let note = "Reqly blocked this request with the rule “No hello”.\n"
            harness.proxy.setRules(
                rules(
                    Rule(name: "No hello", match: RequestMatch(path: "/hello"), action: .block(.status(403))),
                    Rule(
                        name: "Teapot", match: RequestMatch(path: "/echo"),
                        action: .script(Script(code: "function onRequest(r) { return respond(418, 'teapot') }")))))
            var recorded: [(head: ResponseHead, body: Data)] = []
            for (method, path) in [("HEAD", "/hello"), ("GET", "/hello"), ("HEAD", "/echo"), ("GET", "/echo")] {
                let url = try #require(URL(string: "\(harness.originURL)\(path)"))
                _ = harness.proxy.send(OutgoingRequest(method: method, url: url))
                recorded = try await recordedResponses(harness.log, count: recorded.count + 1)
            }
            // Answered with the head a GET gets, with the length of the body a GET gets, and no body.
            #expect(recorded.map(\.head.status) == [403, 403, 418, 418])
            let lengths = ["\(note.utf8.count)", "\(note.utf8.count)", "6", "6"]
            #expect(recorded.map { $0.head.headers["Content-Length"] } == lengths)
            #expect(recorded.map(\.body) == [Data(), Data(note.utf8), Data(), Data("teapot".utf8)])
        }
    }

    /// How the response to a request Reqly sends goes on.
    enum OwnResponse: String, CaseIterable, Sendable {
        /// As it comes.
        case passedOn
        /// Held whole, for a rule that changes its body too.
        case held
        /// Held whole at a breakpoint, where it goes on as it was.
        case paused
    }

    @Test(arguments: OwnResponse.allCases)
    func recordsNoBodyAfterAStatusARuleGivesThatHasNoneToARequestReqlySends(_ way: OwnResponse) async throws {
        // A 304 may say how the body a GET gets is sent (RFC 9112, section 6.1).
        let chunked = try await CannedOriginServer.start { _, _ in
            ("HTTP/1.1 304 Not Modified\r\nTransfer-Encoding: chunked\r\n\r\n", false)
        }
        defer { Task { await chunked.stop() } }
        try await withHarness { harness in
            func status(_ code: Int) -> RuleAction {
                .rewrite([.setStatus(code)] + (way == .held ? [.replaceBody(.response, find: "zz", replace: "z")] : []))
            }
            var list = [
                Rule(name: "Empty", match: RequestMatch(path: "/hello"), action: status(204)),
                Rule(name: "Same", match: RequestMatch(path: "/version"), action: status(304)),
                Rule(name: "Fresh", match: RequestMatch(path: "/gzipped"), action: status(200)),
                Rule(name: "Empty with trailers", match: RequestMatch(path: "/trailers"), action: status(204)),
                Rule(name: "Fresh and chunked", match: RequestMatch(path: "/chunked-304"), action: status(200)),
            ]
            if way == .paused {
                list.append(Rule(name: "Hold", match: RequestMatch(), action: .breakpoint(.response)))
            }
            harness.proxy.setRules(RuleSet(rules: list, kindsOn: Set(list.map(\.kind))))
            let requests: [(origin: String, path: String, headers: Headers)] = [
                (harness.originURL, "/hello", [:]), (harness.originURL, "/version", [:]),
                (harness.originURL, "/gzipped", ["If-None-Match": "\"hello\""]), (harness.originURL, "/trailers", [:]),
                ("http://127.0.0.1:\(chunked.port)", "/chunked-304", [:]),
            ]
            var recorded: [(head: ResponseHead, body: Data)] = []
            for request in requests {
                let url = try #require(URL(string: "\(request.origin)\(request.path)"))
                let ids = harness.proxy.send(OutgoingRequest(method: "GET", url: url, headers: request.headers))
                if way == .paused {
                    let events = try await harness.log.wait { $0.contains { $0.paused?.0 == ids.exchange } }
                    let message = try #require(events.compactMap(\.paused).first { $0.0 == ids.exchange }?.1)
                    harness.proxy.decide(ids.exchange, .resume(message))
                }
                recorded = try await recordedResponses(harness.log, count: recorded.count + 1)
            }
            // The server's body doesn't go with a 204 or a 304, as on the way to an app.
            #expect(recorded.map(\.head.status) == [204, 304, 200, 204, 200])
            #expect(recorded.map(\.body) == [Data(), Data(), Data(), Data(), Data()])
            // A 204 never has a length. A 304 keeps the one its body had. A 304 that goes on as a 200 has no
            // body either, and the server's length and encoding are for the body a GET would get, so it has the
            // empty body Reqly has.
            #expect(recorded.map { $0.head.headers["Content-Length"] } == [nil, "8", "0", nil, "0"])
            #expect(recorded.map { $0.head.headers["Transfer-Encoding"] } == [nil, nil, nil, nil, nil])
            #expect(recorded[2].head.headers["Content-Encoding"] == nil)
            // Trailers come after a body, which a 204 doesn't have.
            #expect(harness.log.events.compactMap(\.responseTrailers).isEmpty)
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func endsARequestReqlySendsAtTheHeadOfAResponseARuleGivesAStatusThatHasNoBody() async throws {
        // The server's body, which the exchange records none of, may be long, or never end, as a download or a
        // stream of events does. The exchange ends with the head, and Reqly lets go of the server, as on the way
        // to an app.
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Empty", match: RequestMatch(path: "/endless"), action: .rewrite([.setStatus(204)]))))
            let id = UUID().uuidString
            let url = try #require(URL(string: "\(harness.originURL)/endless?id=\(id)&every=20&piece=1000"))
            let ids = harness.proxy.send(OutgoingRequest(method: "GET", url: url))
            let events = try await harness.log.wait {
                $0.contains { if case .connectionClosed(ids.connection, _) = $0 { true } else { false } }
            }
            #expect(events.compactMap(\.responseHead).map(\.status) == [204])
            #expect(events.contains { $0.isResponseEnd })
            #expect(events.compactMap(\.responseData).isEmpty)
            #expect(events.compactMap(\.failure).isEmpty)
            try await waitUntil { endlessResponsesClosed.withLock { $0[id] } != nil }
        }
    }
}

/// The checks of responses from the server that send hundreds of requests, or megabytes, which go one at a time:
/// see `HeavyTests`.
extension HeavyTests {
    @Test(arguments: [1000, 70_000])
    func keepsAnHTTP2ServersConnectionThroughManyResponsesWithNoBodyForTheApp(bodySize: Int) async throws {
        // Servers limit how many streams a client may reset, as NIO's do, to 200 in 30 seconds, and close
        // the connection past that, with what's on it. The app gets no body of these, a short one that comes
        // with its head, or one a little longer than a server on HTTP/2 may send before Reqly asks for more,
        // so the rest comes soon after. A longer one may still be coming as the next comes, and past a few of
        // those Reqly resets the stream, which after 100 has the next requests go over another connection.
        try await withDecryptingHarness(http2Origin: true) { harness in
            let port = try await freePort()
            await harness.proxy.setReverseProxies([
                ReverseProxy(localPort: port, serverURL: "https://\(harness.origin.authority)")
            ])
            harness.proxy.setRules(
                rules(Rule(name: "No body", match: RequestMatch(path: "/bytes"), action: .rewrite([.setStatus(204)]))))
            let count = 250
            let statuses = try await withProxyConnection(port: port) { app in
                var statuses: [Int] = []
                while statuses.count < count,
                    let response = try? await app.send(
                        .GET, "/bytes?n=\(bodySize)", headers: ["Host": "localhost:\(port)"])
                {
                    statuses.append(response.status)
                }
                return statuses
            }
            #expect(statuses == Array(repeating: 204, count: count))
            #expect(harness.origin.connectionCount == 1)
            #expect(harness.origin.connectionsEndedForResets == 0)
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
        }
    }

    @Test(arguments: HeadTests.EndlessBody.allCases)
    func staysWithinTheResetsAnHTTP2ServerAllowsThroughManyBodiesTheAppDoesntGet(_ body: HeadTests.EndlessBody)
        async throws
    {
        // A stream is reset once it brings more of a body the app doesn't get than Reqly lets it, or takes
        // longer than Reqly lets it, or at once while Reqly has let go of as many as it may, which with
        // bodies that never end it has. A server closes the connection once more of its streams are reset
        // than it allows, with the request on it, this one past 120: Reqly resets 100 on a connection before
        // the requests that come next go over another, and a few more that were still open on it.
        try await withDecryptingHarness(http2Origin: true, originResetLimit: 120) { harness in
            let port = try await freePort()
            await harness.proxy.setReverseProxies([
                ReverseProxy(localPort: port, serverURL: "https://\(harness.origin.authority)")
            ])
            harness.proxy.setRules(
                rules(
                    Rule(name: "No body", match: RequestMatch(path: "/endless"), action: .rewrite([.setStatus(204)]))))
            let count = 250
            let statuses = try await withProxyConnection(port: port) { app in
                var statuses: [Int] = []
                while statuses.count < count,
                    let response = try? await app.send(
                        .GET, "/endless?id=\(UUID().uuidString)\(body.query)", headers: ["Host": "localhost:\(port)"])
                {
                    statuses.append(response.status)
                }
                return statuses
            }
            #expect(statuses == Array(repeating: 204, count: count))
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
            // Each connection Reqly took no new requests on closed after its last stream, and the server ended
            // none for its resets, whether a request was on it or not.
            #expect(harness.origin.connectionCount > 1)
            try await waitUntil { harness.origin.openConnectionCount == 1 }
            #expect(harness.origin.connectionsEndedForResets == 0)
        }
    }

    @Test func leavesAnHTTP2ServerRoomForTheNextStreamsWhileBodiesTheAppDoesntGetKeepComing() async throws {
        // A stream Reqly lets go of holds one of the streams the server lets a connection have open at once,
        // 100 here, for as long as Reqly lets it bring a body no app gets, which these slow ones never end, and
        // a stream past the server's limit waits.
        try await withDecryptingHarness(http2Origin: true) { harness in
            let port = try await freePort()
            await harness.proxy.setReverseProxies([
                ReverseProxy(localPort: port, serverURL: "https://\(harness.origin.authority)")
            ])
            harness.proxy.setRules(
                rules(
                    Rule(name: "No body", match: RequestMatch(path: "/endless"), action: .rewrite([.setStatus(204)]))))
            let ids = (0..<130).map { _ in UUID().uuidString }
            let (statuses, mostOpen) = try await withProxyConnection(port: port) { app in
                var statuses: [Int] = []
                var mostOpen = 0
                for id in ids {
                    let response = try await app.send(
                        .GET, "/endless?id=\(id)&piece=100&every=200", headers: ["Host": "localhost:\(port)"])
                    statuses.append(response.status)
                    let closed = endlessResponsesClosed.withLock { done in
                        ids[..<statuses.count].filter { done[$0] != nil }.count
                    }
                    mostOpen = max(mostOpen, statuses.count - closed)
                }
                return (statuses, mostOpen)
            }
            #expect(statuses == Array(repeating: 204, count: ids.count))
            // A few are left to bring their bodies, on each connection, and the rest are reset at once: 8 on the
            // connection that took the first 100 resets, 8 on the next, and the one the app waits on, with room
            // for a few whose resets the server hasn't read yet.
            #expect(mostOpen <= 24)
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
        }
    }

    @Test(arguments: [(apps: 1, bodySize: 1_000_000), (apps: 3, bodySize: 100_000)])
    func passesManyResponsesAtOnceWhoseBodiesTheAppDoesntGetOverHTTP2(apps: Int, bodySize: Int) async throws {
        // Apps on HTTP/2 keep 100 requests on their way each, all to one server, and one of every ten is a plain
        // GET. A rule gives the others a 204, so the app gets none of their bodies, and with this many streams
        // open each is reset as its head comes, many in the same read, while the server has already sent some
        // of their bodies, more of the longer ones. With more apps, whose connections share one event loop, and
        // so the connection to the server, more streams are open than the server lets go on at once, and each
        // may be reset too.
        try await withDecryptingHarness(http2Origin: true, proxyOnOneLoop: true) { harness in
            harness.proxy.setRules(
                rules(Rule(name: "No body", match: RequestMatch(path: "/bytes"), action: .rewrite([.setStatus(204)]))))
            let origin = harness.origin.authority
            var multiplexers: [NIOHTTP2Handler.StreamMultiplexer] = []
            for _ in 0..<apps {
                multiplexers.append(try await harness.openSecureConnection(inside: .http2))
            }
            let count = 300 * apps
            let all = multiplexers
            let results = try await withThrowingTaskGroup(of: String.self) { group in
                var sent = 0
                func sendNext() {
                    let plain = sent % 10 == 0
                    let multiplexer = all[sent % all.count]
                    sent += 1
                    group.addTask {
                        let response = try await sendOverStream(
                            multiplexer, .GET, plain ? "/hello" : "/bytes?n=\(bodySize)", authority: origin)
                        return plain ? response.body : String(response.status)
                    }
                }
                while sent < 100 * apps { sendNext() }
                var results: [String] = []
                while let result = try await group.next() {
                    results.append(result)
                    if sent < count { sendNext() }
                }
                return results
            }
            #expect(results.filter { $0 == "204" }.count == count * 9 / 10)
            #expect(results.filter { $0 == "hello" }.count == count / 10)
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
            // The server ended no connection for its resets, whether a request was on it or not.
            #expect(harness.origin.connectionsEndedForResets == 0)
        }
    }

    @Test func endsTheExchangesOnAnHTTP2ConnectionThatGoesAwayWithTheirHeadsUnread() async throws {
        // Two apps on HTTP/2 share one connection to the server, which takes 200 streams at once. It answers 150
        // requests with the heads of responses whose bodies the app doesn't get, as a rule gives them a 204, and
        // with a GOAWAY in the same write, which ends every stream at once, each as it gets its head, which ends
        // its exchange, and so has Reqly close the stream while NIO is still ending the others.
        try await withDecryptingHarness(http2Origin: true, originStreamLimit: 200, proxyOnOneLoop: true) { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "No body", match: RequestMatch(path: "/heads-then-goaway"),
                        action: .rewrite([.setStatus(204)]))))
            let origin = harness.origin.authority
            let apps = [
                try await harness.openSecureConnection(inside: .http2),
                try await harness.openSecureConnection(inside: .http2),
            ]
            let count = 150
            let statuses = try await withThrowingTaskGroup(of: Int.self) { group in
                for request in 0..<count {
                    group.addTask {
                        try await sendOverStream(
                            apps[request % 2], .GET, "/heads-then-goaway?n=\(count)", authority: origin
                        ).status
                    }
                }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            #expect(statuses == Array(repeating: 204, count: count))
            #expect(harness.origin.connectionCount == 1)
        }
    }

    /// How Reqly comes to be done with a server that's slow to take a request, while the app's connection
    /// stays open.
    enum DoneWithASlowServer: String, CaseIterable, Sendable {
        /// A rule gives the server's response, whose body doesn't end, the status 204, so the app's
        /// response ends at its head, and the server's connection closes with the rest of the body.
        case rewrittenTo204
        /// The server's response ends, and the server closes its connection a moment later.
        case serverCloses
        /// The same, closing only its side, so the connection ends cleanly, though with the request unread.
        case serverHalfCloses
        /// The server's response has no length, so its body ends as the server closes its side a moment
        /// later, and a rule holds the response whole.
        case serverEndsItsBodyByClosing

        /// What the server answers the upload with.
        var reply: String {
            switch self {
            case .rewrittenTo204: "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n"
            case .serverCloses, .serverHalfCloses: "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"
            case .serverEndsItsBodyByClosing: "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nrejected"
            }
        }

        /// The body of the response the app gets.
        var body: String { self == .serverEndsItsBodyByClosing ? "rejected" : "" }

        var steps: [Rewrite] {
            switch self {
            case .rewrittenTo204: [.setStatus(204)]
            case .serverCloses, .serverHalfCloses: []
            case .serverEndsItsBodyByClosing: [.replaceBody(.response, find: "zzz", replace: "zzz")]
            }
        }

        /// The ways tested on this system. Windows takes all of a send into its own buffer, however large,
        /// while the socket has no more waiting there than its send buffer's size, as Microsoft's KB 214397
        /// says. So there, Reqly's one write of the held request goes at once, and Reqly never stops reading
        /// from the app. The app's next request then goes over the connection the server keeps after its
        /// response, but never reads from again, and fails as the server closes it, as it does on the Mac and
        /// Linux with a request small enough for their buffers. The other ways close that connection before
        /// the next request, so on Windows they check only that the next request gets its answer.
        static var onThisSystem: [Self] {
            #if os(Windows)
                allCases.filter { $0 != .serverCloses && $0 != .serverHalfCloses }
            #else
                allCases
            #endif
        }
    }

    @Test(arguments: DoneWithASlowServer.onThisSystem)
    func readsTheAppsNextRequestOnceDoneWithAServerThatWasSlowToTakeTheLastOne(_ way: DoneWithASlowServer)
        async throws
    {
        // The server answers an upload as soon as it has the head, and reads none of the body, so Reqly
        // stops reading from the app until the server has taken what Reqly has for it, which it never does.
        let server = try await EarlyAnsweringServer.start(
            answeringAnUploadWith: way.reply, closingAfter: way == .rewrittenTo204 ? nil : .milliseconds(200),
            halfClosing: way != .serverCloses)
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            // Held whole, the request has all reached Reqly when it goes to the server, all at once.
            let steps: [Rewrite] = [.replaceBody(.request, find: "zzz", replace: "zzz")] + way.steps
            harness.proxy.setRules(
                rules(Rule(name: "Held", match: RequestMatch(path: "/upload"), action: .rewrite(steps))))
            let origin = "http://127.0.0.1:\(server.port)"
            // More than the Mac's and Linux's buffers on the way to the server hold: see `onThisSystem`.
            let size = 24 << 20
            let got = try await withCollectingConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("POST", origin, "/upload", headers: "Content-Length: \(size)\r\n"))
                try await app.send(bytes: [UInt8](repeating: UInt8(ascii: "x"), count: size))
                await app.received.wait { $0.text.contains("\r\n\r\n") }
                try await app.send(proxyRequest("GET", origin, "/hello"))
                return await app.received.wait { $0.text.hasSuffix("\r\n\r\nhello") }.text
            }
            let parts = got.components(separatedBy: "\r\n\r\n")
            let status = way == .rewrittenTo204 ? "204 No Content" : "200 OK"
            #expect(parts.first?.hasPrefix("HTTP/1.1 \(status)") == true)
            #expect(parts.dropFirst().first?.hasPrefix(way.body + "HTTP/1.1 200 OK\r\n") == true)
            #expect(parts.count == 3 && parts.last == "hello")
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.body) == [Data(way.body.utf8), Data("hello".utf8)])
        }
    }
}

// MARK: - Test support

/// A rule set with `rules` and each of their kinds on.
private func rules(_ rules: Rule...) -> RuleSet {
    RuleSet(rules: rules, kindsOn: Set(rules.map(\.kind)))
}

/// A request for Reqly's proxy port, in absolute form, with `headers`, each line ending in CRLF.
func proxyRequest(_ method: String, _ origin: String, _ path: String, headers: String = "") -> String {
    let host = origin.split(separator: "/").last.map(String.init) ?? origin
    return "\(method) \(origin)\(path) HTTP/1.1\r\nHost: \(host)\r\n\(headers)\r\n"
}

/// Sends `head`, a request whose response has no body, such as one to HEAD, reads its response's
/// head, then sends `get` on the same connection and reads until `through` arrives: the response
/// with no body, as an app reads one, and every byte that came after it, which should be the second
/// response and nothing else.
func headThenGet(
    port: Int, head: String, get: String, through marker: String = "hello"
) async throws -> (head: String, rest: String) {
    try await withRawConnection(port: port) { app in
        try await app.send(head)
        let response = try await app.read(through: "\r\n\r\n")
        try await app.send(get)
        return (response, try await app.read(through: marker))
    }
}

/// The same, on a connection that keeps its bytes, such as one inside a decrypted tunnel.
func headThenGet(
    on app: CollectingConnection, head: String, get: String, through marker: String = "hello"
) async throws -> (head: String, rest: String) {
    let blank = Array("\r\n\r\n".utf8)
    try await app.send(head)
    let first = await app.received.wait { $0.firstRange(of: blank) != nil }
    let end = try #require(first.firstRange(of: blank)).upperBound
    try await app.send(get)
    let all = await app.received.wait { Array($0[end...]).text.contains(marker) }
    return (Array(all[..<end]).text, Array(all[end...]).text)
}

/// What `body` gives, or `nil` if it takes longer than `limit`, for an answer that may never come.
func within<Result: Sendable>(
    _ limit: Duration, _ body: @escaping @Sendable () async throws -> Result
) async throws -> Result? {
    try await withThrowingTaskGroup(of: Result?.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await Task.sleep(for: limit)
            return nil
        }
        defer { group.cancelAll() }
        return try await group.next() ?? nil
    }
}

/// The responses recorded so far, once `count` have ended, each with its whole body.
func recordedResponses(_ log: EventLog, count: Int) async throws -> [(head: ResponseHead, body: Data)] {
    let events = try await log.wait { $0.filter(\.isResponseEnd).count == count }
    var order: [ExchangeID] = []
    var heads: [ExchangeID: ResponseHead] = [:]
    var bodies: [ExchangeID: Data] = [:]
    for event in events {
        guard let exchange = event.exchange else { continue }
        if let head = event.responseHead {
            order.append(exchange)
            heads[exchange] = head
        }
        if let data = event.responseData {
            bodies[exchange, default: Data()] += data
        }
    }
    return order.compactMap { exchange in heads[exchange].map { ($0, bodies[exchange] ?? Data()) } }
}

/// A website that answers each request with the bytes `answer` gives for its method and path, as
/// they are, for responses NIO would frame another way, such as one to HEAD with no length. With
/// `close`, it closes the connection after them. It reads requests without bodies.
final class CannedOriginServer: Sendable {
    typealias Answer = @Sendable (_ method: String, _ path: String) -> (reply: String, close: Bool)

    let port: Int
    private let channel: any Channel

    private init(channel: any Channel) {
        self.channel = channel
        self.port = channel.localAddress!.port!
    }

    static func start(_ answer: @escaping Answer) async throws -> CannedOriginServer {
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(CannedHandler(answer: answer))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        return CannedOriginServer(channel: channel)
    }

    func stop() async {
        try? await channel.close()
    }

    private final class CannedHandler: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer

        private let answer: Answer
        private var unread = ""

        init(answer: @escaping Answer) {
            self.answer = answer
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            unread += String(buffer: unwrapInboundIn(data))
            while let end = unread.range(of: "\r\n\r\n") {
                let request = unread[..<end.lowerBound].split(separator: " ", maxSplits: 2).map(String.init)
                unread = String(unread[end.upperBound...])
                guard request.count == 3 else {
                    context.close(promise: nil)
                    return
                }
                let (reply, close) = answer(request[0], request[1])
                let written = context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: reply)))
                if close {
                    written.assumeIsolated().whenComplete { _ in context.close(promise: nil) }
                    return
                }
            }
        }
    }
}

/// A website that answers a POST with `reply` as soon as it has the request's head, as one that turns
/// an upload down may, and then reads nothing more on that connection, which it closes after `delay`,
/// if there is one: all of it, or with `halfClosing`, only its side, which ends the connection cleanly,
/// and all of it a few seconds later. It answers any other request with "hello".
final class EarlyAnsweringServer: Sendable {
    let port: Int
    private let channel: any Channel

    private init(channel: any Channel) {
        self.channel = channel
        self.port = channel.localAddress!.port!
    }

    static func start(
        answeringAnUploadWith reply: String, closingAfter delay: TimeAmount? = nil, halfClosing: Bool = false
    ) async throws -> EarlyAnsweringServer {
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.allowRemoteHalfClosure, value: halfClosing)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(
                        Handler(reply: reply, delay: delay, halfClosing: halfClosing))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        return EarlyAnsweringServer(channel: channel)
    }

    func stop() async {
        try? await channel.close()
    }

    private final class Handler: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer

        private let reply: String
        private let delay: TimeAmount?
        private let halfClosing: Bool
        private var unread = ""
        /// It answered an upload, and reads no more.
        private var done = false

        init(reply: String, delay: TimeAmount?, halfClosing: Bool) {
            self.reply = reply
            self.delay = delay
            self.halfClosing = halfClosing
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard !done else { return }
            unread += String(buffer: unwrapInboundIn(data))
            while let end = unread.range(of: "\r\n\r\n") {
                let isUpload = unread.hasPrefix("POST ")
                unread = String(unread[end.upperBound...])
                guard isUpload else {
                    let hello = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"
                    context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: hello)), promise: nil)
                    continue
                }
                done = true
                context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: reply)), promise: nil)
                try? context.channel.syncOptions?.setOption(.autoRead, value: false)
                if let delay {
                    let loop = context.eventLoop.assumeIsolated()
                    loop.scheduleTask(in: delay) {
                        guard self.halfClosing else {
                            context.close(promise: nil)
                            return
                        }
                        context.close(mode: .output, promise: nil)
                        loop.scheduleTask(in: .seconds(5)) { context.close(promise: nil) }
                    }
                }
                return
            }
        }
    }
}
