import CoreInterface
import Foundation
import Presentation
import ReqlyModel

/// What Settings › Connections and the status line say about Reqly's own connections: the
/// upstream proxy, the reverse proxies and the client certificates, in the Mac's words, with
/// Linux's where the Mac names the Mac or the Keychain.
enum ConnectionWords {
    // MARK: - The upstream proxy

    /// The Upstream Proxy row's subtitle: the proxy's address while it's in use, or "Off".
    static func upstreamProxy(_ state: ConnectionsState) -> String {
        guard state.upstreamProxy.isOn, let proxy = state.upstreamProxy.proxy else { return "Off" }
        return proxy.address
    }

    static let upstreamSwitch = "Use an Upstream Proxy"
    static let upstreamSwitchDetail =
        "For networks that reach the internet only through another proxy, as many offices do."
    /// What the Mac's fields say before you type, which rows can't show.
    static let upstreamProxyGroup =
        "The server is a host name or an address, such as proxy.example.com, and the port a number, such as 8080. "
        + "The user name and password are optional."
    static let reachDirectlyGroup =
        "Hosts such as intranet.example.com, *.corp.example.com, separated by commas. This computer is always "
        + "reached directly."
    static let localAddresses = "Addresses on the Local Network"
    static let localAddressesDetail = "Such as 192.168.1.20 and printer.local"
    static let upstreamFooter =
        "HTTPS, WebSocket and encrypted connections go through tunnels the proxy opens, and plain HTTP requests go to "
        + "it with their whole address. Reqly keeps the password in your keyring, or in a file only you can read."

    // MARK: - Reverse proxies

    static let reverseProxiesFooter =
        "Point an app that can't use a proxy at a local address, such as http://localhost:8080. Reqly sends its "
        + "requests on to the server and records them. Reverse proxies listen while Reqly captures, and only this "
        + "computer can reach them."
    static let noReverseProxies = "No reverse proxies yet. Add one with the Add Reverse Proxy button."
    static let reverseProxyGroup = "Such as port 8080, and a server such as https://api.example.com."
    static let keepRedirects = "Keep Redirects on This Address"
    static let keepRedirectsDetail =
        "Redirects to the server point back at localhost, so the app keeps going through Reqly."

    /// Where a reverse proxy sends requests, such as `https://api.example.com`, or what was typed
    /// while that isn't an address.
    static func server(of proxy: ReverseProxy) -> String {
        proxy.server?.url ?? proxy.serverURL
    }

    /// A reverse proxy's row, such as "localhost:8080 → https://api.example.com", and the same as
    /// screen readers hear it, with the arrow read as "to".
    static func reverseProxyTitle(_ proxy: ReverseProxy) -> (text: String, spoken: String) {
        let server = server(of: proxy)
        return ("\(proxy.localAddress) → \(server)", "\(proxy.localAddress) to \(server)")
    }

    /// A reverse proxy's status, as the Mac's row says it: "Off"; why it isn't listening; or,
    /// once on, "Listening" while Reqly captures, and "Listens once you start capturing" before.
    static func reverseProxyStatus(_ row: ConnectionsState.ReverseProxyRow, isCapturing: Bool) -> String {
        if !row.proxy.isOn {
            return "Off"
        }
        if let problem = row.problem {
            return problem
        }
        return isCapturing ? "Listening" : "Listens once you start capturing"
    }

    /// The reverse proxies that listen now: the ones that are on, and have no problem, while Reqly
    /// captures.
    static func listening(_ state: ConnectionsState, isCapturing: Bool) -> [ReverseProxy] {
        guard isCapturing else { return [] }
        return state.reverseProxies.filter { $0.proxy.isOn && $0.problem == nil }.map(\.proxy)
    }

    // MARK: - Client certificates

    static let certificatesFooter =
        "Reqly presents a certificate to the servers that ask apps to identify themselves, for the hosts you choose. "
        + "It keeps certificates and their private keys in your keyring, or in a file only you can read."
    static let noCertificates = "No client certificates yet. Add one with the Add Client Certificate button."
    static let certificateGroup =
        "Hosts such as api.example.com, *.example.com, separated by commas. A password only if the file is locked."
    static let certificateNote = "Choose a .p12 or .pfx file, or PEM files with the certificate and its private key."
    static let missingKey = "Reqly no longer has this certificate's key. Remove it and add it again."
    /// The suffixes of the files a client certificate comes in, for the file dialog.
    static let certificateSuffixes = ["p12", "pfx", "pem", "crt", "cer", "key"]

    /// What a certificate's row says under its hosts: who issued it and when it expires, or that
    /// it has, or that its key is gone. Whether that's a problem, which shows in red.
    static func certificateDetails(
        _ row: ConnectionsState.ClientCertificateRow, now: Date = Date(), locale: Locale = TimeLocale.current,
        timeZone: TimeZone = .current
    ) -> (text: String, isProblem: Bool) {
        if row.isMissing {
            return (missingKey, true)
        }
        let certificate = row.certificate
        let issuer = certificate.issuer.isEmpty ? nil : "Issued by \(certificate.issuer)"
        guard let expires = certificate.expires else { return (issuer ?? "", false) }
        let date = Format.date(expires, locale: locale, timeZone: timeZone)
        let hasExpired = certificate.hasExpired(at: now)
        let when = hasExpired ? "Expired on \(date)" : "Expires on \(date)"
        return ([issuer, when].compactMap { $0 }.joined(separator: " · "), hasExpired)
    }

    /// The chosen files' names, as the Certificate row shows them, or "None".
    static func files(_ files: [URL]) -> String {
        files.isEmpty ? "None" : files.map(\.lastPathComponent).joined(separator: ", ")
    }

    // MARK: - The status line

    /// The connections' notes, while Reqly captures, as the Mac's status bar has them: " · Via
    /// proxy.example.com:8080" while the upstream proxy is in use, and " · 1 reverse proxy" or
    /// " · 2 reverse proxies" for the ones that listen, each with its sentence.
    static func notes(_ state: ConnectionsState?, isCapturing: Bool) -> [StatusNote] {
        guard isCapturing, let state else { return [] }
        var notes: [StatusNote] = []
        if let proxy = state.activeUpstreamProxy {
            notes.append(
                StatusNote(
                    text: "Via \(proxy.address)",
                    sentence: "Traffic goes through the upstream proxy at \(proxy.address)."))
        }
        let listening = listening(state, isCapturing: isCapturing)
        if !listening.isEmpty {
            let count = listening.count == 1 ? "1 reverse proxy" : "\(listening.count) reverse proxies"
            let sentences = listening.map {
                "A reverse proxy on \($0.localAddress) sends requests to \(server(of: $0))."
            }
            notes.append(StatusNote(text: count, sentence: sentences.joined(separator: " ")))
        }
        return notes
    }

    // MARK: - Settings › General's port

    /// Why a port typed in Settings › General can't be used, before the session can say: Reqly's
    /// range, as the core checks it with the reverse proxies too.
    static func portProblem(_ text: String, ports: ClosedRange<Int>) -> String? {
        guard let number = Int(text.trimmingCharacters(in: .whitespaces)), ports.contains(number) else {
            return "Enter a port from \(ports.lowerBound) to \(ports.upperBound)."
        }
        return nil
    }
}
