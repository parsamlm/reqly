import Foundation
import NIOCore
import NIOHTTP1
import NIOHTTP2
import NIOPosix
import ReqlyModel
import Synchronization
import Testing

@testable import ProxyEngine

enum TestError: Error {
    case connectionClosed
    case timedOut
    case noFreePort
}

/// A proxy and a small website to send traffic to, started fresh for each test.
struct Harness {
    let proxy: ProxyServer
    let proxyPort: Int
    let origin: OriginServer
    let log: EventLog

    /// Where the test website lives, as an absolute URL for proxy requests.
    var originURL: String { "http://127.0.0.1:\(origin.port)" }
}

func withHarness(
    group: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
    _ body: (Harness) async throws -> Void
) async throws {
    allowEnoughOpenFiles()
    let proxy = ProxyServer(group: group)
    let log = EventLog(proxy.events)
    let proxyPort = try await proxy.start(ProxyServer.Configuration(port: 0))
    let origin = try await OriginServer.start()
    do {
        try await body(Harness(proxy: proxy, proxyPort: proxyPort, origin: origin, log: log))
    } catch {
        await proxy.stop()
        await origin.stop()
        throw error
    }
    await proxy.stop()
    await origin.stop()
}

/// Lets the test run have as many files open at once as the system allows it, rather than the 1024
/// Linux starts a program with, as systemd and Docker set it. The suite runs its tests together,
/// each with servers and connections of its own, and has about a thousand sockets open as they
/// start, so past 1024 a test's connection failed for too many open files, which Reqly tells the app
/// as a server that didn't accept the connection. Each harness asks before it opens anything, and as
/// the tests start together, the first to start raises the limit for the rest.
func allowEnoughOpenFiles() {
    #if os(Linux)
        _ = openFilesAllowed
    #endif
}

#if os(Linux)
    /// The most files the test run may have open at once, raised to the most it may ask for.
    private let openFilesAllowed: rlim_t = {
        let resource = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
        var limit = rlimit()
        guard getrlimit(resource, &limit) == 0 else { return 0 }
        guard limit.rlim_cur < limit.rlim_max else { return limit.rlim_cur }
        var raised = limit
        raised.rlim_cur = limit.rlim_max
        return setrlimit(resource, &raised) == 0 ? raised.rlim_cur : limit.rlim_cur
    }()
#endif

/// A port that refuses connections. Nothing listens on port 1, and the system never hands it to
/// a test's own listener, as it might a port that was only free when it was picked.
let refusingPort = 1

/// How long a test waits for what it expects before it fails: most of the suite's minute, which still
/// catches what never comes. On a busy CI machine, running the whole suite at once can hold a test up
/// for more than half a minute, as when it opens the first connections to a test website.
let waitLimit = Duration.seconds(50)

/// The checks that send hundreds of requests, or megabytes, which go one at a time, while the other suites' checks
/// go on at once beside them. All at once, they took so much of a small, busy machine that the others ran past time
/// limits a test's own waits don't set, as the 20 seconds Reqly waits for an upstream proxy to answer, and the 10
/// seconds NIO waits for a test's connection to open.
@Suite(.serialized, .timeLimit(.minutes(1))) struct HeavyTests {}

