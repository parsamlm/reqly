import NIOCore
import NIOHTTP1
import NIOSSL
import NIOTLS
import ReqlyModel

/// The way to a server for one exchange: a connection of its own, reused while the app keeps
/// asking the same server over HTTP/1.1, or a stream on an HTTP/2 connection that requests
/// share. Parts sent while it's still opening are written once it's up.
final class ServerConnection {
    let authority: Authority
    let usesTLS: Bool
    /// The slow network the connection goes over, if slow network is on for its host.
    let network: NetworkProfile?
    /// Speaks only HTTP/1.1, as plain HTTP does, and as a request to switch protocols needs.
    let onlyHTTP1: Bool
    /// Straight to the server, or through the upstream proxy.
    let path: ServerPath
    /// ``EngineContext/connectionGeneration`` when the connection was made.
    let generation: Int
    /// The client certificate Reqly has for the server, by name, and whether the server got it.
    var clientCertificate = ClientCertificateUse.noCertificate
    /// The shared HTTP/2 connection a stream is on.
    var shared: HTTP2Connection?
    /// A stream on a shared HTTP/2 connection, which carries one exchange only.
    var isStream = false
    /// Carries an exchange other than the one that opened it: a later one on the same
    /// connection, or one on a stream of an HTTP/2 connection another exchange opened.
    var isReused = false
    private(set) var channel: (any Channel)?
    /// The server's IP address and port, once connected.
    private(set) var address: String?
    /// The TLS version, once the handshake finished.
    var tlsVersion: String?
    private var pending: [(part: HTTPClientRequestPart, promise: EventLoopPromise<Void>?)] = []
    /// How many more bytes of a body no app gets may come before the stream is reset, once Reqly has let go
    /// of it: see `letGo()`.
    private var bytesLeftToDrop: Int?

    /// How much of a body no app gets a stream Reqly has let go of may bring, and for how long, before Reqly
    /// resets it.
    static let dropLimit = 1 << 20
    static let dropTime = TimeAmount.seconds(2)

    init(
        authority: Authority, usesTLS: Bool, network: NetworkProfile? = nil, onlyHTTP1: Bool = true,
        path: ServerPath = .direct, generation: Int = 0
    ) {
        self.authority = authority
        self.usesTLS = usesTLS
        self.network = network
        self.onlyHTTP1 = onlyHTTP1
        self.path = path
        self.generation = generation
    }

    var poolKey: PoolKey { PoolKey(authority: authority, network: network, path: path, generation: generation) }

    deinit {
        failPending()
    }

    var isOpen: Bool { channel?.isActive ?? false }

    /// Writes a part, or keeps it until the connection is up. `promise` succeeds once the part
    /// is written to the server.
    func send(_ part: HTTPClientRequestPart, flush: Bool = false, promise: EventLoopPromise<Void>? = nil) {
        guard let channel else {
            pending.append((part, promise))
            return
        }
        channel.write(part, promise: promise)
        if flush {
            channel.flush()
        }
    }

    func connected(to channel: any Channel) {
        self.channel = channel
        address = channel.remoteAddress?.addressAndPort
        for (part, promise) in pending {
            channel.write(part, promise: promise)
        }
        pending.removeAll()
        channel.flush()
    }

    /// Closes the connection, or resets a stream that's still open a moment later.
    ///
    /// A stream whose request and response have both ended closes on its own once NIO is done with the server's
    /// end, which is often what ends the app's side of the exchange, and so what closes it here. Reset as well, it
    /// would count against the resets a server allows on the connection, and against Reqly's own. Waiting also
    /// keeps the reset out of NIO's handling of the frame that brought the stream's last reads, such as a GOAWAY
    /// that ends many streams at once, each of whose exchanges may then close its stream, and so on, one inside
    /// another.
    func close() {
        guard let channel else {
            failPending()
            return
        }
        self.channel = nil
        if isStream {
            let shared = self.shared
            channel.eventLoop.assumeIsolated().execute {
                guard channel.isActive else { return }
                // A stream that's still open is reset, which the server counts.
                shared?.streamReset()
                channel.close(promise: nil)
            }
        } else {
            channel.close(promise: nil)
        }
        failPending()
    }

