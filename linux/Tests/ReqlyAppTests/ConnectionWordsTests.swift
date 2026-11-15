import CoreInterface
import Foundation
import Presentation
import ReqlyModel
import Testing

@testable import ReqlyApp

/// What Settings › Connections and the status line say about Reqly's own connections, without a
/// window.
@Suite struct ConnectionWordsTests {
    static let english = Locale(identifier: "en_US")
    static let utc = TimeZone(identifier: "UTC")!

    static func state(
        upstream: UpstreamProxy? = nil, isOn: Bool = false, reverse: [ConnectionsState.ReverseProxyRow] = [],
        certificates: [ConnectionsState.ClientCertificateRow] = [], problem: String? = nil
    ) -> ConnectionsState {
        ConnectionsState(
            upstreamProxy: UpstreamProxyDraft(upstream, isOn: isOn), activeUpstreamProxy: isOn ? upstream : nil,
            reverseProxies: reverse, clientCertificates: certificates, problem: problem)
    }

    static let proxy = UpstreamProxy(host: "proxy.example.com", port: 8080)
    static let api = ReverseProxy(localPort: 8080, serverURL: "https://api.example.com/v2")
    static let staging = ReverseProxy(localPort: 8081, serverURL: "staging.weatherly.dev")

    /// The Upstream Proxy row says the proxy's address while it's in use, else "Off".
    @Test func saysWhereTheUpstreamProxyIs() {
        #expect(ConnectionWords.upstreamProxy(Self.state()) == "Off")
        #expect(ConnectionWords.upstreamProxy(Self.state(upstream: Self.proxy)) == "Off")
        #expect(ConnectionWords.upstreamProxy(Self.state(upstream: Self.proxy, isOn: true)) == "proxy.example.com:8080")
        let six = UpstreamProxy(host: "::1", port: 3128)
        #expect(ConnectionWords.upstreamProxy(Self.state(upstream: six, isOn: true)) == "[::1]:3128")
    }

