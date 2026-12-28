import CertificateAuthority
import Foundation
import NIOCore
import NIOHTTP1
import NIOHTTP2
import NIOPosix
import NIOSSL
import NIOTLS
import ReqlyModel
import Synchronization
import Testing

@testable import ProxyEngine

/// Decryption, end to end: an app asks for a tunnel, accepts Reqly's certificate, and speaks
/// HTTP/1.1 or HTTP/2 inside; Reqly reads the requests and sends them on to an HTTPS website.
/// Every certificate lives in memory. Nothing touches the keychain or the Mac's trust settings.
@Suite(.timeLimit(.minutes(1))) struct DecryptionTests {
    @Test func readsHTTP1RequestsInsideADecryptedTunnel() async throws {
        try await withDecryptingHarness { harness in
            let response = try await harness.withSecureConnection(inside: .http1) { app in
                try await app.send(.GET, "/hello", headers: ["Host": harness.origin.authority])
            }
            #expect(response.status == 200)
            #expect(response.body == "hello")

            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            let request = try #require(events.compactMap(\.requestHead).first)
            #expect(request.method == "GET")
            #expect(request.scheme == "https")
            #expect(request.target == "/hello")
            #expect(request.version == "HTTP/1.1")
            #expect(events.compactMap(\.responseData).reduce(Data(), +) == Data("hello".utf8))
            // The requests are the exchanges; the tunnel itself isn't one.
            #expect(!events.contains { $0.requestHead?.method == "CONNECT" })

            // The handshake with the server is timed between connecting and sending.
            let steps = ["serverConnected", "serverSecured", "requestSent", "responseHead"]
            #expect(events.map(\.name).filter(steps.contains) == steps)
            #expect(events.compactMap(\.tlsVersion) == ["1.3"])
        }
    }

    /// An app that starts its TLS handshake without waiting for the proxy's answer, in the same
    /// write as its CONNECT.
    @Test func readsRequestsWhenTheHandshakeComesWithTheConnect() async throws {
        try await withDecryptingHarness { harness in
            let response = try await harness.withSecureConnection(inside: .http1, handshakeWithConnect: true) { app in
                try await app.send(.GET, "/hello", headers: ["Host": harness.origin.authority])
            }
            #expect(response.status == 200)
            #expect(response.body == "hello")
        }
    }

    /// A device that's let in has what it sent while it waited handed on as it came, so the
    /// handshake behind its `CONNECT` still reaches Reqly's TLS.
    @Test func readsADevicesRequestsWhenTheHandshakeComesWithTheConnect() async throws {
        try await withDecryptingHarness { harness in
            harness.proxy.treatLoopbackAsDevices(true)
            harness.proxy.setDeviceAdmission { _ in true }
            let response = try await harness.withSecureConnection(inside: .http1, handshakeWithConnect: true) { app in
                try await app.send(.GET, "/hello", headers: ["Host": harness.origin.authority])
            }
            #expect(response.body == "hello")
        }
    }

    @Test func readsHTTP2Streams() async throws {
        try await withDecryptingHarness { harness in
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            async let hello = sendOverStream(multiplexer, .GET, "/hello", authority: harness.origin.authority)
            async let echo = sendOverStream(
                multiplexer, .POST, "/echo", authority: harness.origin.authority, body: "ping")
            let (first, second) = try await (hello, echo)
            #expect(first.status == 200)
            #expect(first.body == "hello")
            #expect(second.body == "ping")

            let events = try await harness.log.wait { $0.filter(\.isResponseEnd).count == 2 }
            let requests = events.compactMap(\.requestHead)
            #expect(requests.count == 2)
            #expect(events.compactMap(\.failure).isEmpty)
            #expect(requests.allSatisfy { $0.version == "HTTP/2" && $0.scheme == "https" })
            #expect(Set(requests.map(\.target)) == ["/hello", "/echo"])
        }
    }

    @Test func finishesHTTP2ResponsesWithoutABody() async throws {
        try await withDecryptingHarness { harness in
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            let response = try await sendOverStream(
                multiplexer, .POST, "/no-content", authority: harness.origin.authority, body: "{}")
            #expect(response.status == 204)

            // Writing the end closes the stream at once; that's the exchange finishing, not failing.
            try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            try await Task.sleep(for: .milliseconds(100))
            let events = try await harness.log.wait { _ in true }
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func joinsSplitCookiesForTheServer() async throws {
        try await withDecryptingHarness { harness in
            let multiplexer = try await harness.openSecureConnection(inside: .http2)
            // HTTP/2 lets apps send each cookie in a header of its own, as Safari does.
            let cookies = HTTPHeaders([("cookie", "a=1"), ("cookie", "b=2"), ("cookie", "c=3")])
            let response = try await sendOverStream(
                multiplexer, .GET, "/cookies", authority: harness.origin.authority, headers: cookies)
            // HTTP/1.1 servers expect them in one header, which is also how Reqly records them.
            #expect(response.body == "a=1; b=2; c=3")
            let request = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }.compactMap(\.requestHead)
            #expect(request.first?.headers.values(named: "Cookie") == ["a=1; b=2; c=3"])
        }
    }

    @Test func recordsAnAppThatRejectsReqlysCertificate() async throws {
        try await withDecryptingHarness { harness in
            // This app trusts some other root, so it refuses the certificate Reqly presents.
            let stranger = try RootIdentity.create()
            await #expect(throws: (any Error).self) {
                _ = try await harness.withSecureConnection(inside: .http1, trusting: stranger) { app in
                    try await app.send(.GET, "/hello", headers: ["Host": harness.origin.authority])
                }
            }
            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(events.compactMap(\.failure) == [.certificateRejected])
            #expect(events.compactMap(\.requestHead).first?.method == "CONNECT")
        }
    }

    /// An app that hangs up during the handshake without an alert, as Chrome does with spare
    /// connections while others to the same host are decrypted, didn't refuse the certificate.
    @Test func recordsAnAppThatHangsUpDuringTheHandshake() async throws {
        try await withDecryptingHarness { harness in
            // It starts its handshake, then closes the connection.
            try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT \(harness.origin.authority) HTTP/1.1\r\n\r\n")
                _ = try await app.read(through: "\r\n\r\n")
                try await app.send("\u{16}\u{03}\u{01}")
            }
            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(events.compactMap(\.failure) == [.appClosed(duringHandshake: true)])
            #expect(events.compactMap(\.requestHead).first?.method == "CONNECT")

            #if !os(Windows)
                // An app that closes with bytes it hasn't read resets the connection instead, as
                // a zero linger does here, and that's no refusal either.
                try await withCollectingConnection(port: harness.proxyPort) { app in
                    try await (app.channel as! any SocketOptionProvider)
                        .setSoLinger(linger(l_onoff: 1, l_linger: 0)).get()
                    try await app.send("CONNECT \(harness.origin.authority) HTTP/1.1\r\n\r\n")
                    await app.received.wait { $0.afterHead != nil }
                    try await app.send("\u{16}\u{03}\u{01}")
                }
                let both = try await harness.log.wait { $0.filter { $0.failure != nil }.count == 2 }
                #expect(both.compactMap(\.failure) == Array(repeating: .appClosed(duringHandshake: true), count: 2))
            #endif
        }
    }

    @Test func refusesServersWhoseCertificateTheMacDoesNotTrust() async throws {
        // This time Reqly doesn't trust the website's root.
        try await withDecryptingHarness(trustTheWebsite: false) { harness in
            let response = try await harness.withSecureConnection(inside: .http1) { app in
                try await app.send(.GET, "/hello", headers: ["Host": harness.origin.authority])
            }
            #expect(response.status == 502)
            #expect(response.body.contains("certificate"))
            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            guard case .serverCertificateInvalid = events.compactMap(\.failure).first else {
                Issue.record("Expected an invalid server certificate, got \(events.compactMap(\.failure))")
                return
            }
        }
    }

    @Test func refusesServersWhoseCertificateIsForAnotherHost() async throws {
        // Reqly trusts the website's root, but its certificate names localhost, not 127.0.0.1.
        try await withDecryptingHarness(originCertificateHost: "localhost") { harness in
            let response = try await harness.withSecureConnection(inside: .http1) { app in
                try await app.send(.GET, "/hello", headers: ["Host": harness.origin.authority])
            }
            #expect(response.status == 502)
            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(
                events.compactMap(\.failure) == [
                    .serverCertificateInvalid("The certificate the server sent isn't for this host.")
                ])
        }
    }

    @Test func stoppingDecryptionClosesDecryptedConnections() async throws {
        try await withDecryptingHarness { harness in
            try await harness.withSecureConnection(inside: .http1) { app in
                _ = try await app.send(.GET, "/hello", headers: ["Host": harness.origin.authority])
                // The host is no longer decrypted: its open connection closes, so the app reconnects.
                harness.proxy.setDecryption(authority: harness.authority, hosts: [])
                await #expect(throws: (any Error).self) { try await app.readResponse() }
            }
        }
    }

    @Test func decryptingAHostClosesItsEncryptedTunnels() async throws {
        try await withDecryptingHarness(decrypt: "*.weatherly.dev") { harness in
            try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT \(harness.origin.authority) HTTP/1.1\r\n\r\n")
                _ = try await app.read(through: "\r\n\r\n")
                try await harness.log.wait { $0.contains(where: \.isTunnelOpened) }
                // Now the host is decrypted: its encrypted tunnel closes, so the app reconnects.
                harness.proxy.setDecryption(authority: harness.authority, hosts: [HostPattern(rawValue: "127.0.0.1")!])
                _ = try await app.readToEnd()
            }
            try await harness.log.wait { $0.contains { $0.tunnelBytes != nil } }
        }
    }

    @Test func decryptsEveryHostButTheOnesSwitchedOff() async throws {
        try await withDecryptingHarness(decrypt: "*.weatherly.dev") { harness in
            let off = DecryptedHosts(
                entries: [.init(HostPattern(rawValue: "127.0.0.1")!, isOn: false)], includesEveryHost: true)
            harness.proxy.setDecryption(authority: harness.authority, hosts: off)
            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT \(harness.origin.authority) HTTP/1.1\r\n\r\n")
                return try await app.read(through: "\r\n\r\n")
            }
            #expect(reply.hasPrefix("HTTP/1.1 200"))
            try await harness.log.wait { $0.contains(where: \.isTunnelOpened) }

            // Every host, with nothing switched off, includes this one.
            harness.proxy.setDecryption(authority: harness.authority, hosts: DecryptedHosts(includesEveryHost: true))
            let response = try await harness.withSecureConnection(inside: .http1) { app in
                try await app.send(.GET, "/hello", headers: ["Host": harness.origin.authority])
            }
            #expect(response.body == "hello")
        }
    }

    @Test func saysWhyAnAppsHandshakeFailed() {
        struct HandshakeError: Error, CustomStringConvertible {
            let description: String
        }
        let alert = HandshakeError(
            description:
                "handshakeFailed(sslError([Error: 268436496 error:10000410:SSL routines:OPENSSL_internal:SSLV3_ALERT_HANDSHAKE_FAILURE]))"
        )
        guard case .secureConnectionFailed(let reason) = DecryptedTunnelHandler.failure(for: alert) else {
            Issue.record("Expected a failed handshake")
            return
        }
        #expect(reason.contains("(handshake failure)"))
        #expect(reason.contains("current certificate"))
        #expect(
            DecryptedTunnelHandler.tlsReason(in: "error:100000b8:SSL routines:OPENSSL_internal:NO_SHARED_CIPHER")
                == "no shared cipher")
        #expect(DecryptedTunnelHandler.tlsReason(in: "uncleanShutdown") == nil)
        let rejection = HandshakeError(
            description: "error:10000416:SSL routines:OPENSSL_internal:SSLV3_ALERT_CERTIFICATE_UNKNOWN")
        #expect(DecryptedTunnelHandler.failure(for: rejection) == .certificateRejected)
        #expect(ExchangeFailure.certificateRejected.isDecryptionFailure)
        #expect(!ExchangeFailure.timedOut.isDecryptionFailure)

        // A hang-up has no alert, so it's no rejection, nor a handshake that went wrong.
        let hangUp = ExchangeFailure.appClosed(duringHandshake: true)
        let ended = NIOSSLError.handshakeFailed(.sslError([.eofDuringHandshake]))
        #expect(DecryptedTunnelHandler.failure(for: ended) == hangUp)
        #expect(DecryptedTunnelHandler.failure(for: NIOSSLError.uncleanShutdown) == hangUp)
        #if !os(Windows)
            #expect(DecryptedTunnelHandler.failure(for: IOError(errnoCode: ECONNRESET, reason: "read")) == hangUp)
        #endif
        #expect(hangUp.isDecryptionFailure)
        #expect(hangUp.message == "The app closed the connection during its secure handshake with Reqly.")
        #expect(!ExchangeFailure.appClosed().isDecryptionFailure)
        #expect(ExchangeFailure.appClosed().message == "The app closed the connection before the response finished.")
    }

    @Test func tunnelsHostsItDoesNotDecrypt() async throws {
        try await withDecryptingHarness(decrypt: "*.weatherly.dev") { harness in
            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT \(harness.origin.authority) HTTP/1.1\r\n\r\n")
                return try await app.read(through: "\r\n\r\n")
            }
            #expect(reply.hasPrefix("HTTP/1.1 200"))
            let events = try await harness.log.wait { $0.contains(where: \.isTunnelOpened) }
            #expect(events.compactMap(\.requestHead).first?.method == "CONNECT")
        }
    }
}

