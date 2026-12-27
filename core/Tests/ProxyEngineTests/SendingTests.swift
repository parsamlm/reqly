import Foundation
import Presentation
import ProxyEngine
import ReqlyModel
import Testing

/// Requests Reqly sends itself, such as ones you compose. They go straight to the server and
/// are reported like an app's.
@Suite(.timeLimit(.minutes(1))) struct SendingTests {
    func closed(_ connection: ConnectionID) -> ([ProxyEvent]) -> Bool {
        { events in
            events.contains { if case .connectionClosed(connection, _) = $0 { true } else { false } }
        }
    }

    @Test func sendsARequestAndReportsIt() async throws {
        try await withHarness { harness in
            let url = try #require(URL(string: "http://localhost:\(harness.origin.port)/echo?from=composer"))
            // A Content-Length left over from an edit no longer fits the body.
            let request = OutgoingRequest(
                method: "POST", url: url,
                headers: ["Content-Length": "999", "Proxy-Connection": "Keep-Alive", "X-Test": "yes"],
                body: Data("ping".utf8))
            let ids = harness.proxy.send(request)

            let events = try await harness.log.wait(until: closed(ids.connection))
            let steps = [
                "connectionOpened", "requestHead", "requestBody", "requestEnd", "serverConnecting", "serverResolved",
                "serverConnected", "requestSent", "responseHead",
            ]
            #expect(events.map(\.name).filter(steps.contains) == steps)
            let head = try #require(events.compactMap(\.requestHead).first)
            #expect(head.target == "/echo?from=composer")
            #expect(head.headers["Host"] == "localhost:\(harness.origin.port)")
            #expect(head.headers["Content-Length"] == "4")
            #expect(head.headers["X-Test"] == "yes")
            // It goes straight to the server, so what was meant for a proxy stays out.
            #expect(head.headers["Proxy-Connection"] == nil)
            #expect(events.compactMap(\.responseHead).first?.headers["X-Method"] == "POST")
            #expect(events.compactMap(\.responseData).reduce(Data(), +) == Data("ping".utf8))
            #expect(events.contains { $0.isResponseEnd })
            // Marked as Reqly's own, right after its head.
            let marked = try #require(events.firstIndex { $0.isSentByReqly })
            #expect(events[marked - 1].requestHead != nil)
        }
    }

    @Test func explainsWhenTheServerIsUnreachable() async throws {
        try await withHarness { harness in
            let url = try #require(URL(string: "http://127.0.0.1:\(refusingPort)/"))
            let ids = harness.proxy.send(OutgoingRequest(method: "GET", url: url))
            let events = try await harness.log.wait(until: closed(ids.connection))
            guard case .cannotConnect = events.compactMap(\.failure).first else {
                Issue.record("Expected a failure to connect, got \(events.compactMap(\.failure))")
                return
            }
        }
    }

    @Test func refusesURLsItCannotSend() async throws {
        try await withHarness { harness in
            let ids = harness.proxy.send(OutgoingRequest(method: "GET", url: URL(string: "ftp://example.com/file")!))
            let events = try await harness.log.wait(until: closed(ids.connection))
            #expect(events.compactMap(\.failure) == [.invalidRequest("Reqly can send only http and https URLs.")])
            #expect(events.contains { $0.isSentByReqly })
        }
    }

    @Test func letsTheRulesActOnIt() async throws {
        try await withHarness { harness in
            let unreachable = "http://127.0.0.1:\(try await freePort())"
            harness.proxy.setRules(
                RuleSet(
                    rules: [
                        Rule(name: "No hello", match: RequestMatch(path: "/hello"), action: .block(.status(403))),
                        Rule(
                            name: "Local", match: RequestMatch(host: "127.0.0.1", path: "/echo"),
                            action: .mapRemote(MapRemote(destination: harness.originURL))),
                        Rule(
                            name: "Tag", match: RequestMatch(path: "/echo"),
                            action: .rewrite([
                                .setHeader(.response, name: "X-Tag", value: "sent"),
                                .replaceBody(.response, find: "ping", replace: "pong"),
                            ])),
                    ],
                    kindsOn: [.block, .mapRemote, .rewrite]))

            let blocked = harness.proxy.send(
                OutgoingRequest(method: "GET", url: try #require(URL(string: "\(harness.originURL)/hello"))))
            let first = try await harness.log.wait(until: closed(blocked.connection))
            #expect(first.compactMap(\.responseHead).first?.status == 403)
            #expect(first.compactMap(\.appliedRule).map(\.detail) == ["Answered with 403."])
            #expect(!first.contains { $0.isServerConnecting })

            let mapped = harness.proxy.send(
                OutgoingRequest(
                    method: "POST", url: try #require(URL(string: "\(unreachable)/echo")), body: Data("ping".utf8)))
            let events = try await harness.log.wait(until: closed(mapped.connection))
                .filter { $0.exchange == mapped.exchange }
            let response = try #require(events.compactMap(\.responseHead).last)
            #expect(response.headers["X-Tag"] == "sent")
            #expect(response.headers["Content-Length"] == "4")
            #expect(events.compactMap(\.responseData).reduce(Data(), +) == Data("pong".utf8))
            #expect(events.compactMap(\.failure).isEmpty)
            #expect(
                events.compactMap(\.appliedRule).map(\.detail) == [
                    "Sent to \(harness.originURL)/echo", "Set the X-Tag header.",
                    "Replaced “ping” in the response body once.",
                ])
        }
    }

    @Test func pausesAtABreakpoint() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                RuleSet(
                    rules: [Rule(name: "Hold", match: RequestMatch(path: "/echo"), action: .breakpoint(.both))],
                    kindsOn: [.breakpoint]))
            let ids = harness.proxy.send(
                OutgoingRequest(
                    method: "POST", url: try #require(URL(string: "\(harness.originURL)/echo")), body: Data("ping".utf8)
                ))

            let held = try await harness.log.wait { $0.contains { $0.paused != nil } }
            guard case .request(let request, let body) = try #require(held.compactMap(\.paused).first?.1) else {
                Issue.record("Expected a paused request")
                return
            }
            #expect(body == Data("ping".utf8))
            harness.proxy.decide(ids.exchange, .resume(.request(request, body: Data("edited".utf8))))

            let response = try await harness.log.wait { $0.compactMap(\.paused).count == 2 }
            guard case .response(var head, let echoed) = try #require(response.compactMap(\.paused).last?.1) else {
                Issue.record("Expected a paused response")
                return
            }
            #expect(echoed == Data("edited".utf8))
            head.status = 202
            harness.proxy.decide(ids.exchange, .resume(.response(head, body: echoed)))

            let events = try await harness.log.wait(until: closed(ids.connection))
            #expect(events.compactMap(\.responseHead).last?.status == 202)
            #expect(events.compactMap(\.failure).isEmpty)
            #expect(
                events.compactMap(\.appliedRule).map(\.detail) == [
                    "Paused the request.", "You changed the body.", "Paused the response.", "You changed the status.",
                ])
        }
    }

    @Test func saysNothingOfAPauseThatGoesOnAsItWas() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                RuleSet(
                    rules: [Rule(name: "Hold", match: RequestMatch(path: "/echo"), action: .breakpoint(.both))],
                    kindsOn: [.breakpoint]))
            let ids = harness.proxy.send(
                OutgoingRequest(
                    method: "POST", url: try #require(URL(string: "\(harness.originURL)/echo")), body: Data("ping".utf8)
                ))
            // Each part goes on as Reqly's paused editors give it back, without its Content-Length.
            for held in 1...2 {
                let events = try await harness.log.wait { $0.compactMap(\.paused).count == held }
                let message = try #require(events.compactMap(\.paused).last?.1)
                harness.proxy.decide(ids.exchange, .resume(try PausedEdit(message, breakpoint: "Hold").edited()))
            }
            let events = try await harness.log.wait(until: closed(ids.connection))
            #expect(events.compactMap(\.failure).isEmpty)
            #expect(events.compactMap(\.appliedRule).map(\.detail) == ["Paused the request.", "Paused the response."])
        }
    }

    @Test(arguments: [false, true])
    func recordsTheLengthOfAResponseToHead(atABreakpoint: Bool) async throws {
        try await withHarness { harness in
            if atABreakpoint {
                harness.proxy.setRules(
                    RuleSet(
                        rules: [
                            Rule(name: "Hold", match: RequestMatch(path: "/hello"), action: .breakpoint(.response))
                        ],
                        kindsOn: [.breakpoint]))
            }
            let ids = harness.proxy.send(
                OutgoingRequest(method: "HEAD", url: try #require(URL(string: "\(harness.originURL)/hello"))))
            if atABreakpoint {
                let held = try await harness.log.wait { $0.contains { $0.paused != nil } }
                let message = try #require(held.compactMap(\.paused).first?.1)
                harness.proxy.decide(ids.exchange, .resume(try PausedEdit(message, breakpoint: "Hold").edited()))
            }
            let events = try await harness.log.wait(until: closed(ids.connection))
            #expect(events.compactMap(\.failure).isEmpty)
            // A response to HEAD has no body, so it keeps the length the server gave it.
            #expect(events.compactMap(\.responseHead).first?.headers["Content-Length"] == "5")
            #expect(events.compactMap(\.appliedRule).map(\.detail) == (atABreakpoint ? ["Paused the response."] : []))
        }
    }

    @Test func recordsTheFramingOfAResponseWithNoBodyAtABreakpoint() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                RuleSet(
                    rules: [Rule(name: "Hold", match: RequestMatch(), action: .breakpoint(.response))],
                    kindsOn: [.breakpoint]))
            // Sends a request, and goes on from its paused response with the status `status`, if
            // there is one.
            func recorded(_ method: String, _ path: String, as status: String? = nil) async throws -> ResponseHead {
                let ids = harness.proxy.send(
                    OutgoingRequest(method: method, url: try #require(URL(string: "\(harness.originURL)\(path)"))))
                let held = try await harness.log.wait { $0.contains { $0.paused?.0 == ids.exchange } }
                let message = try #require(held.compactMap(\.paused).first { $0.0 == ids.exchange }?.1)
                var edit = PausedEdit(message, breakpoint: "Hold")
                if let status {
                    edit.status = status
                }
                harness.proxy.decide(ids.exchange, .resume(try edit.edited()))
                let events = try await harness.log.wait(until: closed(ids.connection))
                    .filter { $0.exchange == ids.exchange }
                #expect(events.compactMap(\.failure).isEmpty)
                return try #require(events.compactMap(\.responseHead).first)
            }
            // A 204 never has a length. A 304 keeps the one its body had.
            let noContent = try await recorded("GET", "/hello", as: "204")
            #expect(noContent.headers["Content-Length"] == nil)
            let notModified = try await recorded("GET", "/hello", as: "304")
            #expect(notModified.headers["Content-Length"] == "5")
            // The server compressed these anyway. One to HEAD has no body to unpack, so it keeps the
            // encoding its length is for. One Reqly unpacked has the unpacked body's length.
            let head = try await recorded("HEAD", "/gzipped")
            #expect(head.headers["Content-Encoding"] == "gzip")
            #expect(head.headers["Content-Length"] == "25")
            let unpacked = try await recorded("GET", "/gzipped", as: "304")
            #expect(unpacked.headers["Content-Encoding"] == nil)
            #expect(unpacked.headers["Content-Length"] == "5")
        }
    }

    @Test func recordsAResponseWithNoBodyThatGoesOnWithOneWithoutItsEncoding() async throws {
        try await withHarness { harness in
            // Sends a GET for /gzipped, which the server answers with a 304 that has its
            // Content-Encoding and no body, and records it once `editing` it at the response
            // breakpoint, or once `script` runs on it.
            func recorded(script: String? = nil, editing: (inout PausedEdit) -> Void = { _ in }) async throws
                -> (head: ResponseHead, body: Data)
            {
                let match = RequestMatch(path: "/gzipped")
                let rule =
                    script.map { Rule(name: "Script", match: match, action: .script(Script(code: $0))) }
                    ?? Rule(name: "Hold", match: match, action: .breakpoint(.response))
                harness.proxy.setRules(RuleSet(rules: [rule], kindsOn: [rule.kind]))
                let ids = harness.proxy.send(
                    OutgoingRequest(
                        method: "GET", url: try #require(URL(string: "\(harness.originURL)/gzipped")),
                        headers: ["If-None-Match": "\"hello\""]))
                if script == nil {
                    let held = try await harness.log.wait { $0.contains { $0.paused?.0 == ids.exchange } }
                    let message = try #require(held.compactMap(\.paused).first { $0.0 == ids.exchange }?.1)
                    var edit = PausedEdit(message, breakpoint: "Hold")
                    editing(&edit)
                    harness.proxy.decide(ids.exchange, .resume(try edit.edited()))
                }
                let events = try await harness.log.wait(until: closed(ids.connection))
                    .filter { $0.exchange == ids.exchange }
                #expect(events.compactMap(\.failure).isEmpty)
                let head = try #require(events.compactMap(\.responseHead).first)
                return (head, events.compactMap(\.responseData).reduce(Data(), +))
            }
            // The 304 goes on as a 200 with a body you typed, or one a script gave it, which Reqly
            // doesn't pack.
            let edited = try await recorded { edit in
                (edit.status, edit.reason) = ("200", "OK")
                edit.body = "hi"
            }
            let scripted = try await recorded(script: "function onResponse(r) { r.status = 200; r.body = 'hi' }")
            for response in [edited, scripted] {
                #expect(response.head.status == 200)
                #expect(response.head.headers["Content-Encoding"] == nil)
                #expect(response.head.headers["Content-Length"] == "2")
                #expect(response.body == Data("hi".utf8))
            }
            // A 304 that stays one keeps the server's encoding.
            let notModified = try await recorded()
            #expect(notModified.head.status == 304)
            #expect(notModified.head.headers["Content-Encoding"] == "gzip")
            #expect(notModified.body.isEmpty)
        }
    }

    @Test func cancelsAResponseAtABreakpoint() async throws {
        try await withHarness { harness in
            harness.proxy.setRules(
                RuleSet(
                    rules: [Rule(name: "Hold", match: RequestMatch(path: "/hello"), action: .breakpoint(.response))],
                    kindsOn: [.breakpoint]))
            let ids = harness.proxy.send(
                OutgoingRequest(method: "GET", url: try #require(URL(string: "\(harness.originURL)/hello"))))

            let held = try await harness.log.wait { $0.contains { $0.paused != nil } }
            guard case .response = try #require(held.compactMap(\.paused).first?.1) else {
                Issue.record("Expected a paused response")
                return
            }
            harness.proxy.decide(ids.exchange, .cancel)

            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(events.compactMap(\.failure) == [.cancelledAtBreakpoint(part: .response)])
        }
    }

    @Test func sendsOverHTTPS() async throws {
        try await withDecryptingHarness { harness in
            let url = try #require(URL(string: "https://\(harness.origin.authority)/hello"))
            let ids = harness.proxy.send(OutgoingRequest(method: "GET", url: url))
            let events = try await harness.log.wait(until: closed(ids.connection))
            #expect(events.compactMap(\.tlsVersion) == ["1.3"])
            #expect(events.compactMap(\.responseHead).first?.status == 200)
            #expect(events.compactMap(\.responseData).reduce(Data(), +) == Data("hello".utf8))
        }
    }
}