/// Waits until `condition` holds, checking every 10 ms.
func waitUntil(timeout: Duration = waitLimit, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { throw TestError.timedOut }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// The ports `freePort()` has handed out, so no two tests get the same one.
private let handedOutPorts = Mutex<Set<Int>>([])

/// Listens on `port` of `host`, as another app would, waiting for it if a program that's starting
/// holds the socket that just had it, as one of the tests' own may.
func holdPort(_ port: Int, on host: String = "127.0.0.1") async throws -> any Channel {
    #if os(Linux)
        // As freePort's probe lets others use the address, and a port another run's connection
        // has just closed on doesn't keep it for a minute. Linux still lets no two listen at it.
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
    #else
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
    #endif
    return try await bootstrap.bindAllowingAMoment(host: host, port: port, waiting: .seconds(10))
}

/// What a listener has, once it's made in a test's hook: see `ProxyServer.whenGoingBack(_:)`.
final class HeldPort: Sendable {
    private let held = Mutex<(any Channel)?>(nil)

    var channel: (any Channel)? { held.withLock { $0 } }

    func hold(_ port: Int, on host: String = "127.0.0.1") async {
        let channel = try? await holdPort(port, on: host)
        held.withLock { $0 = channel }
    }

    func close() {
        channel?.close(promise: nil)
    }
}

/// The ports a server's listeners find in use, as it waits for each: see
/// `ProxyServer.waitForPortsInUse(_:telling:)`. Made before the change it's to hear of is asked
/// for, and after any other, so it hears of that change alone.
final class PortsRefused: Sendable {
    private let counts = Mutex<[Int: Int]>([:])

    var tell: @Sendable (Int) -> Void {
        { port in self.counts.withLock { $0[port, default: 0] += 1 } }
    }

    /// How many times a listener has found `port` in use.
    func count(of port: Int) -> Int {
        counts.withLock { $0[port, default: 0] }
    }

    /// Waits for a listener to find `port` in use, for no longer than `waitLimit`.
    func wait(for port: Int) async throws {
        try await waitUntil { counts.withLock { $0[port, default: 0] > 0 } }
    }
}

/// Waits until `condition` holds, asking every 10 ms.
func waitUntil(timeout: Duration = waitLimit, asking condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while await !condition() {
        guard ContinuousClock.now < deadline else { throw TestError.timedOut }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// A port that's free to listen on, for a test's own listener. It comes from 20000–29999, below
/// the ranges the system picks from for port 0 and for outgoing connections (32768 and up on
/// Linux, 49152 and up on the Mac), so no other test's listener or connection takes it before
/// the test listens on it.
func freePort() async throws -> Int {
    for _ in 0..<200 {
        let port = Int.random(in: 20_000..<30_000)
        guard handedOutPorts.withLock({ $0.insert(port).inserted }) else { continue }
        if try await isFree(port) {
            return port
        }
    }
    throw TestError.noFreePort
}

#if os(Linux)
    /// Whether nothing listens on `port`, asked by binding to it without listening. A program that's
    /// starting holds a copy of every socket for a moment: a copy of a listener would keep the port
    /// from the test's own listener for that moment, but one that only bound, as both let others
    /// use the address, doesn't.
    private func isFree(_ port: Int) async throws -> Bool {
        let probe = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        guard probe >= 0 else { return false }
        defer { close(probe) }
        var one: Int32 = 1
        setsockopt(probe, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = in_addr_t(UInt32(0x7f00_0001).bigEndian)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(probe, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }
#else
    /// Whether nothing listens on `port`. Here a program that's starting gets its copies of the
    /// sockets it keeps as it starts, and of no others.
    private func isFree(_ port: Int) async throws -> Bool {
        guard
            let channel = try? await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .bind(host: "127.0.0.1", port: port)
                .get()
        else { return false }
        try await channel.close()
        return true
    }
#endif

// MARK: - The test website

/// A tiny HTTP server that plays the part of a real website.
final class OriginServer: Sendable {
    let port: Int
    private let channel: any Channel

    private init(channel: any Channel) {
        self.channel = channel
        self.port = channel.localAddress!.port!
    }

    static func start() async throws -> OriginServer {
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(OriginHandler())
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        return OriginServer(channel: channel)
    }

    func stop() async {
        try? await channel.close()
    }
}

/// How many bytes of its body each `/endless` response had sent when its connection or stream closed,
/// by the `id` its request named.
let endlessResponsesClosed = Mutex<[String: Int]>([:])

/// The `/held` responses the test website hasn't sent yet, by the `id` their requests named, in the order the
/// requests came.
private let heldResponses = Mutex<[String: [@Sendable () -> Void]]>([:])

/// How many `/held` responses for `id` wait to be sent.
func heldResponseCount(_ id: String) -> Int {
    heldResponses.withLock { $0[id]?.count ?? 0 }
}

/// How many `/held` responses the test website has sent, by the `id` their requests named, once they're on their way.
private let heldResponsesSentByID = Mutex<[String: Int]>([:])

/// How many `/held` responses for `id` the test website has sent, all of each on its way to Reqly.
func heldResponsesSent(_ id: String) -> Int {
    heldResponsesSentByID.withLock { $0[id] ?? 0 }
}

/// Has the test website send the first `count` of the `/held` responses for `id` that wait.
func releaseHeldResponses(_ count: Int, of id: String) {
    let released = heldResponses.withLock { held in
        let first = held[id, default: []].prefix(count)
        held[id]?.removeFirst(first.count)
        return first
    }
    for send in released {
        send()
    }
}

final class OriginHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private var head: HTTPRequestHead?
    private var body = ByteBuffer()
    /// The `/endless` response being sent: its `id`, and how many bytes of its body have gone.
    private var endless: (id: String, sent: Int)?

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            self.head = head
            body.clear()
            if head.uri == "/reset-at-head" {
                // Over HTTP/2, resets the stream as the request's head comes, without its body.
                context.close(promise: nil)
            } else if head.uri == "/body-then-no-such-stream" {
                // Answers as the request's head comes, whether the rest of the request comes or not.
                self.head = nil
                respond(to: head, context: context)
            }
        case .body(var buffer):
            body.writeBuffer(&buffer)
        case .end:
            if let head {
                respond(to: head, context: context)
            }
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        if let endless {
            endlessResponsesClosed.withLock { $0[endless.id] = endless.sent }
        }
        context.fireChannelInactive()
    }

    /// Sends the next piece of an `/endless` body once the last has gone, right away or after `pause`.
    private func sendEndlessPiece(of size: Int, every pause: TimeAmount?, context: ChannelHandlerContext) {
        let piece = ByteBuffer(repeating: UInt8(ascii: "x"), count: size)
        context.writeAndFlush(wrapOutboundOut(.body(.byteBuffer(piece)))).assumeIsolated().whenSuccess {
            self.endless?.sent += size
            let next = { self.sendEndlessPiece(of: size, every: pause, context: context) }
            if let pause {
                context.eventLoop.assumeIsolated().scheduleTask(in: pause, next)
            } else {
                context.eventLoop.assumeIsolated().execute(next)
            }
        }
    }

    private func respond(to head: HTTPRequestHead, context: ChannelHandlerContext) {
        switch head.uri.split(separator: "?", maxSplits: 1).first.map(String.init) ?? head.uri {
        case "/hello":
            send("hello", context: context, withBody: head.method != .HEAD, thenClose: !head.isKeepAlive)
        case "/echo":
            send(String(buffer: body), headers: ["X-Method": head.method.rawValue], context: context)
        case "/chunked":
            let responseHead = HTTPResponseHead(
                version: .http1_1, status: .ok, headers: ["Transfer-Encoding": "chunked"])
            context.write(wrapOutboundOut(.head(responseHead)), promise: nil)
            for piece in ["a", "b", "c"] {
                context.writeAndFlush(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(string: piece)))), promise: nil)
            }
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        case "/gzipped":
            // "hello" compressed with gzip, whatever the request asked for, as some servers do. An
            // app that has it already gets a 304 with its Content-Encoding and no body.
            let packed = Data([
                0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00,
                0x86, 0xa6, 0x10, 0x36, 0x05, 0x00, 0x00, 0x00,
            ])
            let notModified = head.headers.contains(name: "If-None-Match")
            let responseHead = HTTPResponseHead(
                version: .http1_1, status: notModified ? .notModified : .ok,
                headers: ["Content-Encoding": "gzip", "Content-Length": String(packed.count)])
            context.write(wrapOutboundOut(.head(responseHead)), promise: nil)
            if head.method != .HEAD, !notModified {
                context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(bytes: packed)))), promise: nil)
            }
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        case "/close":
            send("bye", headers: ["Connection": "close"], context: context, thenClose: true)
        case "/no-content":
            // As Google answers its logging pings: 204, with a Content-Length of 0.
            send(
                "", status: .noContent,
                headers: ["Content-Type": "text/html; charset=UTF-8", "Alt-Svc": "h3=\":443\"; ma=2592000"],
                context: context)
        case "/request-header":
            // Tells what a rule did to the request on its way.
            send(head.headers["X-Rewritten"].first ?? "missing", context: context)
        case "/bytes":
            // As many bytes as `n` asks for, then closes when `close=1`, for slow network.
            let query = URLComponents(string: head.uri)?.queryItems ?? []
            let count = query.first { $0.name == "n" }?.value.flatMap(Int.init) ?? 0
            let close = query.contains { $0.name == "close" && $0.value == "1" }
            send(
                String(repeating: "x", count: count), headers: close ? ["Connection": "close"] : [:],
                context: context, thenClose: close)
        case "/version":
            // Tells which version of HTTP the request came over.
            send("HTTP/\(head.version.major).\(head.version.minor)", context: context)
        case "/endless":
            // A body that never ends, in pieces of `piece` bytes, as fast as the app takes them, or one every
            // `every` milliseconds, until the connection or stream closes, which `endlessResponsesClosed`
            // tells by `id`.
            let query = URLComponents(string: head.uri)?.queryItems ?? []
            let value = { (name: String) in query.first { $0.name == name }?.value }
            endless = (value("id") ?? "", 0)
            let pause = value("every").flatMap(Int64.init).map(TimeAmount.milliseconds)
            let responseHead = HTTPResponseHead(version: .http1_1, status: .ok)
            context.writeAndFlush(wrapOutboundOut(.head(responseHead)), promise: nil)
            sendEndlessPiece(of: value("piece").flatMap(Int.init) ?? 16 << 10, every: pause, context: context)
        case "/held":
            // Answers only once the test has `releaseHeldResponses(_:of:)` send it, by the `id` its request named.
            let id = URLComponents(string: head.uri)?.queryItems?.first { $0.name == "id" }?.value ?? ""
            let loop = context.eventLoop
            let send = NIOLoopBound(
                {
                    self.send("held", context: context)
                    heldResponsesSentByID.withLock { $0[id, default: 0] += 1 }
                }, eventLoop: loop)
            heldResponses.withLock { $0[id, default: []].append { loop.execute { send.value() } } }
        case "/trailers":
            // Answers as gRPC does: the body, then the status in trailers.
            context.write(wrapOutboundOut(.head(HTTPResponseHead(version: head.version, status: .ok))), promise: nil)
            context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(string: "ok")))), promise: nil)
            context.writeAndFlush(
                wrapOutboundOut(.end(["grpc-status": "0", "grpc-message": "fine"])), promise: nil)
        case "/host":
            // Tells which Host the request named.
            send(head.headers["Host"].first ?? "missing", context: context)
        case "/redirect":
            // Sends the app to /hello, by its full URL, as many servers do.
            let host = head.headers["Host"].first ?? "missing"
            send("", status: .found, headers: ["Location": "http://\(host)/hello?from=redirect"], context: context)
        case "/cookies":
            // Tells which Cookie headers arrived, one per line.
            send(head.headers["Cookie"].joined(separator: "\n"), context: context)
        case "/heads-then-goaway":
            // Over HTTP/2: once `n` requests have come on the connection, the heads of their responses, and a
            // GOAWAY that ends every stream on it, all at once.
            let count = URLComponents(string: head.uri)?.queryItems?.first { $0.name == "n" }?.value.flatMap(Int.init)
            let stream = try? context.channel.syncOptions?.getOption(HTTP2StreamChannelOptions.streamID)
            let writer = try? context.channel.parent?.pipeline.syncOperations.handler(type: RawFrameWriter.self)
            if let count, let stream {
                writer?.sendHeadsThenGoAway(for: Int(stream), once: count)
            }
        case "/no-such-stream":
            // Over HTTP/2, a frame for a stream the app never opened, which ends the whole connection for
            // the app, and no answer.
            let writer = try? context.channel.parent?.pipeline.syncOperations.handler(type: RawFrameWriter.self)
            writer?.sendData(on: Int(Int32.max))
        case "/head-then-no-such-stream":
            // Over HTTP/2, the head of the answer, then a frame for a stream the app never opened, which ends the
            // whole connection for the app once it has the head, in one write. Then the website reads nothing more on
            // the connection, so it doesn't answer the app's close, and the connection closes once the app's does.
            guard let connection = context.channel.parent,
                let stream = try? context.channel.syncOptions?.getOption(HTTP2StreamChannelOptions.streamID)
            else { break }
            let writer = try? connection.pipeline.syncOperations.handler(type: RawFrameWriter.self)
            writer?.sendHead(on: Int(stream), thenDataOn: Int(Int32.max))
            (try? connection.pipeline.syncOperations.handler(type: Deafness.self))?.isDeaf = true
        case "/head-then-no-such-stream-then-end":
            // Over HTTP/2, the head of the answer, then a frame for a stream the app never opened, which ends the
            // whole connection for the app once it has the head, in one write. Once the website reads the GOAWAY the
            // app sends as it takes that frame, so in a later read of the app's, it sends the end of the answer,
            // with "hello", before it answers the app's close.
            guard let connection = context.channel.parent,
                let stream = try? context.channel.syncOptions?.getOption(HTTP2StreamChannelOptions.streamID),
                let writer = try? connection.pipeline.syncOperations.handler(type: RawFrameWriter.self),
                let watcher = try? connection.pipeline.syncOperations.handler(type: OriginConnectionWatcher.self)
            else { break }
            watcher.whenGoAwayCame = { writer.sendEnd(on: Int(stream), with: "hello") }
            writer.sendHead(on: Int(stream), thenDataOn: Int(Int32.max))
        case "/body-then-no-such-stream":
            // Over HTTP/2, as the request's head comes, 80 KB of body, more than Reqly takes for an app that reads
            // none of it: the 64 KB the app's window lets through, and the 8 KB NIO holds for the app's stream before
            // Reqly stops reading. Once Reqly has answered a PING that went after the body, so it has read all of the
            // body, the end of the stream and a frame for a stream it never opened, which ends the whole connection
            // for it once it has the end, in one write.
            guard let connection = context.channel.parent,
                let stream = try? context.channel.syncOptions?.getOption(HTTP2StreamChannelOptions.streamID),
                let writer = try? connection.pipeline.syncOperations.handler(type: RawFrameWriter.self),
                let watcher = try? connection.pipeline.syncOperations.handler(type: OriginConnectionWatcher.self)
            else { break }
            context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .ok))), promise: nil)
            let bytes = ByteBuffer(repeating: UInt8(ascii: "x"), count: 80 << 10)
            context.writeAndFlush(wrapOutboundOut(.body(.byteBuffer(bytes)))).assumeIsolated().whenSuccess {
                watcher.whenPingAnswered = { writer.sendEnd(on: Int(stream), thenDataOn: Int(Int32.max)) }
                let ping = HTTP2Frame(streamID: .rootStream, payload: .ping(HTTP2PingData(), ack: false))
                connection.writeAndFlush(ping, promise: nil)
            }
        case "/window-update-of-nothing":
            // Over HTTP/2, a WINDOW_UPDATE for the connection that adds nothing, which ends the whole connection for
            // the app, then the answer, in the same write.
            let writer = try? context.channel.parent?.pipeline.syncOperations.handler(type: RawFrameWriter.self)
            if let stream = try? context.channel.syncOptions?.getOption(HTTP2StreamChannelOptions.streamID) {
                writer?.sendWindowUpdateOfNothing(thenHeadOn: Int(stream))
            }
        case "/chunked-close":
            // As some CDNs answer a request that asks to close: chunked, then closed right away.
            let responseHead = HTTPResponseHead(
                version: .http1_1, status: .ok, headers: ["Transfer-Encoding": "chunked", "Connection": "close"])
            context.write(wrapOutboundOut(.head(responseHead)), promise: nil)
            context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(string: "bye")))), promise: nil)
            context.writeAndFlush(wrapOutboundOut(.end(nil))).assumeIsolated().whenComplete { _ in
                context.close(promise: nil)
            }
        default:
            send("not found", status: .notFound, context: context)
        }
    }

    private func send(
        _ text: String,
        status: HTTPResponseStatus = .ok,
        headers extra: HTTPHeaders = [:],
        context: ChannelHandlerContext,
        withBody: Bool = true,
        thenClose: Bool = false
    ) {
        var headers = extra
        headers.add(name: "Content-Length", value: String(text.utf8.count))
        context.write(
            wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: status, headers: headers))), promise: nil)
        if withBody {
            context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(string: text)))), promise: nil)
        }
        let written = context.eventLoop.makePromise(of: Void.self)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: written)
        if thenClose {
            written.futureResult.assumeIsolated().whenComplete { _ in context.close(promise: nil) }
        }
    }
}