// MARK: - Test support

/// A proxy that decrypts, and an HTTPS website with its own test root, started for one test.
struct DecryptingHarness {
    let proxy: ProxyServer
    let authority: CertificateAuthority
    let proxyPort: Int
    let origin: SecureOriginServer
    let reqlyRoot: RootIdentity
    let log: EventLog
    /// The proxy's one event loop, when it has one, for a test to hold up.
    var proxyLoop: (any EventLoop)?

    /// What the app speaks inside the tunnel: HTTP/1.1, HTTP/2, or bytes of its own over TLS.
    enum Inside { case http1, http2, bytes }

    /// Connects through the proxy the way an app does for HTTPS: CONNECT, then TLS that trusts
    /// Reqly's root (or `root`), then HTTP inside. The tunnel goes to the website, or to `target`,
    /// such as `localhost:8443`. With `handshakeWithConnect`, the app starts its TLS handshake
    /// without waiting for the proxy's answer, in the same write as its CONNECT.
    func withSecureConnection<Result: Sendable>(
        inside: Inside,
        trusting root: RootIdentity? = nil,
        to target: String? = nil,
        handshakeWithConnect: Bool = false,
        _ body: (inout HTTPConversation) async throws -> Result
    ) async throws -> Result {
        let channel = try await openTunnel(
            inside: inside, trusting: root ?? reqlyRoot, to: target, handshakeWithConnect: handshakeWithConnect
        ).channel
        let wrapped = try await channel.eventLoop.submit {
            try NIOAsyncChannel<HTTPClientResponsePart, HTTPClientRequestPart>(wrappingChannelSynchronously: channel)
        }.get()
        return try await wrapped.executeThenClose { inbound, outbound in
            var conversation = HTTPConversation(inbound: inbound.makeAsyncIterator(), outbound: outbound)
            return try await body(&conversation)
        }
    }

