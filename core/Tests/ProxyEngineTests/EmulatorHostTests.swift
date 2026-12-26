import Foundation
import NIOCore
import NIOHTTP1
import NIOHTTP2
import NIOPosix
import NIOSSL
import ReqlyModel
import Testing
import X509

@testable import ProxyEngine

/// An Android emulator's apps reach the computer at 10.0.2.2, such as React Native's Metro on
/// port 8081, and the emulator's connections reach Reqly from the computer itself. Reqly sends
/// those requests to this computer, and shows them as the app asked, for 10.0.2.2. The tests'
/// servers listen on 127.0.0.1, where an emulator's 10.0.2.2 goes.
@Suite(.timeLimit(.minutes(1))) struct EmulatorHostTests {
    @Test func sendsPlainHTTPToThisComputer() async throws {
        try await withHarness { harness in
            let port = harness.origin.port
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "http://10.0.2.2:\(port)/host", headers: ["Host": "10.0.2.2:\(port)"])
            }
            #expect(response.status == 200)
            // The server hears the name the app asked for.
            #expect(response.body == "10.0.2.2:\(port)")
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            let request = try #require(events.compactMap(\.requestHead).first)
            #expect(request.host == "10.0.2.2")
            #expect(request.port == port)
            #expect(events.compactMap(\.serverAddress) == ["127.0.0.1:\(port)"])
        }
    }

    @Test func opensTunnelsToThisComputer() async throws {
        try await withHarness { harness in
            let port = harness.origin.port
            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT 10.0.2.2:\(port) HTTP/1.1\r\nHost: 10.0.2.2:\(port)\r\n\r\n")
                let opened = try await app.read(through: "\r\n\r\n")
                try await app.send("GET /hello HTTP/1.1\r\nHost: 10.0.2.2:\(port)\r\nConnection: close\r\n\r\n")
                return opened + (try await app.readToEnd())
            }
            #expect(reply.hasPrefix("HTTP/1.1 200"))
            #expect(reply.hasSuffix("hello"))
            let events = try await harness.log.wait { $0.contains(where: \.isTunnelOpened) }
            let request = try #require(events.compactMap(\.requestHead).first)
            #expect(request.method == "CONNECT")
            #expect(request.host == "10.0.2.2")
            #expect(events.compactMap(\.serverAddress) == ["127.0.0.1:\(port)"])
        }
    }

    @Test(arguments: [false, true]) func decryptsTunnelsToThisComputer(http2: Bool) async throws {
        try await withDecryptingHarness(decrypt: "10.0.2.2", http2Origin: http2) { harness in
            let target = "10.0.2.2:\(harness.origin.port)"
            let (response, certificate) = try await sendThroughDecryptedTunnel(
                to: target, http2: http2, harness: harness)
            #expect(response.status == 200)
            #expect(response.body == "hello")
            // Reqly's certificate is for the address the app asked for.
            let der = try #require(certificate)
            let names = try #require(try Certificate(derEncoded: der).extensions.subjectAlternativeNames)
            let addresses = names.compactMap { name -> [UInt8]? in
                if case .ipAddress(let address) = name { Array(address.bytes) } else { nil }
            }
            #expect(names.count == 1)
            #expect(addresses == [[10, 0, 2, 2]])

            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.failure).isEmpty)
            let request = try #require(events.compactMap(\.requestHead).first)
            #expect(request.scheme == "https")
            #expect(request.host == "10.0.2.2")
            #expect(request.version == (http2 ? "HTTP/2" : "HTTP/1.1"))
            #expect(events.compactMap(\.serverAddress) == ["127.0.0.1:\(harness.origin.port)"])
            #expect(events.compactMap(\.serverProtocol) == [http2 ? "HTTP/2" : "HTTP/1.1"])
        }
    }

    /// Reqly sends a decrypted request for 10.0.2.2 to 127.0.0.1, so the server's certificate has
    /// to be for 127.0.0.1, as the site's troubleshooting page says: one only for 10.0.2.2, or for
    /// localhost, isn't for the address Reqly connected to.
    @Test(arguments: ["10.0.2.2", "localhost"]) func checksTheServersCertificateFor127_0_0_1(
        certificateHost: String
    ) async throws {
        try await withDecryptingHarness(decrypt: "10.0.2.2", originCertificateHost: certificateHost) { harness in
            let (response, _) = try await sendThroughDecryptedTunnel(
                to: "10.0.2.2:\(harness.origin.port)", http2: false, readsCertificate: false, harness: harness)
            #expect(response.status == 502)
            let events = try await harness.log.wait { $0.contains { $0.failure != nil } }
            #expect(
                events.compactMap(\.failure) == [
                    .serverCertificateInvalid("The certificate the server sent isn't for this host.")
                ])
            #expect(events.compactMap(\.requestHead).first?.host == "10.0.2.2")
        }
    }

    @Test func switchesToWebSocketWithThisComputer() async throws {
        let server = try await EchoingWebSocketServer.start()
        defer { Task { await server.stop() } }
        try await withHarness { harness in
            let authority = "10.0.2.2:\(server.port)"
            try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send(
                    "GET http://\(authority)/live HTTP/1.1\r\nHost: \(authority)\r\nUpgrade: websocket\r\n"
                        + "Connection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
                        + "Sec-WebSocket-Version: 13\r\n\r\n")
                #expect(try await app.read(through: "\r\n\r\n").hasPrefix("HTTP/1.1 101"))
                try await app.send(bytes: frame(0x1, Array("hello".utf8)))
                _ = try await harness.log.wait { $0.compactMap(\.webSocketMessage).count == 2 }
            }
            let events = try await harness.log.wait { $0.contains { $0.name == "tunnelClosed" } }
            #expect(events.compactMap(\.webSocketMessage).map(\.text) == ["hello", "hello"])
            #expect(events.compactMap(\.requestHead).first?.host == "10.0.2.2")
            #expect(events.compactMap(\.serverAddress) == ["127.0.0.1:\(server.port)"])
        }
    }

    /// 10.0.2.2 on Reqly's own ports is Reqly, as 127.0.0.1 on them is: its setup page, or a loop.
    @Test func knowsItselfAt10_0_2_2() async throws {
        try await withHarness { harness in
            let reversePort = try await freePort()
            await harness.proxy.setReverseProxies([ReverseProxy(localPort: reversePort, serverURL: harness.originURL)])
            let page = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(
                    .GET, "http://10.0.2.2:\(harness.proxyPort)/", headers: ["Host": "10.0.2.2:\(harness.proxyPort)"])
            }
            #expect(page.status == 200)
            #expect(page.body.contains("Set up this device"))
            #expect(page.body.contains("<code>10.0.2.2</code> and port <code>\(harness.proxyPort)</code>"))
            // Reqly's own page, not a request it sent on to itself.
            #expect(!harness.log.events.contains { $0.requestHead != nil })
            // A loop closes the connection, so each gets one of its own.
            let again = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.POST, "http://10.0.2.2:\(harness.proxyPort)/", body: "again")
            }
            #expect(again.status == 508)
            // A reverse proxy's port has no setup page, so a GET there is a loop too.
            for (method, host) in [(HTTPMethod.POST, "10.0.2.2"), (.GET, "10.0.2.2"), (.GET, "127.0.0.1")] {
                let body = method == .POST ? "again" : nil
                let reverse = try await withProxyConnection(port: harness.proxyPort) { app in
                    try await app.send(method, "http://\(host):\(reversePort)/echo", body: body)
                }
                #expect(reverse.status == 508, "\(method) \(host)")
            }
            let tunnel = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT 10.0.2.2:\(harness.proxyPort) HTTP/1.1\r\n\r\n")
                return try await app.readToEnd()
            }
            #expect(tunnel.hasPrefix("HTTP/1.1 508"))
            let events = try await harness.log.wait { $0.compactMap(\.failure).count == 5 }
            #expect(events.compactMap(\.failure) == Array(repeating: .loopDetected, count: 5))
        }
    }

    /// With an upstream proxy, requests for 10.0.2.2 from this computer go straight to it, as
    /// requests for this computer do, and a tunnel there stays open when the proxy changes.
    @Test func leavesTheUpstreamProxyOutOfIt() async throws {
        let upstream = try await TestUpstreamProxy.start()
        defer { Task { await upstream.stop() } }
        try await withHarness { harness in
            let proxy = UpstreamProxy(host: "127.0.0.1", port: upstream.port, bypassesLocalAddresses: false)
            harness.proxy.setUpstreamProxy(proxy)
            let port = harness.origin.port
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "http://10.0.2.2:\(port)/hello")
            }
            #expect(response.body == "hello")

            let reply = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("CONNECT 10.0.2.2:\(port) HTTP/1.1\r\n\r\n")
                let opened = try await app.read(through: "\r\n\r\n")
                // The proxy changes while the tunnel is open. A tunnel that now goes another way
                // closes, and this one goes the same way.
                harness.proxy.setUpstreamProxy(nil)
                harness.proxy.setUpstreamProxy(proxy)
                try await Task.sleep(for: .milliseconds(100))
                try await app.send("GET /hello HTTP/1.1\r\nHost: 10.0.2.2:\(port)\r\nConnection: close\r\n\r\n")
                return opened + (try await app.readToEnd())
            }
            #expect(reply.hasPrefix("HTTP/1.1 200"))
            #expect(reply.hasSuffix("hello"))
            #expect(upstream.requests.isEmpty)
            let events = try await harness.log.wait { $0.contains(where: \.isTunnelOpened) }
            #expect(events.compactMap(\.upstreamProxy).isEmpty)
        }
    }

    /// Reqly is an app on this computer too, so what it sends itself, such as Resend of an
    /// emulator's request, goes to this computer for 10.0.2.2, and never through the upstream
    /// proxy, which answers itself, so nothing reaches for 10.0.2.2 on the network.
    @Test func sendsItsOwnRequestsToThisComputer() async throws {
        let upstream = try await TestUpstreamProxy.start()
        defer { Task { await upstream.stop() } }
        try await withHarness { harness in
            harness.proxy.setUpstreamProxy(
                UpstreamProxy(host: "127.0.0.1", port: upstream.port, bypassesLocalAddresses: false))
            let port = harness.origin.port
            let ids = harness.proxy.send(
                OutgoingRequest(method: "GET", url: try #require(URL(string: "http://10.0.2.2:\(port)/host"))))
            let events = try await harness.log.wait { events in
                events.contains { if case .connectionClosed(ids.connection, _) = $0 { true } else { false } }
            }
            #expect(events.compactMap(\.failure).isEmpty)
            let request = try #require(events.compactMap(\.requestHead).first)
            #expect(request.host == "10.0.2.2")
            #expect(request.headers["Host"] == "10.0.2.2:\(port)")
            #expect(events.compactMap(\.responseData).reduce(Data(), +) == Data("10.0.2.2:\(port)".utf8))
            #expect(events.compactMap(\.serverAddress) == ["127.0.0.1:\(port)"])
            #expect(events.compactMap(\.upstreamProxy).isEmpty)
            #expect(upstream.requests.isEmpty)
        }
    }

    /// A reverse proxy listens only on this computer, so its apps are all on it, and one to
    /// 10.0.2.2 reaches this computer, never through the upstream proxy, which answers itself,
    /// so nothing reaches for 10.0.2.2 on the network.
    @Test func sendsReverseProxiesToThisComputer() async throws {
        let upstream = try await TestUpstreamProxy.start()
        defer { Task { await upstream.stop() } }
        try await withHarness { harness in
            harness.proxy.setUpstreamProxy(
                UpstreamProxy(host: "127.0.0.1", port: upstream.port, bypassesLocalAddresses: false))
            let port = try await freePort()
            let server = "http://10.0.2.2:\(harness.origin.port)"
            let problems = await harness.proxy.setReverseProxies([ReverseProxy(localPort: port, serverURL: server)])
            #expect(problems.isEmpty)
            let response = try await withProxyConnection(port: port) { app in
                try await app.send(.GET, "/host", headers: ["Host": "localhost:\(port)"])
            }
            #expect(response.status == 200)
            // The server hears the name the reverse proxy has for it.
            #expect(response.body == "10.0.2.2:\(harness.origin.port)")
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            let request = try #require(events.compactMap(\.requestHead).first)
            #expect(request.url?.absoluteString == "\(server)/host")
            #expect(events.compactMap(\.serverAddress) == ["127.0.0.1:\(harness.origin.port)"])
            #expect(events.compactMap(\.upstreamProxy).isEmpty)
            #expect(upstream.requests.isEmpty)
        }
    }

    /// A device on the network has 10.0.2.2 as any other address: here it goes to the upstream
    /// proxy, which answers itself, so nothing reaches for 10.0.2.2 on the network.
    @Test func leavesDevicesAlone() async throws {
        let upstream = try await TestUpstreamProxy.start()
        defer { Task { await upstream.stop() } }
        try await withHarness { harness in
            harness.proxy.treatLoopbackAsDevices(true)
            harness.proxy.setDeviceAdmission { _ in true }
            harness.proxy.setUpstreamProxy(
                UpstreamProxy(host: "127.0.0.1", port: upstream.port, bypassesLocalAddresses: false))
            let hello = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "http://10.0.2.2:\(harness.origin.port)/hello")
            }
            // Not Reqly's setup page: 10.0.2.2 isn't Reqly for a device.
            let own = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "http://10.0.2.2:\(harness.proxyPort)/")
            }
            #expect(hello.body == "via upstream: GET http://10.0.2.2:\(harness.origin.port)/hello HTTP/1.1")
            #expect(own.body == "via upstream: GET http://10.0.2.2:\(harness.proxyPort)/ HTTP/1.1")
        }
    }

    @Test func meansThisComputerOnlyForAppsOnIt() {
        let emulators = Authority(host: "10.0.2.2", port: 8081)
        #expect(emulators.reached(fromThisComputer: true) == Authority(host: "127.0.0.1", port: 8081))
        #expect(emulators.reached(fromThisComputer: false) == emulators)
        // Only the address itself: a name goes where it leads, so a server at 10.0.2.2 on the
        // network can still be called by its name.
        let named = Authority(host: "server.example.com", port: 8081)
        for other in [Authority(host: "10.0.2.3", port: 8081), Authority(host: "10.0.3.2", port: 8081), named] {
            #expect(other.reached(fromThisComputer: true) == other)
        }
        let engine = EngineContext(continuation: AsyncStream.makeStream(of: ProxyEvent.self).continuation)
        let proxy = UpstreamProxy(host: "proxy.example.com", port: 3128, bypassesLocalAddresses: false)
        engine.setUpstreamProxy(proxy)
        #expect(ServerPath(to: emulators, needsTunnel: true, fromThisComputer: true, engine: engine) == .thisComputer)
        #expect(ServerPath(to: emulators, needsTunnel: true, fromThisComputer: false, engine: engine) == .tunnel(proxy))
        #expect(ServerPath(to: named, needsTunnel: true, fromThisComputer: true, engine: engine) == .tunnel(proxy))
    }

    /// Asks Reqly for a tunnel to `target`, an IP address, and sends GET /hello in it over
    /// HTTP/1.1 or HTTP/2, as an app in an emulator does. TLS checks a certificate for an
    /// address against the address it connected to, which is the proxy's, so this app checks
    /// Reqly's certificate only for its root, and returns it to be checked for the address. With
    /// `readsCertificate` false, as for an error Reqly may close the connection after, it returns
    /// none.
    private func sendThroughDecryptedTunnel(
        to target: String, http2: Bool, readsCertificate: Bool = true, harness: DecryptingHarness
    ) async throws -> (response: TestResponse, certificate: [UInt8]?) {
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.trustRoots = .certificates([
            try NIOSSLCertificate(bytes: try harness.reqlyRoot.certificateDER, format: .der)
        ])
        configuration.certificateVerification = .noHostnameVerification
        configuration.applicationProtocols = http2 ? ["h2"] : ["http/1.1"]
        let tls = try NIOSSLContext(configuration: configuration)
        let loop = MultiThreadedEventLoopGroup.singleton.next()
        let ready = loop.makePromise(of: NIOHTTP2Handler.StreamMultiplexer?.self)
        let channel = try await ClientBootstrap(group: loop)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(
                        TunnelRequester(target: target, tls: tls, inside: http2 ? .http2 : .http1, ready: ready))
                }
            }
            .connect(host: "127.0.0.1", port: harness.proxyPort)
            .get()
        let timeout = loop.scheduleTask(in: .seconds(30)) {
            ready.fail(TestError.timedOut)
            channel.close(promise: nil)
        }
        ready.futureResult.whenComplete { _ in timeout.cancel() }
        let multiplexer = try await ready.futureResult.get()
        defer { channel.close(promise: nil) }
        // Once the handshake is done, while the connection is open.
        @Sendable func certificate() async throws -> [UInt8]? {
            guard readsCertificate else { return nil }
            let der = try await loop.submit {
                try channel.pipeline.syncOperations.handler(type: NIOSSLClientHandler.self).peerCertificate?
                    .toDERBytes()
            }.get()
            let found: [UInt8] = try #require(der)
            return found
        }
        if let multiplexer {
            let response = try await sendOverStream(multiplexer, .GET, "/hello", authority: target)
            return (response, try await certificate())
        }
        let wrapped = try await loop.submit {
            try NIOAsyncChannel<HTTPClientResponsePart, HTTPClientRequestPart>(wrappingChannelSynchronously: channel)
        }.get()
        return try await wrapped.executeThenClose { inbound, outbound in
            var conversation = HTTPConversation(inbound: inbound.makeAsyncIterator(), outbound: outbound)
            let response = try await conversation.send(.GET, "/hello", headers: ["Host": target])
            return (response, try await certificate())
        }
    }
}