    /// A reverse proxy's row: where it sends requests, the arrow read as "to", and its status, as
    /// the Mac's row says it.
    @Test func saysEachReverseProxysStatus() {
        let title = ConnectionWords.reverseProxyTitle(Self.api)
        #expect(title.text == "localhost:8080 → https://api.example.com")
        #expect(title.spoken == "localhost:8080 to https://api.example.com")
        let typed = ReverseProxy(localPort: 9000, serverURL: "ftp://files")
        #expect(ConnectionWords.reverseProxyTitle(typed).text == "localhost:9000 → ftp://files")

        var row = ConnectionsState.ReverseProxyRow(proxy: Self.api)
        #expect(ConnectionWords.reverseProxyStatus(row, isCapturing: false) == "Listens once you start capturing")
        #expect(ConnectionWords.reverseProxyStatus(row, isCapturing: true) == "Listening")
        row.problem = "Port 8080 is in use by another app or reverse proxy."
        #expect(
            ConnectionWords.reverseProxyStatus(row, isCapturing: true)
                == "Port 8080 is in use by another app or reverse proxy.")
        row.proxy.isOn = false
        #expect(ConnectionWords.reverseProxyStatus(row, isCapturing: true) == "Off")
    }

    /// A certificate's details: who issued it and when it expires, in red once it has, or that its
    /// key is gone, in Windows' words, as Linux keeps keys as Windows does.
    @Test func saysWhenACertificateExpires() {
        let expires = Date(timeIntervalSince1970: 1_798_761_600)  // 2027-01-01
        let certificate = ClientCertificate(
            hosts: [HostPattern(rawValue: "api.bank.dev")!], name: "Weatherly Staging", issuer: "Weatherly CA",
            expires: expires)
        let row = ConnectionsState.ClientCertificateRow(certificate: certificate, isMissing: false)
        let before = ConnectionWords.certificateDetails(
            row, now: expires.addingTimeInterval(-60), locale: Self.english, timeZone: Self.utc)
        #expect(before.text == "Issued by Weatherly CA · Expires on Jan 1, 2027" && !before.isProblem)
        let after = ConnectionWords.certificateDetails(
            row, now: expires.addingTimeInterval(60), locale: Self.english, timeZone: Self.utc)
        #expect(after.text == "Issued by Weatherly CA · Expired on Jan 1, 2027" && after.isProblem)

        var unnamed = certificate
        unnamed.issuer = ""
        unnamed.expires = nil
        let plain = ConnectionWords.certificateDetails(.init(certificate: unnamed, isMissing: false))
        #expect(plain.text.isEmpty && !plain.isProblem)
        let missing = ConnectionWords.certificateDetails(.init(certificate: certificate, isMissing: true))
        #expect(missing.text == "Reqly no longer has this certificate's key. Remove it and add it again.")
        #expect(missing.isProblem)
        #expect(ConnectionWords.files([]) == "None")
        #expect(
            ConnectionWords.files([URL(filePath: "/tmp/client.pem"), URL(filePath: "/tmp/client.key")])
                == "client.pem, client.key")
    }

    /// Linux's words where the Mac names the Mac or the Keychain.
    @Test func namesThisComputerAndTheKeyring() {
        let words = [
            ConnectionWords.upstreamFooter, ConnectionWords.reachDirectlyGroup, ConnectionWords.reverseProxiesFooter,
            ConnectionWords.certificatesFooter, ConnectionWords.certificateNote, ConnectionWords.missingKey,
        ]
        #expect(!words.contains { $0.contains("Mac") || $0.contains("Keychain") })
        #expect(
            ConnectionWords.upstreamFooter.hasSuffix(
                "Reqly keeps the password in your keyring, or in a file only you can read."))
        #expect(ConnectionWords.reachDirectlyGroup.hasSuffix("This computer is always reached directly."))
        #expect(
            ConnectionWords.certificateNote
                == "Choose a .p12 or .pfx file, or PEM files with the certificate and its private key.")
    }

    /// The status line's notes, only while Reqly captures: the upstream proxy in use, then the
    /// reverse proxies that listen, with the Mac's sentences.
    @Test func notesTheConnectionsInTheStatusLine() {
        let reverse = [
            ConnectionsState.ReverseProxyRow(proxy: Self.api),
            ConnectionsState.ReverseProxyRow(proxy: Self.staging, problem: "Port 8081 is the port Reqly's proxy uses."),
        ]
        let state = Self.state(upstream: Self.proxy, isOn: true, reverse: reverse)
        #expect(ConnectionWords.notes(state, isCapturing: false).isEmpty)
        #expect(ConnectionWords.notes(nil, isCapturing: true).isEmpty)
        #expect(
            ConnectionWords.notes(state, isCapturing: true) == [
                StatusNote(
                    text: "Via proxy.example.com:8080",
                    sentence: "Traffic goes through the upstream proxy at proxy.example.com:8080."),
                StatusNote(
                    text: "1 reverse proxy",
                    sentence: "A reverse proxy on localhost:8080 sends requests to https://api.example.com."),
            ])
        let two = Self.state(reverse: [.init(proxy: Self.api), .init(proxy: Self.staging)])
        #expect(
            ConnectionWords.notes(two, isCapturing: true) == [
                StatusNote(
                    text: "2 reverse proxies",
                    sentence: "A reverse proxy on localhost:8080 sends requests to https://api.example.com. A reverse "
                        + "proxy on localhost:8081 sends requests to https://staging.weatherly.dev.")
            ])
        var off = Self.api
        off.isOn = false
        #expect(ConnectionWords.notes(Self.state(reverse: [.init(proxy: off)]), isCapturing: true).isEmpty)
        let line = StatusLine(status: "Capturing on port 9090", notes: ConnectionWords.notes(state, isCapturing: true))
        #expect(line.text == "Capturing on port 9090 · Via proxy.example.com:8080 · 1 reverse proxy")
    }

    /// Settings › General's port, before the session can say whether a reverse proxy uses it.
    @Test func checksThePortsRange() {
        let ports = 1024...65535
        #expect(ConnectionWords.portProblem("9090", ports: ports) == nil)
        #expect(ConnectionWords.portProblem(" 65535 ", ports: ports) == nil)
        for typed in ["", "80", "1023", "65536", "90a", "-1"] {
            #expect(ConnectionWords.portProblem(typed, ports: ports) == "Enter a port from 1024 to 65535.")
        }
    }
}
