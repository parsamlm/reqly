import NIOCore
import NIOHTTP1
import NIOHTTP2
import ReqlyModel

/// What two requests share when they share a connection to a server.
struct PoolKey: Hashable {
    var authority: Authority
    /// The slow network the connection goes over, if slow network is on for it.
    var network: NetworkProfile?
    /// Straight to the server, or through the upstream proxy.
    var path: ServerPath
    /// ``EngineContext/connectionGeneration`` when the connection opened.
    var generation: Int
}

/// An HTTP/2 connection to a server. The requests on its event loop share it, each over a
/// stream of its own.
final class HTTP2Connection {
    let key: PoolKey
    let channel: any Channel
    let multiplexer: NIOHTTP2Handler.StreamMultiplexer
    /// The server's IP address and port.
    let address: String?
    let tlsVersion: String?
    /// The pool that shares the connection.
    private weak var pool: ServerPool?
    /// The server said it's going away, or Reqly is done with the connection, so no new requests
    /// start on it.
    var isGoingAway = false
    /// The streams on the connection that are open, or on their way to opening.
    var openStreams = 0
    /// How many streams the server lets the connection have open at once, as its settings say.
    var streamLimit = 100
    /// The streams Reqly has let go of, which still bring the rest of a body no app gets.
    var streamsLetGo = 0
    /// When Reqly reset streams on the connection, oldest first, over the last `resetWindow`.
    private var resets = CircularBuffer<NIODeadline>()
    /// The client certificate Reqly has for the server, by name, and whether the server got it.
    var clientCertificate = ClientCertificateUse.noCertificate
    /// What went wrong with the connection, such as the server's TLS alert, for the streams that
    /// end because of it.
    var failure: (any Error)?
    /// The connection's streams, until each closes.
    private var streams: [ObjectIdentifier: any Channel] = [:]

    /// How many streams Reqly resets on a connection within `resetWindow` before the requests that come
    /// next go over another. Servers close a connection whose client resets more of its streams than they
    /// allow, as NIO's do past 200 in 30 seconds, with the requests on it.
    static let resetBudget = 100
    /// How many resets a connection may have to its name within `resetWindow`, those Reqly made and one for
    /// each stream still open, before the requests that come next go over another. Reqly may yet reset any
    /// stream that's open, on a connection it's done with too, so this keeps what it may reset on one under
    /// what servers allow, however many streams were open as it made its last resets.
    static let resetLimit = 180
    static let resetWindow = TimeAmount.seconds(30)
    /// How many streams Reqly lets go of on a connection at once.
    static let letGoLimit = 8

    init(
        key: PoolKey, channel: any Channel, multiplexer: NIOHTTP2Handler.StreamMultiplexer, tlsVersion: String?,
        pool: ServerPool
    ) {
        self.key = key
        self.channel = channel
        self.multiplexer = multiplexer
        self.address = channel.remoteAddress?.addressAndPort
        self.tlsVersion = tlsVersion
        self.pool = pool
    }

    var isUsable: Bool { channel.isActive && !isGoingAway && hasRoomForResets }

    /// Whether the connection is up and takes new requests but has no room left for another stream, so the
    /// requests that come next go over another.
    var hasNoRoomLeft: Bool { channel.isActive && !isGoingAway && !hasRoomForResets }

    /// Whether the resets Reqly made on the connection within `resetWindow`, with the streams still open on it,
    /// leave room under `resetLimit` for another stream.
    private var hasRoomForResets: Bool { recentResets() + openStreams < Self.resetLimit }

    /// Whether a stream Reqly is done with may bring the rest of a body no app gets, rather than be reset:
    /// a few at once, while they leave the server room for the requests that come next. Each holds one of
    /// the streams the server lets the connection have open, and shares the connection with them.
    var mayLetGo: Bool { streamsLetGo < Self.letGoLimit && openStreams < streamLimit / 2 }