// MARK: - Clients that act like apps

struct TestResponse: Sendable {
    var status: Int
    var headers: HTTPHeaders
    var data: Data
    var trailers: HTTPHeaders?

    var body: String { String(decoding: data, as: UTF8.self) }
}

/// Opens a connection to the proxy and talks HTTP on it, the way an app would.
func withProxyConnection<Result: Sendable>(
    port: Int,
    _ body: (inout HTTPConversation) async throws -> Result
) async throws -> Result {
    let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .connect(host: "127.0.0.1", port: port) { channel in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHTTPClientHandlers()
                return try NIOAsyncChannel<HTTPClientResponsePart, HTTPClientRequestPart>(
                    wrappingChannelSynchronously: channel
                )
            }
        }
    return try await channel.executeThenClose { inbound, outbound in
        var conversation = HTTPConversation(inbound: inbound.makeAsyncIterator(), outbound: outbound)
        return try await body(&conversation)
    }
}

struct HTTPConversation {
    var inbound: NIOAsyncChannelInboundStream<HTTPClientResponsePart>.AsyncIterator
    let outbound: NIOAsyncChannelOutboundWriter<HTTPClientRequestPart>

    mutating func send(
        _ method: HTTPMethod,
        _ uri: String,
        headers extra: HTTPHeaders = [:],
        body: String? = nil
    ) async throws -> TestResponse {
        var headers = extra
        if let body {
            headers.add(name: "Content-Length", value: String(body.utf8.count))
        }
        var parts: [HTTPClientRequestPart] = [
            .head(HTTPRequestHead(version: .http1_1, method: method, uri: uri, headers: headers))
        ]
        if let body {
            parts.append(.body(.byteBuffer(ByteBuffer(string: body))))
        }
        parts.append(.end(nil))
        // In one write, as apps send a request, so a proxy that answers and closes as soon as it
        // has read the head never finds the rest still to be written.
        try await outbound.write(contentsOf: parts)
        return try await readResponse()
    }

