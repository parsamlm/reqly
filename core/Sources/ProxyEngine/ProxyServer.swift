import CertificateAuthority
import Foundation
import NIOCore
import NIOPosix
import ReqlyModel

/// Reqly's HTTP proxy. Apps send their traffic here while capturing is on; the server relays
/// it to the real servers and reports what it sees through `events`.
public actor ProxyServer {
    public struct Configuration: Sendable, Hashable {
        /// The address to listen on. Only the Mac itself can reach 127.0.0.1; devices on the
        /// network reach 0.0.0.0, once ``ProxyServer/setDeviceAdmission(_:)`` lets them in.
        public var host: String
        /// The port to listen on. Use 0 to let the system pick a free port.
        public var port: Int

        public init(host: String = "127.0.0.1", port: Int = 9090) {
            self.host = host
            self.port = port
        }
    }

    public enum ServerError: Error, Equatable {
        case alreadyRunning
        /// Another app already listens on this port.
        case portInUse(Int)
    }

    /// Why a reverse proxy isn't listening.
    public enum ReverseProxyProblem: Error, Hashable, Sendable {
        /// Another app, or another reverse proxy, already listens on the port.
        case portInUse(Int)
        /// The system doesn't let Reqly listen on the port, as Linux keeps the ones below
        /// `ip_unprivileged_port_start` for administrators.
        case notAllowed(Int)
        /// The port is the proxy's own.
        case proxyPort(Int)
        /// Its server isn't an http or https address.
        case invalidServer

        public var message: String { message(lowestPort: 1) }

        /// What it says on a system that lets only administrators use ports below `lowestPort`,
        /// which is why the system refuses one of those.
        public func message(lowestPort: Int) -> String {
            switch self {
            case .portInUse(let port): "Port \(port) is in use by another app or reverse proxy."
            case .notAllowed(let port) where port < lowestPort: Self.belowLowestPort(lowestPort)
            case .notAllowed(let port): "Reqly isn't allowed to listen on port \(port)."
            case .proxyPort(let port): "Port \(port) is the port Reqly's proxy uses."
            case .invalidServer: "The server must be an address that starts with http:// or https://."
            }
        }

        /// Why a reverse proxy can't use a port below `lowestPort`, on Linux, where only
        /// administrators may. The reverse proxy's editor says it as you type the port, too.
        public static func belowLowestPort(_ lowestPort: Int) -> String {
            let floor = String(lowestPort)
            return "Linux lets only administrators use ports below \(floor). Choose \(floor) or above."
        }
    }

    /// Everything the server relays, in order for each exchange. One consumer reads it for the
    /// server's whole life, across starts and stops.
    public nonisolated let events: AsyncStream<ProxyEvent>

    private let engine: EngineContext
    private let group: any EventLoopGroup
    private var listener: (any Channel)?
    private var listeningHost = "127.0.0.1"
    private var reverseProxies: [ReverseProxy] = []
    /// The reverse proxies' listeners, on this Mac's IPv4 and IPv6 loopback addresses.
    private var reverseListeners: [any Channel] = []
    /// The addresses the reverse proxies have listened on, until one is found in use for longer
    /// than a moment. One Reqly let go of may be in use for a moment, so a listener waits for it,
    /// but not for one another app has: each change opens every reverse proxy again, and would
    /// wait for it each time.
    private var reverseAddressesHeld: Set<String> = []
    /// The latest change to what the server listens on: see ``inTurn(_:)``.
    private var lastChange: Task<Void, Never>?
    /// For tests: how many changes to what the server listens on have been asked for, so a test
    /// knows when one waits its turn.
    private(set) var changesAsked = 0
    /// How long a listener waits for a port in use, as it may be only for a moment.
    private var momentInUse = Sockets.momentInUse
    /// For tests: told each time a listener finds its port in use and waits.
    private var portRefused: (@Sendable (Int) -> Void)?
    /// For tests: awaited as a move that couldn't listen where it was to go goes back.
    private var goingBack: (@Sendable () async -> Void)?
    /// Why reverse proxies that are on aren't listening.
    public private(set) var reverseProxyProblems: [ReverseProxy.ID: ReverseProxyProblem] = [:]

    /// - Parameter extraTrustedRoots: Root certificates, in DER, to trust when checking servers, on
    ///   top of the ones the Mac trusts. Tests use it for their own HTTPS servers.
    public init(group: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton, extraTrustedRoots: [[UInt8]] = []) {
        let (events, continuation) = AsyncStream.makeStream(of: ProxyEvent.self)
        self.events = events
        self.engine = EngineContext(continuation: continuation, extraTrustedRoots: extraTrustedRoots)
        self.group = group
    }

    /// Decrypts connections to the hosts that `hosts` decrypts, with certificates from
    /// `authority`. Without an authority nothing is decrypted. Open tunnels that the change
    /// affects close, so apps reconnect the new way.
    public nonisolated func setDecryption(authority: CertificateAuthority?, hosts: DecryptedHosts) {
        engine.setDecryption(authority: authority, hosts: hosts)
    }

    /// Decrypts connections to hosts that match any of `hosts`.
    public nonisolated func setDecryption(authority: CertificateAuthority?, hosts: [HostPattern]) {
        setDecryption(authority: authority, hosts: DecryptedHosts(hosts))
    }

    /// The rules for traffic from now on. Exchanges already on their way keep the rules they
    /// started with.
    public nonisolated func setRules(_ rules: RuleSet) {
        engine.setRules(rules)
    }

    /// Lets an exchange held at a breakpoint go on, or stops it. An exchange that isn't held,
    /// for example because its app went away, is left alone.
    public nonisolated func decide(_ exchange: ExchangeID, _ decision: PausedDecision) {
        engine.decide(exchange, decision)
    }

    /// Decides whether a device on the network may send its traffic through Reqly, once for
    /// each connection, when the device starts a request on it. A connection that closes or
    /// sends something else first asks nothing. Nothing from the device goes further until it's
    /// decided. Without a decider, devices are turned away.
    public nonisolated func setDeviceAdmission(_ admit: (@Sendable (ClientAddress) async -> Bool)?) {
        engine.deviceAdmission = admit
    }

    /// Sends connections to servers through `proxy` from now on, or straight to them without
    /// one. Open tunnels that now go another way close, so apps reconnect.
    public nonisolated func setUpstreamProxy(_ proxy: UpstreamProxy?) {
        engine.setUpstreamProxy(proxy)
    }

    /// Presents these client certificates to the servers they're for, from now on.
    public nonisolated func setClientIdentities(_ identities: [ClientIdentity]) {
        engine.setClientIdentities(identities)
    }

    /// Listens on each reverse proxy that's on, while the server runs, and returns why any
    /// that are on can't.
    @discardableResult
    public func setReverseProxies(_ proxies: [ReverseProxy]) async -> [ReverseProxy.ID: ReverseProxyProblem] {
        let problems = try? await inTurn { await self.applyReverseProxies(proxies) }
        return problems ?? reverseProxyProblems
    }

    private func applyReverseProxies(_ proxies: [ReverseProxy]) async -> [ReverseProxy.ID: ReverseProxyProblem] {
        reverseProxies = proxies
        if listener != nil {
            await openReverseProxies()
        }
        return reverseProxyProblems
    }

    /// Runs `change`, to what the server listens on, once the changes before it are done: one at a
    /// time, as a port in use keeps a change waiting for a moment, and another in that moment
    /// would find the server half changed, and mix its listeners and problems with this one's,
    /// stop it before it listens, or be lost. A change runs to its end whatever becomes of its
    /// caller, cancelled or not, so it never leaves the server half changed.
    private func inTurn<Value: Sendable>(_ change: @escaping @Sendable () async throws -> Value) async throws
        -> Value
    {
        changesAsked += 1
        let previous = lastChange
        let turn = Task {
            await previous?.value
            return try await change()
        }
        lastChange = Task { _ = await turn.result }
        return try await turn.value
    }

    private func openReverseProxies() async {
        await closeReverseProxies()
        var problems: [ReverseProxy.ID: ReverseProxyProblem] = [:]
        var ports: Set<Int> = []
        let engine = self.engine
        for proxy in reverseProxies where proxy.isOn {
            guard let route = ReverseRoute(proxy) else {
                problems[proxy.id] = .invalidServer
                continue
            }
            guard proxy.localPort != engine.listenPort else {
                problems[proxy.id] = .proxyPort(proxy.localPort)
                continue
            }
            guard !ports.contains(proxy.localPort) else {
                problems[proxy.id] = .portInUse(proxy.localPort)
                continue
            }
            let bootstrap = ServerBootstrap(group: group)
                .serverChannelOption(.backlog, value: 256)
                .ownPort()
                .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
                .childChannelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try ClientConnectionHandler.configureReverse(channel, engine: engine, route: route)
                    }
                }
            do {
                // Only this Mac can reach it, so the firewall never asks about it.
                reverseListeners.append(
                    try await bootstrap.bindAllowingAMoment(
                        host: "127.0.0.1", port: proxy.localPort,
                        waiting: momentInUse(at: "127.0.0.1", proxy.localPort), refused: refused(proxy.localPort)))
                reverseAddressesHeld.insert("127.0.0.1 \(proxy.localPort)")
            } catch let error as IOError where Sockets.isPortRefused(error) {
                reverseAddressesHeld.remove("127.0.0.1 \(proxy.localPort)")
                problems[proxy.id] = .notAllowed(proxy.localPort)
                continue
            } catch {
                reverseAddressesHeld.remove("127.0.0.1 \(proxy.localPort)")
                problems[proxy.id] = .portInUse(proxy.localPort)
                continue
            }
            ports.insert(proxy.localPort)
            // Apps that look up "localhost" may try its IPv6 address first.
            if let ipv6 = try? await bootstrap.bindAllowingAMoment(
                host: "::1", port: proxy.localPort, waiting: momentInUse(at: "::1", proxy.localPort),
                refused: refused(proxy.localPort))
            {
                reverseListeners.append(ipv6)
                reverseAddressesHeld.insert("::1 \(proxy.localPort)")
            } else {
                reverseAddressesHeld.remove("::1 \(proxy.localPort)")
            }
        }
        engine.setReversePorts(ports)
        reverseProxyProblems = problems
    }

    /// How long a reverse proxy's listener waits for its address in use: see ``reverseAddressesHeld``.
    private func momentInUse(at host: String, _ port: Int) -> Duration {
        reverseAddressesHeld.contains("\(host) \(port)") ? momentInUse : .zero
    }

    private func closeReverseProxies() async {
        let listeners = reverseListeners
        reverseListeners = []
        for listener in listeners {
            try? await listener.close()
        }
        engine.setReversePorts([])
    }

    /// For tests: connections to this Mac go through the upstream proxy too, since the test
    /// servers all run on it.
    nonisolated func sendLoopbackUpstream(_ sends: Bool) {
        engine.sendsLoopbackUpstream = sends
    }

    /// For tests: how long a listener waits for a port in use, so a test's port, let go of a
    /// moment later, is waited for however busy the computer is, and what's told of each port
    /// found in use, so the test knows when the listener waits.
    func waitForPortsInUse(_ moment: Duration, telling refused: (@Sendable (Int) -> Void)? = nil) {
        momentInUse = moment
        portRefused = refused
    }

    /// For tests: what a move that couldn't listen where it was to go awaits before it goes back.
    func whenGoingBack(_ body: (@Sendable () async -> Void)?) {
        goingBack = body
    }

    private func refused(_ port: Int) -> (@Sendable () -> Void)? {
        guard let told = portRefused else { return nil }
        return { told(port) }
    }

    /// For tests: connections from this Mac count as a device's on the network.
    nonisolated func treatLoopbackAsDevices(_ treats: Bool) {
        engine.treatsLoopbackAsDevices = treats
    }

    deinit {
        engine.finish()
    }

    public var isRunning: Bool { listener != nil }

    /// Sends a request from Reqly itself, such as one you composed, and reports it through
    /// `events` like an app's. It works whether or not the server is listening.
    ///
    /// - Returns: The IDs the request's events carry.
    public nonisolated func send(_ request: OutgoingRequest) -> (exchange: ExchangeID, connection: ConnectionID) {
        SentRequest.start(request, engine: engine, group: group)
    }

    /// Starts listening and returns the port, which matters when the configuration asks for port 0.
    @discardableResult
    public func start(_ configuration: Configuration = Configuration()) async throws -> Int {
        try await inTurn { try await self.startListening(configuration) }
    }

    private func startListening(_ configuration: Configuration) async throws -> Int {
        guard listener == nil else { throw ServerError.alreadyRunning }
        engine.isStopping = false
        let channel = try await bind(host: configuration.host, port: configuration.port)
        listener = channel
        listeningHost = configuration.host
        let port = channel.localAddress?.port ?? configuration.port
        engine.listenPort = port
        await openReverseProxies()
        return port
    }

    /// Moves the listener to another address on the same port: 0.0.0.0 for devices on the
    /// network too, or 127.0.0.1 for this Mac only. Open connections stay, except the devices'
    /// when they may no longer connect.
    public func listen(on host: String) async throws {
        try await inTurn { try await self.move(to: host) }
    }

    private func move(to host: String) async throws {
        guard let current = listener, host != listeningHost else { return }
        let port = engine.listenPort
        // Closed, the old listener stays the listener while the new one binds, so the server
        // still counts as running, as it does once it's moved.
        try? await current.close()
        do {
            listener = try await bind(host: host, port: port)
            listeningHost = host
        } catch {
            // Back where it was, so capturing goes on.
            await goingBack?()
            listener = try? await bind(host: listeningHost, port: port)
            if listener == nil {
                // Listening nowhere, it has stopped, so what stop() would close closes now.
                await closeEverything()
            }
            throw error
        }
        if host == "127.0.0.1" {
            engine.closeDeviceConnections()
        }
    }

    private func bind(host: String, port: Int) async throws -> any Channel {
        let engine = self.engine
        let moment = momentInUse
        let refused = refused(port)
        _ = ClientConnectionHandler.handlersAreMade
        do {
            return try await ServerBootstrap(group: group)
                .serverChannelOption(.backlog, value: 256)
                .ownPort()
                .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
                .childChannelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try ClientConnectionHandler.configure(channel, engine: engine)
                    }
                }
                .bindAllowingAMoment(host: host, port: port, waiting: moment, refused: refused)
        } catch let error as IOError where Sockets.isAddressInUse(error) {
            throw ServerError.portInUse(port)
        }
    }

    /// Stops listening and closes every open connection. Exchanges still in progress fail
    /// with `.captureStopped`.
    public func stop() async {
        _ = try? await inTurn { await self.stopListening() }
    }

    private func stopListening() async {
        guard let listener else { return }
        self.listener = nil
        engine.isStopping = true
        try? await listener.close()
        await closeEverything()
    }

    /// Closes the reverse proxies and every open connection, once the server listens no more.
    private func closeEverything() async {
        engine.isStopping = true
        await closeReverseProxies()
        reverseProxyProblems = [:]
        await engine.closeAllConnections()
        engine.closeServerConnections()
    }
}