    /// Notes that Reqly reset one of the connection's streams. Once it has reset `resetBudget` within
    /// `resetWindow`, the connection takes no new requests, which open another, and closes after its last
    /// stream, which is still open now. Short of that, one with no room left under `resetLimit` takes new
    /// requests again once its streams end.
    func streamReset() {
        resets.append(.now())
        guard !isGoingAway, recentResets() >= Self.resetBudget else { return }
        isGoingAway = true
        pool?.remove(self)
    }

    /// Notes a stream that opened on the connection, until it closes.
    func streamOpened(_ stream: any Channel) {
        let id = ObjectIdentifier(stream)
        streams[id] = stream
        stream.closeFuture.assumeIsolated().whenComplete { _ in self.streams[id] = nil }
    }

    /// Ends the exchanges on the connection's streams, as NIO is done with the connection and reads nothing
    /// more for them. Each has what NIO read for it first. The streams themselves close with the connection.
    func endStreams() {
        for stream in streams.values {
            stream.pipeline.syncOperations.fireUserInboundEventTriggered(HTTP2ConnectionDone())
        }
    }

    /// How many streams Reqly reset on the connection within the last `resetWindow`.
    private func recentResets() -> Int {
        let now = NIODeadline.now()
        while let first = resets.first, now - first > Self.resetWindow {
            resets.removeFirst()
        }
        return resets.count
    }
}

/// The HTTP/2 connections to servers on one event loop, and the ones on their way.
///
/// Requests to the same server share one connection. While the first request's connection
/// opens, the others wait for it: if the server speaks HTTP/2 they share it, as many as it has
/// room for, and the rest wait for another, and otherwise they open connections of their own.
/// A connection with no room left stays for the requests that come once it has room again, and
/// of those with nothing on them, the pool keeps one to each server.
final class ServerPool {
    enum Claim {
        case ready(HTTP2Connection)
        /// Another request is opening a connection to this server. Wait for it.
        case wait
        /// Open a connection, offering HTTP/2, for the requests that wait too.
        case open
        /// The server chose HTTP/1.1 before, so there's nothing to share.
        case openAlone
    }

    /// The connections to each server that take new requests, oldest first.
    private var ready: [PoolKey: [HTTP2Connection]] = [:]
    private var waiting: [PoolKey: [(HTTP2Connection?) -> Void]] = [:]
    /// Servers that chose HTTP/1.1 when HTTP/2 was offered.
    private var http1Servers: Set<Authority> = []

    func claim(_ key: PoolKey) -> Claim {
        if let connection = ready[key]?.first(where: \.isUsable) {
            return .ready(connection)
        }
        if waiting[key] != nil {
            return .wait
        }
        if http1Servers.contains(key.authority) {
            return .openAlone
        }
        waiting[key] = []
        return .open
    }

    func wait(for key: PoolKey, _ use: @escaping (HTTP2Connection?) -> Void) {
        waiting[key, default: []].append(use)
    }

    /// The connection opening for `key` is up: HTTP/2 to share, or none, because the server
    /// chose HTTP/1.1 or the connection failed. The requests waiting for it go on.
    func opened(_ key: PoolKey, _ connection: HTTP2Connection?, serverChoseHTTP1: Bool) {
        if let connection {
            ready[key, default: []].append(connection)
        }
        if serverChoseHTTP1 {
            if http1Servers.count > 10_000 {
                http1Servers.removeAll()
            }
            http1Servers.insert(key.authority)
        }
        for use in waiting.removeValue(forKey: key) ?? [] {
            use(connection)
        }
    }

    /// Shares a connection that opened outside the pool, unless the pool has one to the server
    /// with room already.
    func adopt(_ connection: HTTP2Connection) {
        guard connection.isUsable, !contains(connection), ready[connection.key]?.contains(where: \.isUsable) != true
        else { return }
        ready[connection.key, default: []].append(connection)
    }

    func contains(_ connection: HTTP2Connection) -> Bool {
        ready[connection.key]?.contains { $0 === connection } == true
    }

    func remove(_ connection: HTTP2Connection) {
        ready[connection.key]?.removeAll { $0 === connection }
        if ready[connection.key]?.isEmpty == true {
            ready[connection.key] = nil
        }
    }