    mutating func readResponse() async throws -> TestResponse {
        var head: HTTPResponseHead?
        var body = ByteBuffer()
        while let part = try await inbound.next() {
            switch part {
            case .head(let received):
                head = received
            case .body(var buffer):
                body.writeBuffer(&buffer)
            case .end(let trailers):
                guard let head else { throw TestError.connectionClosed }
                return TestResponse(
                    status: Int(head.status.code), headers: head.headers, data: Data(body.readableBytesView),
                    trailers: trailers)
            }
        }
        throw TestError.connectionClosed
    }
}

/// Opens a plain TCP connection to the proxy, for tunnels.
func withRawConnection<Result: Sendable>(
    port: Int,
    _ body: (inout RawConversation) async throws -> Result
) async throws -> Result {
    let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .connect(host: "127.0.0.1", port: port) { channel in
            channel.eventLoop.makeCompletedFuture {
                try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
            }
        }
    return try await channel.executeThenClose { inbound, outbound in
        var conversation = RawConversation(inbound: inbound.makeAsyncIterator(), outbound: outbound)
        return try await body(&conversation)
    }
}

struct RawConversation {
    var inbound: NIOAsyncChannelInboundStream<ByteBuffer>.AsyncIterator
    let outbound: NIOAsyncChannelOutboundWriter<ByteBuffer>
    private var unread = ""

