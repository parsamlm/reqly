import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL

/// The update check's one request: a GET of apt.reqly.net's list of packages, such as
/// `https://apt.reqly.net/dists/stable/main/binary-amd64/Packages`, over HTTPS, as the Mac's check
/// asks GitHub. Always straight to the server, never through a proxy: while Reqly captures, your
/// desktop's proxy is Reqly itself. The server's certificate is checked against the system's
/// roots, in `/etc/ssl/certs`, for its name. It follows no redirects, and gives up after 20
/// seconds, as the Mac's does.
public enum UpdateFetch {
    /// Why there's no list.
    public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        /// Reqly couldn't reach the server, or its answer: no network, a name that doesn't resolve,
        /// a certificate that isn't trusted, or no answer in time. The words are for Reqly's log.
        case unreachable(String)
        /// The server answered with another status than 200 OK.
        case answered(Int)

        public var description: String {
            switch self {
            case .unreachable(let why): why
            case .answered(let status): "the server answered with \(status)"
            }
        }
    }

    /// How long the request may take, from the start to the answer's end, as on the Mac.
    public static let limit = TimeAmount.seconds(20)
    /// The largest answer Reqly takes, far more than the list's few KB.
    public static let largest = 4 << 20

    /// Fetches `address`, an `https:` address, or a `file:` one, which is read as it is, as a test
    /// run's `--updates-feed` may be. `trust` names a file of certificates, in PEM, that are the
    /// only roots trusted in place of the system's, as a test's throwaway authority's.
    public static func fetch(
        _ address: URL, userAgent: String, trust: String? = nil, limit: TimeAmount = limit
    ) async -> Result<Data, Failure> {
        if address.isFileURL {
            return read(address.path)
        }
        guard address.scheme?.lowercased() == "https", let host = address.host, !host.isEmpty else {
            return .failure(.unreachable("\(address.absoluteString) isn't an https: address"))
        }
        let context: NIOSSLContext
        do {
            var configuration = TLSConfiguration.makeClientConfiguration()
            configuration.applicationProtocols = ["http/1.1"]
            if let trust {
                configuration.trustRoots = .certificates(try NIOSSLCertificate.fromPEMFile(trust))
            }
            context = try NIOSSLContext(configuration: configuration)
        } catch {
            return .failure(.unreachable("Reqly couldn't set up TLS: \(error)"))
        }
        let port = address.port ?? 443
        var path = URLComponents(url: address, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        if path.isEmpty {
            path = "/"
        }
        if let query = address.query(percentEncoded: true) {
            path += "?" + query
        }
        var headers = HTTPHeaders()
        headers.add(name: "Host", value: port == 443 ? host : "\(host):\(port)")
        headers.add(name: "User-Agent", value: userAgent)
        headers.add(name: "Accept", value: "*/*")
        headers.add(name: "Connection", value: "close")
        let head = HTTPRequestHead(version: .http1_1, method: .GET, uri: path, headers: headers)
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        let deadline = NIODeadline.now() + limit
        let answer = loop.makePromise(of: Data.self)
        // An address names no host, so no name to send or check: the certificate must name the
        // address itself.
        let serverHostname = isAddress(host) ? nil : host
        let connecting = ClientBootstrap(group: loop)
            .connectTimeout(limit)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    try pipeline.addHandler(NIOSSLClientHandler(context: context, serverHostname: serverHostname))
                    try pipeline.addHTTPClientHandlers()
                    try pipeline.addHandler(Exchange(head: head, answer: answer, deadline: deadline, limit: limit))
                }
            }
            .connect(host: host, port: port)
        connecting.whenFailure { error in
            answer.fail(Failure.unreachable("Reqly couldn't connect to \(host): \(error)"))
        }
        do {
            return .success(try await answer.futureResult.get())
        } catch let failure as Failure {
            return .failure(failure)
        } catch {
            return .failure(.unreachable(String(describing: error)))
        }
    }

    /// A list in a file, as a test run's feed may be.
    static func read(_ path: String) -> Result<Data, Failure> {
        guard let file = FileHandle(forReadingAtPath: path) else {
            return .failure(.unreachable("Reqly couldn't open \(path)"))
        }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: largest + 1) ?? Data() else {
            return .failure(.unreachable("Reqly couldn't read \(path)"))
        }
        guard data.count <= largest else { return .failure(.unreachable("\(path) is larger than a list of packages")) }
        return .success(data)
    }

    /// Whether `host` is an IPv4 or IPv6 address, rather than a name.
    static func isAddress(_ host: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1
    }
}

/// The request and its answer, on the connection's event loop: it sends the request once the
/// connection opens, which TLS holds until its handshake is done, and gathers the answer.
private final class Exchange: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart
    typealias OutboundOut = HTTPClientRequestPart

    private let head: HTTPRequestHead
    private let answer: EventLoopPromise<Data>
    private let deadline: NIODeadline
    private let limit: TimeAmount
    private var status: HTTPResponseStatus?
    private var body = ByteBuffer()
    private var giveUp: Scheduled<Void>?
    private var isDone = false

    init(head: HTTPRequestHead, answer: EventLoopPromise<Data>, deadline: NIODeadline, limit: TimeAmount) {
        self.head = head
        self.answer = answer
        self.deadline = deadline
        self.limit = limit
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let channel = context.channel
        giveUp = context.eventLoop.assumeIsolated().scheduleTask(deadline: deadline) { [self] in
            finish(.failure(.unreachable("no answer within \(limit.nanoseconds / 1_000_000_000) seconds")))
            channel.close(promise: nil)
        }
    }

    func channelActive(context: ChannelHandlerContext) {
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let response):
            status = response.status
        case .body(var part):
            guard body.readableBytes + part.readableBytes <= UpdateFetch.largest else {
                finish(.failure(.unreachable("the answer is larger than a list of packages")))
                context.close(promise: nil)
                return
            }
            body.writeBuffer(&part)
        case .end:
            if let status, status != .ok {
                finish(.failure(.answered(Int(status.code))))
            } else {
                finish(.success(Data(body.readableBytesView)))
            }
            context.close(promise: nil)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish(.failure(.unreachable("the server closed the connection before it answered")))
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        finish(.failure(.unreachable(String(describing: error))))
        context.close(promise: nil)
    }

    private func finish(_ result: Result<Data, UpdateFetch.Failure>) {
        guard !isDone else { return }
        isDone = true
        giveUp?.cancel()
        switch result {
        case .success(let data): answer.succeed(data)
        case .failure(let failure): answer.fail(failure)
        }
    }
}
