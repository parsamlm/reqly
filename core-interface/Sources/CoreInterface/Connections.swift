import Capture
import Foundation
import Presentation
import ProxyEngine
import ReqlyModel

/// How Reqly's own connections go, as Settings edit them: through an upstream proxy, from reverse
/// proxies, and with client certificates. They're kept in the same file the Mac keeps them in,
/// with the proxy's password and the certificates' private keys in a file only your user can read.
struct ConnectionsBook {
    private(set) var contents = ConnectionsFile.Contents()
    /// Certificates whose private keys are gone from the secrets file.
    private(set) var missing: Set<UUID> = []
    /// Why the settings couldn't be read or saved, if they couldn't.
    private(set) var problem: String?
    /// Why the secrets couldn't be read as the settings last opened, if they couldn't: until they
    /// open again and read them, a certificate may show as missing its key though it's kept.
    private var secretsProblem: String?
    private var identities: [UUID: ClientIdentity] = [:]
    private var file: URL?
    private var secretFile: (any SecretStorage)?
    private var secrets: [String: Data] = [:]

    static let passwordName = "Reqly Upstream Proxy/password"

    static func keyName(_ id: UUID) -> String {
        "Reqly Client Certificate/\(id.uuidString)"
    }

    /// Opens the settings at `url`, with the secrets `secretFile` keeps, which `loaded` holds when
    /// they were read already, as off the actor while a keyring asks to be unlocked.
    mutating func open(
        _ url: URL, secrets secretFile: any SecretStorage, loaded: Result<[String: Data], any Error>? = nil
    ) {
        file = url
        self.secretFile = secretFile
        #if os(Linux)
            // Linux opens them again as Settings › Connections shows after a reading that failed,
            // as when your keyring stayed locked, so a certificate whose key it reads now isn't
            // missing any more. Windows and the Mac open them once.
            missing = []
            identities = [:]
        #endif
        let read = ConnectionsFile.load(from: url)
        contents = read.contents
        problem = read.problem
        secretsProblem = nil
        do {
            secrets = try (loaded ?? Result { try secretFile.load() }).get()
        } catch {
            secrets = [:]
            secretsProblem = "Reqly couldn't read the passwords and keys it keeps. \(error.localizedDescription)"
            problem = secretsProblem
        }
        // Keys of certificates no longer listed, such as one removed while its key couldn't be
        // read, go with the next save.
        let listed = Set(contents.clientCertificates.map { Self.keyName($0.id) } + [Self.passwordName])
        secrets = secrets.filter { listed.contains($0.key) }
        if var proxy = contents.upstreamProxy, proxy.username != nil, let password = secrets[Self.passwordName] {
            proxy.password = String(decoding: password, as: UTF8.self)
            contents.upstreamProxy = proxy
        }
        for certificate in contents.clientCertificates {
            guard let data = secrets[Self.keyName(certificate.id)],
                let identity = try? ClientIdentity(serialized: data, hosts: certificate.hosts)
            else {
                missing.insert(certificate.id)
                continue
            }
            identities[certificate.id] = identity
        }
    }

    /// The proxy traffic goes through now, if any.
    var activeUpstreamProxy: UpstreamProxy? {
        contents.usesUpstreamProxy ? contents.upstreamProxy : nil
    }

    /// The certificates to present, in the order of the list: the first one for a host is the one presented.
    var activeIdentities: [ClientIdentity] {
        contents.clientCertificates.filter(\.isOn).compactMap { identities[$0.id] }
    }

    // MARK: The upstream proxy

    mutating func setUpstreamProxy(_ proxy: UpstreamProxy?, isOn: Bool) {
        contents.upstreamProxy = proxy
        contents.usesUpstreamProxy = isOn && proxy != nil
        if let password = proxy?.password, proxy?.username != nil, !password.isEmpty {
            secrets[Self.passwordName] = Data(password.utf8)
        } else {
            secrets[Self.passwordName] = nil
        }
        save()
        // The session keeps the secrets next, off its actor, so that a password that couldn't be
        // kept is the problem that shows.
    }

