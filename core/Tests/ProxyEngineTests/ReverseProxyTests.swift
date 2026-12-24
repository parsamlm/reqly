import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import ReqlyModel
import Testing

@testable import ProxyEngine

/// Reverse proxies: a local port that sends every request on to one server, for apps that
/// can't use a proxy.
@Suite(.timeLimit(.minutes(1))) struct ReverseProxyTests {
    @Test func sendsEachRequestToItsServer() async throws {
        try await withHarness { harness in
            let port = try await freePort()
            let problems = await harness.proxy.setReverseProxies([
                ReverseProxy(localPort: port, serverURL: harness.originURL)
            ])
            #expect(problems.isEmpty)
            let response = try await withProxyConnection(port: port) { app in
                try await app.send(.GET, "/host", headers: ["Host": "localhost:\(port)"])
            }
            // The server hears its own name, not the reverse proxy's.
            #expect(response.body == "127.0.0.1:\(harness.origin.port)")
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.reverseProxy) == ["localhost:\(port)"])
            let request = try #require(events.compactMap(\.requestHead).first)
            #expect(request.url?.absoluteString == "\(harness.originURL)/host")
            // The app is found by the port it connected to.
            let opened = events.compactMap { event -> ClientAddress? in
                if case .connectionOpened(_, let client, _) = event { client } else { nil }
            }
            #expect(opened.first?.localPort == port)
        }
    }

    @Test func pointsRedirectsBackAtItself() async throws {
        try await withHarness { harness in
            let port = try await freePort()
            await harness.proxy.setReverseProxies([ReverseProxy(localPort: port, serverURL: harness.originURL)])
            let response = try await withProxyConnection(port: port) { app in
                try await app.send(.GET, "/redirect", headers: ["Host": "localhost:\(port)"])
            }
            #expect(response.status == 302)
            #expect(response.headers["Location"] == ["http://localhost:\(port)/hello?from=redirect"])

            // Unless it's asked not to.
            await harness.proxy.setReverseProxies([
                ReverseProxy(localPort: port, serverURL: harness.originURL, rewritesRedirects: false)
            ])
            let untouched = try await withProxyConnection(port: port) { app in
                try await app.send(.GET, "/redirect", headers: ["Host": "localhost:\(port)"])
            }
            #expect(untouched.headers["Location"] == ["\(harness.originURL)/hello?from=redirect"])
        }
    }

    @Test func reachesHTTPSServers() async throws {
        try await withDecryptingHarness(http2Origin: true) { harness in
            let port = try await freePort()
            await harness.proxy.setReverseProxies([
                ReverseProxy(localPort: port, serverURL: "https://\(harness.origin.authority)")
            ])
            let response = try await withProxyConnection(port: port) { app in
                try await app.send(.GET, "/version", headers: ["Host": "localhost:\(port)"])
            }
            // Plain HTTP from the app, and HTTP/2 over TLS to the server.
            #expect(response.body == "HTTP/2.0")
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.compactMap(\.requestHead).first?.scheme == "https")
            #expect(events.compactMap(\.failure).isEmpty)
        }
    }

    @Test func saysWhyItCantListen() async throws {
        try await withHarness { harness in
            let taken = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .bind(host: "127.0.0.1", port: 0).get()
            defer { taken.close(promise: nil) }
            let takenPort = taken.localAddress!.port!
            let free = try await freePort()
            let busy = ReverseProxy(localPort: takenPort, serverURL: harness.originURL)
            let twice = ReverseProxy(localPort: free, serverURL: harness.originURL)
            let again = ReverseProxy(localPort: free, serverURL: harness.originURL)
            let ours = ReverseProxy(localPort: harness.proxyPort, serverURL: harness.originURL)
            let nowhere = ReverseProxy(localPort: try await freePort(), serverURL: "ftp://example.com")
            let off = ReverseProxy(isOn: false, localPort: takenPort, serverURL: harness.originURL)
            let problems = await harness.proxy.setReverseProxies([busy, twice, again, ours, nowhere, off])
            #expect(problems[busy.id] == .portInUse(takenPort))
            #expect(problems[twice.id] == nil)
            #expect(problems[again.id] == .portInUse(free))
            #expect(problems[ours.id] == .proxyPort(harness.proxyPort))
            #expect(problems[nowhere.id] == .invalidServer)
            #expect(problems[off.id] == nil)
        }
    }

    /// A port the system keeps for administrators isn't one in use. Linux says so in the editor's
    /// words; the Mac and Windows still call it in use.
    @Test func saysWhenTheSystemKeepsThePortForAdministrators() async throws {
        let port = 999
        let probe: (any Channel)?
        do {
            probe = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .bind(host: "127.0.0.1", port: port).get()
        } catch {
            probe = nil
            #if os(Linux)
                // Where anyone may use the port but something already listens on it, Linux doesn't
                // refuse it either: it's in use.
                guard let refusal = error as? IOError, Sockets.isPortRefused(refusal) else { return }
            #endif
        }
        // Run by an administrator, or where anyone may use the port, nothing refuses it.
        if let probe {
            try await probe.close()
            return
        }
        try await withHarness { harness in
            let low = ReverseProxy(localPort: port, serverURL: harness.originURL)
            let problems = await harness.proxy.setReverseProxies([low])
            #if os(Linux)
                #expect(problems[low.id] == .notAllowed(port))
            #else
                #expect(problems[low.id] == .portInUse(port))
            #endif
        }
    }

    @Test func tellsARefusedPortFromOneInUseOnLinux() {
        #if os(Linux)
            #expect(Sockets.isPortRefused(IOError(errnoCode: EACCES, reason: "bind")))
            #expect(!Sockets.isPortRefused(IOError(errnoCode: EADDRINUSE, reason: "bind")))
        #elseif !os(Windows)
            #expect(!Sockets.isPortRefused(IOError(errnoCode: EACCES, reason: "bind")))
        #endif
        let refused = ProxyServer.ReverseProxyProblem.notAllowed(80)
        #expect(
            refused.message(lowestPort: 1024)
                == "Linux lets only administrators use ports below 1024. Choose 1024 or above.")
        // Refused for some other reason, it says only that.
        #expect(refused.message(lowestPort: 80) == "Reqly isn't allowed to listen on port 80.")
        #expect(refused.message == "Reqly isn't allowed to listen on port 80.")
        // A port in use is in use wherever it is.
        #expect(
            ProxyServer.ReverseProxyProblem.portInUse(80).message(lowestPort: 1024)
                == "Port 80 is in use by another app or reverse proxy.")
    }

    /// A port a reverse proxy listened on, in use only for a moment once it let go, is waited for,
    /// as the proxy's own is.
    @Test func waitsForAPortInUseForAMoment() async throws {
        try await withHarness { harness in
            let port = try await freePort()
            let proxy = ReverseProxy(localPort: port, serverURL: harness.originURL)
            #expect(await harness.proxy.setReverseProxies([proxy]).isEmpty)
            #expect(await harness.proxy.setReverseProxies([]).isEmpty)
            let holder = try await holdPort(port)
            let refused = PortsRefused()
            // Long enough for this test to let go of the port, however busy the computer is.
            await harness.proxy.waitForPortsInUse(.seconds(10), telling: refused.tell)
            async let problems = harness.proxy.setReverseProxies([proxy])
            try await refused.wait(for: port)
            try await holder.close()
            #expect(await problems.isEmpty)
            let response = try await withProxyConnection(port: port) { app in
                try await app.send(.GET, "/hello", headers: ["Host": "localhost:\(port)"])
            }
            #expect(response.body == "hello")
        }
    }

    /// A port another app has, which no reverse proxy listened on, isn't waited for: every change
    /// would wait for it again.
    @Test func saysAtOnceThatAnotherAppsPortIsInUse() async throws {
        try await withHarness { harness in
            let port = try await freePort()
            let holder = try await holdPort(port)
            defer { holder.close(promise: nil) }
            let refused = PortsRefused()
            await harness.proxy.waitForPortsInUse(.seconds(30), telling: refused.tell)
            let proxy = ReverseProxy(localPort: port, serverURL: harness.originURL)
            #expect(await harness.proxy.setReverseProxies([proxy]) == [proxy.id: .portInUse(port)])
            #expect(refused.count(of: port) == 0)
        }
    }

    /// A port a reverse proxy listened on, which another app has taken since, is waited for once,
    /// and then said to be in use at once.
    @Test func waitsOnceForAPortAnotherAppTookSince() async throws {
        try await withHarness { harness in
            let proxy = ReverseProxy(localPort: try await freePort(), serverURL: harness.originURL)
            #expect(await harness.proxy.setReverseProxies([proxy]).isEmpty)
            #expect(await harness.proxy.setReverseProxies([]).isEmpty)
            let holder = try await holdPort(proxy.localPort)
            defer { holder.close(promise: nil) }
            let refused = PortsRefused()
            await harness.proxy.waitForPortsInUse(.milliseconds(100), telling: refused.tell)
            let inUse: [ReverseProxy.ID: ProxyServer.ReverseProxyProblem] = [proxy.id: .portInUse(proxy.localPort)]
            #expect(await harness.proxy.setReverseProxies([proxy]) == inUse)
            let waited = refused.count(of: proxy.localPort)
            #expect(waited > 0)
            #expect(await harness.proxy.setReverseProxies([proxy]) == inUse)
            #expect(refused.count(of: proxy.localPort) == waited)
        }
    }

    /// A change that comes while another waits for a port in use takes its turn after it, so the
    /// last change is what listens, and the problems are its own.
    @Test func listensAsTheLastOfOverlappingChangesSays() async throws {
        try await withHarness { harness in
            let busy = ReverseProxy(localPort: try await freePort(), serverURL: harness.originURL)
            let earlier = ReverseProxy(localPort: try await freePort(), serverURL: harness.originURL)
            let later = ReverseProxy(localPort: try await freePort(), serverURL: harness.originURL)
            // Once a reverse proxy's, so it's waited for, and then another app's.
            #expect(await harness.proxy.setReverseProxies([busy]).isEmpty)
            #expect(await harness.proxy.setReverseProxies([]).isEmpty)
            let holder = try await holdPort(busy.localPort)
            defer { holder.close(promise: nil) }
            let refused = PortsRefused()
            await harness.proxy.waitForPortsInUse(.seconds(1), telling: refused.tell)
            // The first change waits on the busy port while the second comes.
            async let first = harness.proxy.setReverseProxies([busy, earlier])
            try await refused.wait(for: busy.localPort)
            #expect(await harness.proxy.setReverseProxies([later]).isEmpty)
            _ = await first
            #expect(await harness.proxy.reverseProxyProblems.isEmpty)
            await #expect(throws: (any Error).self) {
                try await withProxyConnection(port: earlier.localPort) { app in
                    try await app.send(.GET, "/hello")
                }
            }
            let response = try await withProxyConnection(port: later.localPort) { app in
                try await app.send(.GET, "/hello", headers: ["Host": "localhost:\(later.localPort)"])
            }
            #expect(response.body == "hello")
        }
    }

    /// The proxy stopping while a change waits for a port in use leaves nothing listening.
    @Test func listensOnNothingWhenItStopsDuringAChange() async throws {
        try await withHarness { harness in
            let busy = ReverseProxy(localPort: try await freePort(), serverURL: harness.originURL)
            let opened = ReverseProxy(localPort: try await freePort(), serverURL: harness.originURL)
            #expect(await harness.proxy.setReverseProxies([busy]).isEmpty)
            #expect(await harness.proxy.setReverseProxies([]).isEmpty)
            let holder = try await holdPort(busy.localPort)
            defer { holder.close(promise: nil) }
            let refused = PortsRefused()
            await harness.proxy.waitForPortsInUse(.seconds(1), telling: refused.tell)
            // The change waits on the busy port while the proxy stops.
            async let changed = harness.proxy.setReverseProxies([busy, opened])
            try await refused.wait(for: busy.localPort)
            await harness.proxy.stop()
            _ = await changed
            #expect(await harness.proxy.reverseProxyProblems.isEmpty)
            await #expect(throws: (any Error).self) {
                try await withProxyConnection(port: opened.localPort) { app in
                    try await app.send(.GET, "/hello")
                }
            }
        }
    }

    @Test func stopsListeningWithTheProxy() async throws {
        let port = try await freePort()
        try await withHarness { harness in
            await harness.proxy.setReverseProxies([ReverseProxy(localPort: port, serverURL: harness.originURL)])
            await harness.proxy.stop()
            await #expect(throws: (any Error).self) {
                try await withProxyConnection(port: port) { app in
                    try await app.send(.GET, "/hello")
                }
            }
            // And starts again with it.
            _ = try await harness.proxy.start(ProxyServer.Configuration(port: 0))
            let response = try await withProxyConnection(port: port) { app in
                try await app.send(.GET, "/hello", headers: ["Host": "localhost:\(port)"])
            }
            #expect(response.body == "hello")
        }
    }

    @Test func refusesToSendRequestsToItself() async throws {
        try await withHarness { harness in
            let port = try await freePort()
            await harness.proxy.setReverseProxies([ReverseProxy(localPort: port, serverURL: "http://localhost:\(port)")]
            )
            let response = try await withProxyConnection(port: port) { app in
                try await app.send(.GET, "/hello", headers: ["Host": "localhost:\(port)"])
            }
            #expect(response.status == 508)
        }
    }

    @Test func readsItsServer() {
        let server = ReverseProxy(localPort: 8080, serverURL: " https://API.weatherly.dev/v2 ").server
        #expect(server == ReverseProxy.Server("https://api.weatherly.dev"))
        #expect(server?.port == 443)
        #expect(server?.hostHeader == "api.weatherly.dev")
        #expect(ReverseProxy.Server("http://localhost:3000")?.hostHeader == "localhost:3000")
        #expect(ReverseProxy.Server("staging.weatherly.dev")?.url == "https://staging.weatherly.dev")
        #expect(ReverseProxy.Server("ftp://example.com") == nil)
        #expect(ReverseProxy(localPort: 8080, serverURL: "").server == nil)
    }
}
