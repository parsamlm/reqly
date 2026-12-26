import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import ReqlyModel
import Testing

@testable import ProxyEngine

/// Responses to HEAD, on every way Reqly answers an app: the head alone, with nothing after it, so
/// the app's next request on the connection gets its own response. The apps here read raw bytes,
/// or speak HTTP/2, so a stray byte shows.
@Suite(.timeLimit(.minutes(1))) struct HeadTests {
    func rules(_ rules: Rule...) -> RuleSet {
        RuleSet(rules: rules, kindsOn: Set(rules.map(\.kind)))
    }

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
                try await headThenGet(
                    on: app, head: "HEAD /chunked HTTP/1.1\r\nHost: \(host)\r\n\r\n",
                    get: "GET /hello HTTP/1.1\r\nHost: \(host)\r\n\r\n")
            }
            #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(rest.hasSuffix("\r\n\r\nhello"))
            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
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
}

// MARK: - Test support

/// A request for Reqly's proxy port, in absolute form.
func proxyRequest(_ method: String, _ origin: String, _ path: String) -> String {
    let host = origin.split(separator: "/").last.map(String.init) ?? origin
    return "\(method) \(origin)\(path) HTTP/1.1\r\nHost: \(host)\r\n\r\n"
}

/// Sends `head`, reads its response's head, then sends `get` on the same connection and reads
/// until `through` arrives: the response to HEAD, as an app reads one, and every byte that came
/// after it, which should be the second response and nothing else.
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