    /// Connects the same way, with nothing on top of TLS inside: what the app sends and gets
    /// there is bytes, kept as they come.
    func withSecureCollectingConnection<Result: Sendable>(
        to target: String,
        _ body: (CollectingConnection) async throws -> Result
    ) async throws -> Result {
        let channel = try await openTunnel(inside: .bytes, trusting: reqlyRoot, to: target).channel
        let received = ReceivedBytes()
        try await channel.eventLoop.submit {
            try channel.pipeline.syncOperations.addHandler(CollectingHandler(received: received))
        }.get()
        return try await CollectingConnection(channel: channel, received: received).run(body)
    }

    func openSecureConnection(inside: Inside, to target: String? = nil) async throws
        -> NIOHTTP2Handler.StreamMultiplexer
    {
        guard let multiplexer = try await openTunnel(inside: inside, trusting: reqlyRoot, to: target).multiplexer
        else {
            throw TestError.connectionClosed
        }
        return multiplexer
    }

    /// Opens a tunnel as `withSecureConnection` does: the app's connection, and the multiplexer for its streams on
    /// HTTP/2.
    func openTunnel(
        inside: Inside,
        trusting root: RootIdentity,
        to target: String?,
        handshakeWithConnect: Bool = false
    ) async throws -> (channel: any Channel, multiplexer: NIOHTTP2Handler.StreamMultiplexer?) {
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.trustRoots = .certificates([try NIOSSLCertificate(bytes: try root.certificateDER, format: .der)])
        configuration.applicationProtocols = inside == .http2 ? ["h2"] : ["http/1.1"]
        let tls = try NIOSSLContext(configuration: configuration)
        let target = target ?? origin.authority
        // The promise and the channel share an event loop, so the requester can fulfil it directly.
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        let ready = loop.makePromise(of: NIOHTTP2Handler.StreamMultiplexer?.self)
        let channel: any Channel
        do {
            channel = try await ClientBootstrap(group: loop)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandler(
                            TunnelRequester(
                                target: target, tls: tls, inside: inside, handshakeWithConnect: handshakeWithConnect,
                                ready: ready))
                    }
                }
                .connect(host: "127.0.0.1", port: proxyPort)
                .get()
        } catch {
            ready.fail(error)
            throw error
        }
        // A tunnel that never answers fails the test instead of holding up the whole run: `get()`
        // doesn't return when the test's time limit cancels the test.
        let timeout = loop.scheduleTask(in: .seconds(30)) {
            ready.fail(TestError.timedOut)
            channel.close(promise: nil)
        }
        ready.futureResult.whenComplete { _ in timeout.cancel() }
        return (channel, try await ready.futureResult.get())
    }
}

