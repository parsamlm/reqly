import CertificateAuthority
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import Synchronization

/// A stand-in for apt.reqly.net, for the tests and the self-check: an HTTPS server on 127.0.0.1,
/// on a port of its own, that answers every request with the same answer, which can change and
/// can wait, and keeps what each asked. Its certificate, for 127.0.0.1, or a name a test gives,
/// comes from a throwaway authority made as it starts, which nothing trusts but a fetch given
/// ``authorityFile``, as a test run's `--updates-trust` names it. It never listens beyond this
/// computer.
public final class FeedStandIn: Sendable {
    /// What it answers with: a status and a body, or nothing at all, as a server that has hung.
    public enum Answer: Sendable, Equatable {
        case answer(status: Int, body: String)
        case nothing
    }

    /// A request it was sent.
    public struct Request: Sendable, Equatable {
        public var path: String
        public var host: String?
        public var userAgent: String?
        public var acceptEncoding: String?
    }

    /// The port it listens on, at 127.0.0.1.
    public let port: Int
    /// The throwaway authority's certificate, in PEM, in its own file, as the only root a fetch
    /// may trust in place of the system's.
    public let authorityFile: String
    private let state: Shared
    private let channel: any Channel

    /// The list's address at the stand-in, as apt.reqly.net's is, for a suite and an architecture.
    public func address(suite: String = "stable", arch: String = "amd64") -> URL {
        URL(string: "https://127.0.0.1:\(port)/dists/\(suite)/main/binary-\(arch)/Packages")!
    }

    /// What it answers each request with from now on.
    public var answer: Answer {
        get { state.state.withLock { $0.answer } }
        set { state.state.withLock { $0.answer = newValue } }
    }

    /// Whether it holds each answer, as a slow server would, until this is false again, so a test
    /// can act while a check waits for it. It keeps the requests as they come.
    public var holds: Bool {
        get { state.state.withLock { $0.holds } }
        set { state.state.withLock { $0.holds = newValue } }
    }

    /// The Content-Encoding it says its answers come in, such as gzip, as a server or a box on the
    /// way that compresses would, though their bodies stay as they are. None by default.
    public var contentEncoding: String? {
        get { state.state.withLock { $0.contentEncoding } }
        set { state.state.withLock { $0.contentEncoding = newValue } }
    }

    /// The requests it was sent, in order.
    public var requests: [Request] { state.state.withLock { $0.requests } }

    /// Starts one that answers with `answer`, keeping its authority's certificate in `folder`,
    /// with a certificate that names `name`: an address, as its only IP address, or a name, as its
    /// only DNS name.
    public static func start(answer: Answer, folder: URL, name: String = "127.0.0.1") async throws -> FeedStandIn {
        let authority = try CertificateAuthority(root: try RootIdentity.create())
        let identity = try authority.identity(for: name)
        let configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: try identity.certificateChain.map {
                .certificate(try NIOSSLCertificate(bytes: $0, format: .der))
            },
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(identity.privateKeyPEM.utf8), format: .pem)))
        let tls = try NIOSSLContext(configuration: configuration)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "Feed-Authority-\(UUID().uuidString).pem")
        try pem(try authority.root.certificateDER).write(to: file, atomically: true, encoding: .utf8)
        let state = Shared(answer: answer)
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls))
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Responder(state: state))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        return FeedStandIn(channel: channel, state: state, authorityFile: file.path)
    }

    private init(channel: any Channel, state: Shared, authorityFile: String) {
        self.channel = channel
        self.state = state
        self.authorityFile = authorityFile
        port = channel.localAddress?.port ?? 0
    }

    /// Stops listening, and deletes the authority's certificate.
    public func stop() async {
        try? await channel.close()
        try? FileManager.default.removeItem(atPath: authorityFile)
    }

    /// A certificate in DER as PEM.
    static func pem(_ der: [UInt8]) -> String {
        let base64 = Data(der).base64EncodedString()
        var lines: [Substring] = []
        var rest = Substring(base64)
        while !rest.isEmpty {
            lines.append(rest.prefix(64))
            rest = rest.dropFirst(64)
        }
        return "-----BEGIN CERTIFICATE-----\n" + lines.joined(separator: "\n") + "\n-----END CERTIFICATE-----\n"
    }

    /// What the connections share.
    fileprivate final class Shared: Sendable {
        struct State {
            var answer: Answer
            var holds = false
            var contentEncoding: String?
            var requests: [Request] = []
        }

        let state: Mutex<State>

        init(answer: Answer) {
            state = Mutex(State(answer: answer))
        }
    }
}

/// One connection's requests, each answered with the stand-in's answer, once it doesn't hold it,
/// then the connection closes.
private final class Responder: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let state: FeedStandIn.Shared
    private var request: FeedStandIn.Request?

    init(state: FeedStandIn.Shared) {
        self.state = state
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            request = FeedStandIn.Request(
                path: head.uri, host: head.headers.first(name: "Host"),
                userAgent: head.headers.first(name: "User-Agent"),
                acceptEncoding: head.headers.first(name: "Accept-Encoding"))
        case .body:
            break
        case .end:
            guard let request else { return }
            state.state.withLock { $0.requests.append(request) }
            answer(context: context)
        }
    }

    /// Answers with the stand-in's answer, once it doesn't hold it, while the connection is open.
    private func answer(context: ChannelHandlerContext) {
        guard context.channel.isActive else { return }
        let (holds, answer, encoding) = state.state.withLock { ($0.holds, $0.answer, $0.contentEncoding) }
        if holds {
            context.eventLoop.assumeIsolated().scheduleTask(in: .milliseconds(10)) { [self] in
                self.answer(context: context)
            }
            return
        }
        guard case .answer(let status, let text) = answer else { return }
        let body = ByteBuffer(string: text)
        var headers: HTTPHeaders = ["Content-Length": String(body.readableBytes), "Content-Type": "text/plain"]
        if let encoding {
            headers.add(name: "Content-Encoding", value: encoding)
        }
        let head = HTTPResponseHead(version: .http1_1, status: HTTPResponseStatus(statusCode: status), headers: headers)
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        context.write(wrapOutboundOut(.body(.byteBuffer(body))), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil))).assumeIsolated().whenComplete { _ in
            context.close(promise: nil)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }
}