    init(
        inbound: NIOAsyncChannelInboundStream<ByteBuffer>.AsyncIterator,
        outbound: NIOAsyncChannelOutboundWriter<ByteBuffer>
    ) {
        self.inbound = inbound
        self.outbound = outbound
    }

    func send(_ text: String) async throws {
        try await outbound.write(ByteBuffer(string: text))
    }

    /// Reads until `marker` arrives and returns everything up to and including it.
    mutating func read(through marker: String) async throws -> String {
        while !unread.contains(marker) {
            guard let buffer = try await inbound.next() else { throw TestError.connectionClosed }
            unread += String(buffer: buffer)
        }
        let end = unread.range(of: marker)!.upperBound
        defer { unread = String(unread[end...]) }
        return String(unread[..<end])
    }

    /// Reads until the other side closes the connection.
    mutating func readToEnd() async throws -> String {
        while let buffer = try await inbound.next() {
            unread += String(buffer: buffer)
        }
        defer { unread = "" }
        return unread
    }
}

/// The bytes a connection got, kept as they come, so a test can wait for bytes that may never
/// arrive without a read that doesn't return.
final class ReceivedBytes: Sendable {
    private let bytes = Mutex<[UInt8]>([])

    var all: [UInt8] { bytes.withLock { $0 } }