func withDecryptingHarness(
    trustTheWebsite: Bool = true,
    decrypt pattern: String = "127.0.0.1",
    http2Origin: Bool = false,
    clientCertificatesFrom clientRoot: RootIdentity? = nil,
    originCertificateHost: String = "127.0.0.1",
    originMaximumTLSVersion: TLSVersion? = nil,
    originStreamLimit: Int = 100,
    originResetLimit: Int = 200,
    proxyOnOneLoop: Bool = false,
    _ body: (DecryptingHarness) async throws -> Void
) async throws {
    allowEnoughOpenFiles()
    let origin = try await SecureOriginServer.start(
        http2: http2Origin, clientCertificatesFrom: clientRoot, certificateHost: originCertificateHost,
        maximumTLSVersion: originMaximumTLSVersion, streamLimit: originStreamLimit, resetLimit: originResetLimit)
    // On one loop, the apps' connections all share it, and with it the connections to each server. It's the
    // harness's own, as tests that shared one would wait on each other.
    let oneLoop = proxyOnOneLoop ? MultiThreadedEventLoopGroup(numberOfThreads: 1) : nil
    let proxy = ProxyServer(
        group: oneLoop ?? MultiThreadedEventLoopGroup.singleton,
        extraTrustedRoots: trustTheWebsite ? [try origin.root.certificateDER] : [])
    let log = EventLog(proxy.events)
    let reqlyRoot = try RootIdentity.create()
    let authority = try CertificateAuthority(root: reqlyRoot)
    proxy.setDecryption(authority: authority, hosts: [HostPattern(rawValue: pattern)!])
    let proxyPort = try await proxy.start(ProxyServer.Configuration(port: 0))
    do {
        try await body(
            DecryptingHarness(
                proxy: proxy, authority: authority, proxyPort: proxyPort, origin: origin, reqlyRoot: reqlyRoot,
                log: log, proxyLoop: oneLoop?.next()))
    } catch {
        await proxy.stop()
        await origin.stop()
        try? await oneLoop?.shutdownGracefully()
        throw error
    }
    await proxy.stop()
    await origin.stop()
    try? await oneLoop?.shutdownGracefully()
}