    // MARK: Reverse proxies

    /// Adds a reverse proxy, or changes the one with the same ID.
    mutating func saveReverseProxy(_ proxy: ReverseProxy) {
        if let index = contents.reverseProxies.firstIndex(where: { $0.id == proxy.id }) {
            contents.reverseProxies[index] = proxy
        } else {
            contents.reverseProxies.append(proxy)
        }
        save()
    }

    mutating func removeReverseProxy(_ id: UUID) {
        contents.reverseProxies.removeAll { $0.id == id }
        save()
    }

    mutating func setReverseProxy(_ id: UUID, isOn: Bool) {
        guard let index = contents.reverseProxies.firstIndex(where: { $0.id == id }) else { return }
        contents.reverseProxies[index].isOn = isOn
        save()
    }

    // MARK: Client certificates

    /// A certificate for `identity`, with its private key among the secrets to keep, which the
    /// session keeps next, then calls ``add(_:with:isKept:)``; or `nil` when the key can't be
    /// written down, and the problem says why.
    mutating func keep(_ identity: ClientIdentity) -> ClientCertificate? {
        let certificate = ClientCertificate(
            hosts: identity.hosts, name: identity.name, issuer: identity.issuer, expires: identity.expires)
        do {
            secrets[Self.keyName(certificate.id)] = try identity.serialized
        } catch {
            problem = "Reqly couldn't keep the certificate. \(error.localizedDescription)"
            return nil
        }
        return certificate
    }

    /// Adds a certificate ``keep(_:)`` gave, switched on, last in the list, once its key is kept;
    /// one whose key couldn't be kept isn't added.
    mutating func add(_ certificate: ClientCertificate, with identity: ClientIdentity, isKept: Bool) {
        guard isKept else {
            secrets[Self.keyName(certificate.id)] = nil
            return
        }
        identities[certificate.id] = identity
        contents.clientCertificates.append(certificate)
        save()
    }

    mutating func setHosts(_ hosts: [HostPattern], of id: UUID) {
        guard let index = contents.clientCertificates.firstIndex(where: { $0.id == id }) else { return }
        contents.clientCertificates[index].hosts = hosts
        identities[id]?.hosts = hosts
        save()
    }

    mutating func setClientCertificate(_ id: UUID, isOn: Bool) {
        guard let index = contents.clientCertificates.firstIndex(where: { $0.id == id }) else { return }
        contents.clientCertificates[index].isOn = isOn
        save()
    }

    mutating func removeClientCertificate(_ id: UUID) {
        contents.clientCertificates.removeAll { $0.id == id }
        identities[id] = nil
        missing.remove(id)
        secrets[Self.keyName(id)] = nil
        save()
        // The session keeps the secrets without its key next, off its actor.
    }

    // MARK: Saving

    private mutating func save() {
        guard let file else { return }
        var saved = contents
        saved.upstreamProxy?.password = nil
        do {
            try ConnectionsFile.save(saved, to: file)
            problem = nil
            #if os(Linux)
                // The secrets still weren't read: Linux opens the connections again for them as
                // Settings › Connections shows, and the banner says so till then.
                problem = secretsProblem
            #endif
        } catch {
            problem = ConnectionsFile.saveProblem(error)
        }
    }

    /// The secrets as changes left them, and where to keep them, which may wait for you to unlock
    /// your keyring, so the session keeps them off its actor.
    var secretsToSave: (storage: any SecretStorage, secrets: [String: Data])? {
        secretFile.map { ($0, secrets) }
    }

    /// The secrets were kept, or `problem` says why they couldn't be. Whether they were.
    @discardableResult
    mutating func secretsSaved(problem error: String?, failure: String) -> Bool {
        guard let error else { return true }
        problem = "\(failure) \(error)"
        return false
    }