    /// Lets a stream bring the rest of a response no app gets, and drops it, rather than reset the stream
    /// now. A server counts the streams a client resets, and past a limit, as NIO's 200 in 30 seconds,
    /// closes the connection the requests to it share, with the ones on it, while a body nobody gets mostly
    /// ends soon. One that brings more than `dropLimit` bytes, or hasn't ended within `dropTime`, is reset.
    ///
    /// A stream is reset now when its connection has as many streams let go of as it may, or too few
    /// streams left for the requests that come next, or goes over a slow network, where the body would
    /// slow the responses that come next.
    func letGo() {
        guard let channel, let shared, shared.mayLetGo, network == nil else {
            close()
            return
        }
        shared.streamsLetGo += 1
        bytesLeftToDrop = Self.dropLimit
        let resetting = channel.eventLoop.assumeIsolated().scheduleTask(in: Self.dropTime) { self.close() }
        // Nothing else holds the connection now, and it has to last as long as its stream does.
        channel.closeFuture.assumeIsolated().whenComplete { _ in
            resetting.cancel()
            self.bytesLeftToDrop = nil
            shared.streamsLetGo -= 1
        }
    }

    /// Drops `part` if it came after Reqly let go of the stream, as it belongs to no exchange, and resets
    /// the stream once it has brought more than it may. Returns whether it dropped it.
    func drops(_ part: HTTPClientResponsePart) -> Bool {
        guard let left = bytesLeftToDrop else { return false }
        if case .body(let buffer) = part {
            bytesLeftToDrop = left - buffer.readableBytes
            if buffer.readableBytes > left {
                close()
            }
        }
        return true
    }

    /// Parts that were never written still owe their promises an answer.
    private func failPending() {
        for (_, promise) in pending {
            promise?.fail(ChannelError.ioOnClosedChannel)
        }
        pending.removeAll()
    }
}

extension SocketAddress {
    /// The address as people write it, such as `203.0.113.24:443` or `[2001:db8::1]:443`.
    var addressAndPort: String? {
        guard let ip = ipAddress, let port else { return nil }
        return ip.contains(":") ? "[\(ip)]:\(port)" : "\(ip):\(port)"
    }
}

extension TLSVersion {
    /// The version's number, such as `1.3`.
    var number: String {
        switch self {
        case .tlsv1: "1.0"
        case .tlsv11: "1.1"
        case .tlsv12: "1.2"
        case .tlsv13: "1.3"
        }
    }
}

/// Sits on a server connection and passes the server's responses back to the app's connection handler.
final class ServerResponseHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart

    private weak var client: ClientConnectionHandler?
    private weak var connection: ServerConnection?

    init(client: ClientConnectionHandler, connection: ServerConnection) {
        self.client = client
        self.connection = connection
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        if connection?.drops(part) == true { return }
        client?.serverRead(part, from: connection)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        client?.serverReadComplete(from: connection)
    }

    func channelInactive(context: ChannelHandlerContext) {
        client?.serverInactive(connection)
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is HTTP2ConnectionDone {
            // The exchange on the stream ends as it would once the connection closed, after what NIO read for the
            // stream, which waits for a read while Reqly has stopped reading from the stream for a slow app.
            context.read()
            client?.serverInactive(connection)
            return
        }
        if case .handshakeCompleted = event as? TLSUserEvent {
            let version = (try? context.pipeline.syncOperations.nioSSL_tlsVersion()) ?? nil
            client?.serverSecured(version, from: connection)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        client?.serverWritabilityChanged(context.channel.isWritable, from: connection)
        context.fireChannelWritabilityChanged()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        client?.serverFailed(error, from: connection)
        context.close(promise: nil)
    }
}