/// Sends one request on a new HTTP/2 stream.
func sendOverStream(
    _ multiplexer: NIOHTTP2Handler.StreamMultiplexer,
    _ method: HTTPMethod,
    _ path: String,
    authority: String,
    headers: HTTPHeaders = [:],
    body: String? = nil
) async throws -> TestResponse {
    let stream = try await multiplexer.createStreamChannel { stream in
        stream.eventLoop.makeCompletedFuture {
            try stream.pipeline.syncOperations.addHandler(HTTP2FramePayloadToHTTP1ClientCodec(httpProtocol: .https))
        }
    }.get()
    let wrapped = try await stream.eventLoop.submit {
        try NIOAsyncChannel<HTTPClientResponsePart, HTTPClientRequestPart>(wrappingChannelSynchronously: stream)
    }.get()
    return try await wrapped.executeThenClose { inbound, outbound in
        var conversation = HTTPConversation(inbound: inbound.makeAsyncIterator(), outbound: outbound)
        var all: HTTPHeaders = ["Host": authority]
        all.add(contentsOf: headers)
        return try await conversation.send(method, path, headers: all, body: body)
    }
}

/// Asks the proxy for a tunnel, then starts TLS and HTTP inside it, the way an app does.
final class TunnelRequester: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    private let ready: EventLoopPromise<NIOHTTP2Handler.StreamMultiplexer?>
    private let target: String
    private let tls: NIOSSLContext
    private let inside: DecryptingHarness.Inside
    private let handshakeWithConnect: Bool
    private var multiplexer: NIOHTTP2Handler.StreamMultiplexer?
    private var reply = ByteBuffer()
    private var done = false

    init(
        target: String,
        tls: NIOSSLContext,
        inside: DecryptingHarness.Inside,
        handshakeWithConnect: Bool = false,
        ready: EventLoopPromise<NIOHTTP2Handler.StreamMultiplexer?>
    ) {
        self.target = target
        self.tls = tls
        self.inside = inside
        self.handshakeWithConnect = handshakeWithConnect
        self.ready = ready
    }

    func channelActive(context: ChannelHandlerContext) {
        let request = ByteBuffer(string: "CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\r\n")
        guard handshakeWithConnect else {
            context.writeAndFlush(NIOAny(request), promise: nil)
            context.fireChannelActive()
            return
        }
        // Unflushed, it goes out with the handshake's first bytes, in one write.
        context.write(NIOAny(request), promise: nil)
        context.fireChannelActive()
        do {
            try addInside(context: context)
        } catch {
            done = true
            ready.fail(error)
            context.close(promise: nil)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var bytes = unwrapInboundIn(data)
        reply.writeBuffer(&bytes)
        guard !done, let end = reply.readableBytesView.firstRange(of: Array("\r\n\r\n".utf8)) else { return }
        done = true
        guard reply.readableBytesView.starts(with: Array("HTTP/1.1 200".utf8)) else {
            ready.fail(TestError.connectionClosed)
            context.close(promise: nil)
            return
        }
        do {
            if handshakeWithConnect {
                // What came after the answer is the server's side of the handshake.
                reply.moveReaderIndex(forwardBy: end.upperBound - reply.readableBytesView.startIndex)
                if reply.readableBytes > 0 {
                    context.fireChannelRead(wrapInboundOut(reply))
                }
            } else {
                try addInside(context: context)
            }
            context.pipeline.syncOperations.removeHandler(context: context, promise: nil)
            ready.succeed(multiplexer)
        } catch {
            ready.fail(error)
        }
    }

    /// Adds TLS, and what the app speaks inside it, after this handler. TLS starts its handshake
    /// as it's added.
    private func addInside(context: ChannelHandlerContext) throws {
        let pipeline = context.pipeline.syncOperations
        // To a name, the certificate Reqly makes has to be for it. Without one, for an
        // address, TLS checks the certificate against the address it connected to.
        let authority = Authority(target[...], defaultPort: 443)
        let name = authority.flatMap { $0.isIPAddress ? nil : $0.host }
        try pipeline.addHandler(NIOSSLClientHandler(context: tls, serverHostname: name))
        switch inside {
        case .http1:
            try pipeline.addHTTPClientHandlers()
        case .http2:
            multiplexer = try pipeline.configureHTTP2Pipeline(
                mode: .client, connectionConfiguration: .init(), streamConfiguration: .init()
            ) { $0.eventLoop.makeSucceededVoidFuture() }
        case .bytes:
            break
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if !done {
            done = true
            ready.fail(error)
        }
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !done {
            done = true
            ready.fail(TestError.connectionClosed)
        }
        context.fireChannelInactive()
    }
}

/// The test website over HTTPS, with a certificate for 127.0.0.1 from its own test root.
final class SecureOriginServer: Sendable {
    let port: Int
    let root: RootIdentity
    private let channel: any Channel
    private let accepted: Counter
    private let open: Counter
    private let windowIncrease: Counter
    private let endedForResets: Counter
    private let closes: Times

    final class Counter: Sendable {
        let value = Atomic<Int>(0)
    }

    final class Times: Sendable {
        let value = Mutex<[Date]>([])
    }

    var authority: String { "127.0.0.1:\(port)" }

    /// How many connections the website accepted.
    var connectionCount: Int { accepted.value.load(ordering: .relaxed) }

    /// How many of its connections are still open.
    var openConnectionCount: Int { open.value.load(ordering: .relaxed) }

    /// The most an app added at once to how much the website may send on an HTTP/2 connection.
    var largestConnectionWindowIncrease: Int { windowIncrease.value.load(ordering: .relaxed) }

    /// How many of its HTTP/2 connections it ended, with a GOAWAY, as the app reset more of their streams than it
    /// allows, whether or not a request was still on them.
    var connectionsEndedForResets: Int { endedForResets.value.load(ordering: .relaxed) }

    /// When each of its connections closed, in order, by its own clock as each did.
    var connectionCloseTimes: [Date] { closes.value.withLock { $0 } }

    private init(
        channel: any Channel, root: RootIdentity, accepted: Counter, open: Counter, windowIncrease: Counter,
        endedForResets: Counter, closes: Times
    ) {
        self.channel = channel
        self.root = root
        self.accepted = accepted
        self.open = open
        self.windowIncrease = windowIncrease
        self.endedForResets = endedForResets
        self.closes = closes
        self.port = channel.localAddress!.port!
    }

    /// - Parameters:
    ///   - http2: Whether the website offers HTTP/2 as well as HTTP/1.1.
    ///   - clientRoot: Asks apps for a client certificate, which this root must have issued.
    ///   - certificateHost: The host its certificate is for. It listens on 127.0.0.1 whatever it is.
    ///   - maximumTLSVersion: The newest TLS version it speaks, such as 1.2 for an older server.
    ///   - streamLimit: How many streams it lets an HTTP/2 connection have open at once.
    ///   - resetLimit: How many of an HTTP/2 connection's streams it lets the app reset within 30 seconds
    ///     before it closes the connection, as NIO's servers do past 200.
    static func start(
        http2: Bool = false, clientCertificatesFrom clientRoot: RootIdentity? = nil,
        certificateHost: String = "127.0.0.1", maximumTLSVersion: TLSVersion? = nil, streamLimit: Int = 100,
        resetLimit: Int = 200
    ) async throws -> SecureOriginServer {
        let root = try RootIdentity.create()
        let identity = try CertificateAuthority(root: root).identity(for: certificateHost)
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: try identity.certificateChain.map {
                .certificate(try NIOSSLCertificate(bytes: $0, format: .der))
            },
            privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(identity.privateKeyPEM.utf8), format: .pem))
        )
        configuration.applicationProtocols = http2 ? ["h2", "http/1.1"] : ["http/1.1"]
        configuration.maximumTLSVersion = maximumTLSVersion
        if let clientRoot {
            configuration.certificateVerification = .noHostnameVerification
            configuration.trustRoots = .certificates([
                try NIOSSLCertificate(bytes: try clientRoot.certificateDER, format: .der)
            ])
        }
        let tls = try NIOSSLContext(configuration: configuration)
        let http2Configuration = {
            var configuration = NIOHTTP2Handler.ConnectionConfiguration()
            configuration.initialSettings = nioDefaultSettings.map { setting in
                guard setting.parameter == .maxConcurrentStreams else { return setting }
                return HTTP2Setting(parameter: .maxConcurrentStreams, value: streamLimit)
            }
            return configuration
        }()
        let streamConfiguration = {
            var configuration = NIOHTTP2Handler.StreamConfiguration()
            configuration.streamResetFrameRateLimit.maximumCount = resetLimit
            return configuration
        }()
        let accepted = Counter()
        let open = Counter()
        let windowIncrease = Counter()
        let endedForResets = Counter()
        let closes = Times()
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                accepted.value.add(1, ordering: .relaxed)
                open.value.add(1, ordering: .relaxed)
                channel.closeFuture.whenComplete { _ in
                    closes.value.withLock { $0.append(Date()) }
                    open.value.subtract(1, ordering: .relaxed)
                }
                return channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    if clientRoot != nil {
                        try pipeline.addHandler(LingeringClose())
                    }
                    try pipeline.addHandler(Deafness())
                    try pipeline.addHandler(NIOSSLServerHandler(context: tls))
                    guard http2 else {
                        try pipeline.configureHTTPServerPipeline()
                        try pipeline.addHandler(OriginHandler())
                        return
                    }
                    try pipeline.addHandler(
                        ApplicationProtocolNegotiationHandler { result, channel in
                            channel.eventLoop.makeCompletedFuture {
                                let pipeline = channel.pipeline.syncOperations
                                if case .negotiated("h2") = result {
                                    try pipeline.addHandler(RawFrameWriter())
                                    _ = try pipeline.configureHTTP2Pipeline(
                                        mode: .server, connectionConfiguration: http2Configuration,
                                        streamConfiguration: streamConfiguration
                                    ) { stream in
                                        stream.eventLoop.makeCompletedFuture {
                                            try stream.pipeline.syncOperations.addHandlers([
                                                HTTP2FramePayloadToHTTP1ServerCodec(), OriginHandler(),
                                            ])
                                        }
                                    }
                                    try pipeline.addHandler(
                                        OriginConnectionWatcher(
                                            largestIncrease: windowIncrease, endedForResets: endedForResets))
                                } else {
                                    try pipeline.configureHTTPServerPipeline()
                                    try pipeline.addHandler(OriginHandler())
                                }
                            }
                        })
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        return SecureOriginServer(
            channel: channel, root: root, accepted: accepted, open: open, windowIncrease: windowIncrease,
            endedForResets: endedForResets, closes: closes)
    }

    func stop() async {
        try? await channel.close()
    }
}