    func append(_ buffer: ByteBuffer) {
        bytes.withLock { $0 += buffer.readableBytesView }
    }

    /// Waits until `condition` holds for the bytes so far, or the wait runs out, and returns them.
    @discardableResult
    func wait(timeout: Duration = waitLimit, until condition: ([UInt8]) -> Bool) async -> [UInt8] {
        try? await waitUntil(timeout: timeout) { condition(all) }
        return all
    }
}

extension [UInt8] {
    /// What follows the first blank line: on a connection that became a tunnel, what came
    /// through it after the HTTP head that opened it.
    var afterHead: [UInt8]? {
        firstRange(of: Array("\r\n\r\n".utf8)).map { Array(self[$0.upperBound...]) }
    }

    var text: String { String(decoding: self, as: UTF8.self) }
}

/// Keeps every byte that reaches it.
final class CollectingHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private let received: ReceivedBytes

    init(received: ReceivedBytes) {
        self.received = received
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        received.append(unwrapInboundIn(data))
    }
}

/// A connection to the proxy that keeps everything it gets, for tunnels.
struct CollectingConnection: Sendable {
    let channel: any Channel
    let received: ReceivedBytes

    func send(_ text: String) async throws {
        try await channel.writeAndFlush(ByteBuffer(string: text)).get()
    }

