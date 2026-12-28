import Foundation
import NIOCore
import NIOHTTP1
import ProxyEngine
import ReqlyModel
import Testing

/// A 205 asks the app to reset what it shows, and has no content (RFC 9110, section 15.3.6), so an app may read what
/// comes after its head as the next response, whatever its length says. One Reqly gives, a rule's, a script's or a
/// breakpoint's, goes with a length of 0 and no body, on HTTP/1.1 and HTTP/2, to HEAD too, and Reqly's own requests
/// record it so. A server's own 205 goes on as it came.
@Suite(.timeLimit(.minutes(1))) struct ResetContentTests {
    /// Where the 205 the response to `/hello` comes with comes from.
    enum Source: String, CaseIterable, Sendable {
        /// A Block rule answers with it.
        case block
        /// A Map Local rule answers with a file, and the status 205.
        case mapLocal
        /// A Rewrite rule gives the server's response the status, as it goes on.
        case rewrite
        /// A script gives the server's response, held whole, the status.
        case script
        /// A script answers with it, and a body.
        case scriptAnswer
        /// A breakpoint holds the server's response, and you give it the status, and a body.
        case breakpoint

        /// The rule that does it, with `file` for Map Local.
        func rule(file: URL) -> Rule {
            let action: RuleAction =
                switch self {
                case .block: .block(.status(205))
                case .mapLocal: .mapLocal(MapLocal(path: file.path(percentEncoded: false), status: 205))
                case .rewrite: .rewrite([.setStatus(205)])
                case .script: .script(Script(code: "function onResponse(r) { r.status = 205 }"))
                case .scriptAnswer: .script(Script(code: "function onRequest(r) { return respond(205, 'reset') }"))
                case .breakpoint: .breakpoint(.response)
                }
            return Rule(name: "Reset", match: RequestMatch(path: "/hello"), action: action)
        }
    }

    @Test(arguments: Source.allCases) func givesNoContent(_ source: Source) async throws {
        try await withReset(from: source) { harness in
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("GET", harness.originURL, "/hello"),
                get: proxyRequest("GET", harness.originURL, "/chunked"), through: "\r\n0\r\n\r\n")
            #expect(head.hasPrefix("HTTP/1.1 205 "))
            #expect(head.contains("Content-Length: 0\r\n"))
            #expect(!head.lowercased().contains("transfer-encoding"))
            // The next response comes right after the head, with nothing ahead of it.
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.head.status) == [205, 200])
            #expect(recorded.map { $0.head.headers["Content-Length"] } == ["0", nil])
            #expect(recorded.map(\.body) == [Data(), Data("abc".utf8)])
        }
    }

    @Test(arguments: Source.allCases) func givesNoContentToHead(_ source: Source) async throws {
        // A response to HEAD keeps the length of the body a GET gets, but a 205 has none.
        try await withReset(from: source) { harness in
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("HEAD", harness.originURL, "/hello"),
                get: proxyRequest("GET", harness.originURL, "/chunked"), through: "\r\n0\r\n\r\n")
            #expect(head.hasPrefix("HTTP/1.1 205 "))
            #expect(head.contains("Content-Length: 0\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map { $0.head.headers["Content-Length"] } == ["0", nil])
            #expect(recorded[0].body.isEmpty)
        }
    }

    @Test(arguments: Source.allCases) func givesNoContentOverHTTP2(_ source: Source) async throws {
        try await withDecryptingHarness(http2Origin: true) { harness in
            try await withReset(from: source, proxy: harness.proxy, log: harness.log) {
                let app = try await harness.openSecureConnection(inside: .http2)
                let authority = harness.origin.authority
                let reset = try await sendOverStream(app, .GET, "/hello", authority: authority)
                let next = try await sendOverStream(app, .GET, "/chunked", authority: authority)
                #expect(reset.status == 205)
                #expect(reset.headers["content-length"] == ["0"])
                #expect(reset.data.isEmpty)
                #expect(next.status == 200)
                #expect(next.body == "abc")
                let recorded = try await recordedResponses(harness.log, count: 2)
                #expect(recorded.map { $0.head.headers["Content-Length"] } == ["0", nil])
                #expect(recorded[0].body.isEmpty)
            }
        }
    }

    @Test(arguments: Source.allCases) func recordsNoContentForWhatReqlySends(_ source: Source) async throws {
        try await withReset(from: source) { harness in
            let url = try #require(URL(string: "\(harness.originURL)/hello"))
            for method in ["GET", "HEAD"] {
                _ = harness.proxy.send(OutgoingRequest(method: method, url: url))
                let recorded = try await recordedResponses(harness.log, count: method == "GET" ? 1 : 2)
                #expect(recorded.last?.head.status == 205)
                #expect(recorded.last?.head.headers["Content-Length"] == "0")
                #expect(recorded.last?.body.isEmpty == true)
            }
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func leavesOutTheServersBodyAndLetsGoOfTheServer() async throws {
        // A body that never ends, and one the server packed: the app gets neither, nor the length and encoding that
        // were for them, and Reqly lets go of the server that sends the first, as for a rule's 204, so the app's
        // next request goes on.
        try await withHarness { harness in
            let reset = RuleAction.rewrite([.setStatus(205)])
            harness.proxy.setRules(
                RuleSet(
                    rules: [
                        Rule(name: "Reset", match: RequestMatch(path: "/endless"), action: reset),
                        Rule(name: "Reset packed", match: RequestMatch(path: "/gzipped"), action: reset),
                    ], kindsOn: [.rewrite]))
            let id = UUID().uuidString
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort,
                head: proxyRequest("GET", harness.originURL, "/endless?id=\(id)&every=20&piece=1000"),
                get: proxyRequest("GET", harness.originURL, "/gzipped"), through: "\r\n\r\n")
            #expect(head.hasPrefix("HTTP/1.1 205 Reset Content\r\n"))
            #expect(head.contains("Content-Length: 0\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 205 Reset Content\r\n"))
            #expect(rest.contains("Content-Length: 0\r\n"))
            #expect(!rest.lowercased().contains("content-encoding"))
            try await waitUntil { endlessResponsesClosed.withLock { $0[id] } != nil }
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map(\.body) == [Data(), Data()])
            #expect(recorded[1].head.headers["Content-Encoding"] == nil)
            // The same for a request Reqly sends.
            let sentID = UUID().uuidString
            let url = try #require(URL(string: "\(harness.originURL)/endless?id=\(sentID)&every=20&piece=1000"))
            _ = harness.proxy.send(OutgoingRequest(method: "GET", url: url))
            let sent = try await recordedResponses(harness.log, count: 3)
            #expect(sent.last?.head.headers["Content-Length"] == "0")
            #expect(sent.last?.body.isEmpty == true)
            try await waitUntil { endlessResponsesClosed.withLock { $0[sentID] } != nil }
            #expect(harness.log.events.compactMap(\.failure).isEmpty)
        }
    }

    @Test(arguments: [false, true]) func leavesOutTheServersEncoding(held: Bool) async throws {
        // The body the server packed is left out, and so is its encoding, for an app and for a request Reqly sends,
        // with the response passed on or held whole for a script.
        try await withHarness { harness in
            var rules = [
                Rule(name: "Reset", match: RequestMatch(path: "/gzipped"), action: .rewrite([.setStatus(205)]))
            ]
            if held {
                rules.append(
                    Rule(
                        name: "Look", match: RequestMatch(path: "/gzipped"),
                        action: .script(Script(code: "function onResponse(r) {}"))))
            }
            harness.proxy.setRules(RuleSet(rules: rules, kindsOn: [.rewrite, .script]))
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("GET", harness.originURL, "/gzipped"),
                get: proxyRequest("GET", harness.originURL, "/hello"))
            #expect(head.hasPrefix("HTTP/1.1 205 Reset Content\r\n"))
            #expect(head.contains("Content-Length: 0\r\n"))
            #expect(!head.lowercased().contains("content-encoding"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            let url = try #require(URL(string: "\(harness.originURL)/gzipped"))
            _ = harness.proxy.send(OutgoingRequest(method: "GET", url: url))
            let recorded = try await recordedResponses(harness.log, count: 3)
            #expect(recorded.map(\.head.status) == [205, 200, 205])
            #expect(recorded.map { $0.head.headers["Content-Length"] } == ["0", "5", "0"])
            #expect(recorded.map { $0.head.headers["Content-Encoding"] } == [nil, nil, nil])
            #expect(recorded.map(\.body) == [Data(), Data("hello".utf8), Data()])
        }
    }

    @Test(arguments: [Source.script, .breakpoint]) func leavesOutAnEncodingReqlyCantUnpack(_ source: Source)
        async throws
    {
        // Reqly can't unpack zstd, so the response, held whole, keeps its encoding, which the 205 a script or a
        // breakpoint then gives it leaves out with the body, as a Rewrite rule's does, to an app and for a request
        // Reqly sends.
        let server = try await CannedOriginServer.start { _, path in
            switch path {
            case "/hello": ("HTTP/1.1 200 OK\r\nContent-Encoding: zstd\r\nContent-Length: 5\r\n\r\nhello", false)
            default: ("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nnext", false)
            }
        }
        defer { Task { await server.stop() } }
        try await withReset(from: source) { harness in
            let origin = "http://127.0.0.1:\(server.port)"
            let (head, rest) = try await headThenGet(
                port: harness.proxyPort, head: proxyRequest("GET", origin, "/hello"),
                get: proxyRequest("GET", origin, "/next"), through: "next")
            #expect(head.hasPrefix("HTTP/1.1 205 Reset Content\r\n"))
            #expect(head.contains("Content-Length: 0\r\n"))
            #expect(!head.lowercased().contains("content-encoding"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            let url = try #require(URL(string: "\(origin)/hello"))
            _ = harness.proxy.send(OutgoingRequest(method: "GET", url: url))
            let recorded = try await recordedResponses(harness.log, count: 3)
            #expect(recorded.map(\.head.status) == [205, 200, 205])
            #expect(recorded.map { $0.head.headers["Content-Length"] } == ["0", "4", "0"])
            #expect(recorded.map { $0.head.headers["Content-Encoding"] } == [nil, nil, nil])
            #expect(recorded.map(\.body) == [Data(), Data("next".utf8), Data()])
        }
    }

    @Test(arguments: [false, true]) func keepsAnEncodingReqlyCantUnpackForTheBodyItsFor(changed: Bool) async throws {
        // Held whole for a script, a body Reqly can't unpack goes on packed, with its encoding, while it's the one the
        // server sent. One the script gives it goes without the encoding, as Reqly doesn't pack it.
        let server = try await CannedOriginServer.start { _, _ in
            ("HTTP/1.1 200 OK\r\nContent-Encoding: zstd\r\nContent-Length: 5\r\n\r\nhello", false)
        }
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            let code = changed ? "function onResponse(r) { r.body = 'changed' }" : "function onResponse(r) {}"
            harness.proxy.setRules(
                RuleSet(
                    rules: [
                        Rule(name: "Look", match: RequestMatch(path: "/packed"), action: .script(Script(code: code)))
                    ],
                    kindsOn: [.script]))
            let origin = "http://127.0.0.1:\(server.port)"
            let body = changed ? "changed" : "hello"
            let got = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("GET", origin, "/packed"))
                return try await app.read(through: "\r\n\r\n\(body)")
            }
            #expect(got.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(got.contains("Content-Length: \(body.utf8.count)\r\n"))
            #expect(got.lowercased().contains("content-encoding: zstd") == !changed)
            let url = try #require(URL(string: "\(origin)/packed"))
            _ = harness.proxy.send(OutgoingRequest(method: "GET", url: url))
            let recorded = try await recordedResponses(harness.log, count: 2)
            let encoding: String? = changed ? nil : "zstd"
            #expect(recorded.map { $0.head.headers["Content-Encoding"] } == [encoding, encoding])
            #expect(recorded.map(\.body) == [Data(body.utf8), Data(body.utf8)])
        }
    }

    @Test(arguments: [false, true]) func passesOnAServersOwn(held: Bool) async throws {
        let server = try await CannedOriginServer.start { _, _ in
            ("HTTP/1.1 205 Reset Content\r\nContent-Length: 5\r\n\r\nhello", false)
        }
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            if held {
                // A script that leaves the status as it was.
                harness.proxy.setRules(
                    RuleSet(
                        rules: [
                            Rule(
                                name: "Look", match: RequestMatch(path: "/reset"),
                                action: .script(Script(code: "function onResponse(r) { r.status = 205 }")))
                        ], kindsOn: [.script]))
            }
            let origin = "http://127.0.0.1:\(server.port)"
            let got = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send(proxyRequest("GET", origin, "/reset"))
                return try await app.read(through: "hello")
            }
            #expect(got.hasPrefix("HTTP/1.1 205 Reset Content\r\n"))
            #expect(got.contains("Content-Length: 5\r\n"))
            #expect(got.hasSuffix("\r\n\r\nhello"))
            let url = try #require(URL(string: "\(origin)/reset"))
            _ = harness.proxy.send(OutgoingRequest(method: "GET", url: url))
            let recorded = try await recordedResponses(harness.log, count: 2)
            #expect(recorded.map { $0.head.headers["Content-Length"] } == ["5", "5"])
            #expect(recorded.map(\.body) == [Data("hello".utf8), Data("hello".utf8)])
        }
    }
}