/// Sits after an HTTP/2 connection's handler on the test website, and notes the most an app adds at once to how much
/// the website may send on the connection, and whether the handler ended the connection as the app reset more of its
/// streams than the website allows.
final class OriginConnectionWatcher: ChannelInboundHandler {
    typealias InboundIn = HTTP2Frame
    typealias InboundOut = HTTP2Frame

    private let largestIncrease: SecureOriginServer.Counter
    private let endedForResets: SecureOriginServer.Counter
    /// What the website does once the app answers a PING, if anything.
    var whenPingAnswered: (() -> Void)?
    /// What the website does once the app sends a GOAWAY, if anything.
    var whenGoAwayCame: (() -> Void)?

    init(largestIncrease: SecureOriginServer.Counter, endedForResets: SecureOriginServer.Counter) {
        self.largestIncrease = largestIncrease
        self.endedForResets = endedForResets
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if error is NIOHTTP2Errors.ExcessiveRSTFrames {
            endedForResets.value.add(1, ordering: .relaxed)
        }
        context.fireErrorCaught(error)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        if case .windowUpdate(let increment) = frame.payload, frame.streamID == .rootStream {
            largestIncrease.value.max(increment, ordering: .relaxed)
        } else if case .ping(_, ack: true) = frame.payload, let answered = whenPingAnswered {
            whenPingAnswered = nil
            answered()
        } else if case .goAway = frame.payload, let came = whenGoAwayCame {
            whenGoAwayCame = nil
            came()
        }
        context.fireChannelRead(data)
    }
}