    func send(bytes: [UInt8]) async throws {
        try await channel.writeAndFlush(ByteBuffer(bytes: bytes)).get()
    }

    /// Runs `body`, then closes the connection.
    func run<Result: Sendable>(_ body: (CollectingConnection) async throws -> Result) async throws -> Result {
        let result: Result
        do {
            result = try await body(self)
        } catch {
            try? await channel.close()
            throw error
        }
        try? await channel.close()
        return result
    }
}

/// Opens a plain TCP connection to the proxy that keeps everything it gets.
func withCollectingConnection<Result: Sendable>(
    port: Int,
    _ body: (CollectingConnection) async throws -> Result
) async throws -> Result {
    let received = ReceivedBytes()
    let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .channelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(CollectingHandler(received: received))
            }
        }
        .connect(host: "127.0.0.1", port: port)
        .get()
    return try await CollectingConnection(channel: channel, received: received).run(body)
}

// MARK: - Events

/// Collects a proxy's events so tests can wait for the ones they expect.
final class EventLog: Sendable {
    private final class Storage: Sendable {
        let events = Mutex<[ProxyEvent]>([])
    }

    private let storage = Storage()

    init(_ stream: AsyncStream<ProxyEvent>) {
        let storage = self.storage
        Task {
            for await event in stream {
                storage.events.withLock { $0.append(event) }
            }
        }
    }

    /// The events so far.
    var events: [ProxyEvent] {
        storage.events.withLock { $0 }
    }