    /// The settings as Settings show them, with why each reverse proxy that's on isn't listening.
    func state(reverseProxyProblems: [UUID: String]) -> ConnectionsState {
        ConnectionsState(
            upstreamProxy: UpstreamProxyDraft(contents.upstreamProxy, isOn: contents.usesUpstreamProxy),
            activeUpstreamProxy: activeUpstreamProxy,
            reverseProxies: contents.reverseProxies.map {
                ConnectionsState.ReverseProxyRow(proxy: $0, problem: $0.isOn ? reverseProxyProblems[$0.id] : nil)
            },
            clientCertificates: contents.clientCertificates.map {
                ConnectionsState.ClientCertificateRow(certificate: $0, isMissing: missing.contains($0.id))
            },
            problem: problem, secretsUnread: secretsProblem != nil)
    }
}

/// How Reqly's own connections go, as Settings show them.
public struct ConnectionsState: Sendable, Equatable {
    /// A reverse proxy in the list.
    public struct ReverseProxyRow: Sendable, Equatable {
        public var proxy: ReverseProxy
        /// Why it isn't listening, while Reqly captures.
        public var problem: String?

        public init(proxy: ReverseProxy, problem: String? = nil) {
            self.proxy = proxy
            self.problem = problem
        }
    }

    /// A client certificate in the list. Its private key stays in the core.
    public struct ClientCertificateRow: Sendable, Equatable {
        public var certificate: ClientCertificate
        /// Its private key is gone, so it can't be presented.
        public var isMissing: Bool

        public init(certificate: ClientCertificate, isMissing: Bool) {
            self.certificate = certificate
            self.isMissing = isMissing
        }
    }

    /// The upstream proxy as it's saved, whether or not it's in use.
    public var upstreamProxy: UpstreamProxyDraft
    /// The proxy traffic goes through now.
    public var activeUpstreamProxy: UpstreamProxy?
    public var reverseProxies: [ReverseProxyRow]
    /// In the order they're tried: the first one for a host is the one presented.
    public var clientCertificates: [ClientCertificateRow]
    public var problem: String?
    /// Whether the secrets couldn't be read as the connections last opened, as when your keyring
    /// stayed locked, so a certificate may show as missing its key though it's kept, until they
    /// open again. Not a problem saving them, which opening again would lose.
    public var secretsUnread: Bool

    public init(
        upstreamProxy: UpstreamProxyDraft, activeUpstreamProxy: UpstreamProxy? = nil, reverseProxies: [ReverseProxyRow],
        clientCertificates: [ClientCertificateRow], problem: String? = nil, secretsUnread: Bool = false
    ) {
        self.upstreamProxy = upstreamProxy
        self.activeUpstreamProxy = activeUpstreamProxy
        self.reverseProxies = reverseProxies
        self.clientCertificates = clientCertificates
        self.problem = problem
        self.secretsUnread = secretsUnread
    }
}

/// A reverse proxy as its editor edits it, with its port as typed.
public struct ReverseProxyDraft: Sendable, Equatable {
    public var id: UUID
    public var isOn: Bool
    public var port: String
    public var serverURL: String
    public var rewritesRedirects: Bool

    public init(id: UUID, isOn: Bool, port: String, serverURL: String, rewritesRedirects: Bool) {
        self.id = id
        self.isOn = isOn
        self.port = port
        self.serverURL = serverURL
        self.rewritesRedirects = rewritesRedirects
    }

    public init(_ proxy: ReverseProxy) {
        self.init(
            id: proxy.id, isOn: proxy.isOn, port: String(proxy.localPort), serverURL: proxy.serverURL,
            rewritesRedirects: proxy.rewritesRedirects)
    }

    /// The proxy to save, with the port it has while the one typed isn't a number.
    func proxy(keeping old: ReverseProxy?) -> ReverseProxy {
        ReverseProxy(
            id: id, isOn: isOn, localPort: Int(port.trimmingCharacters(in: .whitespaces)) ?? old?.localPort ?? 0,
            serverURL: serverURL, rewritesRedirects: rewritesRedirects)
    }
}