/// Runs `body` with a proxy whose rules give the response to `/hello` the status 205, as `source` says.
func withReset(from source: ResetContentTests.Source, _ body: (Harness) async throws -> Void) async throws {
    try await withHarness { harness in
        try await withReset(from: source, proxy: harness.proxy, log: harness.log) { try await body(harness) }
    }
}

/// Sets `proxy`'s rules so they give the response to `/hello` the status 205, as `source` says, and runs `body`. For a
/// breakpoint, each response that waits at it goes on with the status, and a body, as you'd give them.
func withReset(
    from source: ResetContentTests.Source, proxy: ProxyServer, log: EventLog, _ body: () async throws -> Void
) async throws {
    let file = URL.temporaryDirectory.appending(path: "ReqlyTests-\(UUID().uuidString).txt")
    try Data("from a file".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let rule = source.rule(file: file)
    proxy.setRules(RuleSet(rules: [rule], kindsOn: [rule.kind]))
    let deciding = Task {
        var decided: Set<ExchangeID> = []
        while !Task.isCancelled {
            for (exchange, message) in log.events.compactMap(\.paused) where !decided.contains(exchange) {
                decided.insert(exchange)
                guard case .response(var head, _) = message else { continue }
                head.status = 205
                head.reason = "Reset Content"
                proxy.decide(exchange, .resume(.response(head, body: Data("edited".utf8))))
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
    defer { deciding.cancel() }
    try await body()
}