    /// Waits until `condition` holds for the events so far, and returns them.
    @discardableResult
    func wait(
        timeout: Duration = waitLimit,
        until condition: ([ProxyEvent]) -> Bool
    ) async throws -> [ProxyEvent] {
        let deadline = ContinuousClock.now + timeout
        while true {
            let events = storage.events.withLock { $0 }
            if condition(events) {
                return events
            }
            guard ContinuousClock.now < deadline else { throw TestError.timedOut }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

extension ProxyEvent {
    /// The exchange the event belongs to. A connection's own events have none.
    var exchange: ExchangeID? {
        switch self {
        case .connectionOpened, .connectionClosed:
            nil
        case .requestHead(let id, _, _, _), .requestBody(let id, _), .requestEnd(let id, _),
            .serverConnecting(let id, _), .serverResolved(let id, _), .serverConnected(let id, _, _),
            .serverSecured(let id, _, _), .serverReused(let id, _, _), .serverProtocol(let id, _),
            .upstreamProxy(let id, _), .reverseProxy(let id, _), .clientCertificate(let id, _),
            .sentByReqly(let id), .scriptOutput(let id, _),
            .webSocketMessage(let id, _),
            .requestSent(let id, _),
            .responseHead(let id, _, _), .responseBody(let id, _), .responseTrailers(let id, _),
            .responseEnd(let id, _), .tunnelOpened(let id, _),
            .tunnelClosed(let id, _, _, _), .failed(let id, _, _), .ruleApplied(let id, _), .paused(let id, _, _),
            .resumed(let id, _):
            id
        }
    }

    var requestHead: RequestHead? {
        if case .requestHead(_, _, let head, _) = self { head } else { nil }
    }

    var responseHead: ResponseHead? {
        if case .responseHead(_, let head, _) = self { head } else { nil }
    }

    var requestData: Data? {
        if case .requestBody(_, let data) = self { data } else { nil }
    }

    var responseData: Data? {
        if case .responseBody(_, let data) = self { data } else { nil }
    }

    var failure: ExchangeFailure? {
        if case .failed(_, let failure, _) = self { failure } else { nil }
    }

    var responseTrailers: Headers? {
        if case .responseTrailers(_, let trailers) = self { trailers } else { nil }
    }

    var isResponseEnd: Bool {
        if case .responseEnd = self { true } else { false }
    }

    var isServerConnecting: Bool {
        if case .serverConnecting = self { true } else { false }
    }

    var isSentByReqly: Bool {
        if case .sentByReqly = self { true } else { false }
    }

    /// The event's case, such as `serverConnected`, for checking the order of an exchange's steps.
    var name: String {
        String(String(describing: self).prefix { $0 != "(" })
    }

    var serverAddress: String? {
        if case .serverConnected(_, let address, _) = self { address } else { nil }
    }

    var reusedAddress: String? {
        if case .serverReused(_, let address, _) = self { address } else { nil }
    }

    var tlsVersion: String? {
        if case .serverSecured(_, let version, _) = self { version } else { nil }
    }

    var webSocketMessage: WebSocketMessage? {
        if case .webSocketMessage(_, let message) = self { message } else { nil }
    }

    var serverProtocol: String? {
        if case .serverProtocol(_, let name) = self { name } else { nil }
    }

    var upstreamProxy: String? {
        if case .upstreamProxy(_, let address) = self { address } else { nil }
    }

    var reverseProxy: String? {
        if case .reverseProxy(_, let address) = self { address } else { nil }
    }

    var clientCertificate: String? {
        if case .clientCertificate(_, let name) = self { name } else { nil }
    }

    var scriptOutput: ScriptOutput? {
        if case .scriptOutput(_, let output) = self { output } else { nil }
    }

    var appliedRule: AppliedRule? {
        if case .ruleApplied(_, let rule) = self { rule } else { nil }
    }

    var paused: (ExchangeID, PausedMessage)? {
        if case .paused(let exchange, let message, _) = self { (exchange, message) } else { nil }
    }

    var isTunnelOpened: Bool {
        if case .tunnelOpened = self { true } else { false }
    }

    var tunnelBytes: (sent: Int64, received: Int64)? {
        if case .tunnelClosed(_, let sent, let received, _) = self { (sent, received) } else { nil }
    }
}