    /// Closes a connection with no streams left that the pool doesn't share, or shares with another
    /// to the server that has none either. While the others have streams on them, it stays for the
    /// requests that come once they have no room.
    func closeIfIdle(_ connection: HTTP2Connection) {
        guard connection.openStreams == 0 else { return }
        if contains(connection) {
            let other = ready[connection.key]?.first { $0 !== connection && $0.openStreams == 0 && $0.isUsable }
            guard other != nil else { return }
            remove(connection)
        }
        connection.channel.close(promise: nil)
    }

    /// Takes no new requests on any connection: they go another way now. A connection closes
    /// once the requests on it are done.
    func retireAll() {
        for connection in ready.values.joined() {
            connection.isGoingAway = true
            if connection.openStreams == 0 {
                connection.channel.close(promise: nil)
            }
        }
        ready.removeAll()
        http1Servers.removeAll()
    }

    /// Closes every connection, as when the proxy stops.
    func closeAll() {
        for connection in ready.values.joined() {
            connection.channel.close(promise: nil)
        }
        ready.removeAll()
    }
}

/// Watches a shared HTTP/2 connection: it leaves the pool once it closes, or once the server
/// says it's going away, and closes, and ends the exchanges on it, once NIO is done with it, and
/// learns how many streams the server lets it have open at once.
final class HTTP2ConnectionWatcher: ChannelInboundHandler {
    typealias InboundIn = HTTP2Frame
    typealias InboundOut = HTTP2Frame

    private let connection: HTTP2Connection
    private weak var pool: ServerPool?
    private let framesSent: HTTP2FramesSent
    /// Whether the exchanges on the connection are ending, as NIO is done with it.
    private var isEnding = false

    init(connection: HTTP2Connection, pool: ServerPool, framesSent: HTTP2FramesSent) {
        self.connection = connection
        self.pool = pool
        self.framesSent = framesSent
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data).payload {
        case .goAway:
            connection.isGoingAway = true
            pool?.remove(connection)
        case .settings(.settings(let settings)):
            for setting in settings where setting.parameter == .maxConcurrentStreams {
                connection.streamLimit = setting.value
            }
        default:
            break
        }
        context.fireChannelRead(data)
    }

    func channelInactive(context: ChannelHandlerContext) {
        pool?.remove(connection)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        connection.failure = error
        if framesSent.goAway {
            // NIO took what the server sent as the end of the whole connection, and told the server so. It reads
            // none of the frames after it, as HTTP2ReadsAfterGoAway drops what comes from now on, but leaves the
            // connection open. It closes now, and the requests that come next go over another. NIO tells of the
            // errors that end a stream alone the same way, without a GOAWAY, and the rest of the connection carries
            // on.
            connection.isGoingAway = true
            pool?.remove(connection)
            context.close(promise: nil)
            // NIO ends the streams only once the connection has closed, which waits for the server to answer
            // Reqly's close, for up to 5 seconds. Their exchanges end once this read is done instead, as by then
            // NIO has given each stream what it read for it before the end.
            if !isEnding {
                isEnding = true
                context.eventLoop.assumeIsolated().execute { self.connection.endStreams() }
            }
        }
        context.fireErrorCaught(error)
    }
}

/// Tells a stream to a server on HTTP/2 that NIO is done with its connection: what NIO read for the stream is all
/// that comes, though the stream closes only once the connection has.
struct HTTP2ConnectionDone {}

/// Sits in front of NIO's handler on a connection to a server on HTTP/2, and drops what the server sends once NIO has
/// sent its GOAWAY. NIO stops at the frame it couldn't take, but would go on with what comes after it, in the reads
/// that follow, until the connection has closed, which waits for the server to answer Reqly's close, for up to 5
/// seconds, though the exchanges on it have ended. HTTP/2 has an endpoint close the connection after such an error, so
/// nothing the server sends after that frame counts, however its bytes come.
final class HTTP2ReadsAfterGoAway: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    private let framesSent: HTTP2FramesSent

    init(framesSent: HTTP2FramesSent) {
        self.framesSent = framesSent
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !framesSent.goAway else { return }
        context.fireChannelRead(data)
    }
}