/// Sits under the TLS handler of a connection to the test website, and once told to, drops what the app sends, as
/// a server that reads nothing more would leave it unread, though the connection still closes as the app's does.
final class Deafness: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    var isDeaf = false

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !isDeaf else { return }
        context.fireChannelRead(data)
    }
}

/// Sits under an HTTP/2 connection's handler on the test website, to send frames as that handler wouldn't.
final class RawFrameWriter: ChannelOutboundHandler {
    typealias OutboundIn = ByteBuffer

    private var context: ChannelHandlerContext?
    /// The streams whose requests wait for `sendHeadsThenGoAway(for:once:)`.
    private var waiting: [Int] = []

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
    }

    /// Sends an empty DATA frame for `stream`.
    func sendData(on stream: Int) {
        guard let context else { return }
        var frame = context.channel.allocator.buffer(capacity: 9)
        Self.write(type: 0, flags: 0, stream: stream, payload: [], to: &frame)
        context.writeAndFlush(NIOAny(frame), promise: nil)
    }

    /// Sends the head of a 200 on `stream`, with nothing after it, then an empty DATA frame for `other`, in one write.
    func sendHead(on stream: Int, thenDataOn other: Int) {
        guard let context else { return }
        var frames = context.channel.allocator.buffer(capacity: 19)
        // HEADERS that end the head, with ":status: 200", entry 8 of HPACK's own table.
        Self.write(type: 1, flags: 0x4, stream: stream, payload: [0x88], to: &frames)
        Self.write(type: 0, flags: 0, stream: other, payload: [], to: &frames)
        context.writeAndFlush(NIOAny(frames), promise: nil)
    }

    /// Sends an empty DATA frame that ends `stream`, then an empty DATA frame for `other`, in one write.
    func sendEnd(on stream: Int, thenDataOn other: Int) {
        guard let context else { return }
        var frames = context.channel.allocator.buffer(capacity: 18)
        Self.write(type: 0, flags: 0x1, stream: stream, payload: [], to: &frames)
        Self.write(type: 0, flags: 0, stream: other, payload: [], to: &frames)
        context.writeAndFlush(NIOAny(frames), promise: nil)
    }

    /// Sends a DATA frame with `text` that ends `stream`.
    func sendEnd(on stream: Int, with text: String) {
        guard let context else { return }
        var frame = context.channel.allocator.buffer(capacity: 9 + text.utf8.count)
        Self.write(type: 0, flags: 0x1, stream: stream, payload: Array(text.utf8), to: &frame)
        context.writeAndFlush(NIOAny(frame), promise: nil)
    }

    /// Sends a WINDOW_UPDATE for the connection that adds nothing, which HTTP/2 doesn't allow, then the head of a 204
    /// that ends `stream`, in one write.
    func sendWindowUpdateOfNothing(thenHeadOn stream: Int) {
        guard let context else { return }
        var frames = context.channel.allocator.buffer(capacity: 23)
        Self.write(type: 8, flags: 0, stream: 0, payload: [0, 0, 0, 0], to: &frames)
        // HEADERS that end the head and the stream, with ":status: 204", entry 9 of HPACK's own table.
        Self.write(type: 1, flags: 0x5, stream: stream, payload: [0x89], to: &frames)
        context.writeAndFlush(NIOAny(frames), promise: nil)
    }

    /// Notes a request on `stream`, and once `count` have come, sends the head of a 200 for each, with nothing
    /// after it, then a GOAWAY that says the server took none of them, all in one write, as a server may close a
    /// connection whose client resets more of its streams than it allows.
    func sendHeadsThenGoAway(for stream: Int, once count: Int) {
        waiting.append(stream)
        guard waiting.count == count, let context else { return }
        var frames = context.channel.allocator.buffer(capacity: 10 * count + 17)
        for stream in waiting {
            // HEADERS that end the head, with ":status: 200", entry 8 of HPACK's own table.
            Self.write(type: 1, flags: 0x4, stream: stream, payload: [0x88], to: &frames)
        }
        // The last stream the server took, none, and ENHANCE_YOUR_CALM.
        Self.write(type: 7, flags: 0, stream: 0, payload: [0, 0, 0, 0, 0, 0, 0, 0xb], to: &frames)
        context.writeAndFlush(NIOAny(frames), promise: nil)
    }

    private static func write(type: UInt8, flags: UInt8, stream: Int, payload: [UInt8], to buffer: inout ByteBuffer) {
        buffer.writeBytes([0, 0, UInt8(payload.count), type, flags])
        buffer.writeInteger(UInt32(stream))
        buffer.writeBytes(payload)
    }
}

