import CertificateAuthority
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import ReqlyModel
import Synchronization
import Testing

@testable import ProxyEngine

/// Phones and tablets on the network: let in only once they're allowed, and offered Reqly's
/// setup page. The tests count connections from this Mac as a device's, so nothing listens on
/// the network.
@Suite(.timeLimit(.minutes(1))) struct DeviceTests {
    @Test func turnsDevicesAwayWhenNothingCanAllowThem() async throws {
        try await withHarness { harness in
            harness.proxy.treatLoopbackAsDevices(true)
            await #expect(throws: (any Error).self) {
                try await withProxyConnection(port: harness.proxyPort) { app in
                    try await app.send(.GET, "\(harness.originURL)/hello")
                }
            }
            // A device that isn't let in leaves no trace in the traffic.
            try await Task.sleep(for: .milliseconds(100))
            #expect(harness.log.events.isEmpty)
        }
    }

    @Test func waitsForTheDecision() async throws {
        try await withHarness { harness in
            harness.proxy.treatLoopbackAsDevices(true)
            let (decisions, decide) = AsyncStream.makeStream(of: Bool.self)
            let asked = Mutex<[ClientAddress]>([])
            harness.proxy.setDeviceAdmission { client in
                asked.withLock { $0.append(client) }
                for await decision in decisions {
                    return decision
                }
                return false
            }
            async let response = withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "\(harness.originURL)/hello")
            }
            // Nothing is read while the decision waits. How soon it's asked depends on how busy
            // the machine is, so the test waits for that rather than for a set time.
            try await waitUntil { asked.withLock { !$0.isEmpty } }
            try await Task.sleep(for: .milliseconds(100))
            #expect(harness.log.events.isEmpty)
            #expect(asked.withLock { $0.map(\.ip) } == ["127.0.0.1"])
            decide.yield(true)
            #expect(try await response.body == "hello")
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.first?.name == "connectionOpened")
        }
    }

    /// A connection alone asks nothing, as any computer on the network may probe the port: one
    /// that closes without a word, as `nc -z` does, or sends something that isn't HTTP, leaves
    /// nothing behind.
    @Test func asksOnlyOnceADeviceStartsARequest() async throws {
        try await withHarness { harness in
            harness.proxy.treatLoopbackAsDevices(true)
            let asked = Mutex<[ClientAddress]>([])
            harness.proxy.setDeviceAdmission { client in
                asked.withLock { $0.append(client) }
                return true
            }
            try await withRawConnection(port: harness.proxyPort) { _ in }
            // Such as TLS, straight to the port. Reqly closes it.
            let answer = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("\u{16}\u{03}\u{01}\u{02}\u{00}")
                return try await app.readToEnd()
            }
            #expect(answer.isEmpty)
            try await Task.sleep(for: .milliseconds(100))
            #expect(asked.withLock { $0.isEmpty })
            #expect(harness.log.events.isEmpty)

            // A request asks, even one that comes a few bytes at a time after an empty line, and
            // goes on as it came.
            let response = try await withRawConnection(port: harness.proxyPort) { app in
                try await app.send("\r\nGE")
                try await Task.sleep(for: .milliseconds(100))
                #expect(asked.withLock { $0.isEmpty })
                try await app.send(
                    "T \(harness.originURL)/hello HTTP/1.1\r\nHost: 127.0.0.1:\(harness.origin.port)\r\n\r\n")
                return try await app.read(through: "hello")
            }
            #expect(response.hasPrefix("HTTP/1.1 200"))
            #expect(asked.withLock { $0.map(\.ip) } == ["127.0.0.1"])
            let events = try await harness.log.wait { $0.contains(where: \.isResponseEnd) }
            #expect(events.first?.name == "connectionOpened")
            #expect(events.compactMap(\.requestHead).first?.url?.absoluteString == "\(harness.originURL)/hello")
        }
    }

    @Test func tellsARequestFromAProbe() {
        func starts(_ text: String) -> Bool? {
            DeviceAdmissionHandler.startsRequest(ByteBuffer(string: text).readableBytesView)
        }
        #expect(starts("CONNECT reqly.net:443 HTTP/1.1\r\n") == true)
        #expect(starts("GET ") == true)
        // Too little to tell yet.
        #expect(starts("") == nil)
        #expect(starts("GE") == nil)
        #expect(starts(" GET /") == false)
        #expect(starts("\u{16}\u{03}\u{01}") == false)
        #expect(starts("SSH-2.0-OpenSSH_9.6\r\n") == false)
        #expect(starts(String(repeating: "A", count: 33)) == false)
        // An empty line or two before a request, which HTTP asks a server to look past.
        #expect(starts("\r\nGET /") == true)
        #expect(starts("\r\n") == nil)
        #expect(starts("\r\n GET /") == false)
        #expect(starts(String(repeating: "\r\n", count: 5) + "GET /") == false)
        // What the device sent first may start partway into what's held.
        var held = ByteBuffer(string: "xx\nGET /")
        held.moveReaderIndex(forwardBy: 2)
        #expect(DeviceAdmissionHandler.startsRequest(held.readableBytesView) == true)
    }

    /// A device that's let in at once gets in, even though NIO sets its connection up on one
    /// event loop and makes it active from another, and busy loops hold that up. Asked any
    /// sooner, the answer would find the connection not yet active.
    @Test func letsInADeviceAllowedAtOnce() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
        let isBusy = Mutex(true)
        // Busy for 2 ms at a time. A scheduled task, unlike an immediate one, lets the loop
        // handle its connections in between.
        @Sendable func keepBusy(_ loop: any EventLoop) {
            loop.scheduleTask(in: .microseconds(100)) {
                let end = ContinuousClock.now + .milliseconds(2)
                while ContinuousClock.now < end {}
                if isBusy.withLock({ $0 }) {
                    keepBusy(loop)
                }
            }
        }
        for loop in group.makeIterator() {
            keepBusy(loop)
        }
        do {
            try await withHarness(group: group) { harness in
                harness.proxy.treatLoopbackAsDevices(true)
                harness.proxy.setDeviceAdmission { _ in true }
                // Connections take turns between the two loops, so half of them are set up on
                // the loop that didn't accept them.
                for _ in 0..<10 {
                    let response = try await withProxyConnection(port: harness.proxyPort) { app in
                        try await app.send(.GET, "\(harness.originURL)/hello")
                    }
                    #expect(response.body == "hello")
                }
            }
        } catch {
            isBusy.withLock { $0 = false }
            try await group.shutdownGracefully()
            throw error
        }
        isBusy.withLock { $0 = false }
        try await group.shutdownGracefully()
    }

    @Test func closesTheConnectionsOfDevicesThatArentAllowed() async throws {
        try await withHarness { harness in
            harness.proxy.treatLoopbackAsDevices(true)
            harness.proxy.setDeviceAdmission { _ in false }
            await #expect(throws: (any Error).self) {
                try await withProxyConnection(port: harness.proxyPort) { app in
                    try await app.send(.GET, "\(harness.originURL)/hello")
                }
            }
            try await Task.sleep(for: .milliseconds(100))
            #expect(harness.log.events.isEmpty)
        }
    }

    @Test func offersReqlysCertificate() async throws {
        try await withDecryptingHarness { harness in
            let (page, certificate) = try await withProxyConnection(port: harness.proxyPort) { app in
                let page = try await app.send(
                    .GET, "/", headers: ["Host": "192.168.1.125:9090", "User-Agent": "Mozilla/5.0 (Linux; Android 16)"])
                let certificate = try await app.send(.GET, "/reqly-ca.crt", headers: ["Host": "192.168.1.125:9090"])
                return (page, certificate)
            }
            #expect(page.body.contains(#"href="/reqly-ca.crt""#))
            #expect(page.body.contains(harness.reqlyRoot.name))
            // An Android device gets its own steps first.
            let android = try #require(page.body.range(of: "<h2>Android</h2>"))
            let iPhone = try #require(page.body.range(of: "<h2>iPhone and iPad</h2>"))
            #expect(android.lowerBound < iPhone.lowerBound)
            // Its note links to how your own app's debug builds can trust the certificate.
            #expect(
                page.body.contains(
                    #"Debug builds of your own apps can: see <a href="https://reqly.net/docs/android-apps/">reqly.net/docs/android-apps</a>.</p>"#
                ))

            #expect(certificate.status == 200)
            #expect(certificate.headers["Content-Type"] == ["application/x-x509-ca-cert"])
            #expect(certificate.data == Data(try harness.reqlyRoot.certificateDER))
        }
    }

    @Test func servesTheSetupPageThroughTheProxyToo() async throws {
        try await withHarness { harness in
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "http://127.0.0.1:\(harness.proxyPort)/")
            }
            #expect(response.status == 200)
            #expect(response.body.contains("Set up this device"))
            // Before HTTPS is set up, the Android note still says how your own apps can opt in.
            #expect(response.body.contains(#"<a href="https://reqly.net/docs/android-apps/">"#))
            #expect(!harness.log.events.contains { $0.requestHead != nil })
        }
    }

    @Test func keepsWhatTheHostHeaderSaysOutOfThePage() async throws {
        try await withHarness { harness in
            let response = try await withProxyConnection(port: harness.proxyPort) { app in
                try await app.send(.GET, "/", headers: ["Host": "<script>alert(1)</script>"])
            }
            #expect(!response.body.contains("<script>"))
            #expect(response.body.contains("this \(ThisComputer.name)'s address"))
        }
    }

    @Test func knowsTheMacsOwnAddresses() throws {
        let engine = EngineContext(continuation: AsyncStream.makeStream(of: ProxyEvent.self).continuation)
        engine.listenPort = 9090
        #expect(engine.isLoop(Authority(host: "127.0.0.1", port: 9090)))
        #expect(!engine.isLoop(Authority(host: "127.0.0.1", port: 9091)))
        #expect(!engine.isLoop(Authority(host: "203.0.113.24", port: 9090)))
        // A request to the Mac's address on a network, on Reqly's port, would come back to Reqly.
        let networkAddresses = try System.enumerateDevices().compactMap { $0.address?.ipAddress }
            .filter { !ClientAddress(ip: $0, port: 0).isLoopback }
        for address in networkAddresses {
            #expect(engine.isLoop(Authority(host: address, port: 9090)))
        }
    }
}