/// Notes the frames NIO sends on a connection to a server on HTTP/2. Reqly sends no GOAWAY of its own, so one
/// NIO sent says it's done with the connection, as when the server sent something it couldn't take, and errors
/// that come with it end the connection, rather than a stream alone.
final class HTTP2FramesSent: NIOHTTP2FrameDelegate {
    private(set) var goAway = false

    func wroteFrame(_ frame: HTTP2Frame) {
        if case .goAway = frame.payload {
            goAway = true
        }
    }
}

/// HTTP/2 allows TE only to say the client takes trailers. Any other value goes.
final class HTTP2RequestCleaner: ChannelOutboundHandler {
    typealias OutboundIn = HTTPClientRequestPart
    typealias OutboundOut = HTTPClientRequestPart

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        guard case .head(var head) = unwrapOutboundIn(data), head.headers.contains(name: "TE") else {
            context.write(data, promise: promise)
            return
        }
        let takesTrailers = head.headers["TE"].contains { $0.lowercased().contains("trailers") }
        head.headers.remove(name: "TE")
        if takesTrailers {
            head.headers.add(name: "te", value: "trailers")
        }
        context.write(wrapOutboundOut(.head(head)), promise: promise)
    }
}

/// A connection to a server that's opening, offering HTTP/2. It tells the requests waiting on
/// the pool, once, how it turned out.
///
/// To a name with several addresses, such as an IPv6 and an IPv4 one, the connection may try
/// more than one, each with a ``ServerNegotiationHandler`` of its own. A try that fails says
/// nothing about the connection while another may still open, so only the try that connects
/// reports, or the connection's dial does, once every try has failed.
final class ServerOpening {
    let key: PoolKey
    /// The pool to offer the connection to. Without one, it's the request's alone.
    private weak var pool: ServerPool?
    private(set) var isDone = false

    init(key: PoolKey, pool: ServerPool?) {
        self.key = key
        self.pool = pool
    }

    /// The server chose: a connection to share, or none, as when the connection failed.
    func finish(_ shared: HTTP2Connection?, serverChoseHTTP1: Bool) {
        guard !isDone else { return }
        isDone = true
        pool?.opened(key, shared, serverChoseHTTP1: serverChoseHTTP1)
    }
}

/// Sits behind the TLS handler of a try at a new connection to a server until the server has
/// chosen HTTP/2 or HTTP/1.1. Once the try has connected, it reports a connection that fails
/// to the request that opened it, and to the requests waiting on the pool through `opening`.
final class ServerNegotiationHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = NIOAny

    private weak var client: ClientConnectionHandler?
    private weak var connection: ServerConnection?
    private let opening: ServerOpening
    /// Whether this try connected. Only one of the connection's tries does: the others fail
    /// or close before they connect, and the dial reports if none did.
    private var isConnected = false

    init(client: ClientConnectionHandler, connection: ServerConnection, opening: ServerOpening) {
        self.client = client
        self.connection = connection
        self.opening = opening
    }

    /// The server chose: a connection to share, or none.
    func finish(_ shared: HTTP2Connection?, serverChoseHTTP1: Bool) {
        opening.finish(shared, serverChoseHTTP1: serverChoseHTTP1)
    }

    func handlerAdded(context: ChannelHandlerContext) {
        // Through an upstream proxy's tunnel, the handler joins once the connection is open.
        if context.channel.isActive {
            isConnected = true
        }
    }

    func channelActive(context: ChannelHandlerContext) {
        isConnected = true
        context.fireChannelActive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if isConnected, !opening.isDone {
            finish(nil, serverChoseHTTP1: false)
            client?.serverFailed(error, from: connection)
        }
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if isConnected, !opening.isDone {
            finish(nil, serverChoseHTTP1: false)
            client?.serverInactive(connection)
        }
        context.fireChannelInactive()
    }

    /// A connection that goes before the server has chosen still answers the requests waiting
    /// on it.
    func handlerRemoved(context: ChannelHandlerContext) {
        if isConnected {
            finish(nil, serverChoseHTTP1: false)
        }
    }
}