/// Closes the way careful servers do: a full close becomes a half close, which sends FIN after
/// what was written, and the server reads and drops what the app still sends until the app
/// closes, or 2 seconds pass.
///
/// A server that turns a client certificate down sends an alert and closes. On TLS 1.3 Reqly's
/// side of the handshake is done by then, and its request is on the way, so the server would
/// close with the request unread, which sends RST instead of FIN. The Mac and Linux keep the
/// alert that arrived before the RST for Reqly to read; Windows drops it.
final class LingeringClose: ChannelDuplexHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private var lingering = false
    private var closePromise: EventLoopPromise<Void>?

    func close(context: ChannelHandlerContext, mode: CloseMode, promise: EventLoopPromise<Void>?) {
        guard mode == .all, !lingering, context.channel.isActive else {
            context.close(mode: mode, promise: promise)
            return
        }
        lingering = true
        closePromise = promise
        context.close(mode: .output, promise: nil)
        context.read()
        let loopContext = NIOLoopBound(context, eventLoop: context.eventLoop)
        context.eventLoop.scheduleTask(in: .seconds(2)) {
            loopContext.value.close(mode: .all, promise: nil)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !lingering else { return }
        context.fireChannelRead(data)
    }

    func channelInactive(context: ChannelHandlerContext) {
        closePromise?.succeed()
        closePromise = nil
        context.fireChannelInactive()
    }
}
