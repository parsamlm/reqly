import Foundation
import NIOHTTP1
import Presentation
import ReqlyModel
import Testing

@testable import ProxyEngine

/// Rules acting on traffic as it passes through the proxy.
@Suite(.timeLimit(.minutes(1))) struct RuleEngineTests {
    func rules(_ rules: Rule..., kinds: Set<RuleKind>? = nil) -> RuleSet {
        RuleSet(rules: rules, kindsOn: kinds ?? Set(rules.map(\.kind)))
    }

    @Test func blocksWithAStatus() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "No hello", match: RequestMatch(path: "/hello"), action: .block(.status(403)))))
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/hello")
            }
            #expect(response.status == 403)
            #expect(response.body.contains("No hello"))
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.appliedRule).map(\.detail) == ["Answered with 403."])
            // The server never saw it.
            #expect(!events.contains { $0.name == "serverConnecting" })
        }
    }

    @Test func blocksBeforeMapLocal() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(name: "Sunny", match: RequestMatch(), action: .mapLocal(MapLocal(path: "/nonexistent.json"))),
                    Rule(name: "No hello", match: RequestMatch(path: "/hello"), action: .block(.status(403)))))
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/hello")
            }
            #expect(response.status == 403)
        }
    }

    @Test func blocksByClosingTheConnection() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Offline", match: RequestMatch(), action: .block(.closeConnection))))
            await #expect(throws: (any Error).self) {
                try await withProxyConnection(port: harness.proxyPort) { app in
                    try await app.send(.GET, "\(harness.originURL)/hello")
                }
            }
            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(events.compactMap(\.failure) == [.blocked(rule: "Offline")])
        }
    }

    @Test func blocksTunnelsToAHost() async throws {
        try await withHarness { harness in
            let origin = "127.0.0.1:\(harness.origin.port)"
            harness.proxy.setRules(
                rules(
                    // Paths can't be seen in a tunnel that isn't decrypted, so this one passes.
                    Rule(
                        name: "No ads", match: RequestMatch(host: "127.0.0.1", path: "/ads/*"),
                        action: .block(.status(404))),
                    Rule(name: "No local", match: RequestMatch(host: "127.0.0.1"), action: .block(.status(403)))))
            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT \(origin) HTTP/1.1\r\nHost: \(origin)\r\n\r\n")
                return try await app.readToEnd()
            }
            #expect(reply.hasPrefix("HTTP/1.1 403"))
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.appliedRule).map(\.name) == ["No local"])
            #expect(!events.contains { $0.isServerConnecting })
        }
    }

    @Test func answersWithALocalFile() async throws {
        let file = URL.temporaryDirectory.appending(path: "ReqlyTests-\(UUID().uuidString).json")
        try Data(#"{"forecast":"sunny"}"#.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "Sunny", match: RequestMatch(path: "/v2/forecast"),
                        action: .mapLocal(MapLocal(path: file.path(percentEncoded: false))))))
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/v2/forecast?city=amsterdam")
            }
            #expect(response.status == 200)
            #expect(response.body == #"{"forecast":"sunny"}"#)
            #expect(response.headers["Content-Type"] == ["application/json"])
        }
    }

    @Test func sendsRequestsToAnotherServer() async throws {
        try await withHarness { harness in
            let unreachable = "http://127.0.0.1:\(try await freePort())"
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "Local", match: RequestMatch(host: "127.0.0.1"),
                        action: .mapRemote(MapRemote(destination: harness.originURL)))))
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(unreachable)/hello")
            }
            #expect(response.body == "hello")
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.appliedRule).map(\.detail) == ["Sent to \(harness.originURL)/hello"])
            // What the app asked for stays on record.
            #expect(events.compactMap(\.requestHead).first?.port != harness.origin.port)
        }
    }

    @Test func rewritesRequestsAndResponses() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "Tag", match: RequestMatch(path: "/request-header"),
                        action: .rewrite([.setHeader(.request, name: "X-Rewritten", value: "yes")])),
                    Rule(
                        name: "Howdy", match: RequestMatch(path: "/hello"),
                        action: .rewrite([
                            .setStatus(203), .setHeader(.response, name: "Cache-Control", value: "no-store"),
                            .replaceBody(.response, find: "hello", replace: "howdy"),
                        ]))))
            let (tagged, howdy) = try await withProxyConnection(port: harness.proxyPort) { app in
                (
                    try await app.send(.GET, "\(harness.originURL)/request-header"),
                    try await app.send(.GET, "\(harness.originURL)/hello")
                )
            }
            #expect(tagged.body == "yes")
            #expect(howdy.status == 203)
            #expect(howdy.headers["Cache-Control"] == ["no-store"])
            #expect(howdy.body == "howdy")
            #expect(howdy.headers["Content-Length"] == ["5"])
        }
    }

    @Test func pausesARequestForYouToEdit() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Hold", match: RequestMatch(path: "/hello"), action: .breakpoint(.request))))
            async let response = withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/hello")
            }
            let events = try await harness.log.wait { $0.contains { $0.paused != nil } }
            let (exchange, message) = try #require(events.compactMap(\.paused).first)
            guard case .request(var request, _) = message else {
                Issue.record("Expected a paused request")
                return
            }
            request.target = "/echo"
            request.method = "POST"
            harness.proxy.decide(exchange, .resume(.request(request, body: Data("edited".utf8))))
            #expect(try await response.body == "edited")
            #expect(try await response.headers["X-Method"] == ["POST"])
            let later = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(
                later.compactMap(\.appliedRule).map(\.detail) == [
                    "Paused the request.", "You changed the method, the URL and the body.",
                ])
        }
    }

    @Test func pausesAResponseForYouToEdit() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Hold", match: RequestMatch(path: "/hello"), action: .breakpoint(.response))))
            async let response = withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/hello")
            }
            let events = try await harness.log.wait { $0.contains { $0.paused != nil } }
            let (exchange, message) = try #require(events.compactMap(\.paused).first)
            guard case .response(var head, let body) = message else {
                Issue.record("Expected a paused response")
                return
            }
            #expect(body == Data("hello".utf8))
            head.status = 202
            head.reason = "Accepted"
            harness.proxy.decide(exchange, .resume(.response(head, body: Data("changed at a breakpoint".utf8))))
            #expect(try await response.status == 202)
            #expect(try await response.body == "changed at a breakpoint")
            let later = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(
                later.compactMap(\.appliedRule).map(\.detail) == [
                    "Paused the response.", "You changed the status and the body.",
                ])
        }
    }

    /// What a breakpoint holding both parts of a request to `path` says, when each part goes on
    /// as Reqly's paused editors give it back after `editing` it. The editors leave out the
    /// headers Reqly sets from the body, such as Content-Length.
    func notes(
        _ method: HTTPMethod, _ path: String, body: String? = nil, editing: (inout PausedEdit) -> Void
    ) async throws -> [String] {
        var notes: [String] = []
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Hold", match: RequestMatch(path: path), action: .breakpoint(.both))))
            async let response = withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(method, "\(harness.originURL)\(path)", headers: ["X-Test": "sent"], body: body)
            }
            for held in 1...2 {
                let events = try await harness.log.wait { $0.compactMap(\.paused).count == held }
                let (exchange, message) = try #require(events.compactMap(\.paused).last)
                var edit = PausedEdit(message, breakpoint: "Hold")
                editing(&edit)
                harness.proxy.decide(exchange, .resume(try edit.edited()))
            }
            #expect(try await response.status == 200)
            let later = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            notes = later.compactMap(\.appliedRule).map(\.detail)
        }
        return notes
    }

    @Test func comparesWithoutTheHeadersThePausedEditorsLeaveOut() {
        // A header the editors leave out but the notes compare would make every message say it changed.
        #expect(RuleActions.framingHeaders == PausedEdit.framingHeaders)
    }

    @Test func saysNothingOfAMessageThatGoesOnAsItWas() async throws {
        // The request and the response have a Content-Length, and the next response is chunked.
        let echoed = try await notes(.POST, "/echo", body: "ping") { _ in }
        #expect(echoed == ["Paused the request.", "Paused the response."])
        let chunked = try await notes(.GET, "/chunked") { _ in }
        #expect(chunked == ["Paused the request.", "Paused the response."])
    }

    @Test func saysWhatYouChangedInTheEditors() async throws {
        let header = try await notes(.POST, "/echo", body: "ping") { edit in
            // X-Test on the request, X-Method on the response.
            for index in edit.headers.indices where edit.headers[index].name.hasPrefix("X-") {
                edit.headers[index].value = "edited"
            }
        }
        #expect(
            header == [
                "Paused the request.", "You changed the headers.", "Paused the response.", "You changed the headers.",
            ])
        let body = try await notes(.POST, "/echo", body: "ping") { $0.body += "!" }
        #expect(
            body == ["Paused the request.", "You changed the body.", "Paused the response.", "You changed the body."])
    }

    @Test func saysOnlyTheURLWhenHostFollowsIt() throws {
        let request = RequestHead(
            method: "GET", scheme: "http", host: "example.com", port: 80, target: "/hello",
            headers: ["Host": "example.com", "Accept": "*/*"])
        let message = PausedMessage.request(request, body: Data())
        var edit = PausedEdit(message, breakpoint: "Hold")
        edit.url = "http://example.org:8080/hello"
        let moved = try edit.edited()
        // The editors move Host to the other server, as you left it as it was.
        guard case .request(let sent, _) = moved else {
            Issue.record("Expected a request")
            return
        }
        #expect(sent.headers["Host"] == "example.org:8080")
        #expect(RuleActions.edits(from: message, to: moved) == "You changed the URL.")
        // A Host you set yourself is a change to the headers.
        let host = try #require(edit.headers.firstIndex { $0.name == "Host" })
        edit.headers[host].value = "elsewhere.example"
        #expect(RuleActions.edits(from: message, to: try edit.edited()) == "You changed the URL and the headers.")
    }

    @Test func keepsTheLengthOfAResponseToHeadAtABreakpoint() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Hold", match: RequestMatch(path: "/hello"), action: .breakpoint(.response))))
            async let responses = withProxyConnection(port: harness.proxyPort) { app in
                (
                    try await app.send(.HEAD, "\(harness.originURL)/hello"),
                    try await app.send(.GET, "\(harness.originURL)/hello")
                )
            }
            // Each response goes on as Reqly's paused editors give it back, without its Content-Length.
            for held in 1...2 {
                let events = try await harness.log.wait { $0.compactMap(\.paused).count == held }
                let (exchange, message) = try #require(events.compactMap(\.paused).last)
                harness.proxy.decide(exchange, .resume(try PausedEdit(message, breakpoint: "Hold").edited()))
            }
            let (head, get) = try await responses
            // A response to HEAD has no body, so it keeps the length the server gave it.
            #expect(head.headers["Content-Length"] == ["5"])
            #expect(head.data.isEmpty)
            // Nothing else went to the app after it, so the next request on the connection works.
            #expect(get.body == "hello")
            let later = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
            #expect(later.compactMap(\.responseHead).first?.headers["Content-Length"] == "5")
            #expect(later.compactMap(\.appliedRule).map(\.detail) == ["Paused the response.", "Paused the response."])
        }
    }

    @Test func keepsTheLengthOfAResponseToHeadARuleRewrites() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(
                    Rule(
                        name: "Howdy", match: RequestMatch(),
                        action: .rewrite([.replaceBody(.response, find: "hello", replace: "howdy")]))))
            let (head, chunked, get) = try await withProxyConnection(port: harness.proxyPort) { app in
                (
                    try await app.send(.HEAD, "\(harness.originURL)/hello"),
                    try await app.send(.HEAD, "\(harness.originURL)/chunked"),
                    try await app.send(.GET, "\(harness.originURL)/hello")
                )
            }
            #expect(head.headers["Content-Length"] == ["5"])
            #expect(head.data.isEmpty)
            // This server gives no length for HEAD, only that a GET's body would be chunked.
            #expect(chunked.data.isEmpty)
            // Nothing else went to the app after them, so the next request on the connection works.
            #expect(get.body == "howdy")
        }
    }

    @Test func sendsNoBodyToAnAppThatAskedWithHead() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Hold", match: RequestMatch(path: "/hello"), action: .breakpoint(.both))))
            async let responses = withProxyConnection(port: harness.proxyPort) { app in
                (
                    try await app.send(.HEAD, "\(harness.originURL)/hello"),
                    try await app.send(.GET, "\(harness.originURL)/hello")
                )
            }
            // The HEAD goes to the server as a GET, so its response comes back with a body.
            for held in 1...4 {
                let events = try await harness.log.wait { $0.compactMap(\.paused).count == held }
                let (exchange, message) = try #require(events.compactMap(\.paused).last)
                var edit = PausedEdit(message, breakpoint: "Hold")
                if held == 1 {
                    edit.method = "GET"
                }
                harness.proxy.decide(exchange, .resume(try edit.edited()))
            }
            let (head, get) = try await responses
            // The app asked with HEAD, so it gets the body's length and none of the body.
            #expect(head.headers["Content-Length"] == ["5"])
            #expect(head.data.isEmpty)
            // Nothing else went to the app after it, so the next request on the connection works.
            #expect(get.body == "hello")
        }
    }

    @Test func framesAResponseYouGiveAStatusWithNoBody() async throws {
        try await withDecryptingHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Hold", match: RequestMatch(path: "/hello"), action: .breakpoint(.response))))
            // HTTP/2 checks a response's length against its body, unless the response is to HEAD
            // or a 304.
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            var responses: [TestResponse] = []
            for (held, status, reason) in [(1, "204", "No Content"), (2, "304", "Not Modified")] {
                async let response = sendOverStream(multiplexer, .GET, "/hello", authority: harness.origin.authority)
                let events = try await harness.log.wait { $0.compactMap(\.paused).count == held }
                let (exchange, message) = try #require(events.compactMap(\.paused).last)
                var edit = PausedEdit(message, breakpoint: "Hold")
                (edit.status, edit.reason) = (status, reason)
                harness.proxy.decide(exchange, .resume(try edit.edited()))
                responses.append(try await response)
            }
            #expect(responses.map(\.status) == [204, 304])
            #expect(responses.map(\.data.isEmpty) == [true, true])
            // A 204 never has a length. A 304 keeps the one its body had.
            #expect(responses[0].headers["Content-Length"].isEmpty)
            let later = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
            #expect(later.compactMap(\.responseHead).map { $0.headers["Content-Length"] } == [nil, "5"])
            try await Task.sleep(for: .milliseconds(100))
            let events = try await harness.log.wait { _ in true }
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func keepsTheEncodingOfAHeldResponseWithNoBody() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Hold", match: RequestMatch(path: "/gzipped"), action: .breakpoint(.response))))
            async let responses = withProxyConnection(port: harness.proxyPort) { app in
                (
                    try await app.send(.HEAD, "\(harness.originURL)/gzipped"),
                    try await app.send(.GET, "\(harness.originURL)/gzipped"),
                    try await app.send(.GET, "\(harness.originURL)/gzipped")
                )
            }
            for held in 1...3 {
                let events = try await harness.log.wait { $0.compactMap(\.paused).count == held }
                let (exchange, message) = try #require(events.compactMap(\.paused).last)
                var edit = PausedEdit(message, breakpoint: "Hold")
                if held == 2 {
                    (edit.status, edit.reason) = ("304", "Not Modified")
                }
                harness.proxy.decide(exchange, .resume(try edit.edited()))
            }
            let (head, notModified, get) = try await responses
            // The server compressed the response anyway. One to HEAD has no body to unpack, so it
            // keeps the encoding its length is for.
            #expect(head.headers["Content-Encoding"] == ["gzip"])
            #expect(head.headers["Content-Length"] == ["25"])
            #expect(notModified.status == 304)
            #expect(get.headers["Content-Encoding"].isEmpty)
            #expect(get.body == "hello")
            // A response Reqly unpacked has the unpacked body's length, which a 304 keeps.
            let later = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 3 }
            let recorded = later.compactMap(\.responseHead)
            #expect(recorded.map { $0.headers["Content-Encoding"] } == ["gzip", nil, nil])
            #expect(recorded.map { $0.headers["Content-Length"] } == ["25", "5", "5"])
        }
    }

    /// The response to a GET for /gzipped, which a request breakpoint sends to the server as
    /// `method` and a rule gives the status 304, so it's held as the server packed it, as the app
    /// gets it and Reqly records it once `editing` it at the response breakpoint, or once `script`
    /// runs on it.
    func heldWithNoBody(
        sentAs method: String = "HEAD", script: String? = nil, editing: (inout PausedEdit) -> Void = { _ in }
    ) async throws -> (TestResponse, ResponseHead) {
        var result: (TestResponse, ResponseHead)?
        try await withHarness { harness in
            let match = RequestMatch(path: "/gzipped")
            var list = [
                Rule(name: "Not modified", match: match, action: .rewrite([.setStatus(304)])),
                Rule(name: "Hold", match: match, action: .breakpoint(script == nil ? .both : .request)),
            ]
            if let script {
                list.append(Rule(name: "Script", match: match, action: .script(Script(code: script))))
            }
            harness.proxy.setRules(RuleSet(rules: list, kindsOn: Set(list.map(\.kind))))
            async let response = withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/gzipped")
            }
            for held in 1...(script == nil ? 2 : 1) {
                let events = try await harness.log.wait { $0.compactMap(\.paused).count == held }
                let (exchange, message) = try #require(events.compactMap(\.paused).last)
                var edit = PausedEdit(message, breakpoint: "Hold")
                if held == 1 {
                    edit.method = method
                } else {
                    editing(&edit)
                }
                harness.proxy.decide(exchange, .resume(try edit.edited()))
            }
            let got = try await response
            let later = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            result = (got, try #require(later.compactMap(\.responseHead).first))
        }
        return try #require(result)
    }

    @Test func takesTheEncodingOffAHeldResponseWithNoBodyThatGoesOnWithOne() async throws {
        // The server sends HEAD's response packed, with no body. It goes on as a 200 with a body
        // you typed, or one a script gave it, which Reqly doesn't pack.
        let edited = try await heldWithNoBody { edit in
            (edit.status, edit.reason) = ("200", "OK")
            edit.body = "hi"
        }
        let scripted = try await heldWithNoBody(script: "function onResponse(r) { r.status = 200; r.body = 'hi' }")
        for (app, recorded) in [edited, scripted] {
            #expect(app.status == 200)
            #expect(app.headers["Content-Encoding"].isEmpty)
            #expect(app.headers["Content-Length"] == ["2"])
            #expect(app.body == "hi")
            #expect(recorded.headers["Content-Encoding"] == nil)
            #expect(recorded.headers["Content-Length"] == "2")
        }
        // A body you leave empty has nothing packed in it either.
        let empty = try await heldWithNoBody { edit in (edit.status, edit.reason) = ("200", "OK") }
        #expect(empty.0.headers["Content-Encoding"].isEmpty)
        #expect(empty.0.headers["Content-Length"] == ["0"])
        // A Content-Encoding you set yourself stays.
        let own = try await heldWithNoBody { edit in
            (edit.status, edit.reason) = ("200", "OK")
            edit.body = "hi"
            for index in edit.headers.indices where edit.headers[index].name == "Content-Encoding" {
                edit.headers[index].value = "identity"
            }
        }
        #expect(own.0.headers["Content-Encoding"] == ["identity"])
    }

    @Test func keepsTheEncodingOfAHeldResponseThatStaysWithNoBody() async throws {
        // The 304 goes on as it is, or as a 204.
        let (notModified, recorded) = try await heldWithNoBody()
        #expect(notModified.status == 304)
        #expect(notModified.headers["Content-Encoding"] == ["gzip"])
        #expect(notModified.data.isEmpty)
        // NIO takes a 304's length off as it goes to the app, so only the record shows it.
        #expect(recorded.headers["Content-Encoding"] == "gzip")
        #expect(recorded.headers["Content-Length"] == "25")
        let (noContent, _) = try await heldWithNoBody { edit in (edit.status, edit.reason) = ("204", "No Content") }
        #expect(noContent.status == 204)
        #expect(noContent.headers["Content-Encoding"] == ["gzip"])
        #expect(noContent.headers["Content-Length"].isEmpty)
        // Asked with GET, the server sends the packed body, which the 304 holds. As a 200 again,
        // the response keeps the encoding of the body the server packed, unless a script changes
        // the body.
        let (packed, _) = try await heldWithNoBody(sentAs: "GET") { edit in (edit.status, edit.reason) = ("200", "OK") }
        #expect(packed.headers["Content-Encoding"] == ["gzip"])
        #expect(packed.headers["Content-Length"] == ["25"])
        #expect(packed.data.count == 25 && packed.data.starts(with: [0x1f, 0x8b]))
        let (scripted, _) = try await heldWithNoBody(
            sentAs: "GET", script: "function onResponse(r) { r.status = 200; r.body = 'hi' }")
        #expect(scripted.headers["Content-Encoding"].isEmpty)
        #expect(scripted.body == "hi")
    }

    @Test func takesTheEncodingOffAResponseToHEADThatGetsTheLengthOfABodyYouGaveIt() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Hold", match: RequestMatch(path: "/gzipped"), action: .breakpoint(.response))))
            // The server answers each HEAD with a packed 304 that has no length, which goes on as a
            // 200, with a body you typed or with the server's, which it doesn't have.
            let cached: HTTPHeaders = ["If-None-Match": "\"hello\""]
            async let responses = withProxyConnection(port: harness.proxyPort) { app in
                (
                    try await app.send(.HEAD, "\(harness.originURL)/gzipped", headers: cached),
                    try await app.send(.HEAD, "\(harness.originURL)/gzipped", headers: cached),
                    try await app.send(.GET, "\(harness.originURL)/hello")
                )
            }
            for held in 1...2 {
                let events = try await harness.log.wait { $0.compactMap(\.paused).count == held }
                let (exchange, message) = try #require(events.compactMap(\.paused).last)
                var edit = PausedEdit(message, breakpoint: "Hold")
                (edit.status, edit.reason) = ("200", "OK")
                if held == 1 {
                    edit.body = "hi"
                }
                harness.proxy.decide(exchange, .resume(try edit.edited()))
            }
            let (typed, untouched, get) = try await responses
            // The length is the typed body's, which Reqly doesn't pack, and none of it goes.
            #expect(typed.status == 200)
            #expect(typed.headers["Content-Encoding"].isEmpty)
            #expect(typed.headers["Content-Length"] == ["2"])
            #expect(typed.data.isEmpty)
            // Without a body, it keeps the server's encoding, and has no length, as the server gave it
            // none.
            #expect(untouched.headers["Content-Encoding"] == ["gzip"])
            #expect(untouched.headers["Content-Length"].isEmpty)
            #expect(get.body == "hello")
            let later = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 3 }
            let recorded = later.compactMap(\.responseHead)
            #expect(recorded.map { $0.headers["Content-Encoding"] } == [nil, "gzip", nil])
            #expect(recorded.map { $0.headers["Content-Length"] } == ["2", nil, "5"])
        }
    }

    @Test func takesTheEncodingOffAResponseToHEADThatAScriptGivesABody() async throws {
        // The server answers a HEAD with a packed 304 that has no length. A script that makes it a
        // 200 with a body of its own sends that body's length without the server's encoding; one
        // that changes only the status keeps the server's encoding, and no length, as the server's
        // response to HEAD has no body to measure. A GET on the same connection still works after
        // either.
        let cases: [(script: String, encoding: [String], length: [String])] = [
            ("function onResponse(r) { r.status = 200; r.body = 'hi' }", [], ["2"]),
            ("function onResponse(r) { r.status = 200 }", ["gzip"], []),
        ]
        for (script, encoding, length) in cases {
            try await withHarness { harness in
                harness.proxy.setRules(
                    rules(
                        Rule(
                            name: "Script", match: RequestMatch(path: "/gzipped"),
                            action: .script(Script(code: script)))))
                let (head, get) = try await withProxyConnection(port: harness.proxyPort) { app in
                    (
                        try await app.send(
                            .HEAD, "\(harness.originURL)/gzipped", headers: ["If-None-Match": "\"hello\""]),
                        try await app.send(.GET, "\(harness.originURL)/hello")
                    )
                }
                #expect(head.status == 200)
                #expect(head.headers["Content-Encoding"] == encoding)
                #expect(head.headers["Content-Length"] == length)
                #expect(head.data.isEmpty)
                #expect(get.body == "hello")
            }
        }
    }

    @Test func cancelsARequestAtABreakpoint() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Hold", match: RequestMatch(), action: .breakpoint(.request))))
            async let response = withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/hello")
            }
            let events = try await harness.log.wait { $0.contains { $0.paused != nil } }
            let (exchange, _) = try #require(events.compactMap(\.paused).first)
            harness.proxy.decide(exchange, .cancel)
            #expect(try await response.status == 502)
            #expect(try await response.body == "You cancelled this request at a breakpoint.\n")
            let later = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(later.compactMap(\.failure) == [.cancelledAtBreakpoint(part: .request)])
        }
    }

    @Test func cancelsAResponseAtABreakpoint() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "Hold", match: RequestMatch(), action: .breakpoint(.response))))
            async let response = withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/hello")
            }
            let events = try await harness.log.wait { $0.contains { $0.paused != nil } }
            let (exchange, _) = try #require(events.compactMap(\.paused).first)
            harness.proxy.decide(exchange, .cancel)
            #expect(try await response.status == 502)
            #expect(try await response.body == "You cancelled this response at a breakpoint.\n")
            let later = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(later.compactMap(\.failure) == [.cancelledAtBreakpoint(part: .response)])
        }
    }

    // MARK: - Statuses that can't end a response

    /// How a rule an older Reqly saved, which took any status from 100, or a script, gives a response a 1xx, which
    /// can't end it.
    enum StatusBelow200: String, CaseIterable, Sendable {
        /// A Block rule answers with it.
        case blocked
        /// A Map Local rule answers with it.
        case mapped
        /// A Rewrite rule gives the server's response it, as the response goes on as it comes.
        case rewritten
        /// The same, with the response held whole for a change to its body too.
        case rewrittenHeld
        /// A response script gives the server's response it.
        case scripted
        /// A request script answers with it.
        case answeredByScript

        func rule(answeringWith file: URL) -> Rule {
            let match = RequestMatch(path: "/hello")
            return switch self {
            case .blocked: Rule(name: "Early", match: match, action: .block(.status(100)))
            case .mapped:
                Rule(
                    name: "Early", match: match,
                    action: .mapLocal(MapLocal(path: file.path(percentEncoded: false), status: 101)))
            case .rewritten: Rule(name: "Early", match: match, action: .rewrite([.setStatus(103)]))
            case .rewrittenHeld:
                Rule(
                    name: "Early", match: match,
                    action: .rewrite([.setStatus(103), .replaceBody(.response, find: "hello", replace: "howdy")]))
            case .scripted:
                Rule(
                    name: "Early", match: match,
                    action: .script(Script(code: "function onResponse(r) { r.status = 100 }")))
            case .answeredByScript:
                Rule(
                    name: "Early", match: match,
                    action: .script(Script(code: "function onRequest(r) { return respond(103, 'early') }")))
            }
        }

        /// What the app gets instead, and what the rule says it did.
        var expected: (status: Int, body: String, applied: [String]) {
            switch self {
            case .blocked: (500, Self.note(100, of: "Block"), ["Couldn't answer with 100."])
            case .mapped: (500, Self.note(101, of: "Map Local"), ["Couldn't answer with 101."])
            case .rewritten: (200, "hello", [])
            case .rewrittenHeld: (200, "howdy", ["Replaced “hello” in the response body once."])
            case .scripted: (200, "hello", ["Ran, and changed nothing."])
            case .answeredByScript: (200, "early", ["Answered with 200."])
            }
        }

        /// Reqly's note for a rule of `kind` named Early that would answer with `status`.
        static func note(_ status: Int, of kind: String) -> String {
            "Reqly couldn't answer with \(status) for the \(kind) rule “Early”, as a status below 200 can't end a "
                + "response.\n"
        }
    }

    /// Where the request comes from.
    enum Sender: String, CaseIterable, Sendable {
        /// An app on HTTP/1.1, through the proxy.
        case appOnHTTP1
        /// An app on HTTP/2, inside a decrypted tunnel.
        case appOnHTTP2
        /// Reqly itself, as for New Request.
        case reqly
    }

    @Test(arguments: StatusBelow200.allCases, Sender.allCases)
    func neverEndsAResponseWithAStatusBelow200(_ way: StatusBelow200, from sender: Sender) async throws {
        // A 1xx is an interim response, which the final one follows: an app on HTTP/1 given one as the response waits
        // for one that never comes, and HTTP/2 resets the stream.
        let file = URL.temporaryDirectory.appending(path: "ReqlyTests-\(UUID().uuidString).txt")
        try Data("from a file".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let rule = way.rule(answeringWith: file)
        let expected = way.expected
        // The app gets what the exchange records, and the request after it, if any, gets its own.
        func check(_ response: TestResponse?, _ log: EventLog) async throws {
            if let response {
                #expect(response.status == expected.status)
                #expect(response.body == expected.body)
            }
            let recorded = try await recordedResponses(log, count: response == nil ? 1 : 2)
            #expect(recorded.first?.head.status == expected.status)
            #expect(recorded.first?.body == Data(expected.body.utf8))
            #expect(log.events.compactMap(\.appliedRule).map(\.detail) == expected.applied)
            #expect(log.events.compactMap(\.failure).isEmpty)
        }
        switch sender {
        case .appOnHTTP1:
            try await withHarness { harness in
                harness.proxy.setRules(rules(rule))
                let (first, next) = try await withRawConnection(port: harness.proxyPort) { app in
                    try await app.send(proxyRequest("GET", harness.originURL, "/hello"))
                    let head = try await app.read(through: "\r\n\r\n")
                    try #require(head.hasPrefix("HTTP/1.1 \(expected.status) "))
                    let body = try await app.read(through: expected.body)
                    let first = TestResponse(status: expected.status, headers: [:], data: Data(body.utf8))
                    // The connection goes on to the next request.
                    try await app.send(proxyRequest("GET", harness.originURL, "/chunked"))
                    return (first, try await app.read(through: "\r\n0\r\n\r\n"))
                }
                #expect(next.hasPrefix("HTTP/1.1 200 OK\r\n"))
                try await check(first, harness.log)
            }
        case .appOnHTTP2:
            try await withDecryptingHarness { harness in
                harness.proxy.setRules(rules(rule))
                let multiplexer = try await harness.openSecureConnection(inside: .http2)
                let host = harness.origin.authority
                let response = try await sendOverStream(multiplexer, .GET, "/hello", authority: host)
                // The stream ended as it should, so the next one on the connection works.
                #expect(try await sendOverStream(multiplexer, .GET, "/chunked", authority: host).body == "abc")
                try await check(response, harness.log)
            }
        case .reqly:
            try await withHarness { harness in
                harness.proxy.setRules(rules(rule))
                let url = try #require(URL(string: "\(harness.originURL)/hello"))
                _ = harness.proxy.send(OutgoingRequest(method: "GET", url: url))
                try await check(nil, harness.log)
            }
        }
    }

    @Test func blocksATunnelWithA500WhenTheRulesStatusCantEndAResponse() async throws {
        try await withHarness { harness in
            let origin = "127.0.0.1:\(harness.origin.port)"
            harness.proxy.setRules(
                rules(Rule(name: "Early", match: RequestMatch(host: "127.0.0.1"), action: .block(.status(100)))))
            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT \(origin) HTTP/1.1\r\nHost: \(origin)\r\n\r\n")
                return try await app.readToEnd()
            }
            #expect(reply.hasPrefix("HTTP/1.1 500 Internal Server Error\r\n"))
            #expect(reply.hasSuffix("\r\n\r\n" + StatusBelow200.note(100, of: "Block")))
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.responseHead).map(\.status) == [500])
            #expect(events.compactMap(\.appliedRule).map(\.detail) == ["Couldn't answer with 100."])
            #expect(!events.contains { $0.isServerConnecting })
        }
    }

    @Test func leavesTrafficAloneWhenTheKindIsOff() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                rules(Rule(name: "No hello", match: RequestMatch(), action: .block(.status(403))), kinds: []))
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/hello")
            }
            #expect(response.body == "hello")
        }
    }
}
