import BodyKit
import Foundation
import NIOCore
import NIOHTTP1
import NIOHTTP2
import NIOPosix
import NIOSSL
import NIOTLS
import ReqlyModel
import Scripts

/// Handles one connection from an app. On Reqly's proxy port it reads the app's HTTP requests,
/// forwards plain HTTP to the server, and turns `CONNECT` requests into tunnels: encrypted
/// tunnels that pass through untouched, or decrypted ones for the hosts the user chose.
///
/// Inside a decrypted tunnel it handles the app's requests over HTTP/1.1, or one HTTP/2 stream
/// each, and sends them on to the server over TLS.
///
/// The connection to the server runs on the same event loop, so the handlers on both sides
/// talk to each other directly.
///
/// It's the last handler on the app's connection, so it also hears of a close that comes from
/// elsewhere, as when capturing stops. On HTTP/2 it's the last on a stream, and `TunnelStreams`,
/// the last on the connection, tells it.
final class ClientConnectionHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundIn = HTTPServerResponsePart
    typealias OutboundOut = HTTPServerResponsePart

    /// What the connection carries.
    enum Mode {
        /// Reqly's proxy port: absolute-form HTTP requests and `CONNECT`.
        case proxy
        /// Requests from a decrypted tunnel to `authority`, over HTTP/1.1 or an HTTP/2 stream.
        case decrypted(Authority, http2: Bool)
        /// A reverse proxy's port: every request goes to its one server.
        case reverse(ReverseRoute)
    }

    /// Makes the generic handlers every HTTP/1 connection has, once, before connections come.
    ///
    /// Swift's runtime makes a generic class's metadata the first time it's used. When several
    /// event loops first use `HTTPDecoder<In, Out>` at once, as a burst of new connections to a
    /// Reqly that has had none does, one may check `ByteToMessageHandler`'s requirement on the
    /// decoder's metadata while another is still finishing it, and Swift 6.4's runtime on Linux
    /// then follows that root class's superclass, which is null, and crashes. Made here, on one
    /// thread, before the proxy listens, the metadata is complete before any event loop asks.
    static let handlersAreMade: Void = {
        _ = ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes))
        _ = ByteToMessageHandler(
            HTTPResponseDecoder(leftOverBytesStrategy: .forwardBytes, informationalResponseStrategy: .forward))
        _ = HTTPResponseEncoder()
        _ = HTTPRequestEncoder()
    }()

    /// Sets up a new connection to Reqly's proxy port.
    static func configure(_ channel: any Channel, engine: EngineContext) throws {
        let id = engine.makeConnectionID()
        // No pipelining helper: this handler queues pipelined requests itself, and the fewer
        // HTTP handlers there are, the simpler it is to hand the connection over to a tunnel.
        let encoder = HTTPResponseEncoder()
        let decoder = ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes))
        let handler = ClientConnectionHandler(
            id: id, mode: .proxy, engine: engine, encoder: encoder, decoder: decoder)
        try channel.pipeline.syncOperations.addHandlers([encoder, decoder, handler])

        engine.register(channel)
        let address = channel.remoteAddress
        let client = ClientAddress(ip: address?.ipAddress ?? "", port: address?.port ?? 0)
        @Sendable func open() {
            engine.emit(.connectionOpened(id, client: client, at: Date()))
            channel.closeFuture.whenComplete { _ in
                engine.emit(.connectionClosed(id, at: Date()))
            }
        }
        guard engine.isDevice(client) else {
            open()
            return
        }
        // A device on the network: nothing it sends goes further until it's allowed, which it's
        // asked about once it starts a request, and a device that isn't leaves no trace in the
        // traffic.
        try channel.syncOptions?.setOption(ChannelOptions.autoRead, value: false)
        guard let admit = engine.deviceAdmission else {
            channel.close(promise: nil)
            return
        }
        try channel.pipeline.syncOperations.addHandler(
            DeviceAdmissionHandler(client: client, admit: admit, open: open), position: .first)
    }

    /// Sets up a new connection to a reverse proxy's port, which only this Mac can reach.
    static func configureReverse(_ channel: any Channel, engine: EngineContext, route: ReverseRoute) throws {
        let id = engine.makeConnectionID()
        let encoder = HTTPResponseEncoder()
        let decoder = ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes))
        let handler = ClientConnectionHandler(
            id: id, mode: .reverse(route), engine: engine, encoder: encoder, decoder: decoder)
        try channel.pipeline.syncOperations.addHandlers([encoder, decoder, handler])
        engine.register(channel)
        let address = channel.remoteAddress
        // The app connected to the reverse proxy's port, which is how Reqly finds which app it is.
        let client = ClientAddress(ip: address?.ipAddress ?? "", port: address?.port ?? 0, localPort: route.localPort)
        engine.emit(.connectionOpened(id, client: client, at: Date()))
        channel.closeFuture.whenComplete { _ in
            engine.emit(.connectionClosed(id, at: Date()))
        }
    }

    /// Sets up HTTP/1.1 inside a decrypted tunnel, once the app accepted Reqly's certificate.
    static func configureDecrypted(
        _ channel: any Channel, engine: EngineContext, connectionID: ConnectionID, authority: Authority
    ) throws {
        let encoder = HTTPResponseEncoder()
        let decoder = ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes))
        let handler = ClientConnectionHandler(
            id: connectionID, mode: .decrypted(authority, http2: false), engine: engine, encoder: encoder,
            decoder: decoder)
        try channel.pipeline.syncOperations.addHandlers([encoder, decoder, handler])
    }

    /// Sets up one HTTP/2 stream inside a decrypted tunnel, one of the connection's `streams`.
    static func configureDecryptedStream(
        _ stream: any Channel, engine: EngineContext, connectionID: ConnectionID, authority: Authority,
        streams: TunnelStreams
    ) throws {
        let handler = ClientConnectionHandler(
            id: connectionID, mode: .decrypted(authority, http2: true), engine: engine, encoder: nil, decoder: nil,
            streams: streams)
        try stream.pipeline.syncOperations.addHandlers([HTTP2FramePayloadToHTTP1ServerCodec(), handler])
    }

    private enum State {
        /// Waiting for the next request.
        case idle
        /// Relaying a request and its response.
        case forwarding(Forwarding)
        /// Read the head of a `CONNECT` request for a tunnel; waiting for its end.
        case tunnelRequested(ExchangeID, Authority)
        case tunnelConnecting(ExchangeID, Authority)
        /// Read the head of a `CONNECT` request for a host Reqly decrypts; waiting for its end.
        case decryptRequested(PendingConnect)
        /// Handing the connection over to a tunnel. This handler is on its way out.
        case switching
        case closed
    }

    private struct Forwarding {
        let exchange: ExchangeID
        let appKeepsAlive: Bool
        /// The app asked with HEAD, so the response it gets has no body.
        let appAskedForHead: Bool
        /// The request went to the server as HEAD, so the server's response has no body, whichever
        /// method the app asked with.
        var serverAskedForHead = false
        /// What the rules do to this exchange.
        var plan = RulePlan([])
        /// Where the request goes, once the rules have had their say.
        var destination: Destination?
        /// The slow network it goes over, if slow network is on for the host the app asked for.
        var network: NetworkProfile?
        /// The request as it goes to the server, kept while it's held.
        var serverHead: HTTPRequestHead?
        /// The request's body while it's held, for a breakpoint or a body rewrite. `nil` once
        /// it's gone to the server, or when nothing holds it.
        var heldRequestBody: Data?
        /// The response while it's held, for a breakpoint or a body rewrite.
        var heldResponse: (head: HTTPResponseHead, body: Data)?
        /// The status the server's response came with, before the rules had their say. None for an answer Reqly
        /// makes.
        var serverStatus: UInt?
        /// The server sent all of a held response, so its connection closing doesn't matter.
        var responseComplete = false
        /// Waiting at a breakpoint for you to decide.
        var isPaused = false
        var requestEnded = false
        /// The app has the response's head.
        var responseStarted = false
        /// Set before the response's end goes to the app. On an HTTP/2 stream, writing the end
        /// closes the stream right away, and that's no failure.
        var responseEnded = false
        var serverKeepsAlive = true
        /// The app's connection can stay open after the response: the server's does, or the response the
        /// app gets ends on its own, with no body or with a length Reqly gave it, however the server ends
        /// its own, and its head doesn't say to close.
        var responseKeepsAlive = true
        /// The response the app gets can have a body: the app didn't ask with HEAD, and the status the
        /// rules, a script or a breakpoint leave the response with allows one.
        var appGetsBody = true
        /// The server's response has a body: the request didn't go to it as HEAD, and its status allows one.
        var serverSendsBody = false
        var switchingProtocols = false
        /// What the server agreed to, when it switched to WebSocket.
        var webSocket: WebSocketSettings?
        /// The request as it went to the server, kept for scripts' `onResponse`.
        var scriptRequest: ScriptRequest?
    }

    private let id: ConnectionID
    private let mode: Mode
    private let engine: EngineContext
    /// The HTTP/1 handlers in front of this one. An HTTP/2 stream has a codec instead.
    private let encoder: HTTPResponseEncoder?
    private let decoder: ByteToMessageHandler<HTTPRequestDecoder>?
    private var context: ChannelHandlerContext?
    private var state = State.idle
    private var server: ServerConnection?
    /// Requests the app sent before the current response finished (HTTP pipelining), and what it sends once Reqly is
    /// done with the connection, which is closing, each part with the time Reqly read it. Once the connection ends,
    /// Reqly takes none of them, and records each as an exchange that failed.
    private var queued = CircularBuffer<(part: HTTPServerRequestPart, at: Date)>()
    /// Set once the connection ends: the failure the requests Reqly didn't take fail with, and the exchange of the one
    /// whose end hasn't come yet.
    private var ending: (failure: ExchangeFailure, unfinished: ExchangeID?)?
    /// What to do once you decide at a breakpoint.
    private var onDecision: ((PausedDecision) -> Void)?
    /// The app's connection came from this computer, as an Android emulator's do, not from a
    /// device on the network.
    private var isFromThisComputer = false
    /// The streams of the app's connection, on HTTP/2, which this one is among.
    private let streams: TunnelStreams?

    private init(
        id: ConnectionID,
        mode: Mode,
        engine: EngineContext,
        encoder: HTTPResponseEncoder?,
        decoder: ByteToMessageHandler<HTTPRequestDecoder>?,
        streams: TunnelStreams? = nil
    ) {
        self.id = id
        self.mode = mode
        self.engine = engine
        self.encoder = encoder
        self.decoder = decoder
        self.streams = streams
    }

    private var isHTTP2: Bool {
        if case .decrypted(_, http2: true) = mode { true } else { false }
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        // An HTTP/2 stream has its connection's address.
        let address = context.channel.remoteAddress
        isFromThisComputer = !engine.isDevice(ClientAddress(ip: address?.ipAddress ?? "", port: 0))
        streams?.opened(self)
    }

    /// Would connecting here reach Reqly itself? For an app on this computer, 10.0.2.2 is this
    /// computer too.
    private func isLoop(_ authority: Authority) -> Bool {
        engine.isLoop(authority.reached(fromThisComputer: isFromThisComputer))
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        streams?.closed(self)
        if let ending, let exchange = ending.unfinished {
            // The app hadn't sent all of it. Once the connection has closed, nothing more comes.
            engine.emit(.failed(exchange, ending.failure, at: Date()))
            self.ending?.unfinished = nil
        }
        self.context = nil
    }

    // MARK: - From the app

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        // Reqly is done with the connection, which is closing, but it reads what the app sends until it closes, as a
        // close inside a decrypted tunnel waits for the app's close_notify, and what came in the same read as a
        // request Reqly answered and closed the connection for comes after. Reqly takes none of it, and records it
        // with the requests that wait, at once if the connection has ended. The rest of a request Reqly has answered
        // or recorded already, such as a long body, is left out as it comes.
        if case .closed = state {
            let isHead = if case .head = part { true } else { false }
            guard isHead || !queued.isEmpty || ending?.unfinished != nil else { return }
            queued.append((part, Date()))
            recordWaiting()
            return
        }
        // What comes after the requests that wait goes after them too.
        if !queued.isEmpty {
            queued.append((part, Date()))
            return
        }
        if case .forwarding(let forwarding) = state, forwarding.requestEnded {
            queued.append((part, Date()))
            return
        }
        handle(part, context: context)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        server?.channel?.flush()
        context.fireChannelReadComplete()
    }

    func channelInactive(context: ChannelHandlerContext) {
        endConnection()
        context.fireChannelInactive()
    }

    /// Something else closes the app's connection, as Reqly's engine does when capturing stops.
    func close(context: ChannelHandlerContext, mode: CloseMode, promise: EventLoopPromise<Void>?) {
        if mode == .all {
            endConnection()
        }
        context.close(mode: mode, promise: promise)
    }

    /// Reqly is closing the HTTP/2 connection this stream is on. The stream closes only once the connection has, which
    /// may wait for the app's close_notify.
    func connectionCloses() {
        endConnection()
    }

    /// Ends what the app's connection carries, as it closes, whether the app closes it or Reqly does: the
    /// exchange still going fails, and so does each request that waits, which Reqly takes none of, and what
    /// the app sends from now on. Reqly is done with the connection at once, as a close Reqly starts inside a
    /// decrypted tunnel waits for the app's close_notify, and a response that ended meanwhile would have
    /// Reqly take the next request.
    private func endConnection() {
        let failure: ExchangeFailure = ending?.failure ?? (engine.isStopping ? .captureStopped : .appClosed())
        switch state {
        case .forwarding(let forwarding):
            if forwarding.isPaused {
                engine.forgetPause(forwarding.exchange)
                onDecision = nil
            }
            if !forwarding.responseEnded {
                engine.emit(.failed(forwarding.exchange, failure, at: Date()))
            }
        case .tunnelRequested(let exchange, _), .tunnelConnecting(let exchange, _):
            engine.emit(.failed(exchange, failure, at: Date()))
        case .idle, .decryptRequested, .switching, .closed:
            break
        }
        state = .closed
        if ending == nil {
            ending = (failure, nil)
        }
        recordWaiting()
        closeServer()
    }

    /// Once the connection has ended, records each request that waits as an exchange that failed: its head, as
    /// `begin(_:context:)` records one, and the body and end the app sent for it, at the times Reqly read them, with
    /// nothing from a server, as none reached one. It fails now, or, if its end hasn't come, once the connection has
    /// closed, as more of it may come until then.
    ///
    /// A request for the setup page isn't recorded, as `begin(_:context:)` doesn't record one. Nor is a `CONNECT`,
    /// left out on purpose: Reqly records one to a host it doesn't decrypt, or one that would reach Reqly itself, as an
    /// exchange when it takes it, but one that waits opens no tunnel. Nothing after a `CONNECT` is read as HTTP.
    private func recordWaiting() {
        guard var ending else { return }
        while !queued.isEmpty {
            let (part, time) = queued.removeFirst()
            switch part {
            case .head(let head):
                let head = received(head)
                ending.unfinished =
                    if case .server(let target) = asked(head) {
                        record(head, to: target, at: time).exchange
                    } else {
                        nil
                    }
            case .body(let buffer):
                if let exchange = ending.unfinished {
                    engine.emit(.requestBody(exchange, Data(buffer.readableBytesView)))
                }
            case .end:
                if let exchange = ending.unfinished {
                    engine.emit(.requestEnd(exchange, at: time))
                    engine.emit(.failed(exchange, ending.failure, at: Date()))
                }
                ending.unfinished = nil
            }
        }
        self.ending = ending
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        // A slow app: stop reading from the server until the app catches up.
        if let channel = server?.channel {
            Self.setReading(channel, context.channel.isWritable)
        }
        context.fireChannelWritabilityChanged()
    }

    /// Stops reading from `channel`, or reads from it again. An HTTP/2 stream only notes that it may read on its own,
    /// and reads again only once asked to, so reading again asks for a read too, which a connection of its own takes
    /// as it would have anyway.
    private static func setReading(_ channel: any Channel, _ reads: Bool) {
        _ = channel.setOption(.autoRead, value: reads)
        if reads {
            channel.read()
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        if Self.comesAfterTheLastRequest(error) {
            // The app sent more behind a request it said was its last, which isn't HTTP Reqly reads, as nothing after
            // the last request on a connection is. Reqly answers the requests up to that one, as a server would, and
            // leaves out the rest: the connection closes once the last response has gone, as for any last request, or
            // now, with none left to answer.
            if case .idle = state, queued.isEmpty {
                closeConnection(context: context)
            }
            return
        }
        // A request Reqly can't read gets an answer that says so only when Reqly waits for the next one, with none
        // waiting. Otherwise the connection only closes, as it does on any other error: in the middle of a request,
        // while a response goes on, or with requests that wait, which Reqly takes once it's done with the read a
        // response ended in, as the answer would go ahead of their responses, and the app would take it for the next
        // one's. Reqly is done with the connection at once: the exchange still going fails, and so does each request
        // that waits, which Reqly doesn't take, and anything the app sends as the connection closes.
        if error is HTTPParserError, case .idle = state, queued.isEmpty {
            respond(.badRequest, "Reqly couldn't read this request.", context: context, close: true)
        } else {
            closeConnection(context: context)
        }
    }

    /// Whether `error` says the app sent more behind a request that said it was the last on the connection, with
    /// Connection: close or as HTTP/1.0, which NIO's decoder reads no more of, in the read the request came in or a
    /// later one.
    private static func comesAfterTheLastRequest(_ error: any Error) -> Bool {
        switch error {
        case HTTPParserError.closedConnection: true
        case ByteToMessageDecoderError.dataReceivedInErrorState(let first, _): comesAfterTheLastRequest(first)
        default: false
        }
    }

    /// Closes the app's connection, and is done with it at once: see `endConnection()`.
    private func closeConnection(context: ChannelHandlerContext) {
        endConnection()
        context.close(promise: nil)
    }

    private func handle(_ part: HTTPServerRequestPart, context: ChannelHandlerContext) {
        switch (state, part) {
        case (.idle, .head(let head)):
            begin(head, context: context)
        case (.forwarding(var forwarding), .body(let buffer)):
            engine.emit(.requestBody(forwarding.exchange, Data(buffer.readableBytesView)))
            if forwarding.heldRequestBody != nil {
                forwarding.heldRequestBody?.append(contentsOf: buffer.readableBytesView)
                state = .forwarding(forwarding)
            } else {
                if forwarding.plan.localAnswer == nil {
                    server?.send(.body(.byteBuffer(buffer)))
                }
                if let body = forwarding.scriptRequest?.body, body.count < ScriptRunner.bodyLimit {
                    forwarding.scriptRequest?.body.append(contentsOf: buffer.readableBytesView)
                    state = .forwarding(forwarding)
                }
            }
        case (.forwarding(var forwarding), .end(let trailers)):
            forwarding.requestEnded = true
            state = .forwarding(forwarding)
            engine.emit(.requestEnd(forwarding.exchange, at: Date()))
            if let answer = forwarding.plan.localAnswer {
                answerLocally(answer, for: forwarding.exchange, context: context)
            } else if let body = forwarding.heldRequestBody {
                releaseHeldRequest(body, context: context)
            } else {
                sendEnd(trailers, for: forwarding.exchange, context: context)
                // The server may have answered while the app was sending, with a response the app gets no
                // body of, whose body is still coming.
                endWithoutTheServersBody(context: context)
            }
        case (.tunnelRequested(let exchange, let authority), .end):
            engine.emit(.requestEnd(exchange, at: Date()))
            openTunnel(exchange, to: authority, context: context)
        case (.decryptRequested(let pending), .end):
            openDecryptedTunnel(pending, context: context)
        case (.tunnelRequested, .body), (.decryptRequested, .body), (.idle, .body), (.idle, .end):
            // A CONNECT body, or the rest of a request that was already answered.
            break
        default:
            closeConnection(context: context)
        }
    }

    /// What a request asks for, as its head says on this connection.
    private enum Asked {
        /// A tunnel, as `CONNECT` asks.
        case tunnel
        /// Reqly's own setup page for devices, at `path`, which isn't traffic.
        case setupPage(path: String)
        /// A server, which makes the request an exchange.
        case server(ProxyTarget)
    }

    private func asked(_ head: HTTPRequestHead) -> Asked {
        if head.method == .CONNECT {
            return .tunnel
        }
        switch mode {
        case .proxy:
            guard let target = ProxyTarget(absoluteForm: head.uri) else {
                // Not a proxy request: someone opened Reqly's address in a browser, such as a
                // phone that's setting up.
                return .setupPage(path: head.uri)
            }
            if isLoop(target.authority), target.authority.port == engine.listenPort,
                head.method == .GET || head.method == .HEAD
            {
                // The same page, for a device that uses Reqly as its proxy already. A reverse
                // proxy's port isn't the page's, so a request for it is a loop, as any other is.
                return .setupPage(path: target.originForm)
            }
            return .server(target)
        case .decrypted(let authority, _):
            return .server(ProxyTarget(authority: authority, originForm: ProxyTarget.originForm(of: head.uri)))
        case .reverse(let route):
            return .server(ProxyTarget(authority: route.authority, originForm: ProxyTarget.originForm(of: head.uri)))
        }
    }

    /// The scheme of the requests on this connection.
    private var scheme: String {
        switch mode {
        case .proxy: "http"
        case .decrypted: "https"
        case .reverse(let route): route.server.scheme
        }
    }

    /// Records the head of a request to `target`, as the app sent it, as a new exchange's, read at `time`.
    private func record(
        _ head: HTTPRequestHead, to target: ProxyTarget, at time: Date = Date()
    ) -> (exchange: ExchangeID, request: RequestHead) {
        let exchange = engine.makeExchangeID()
        let request = RequestHead(head, scheme: scheme, authority: target.authority, target: target.originForm)
        engine.emit(.requestHead(exchange, id, request, at: time))
        if case .reverse(let route) = mode {
            engine.emit(.reverseProxy(exchange, route.localAddress))
        }
        return (exchange, request)
    }

    /// A request's head as Reqly records it and sends it on: on HTTP/2, with its cookies in one header.
    private func received(_ head: HTTPRequestHead) -> HTTPRequestHead {
        guard isHTTP2 else { return head }
        var head = head
        head.headers = Self.joiningCookies(head.headers)
        return head
    }

    private func begin(_ head: HTTPRequestHead, context: ChannelHandlerContext) {
        let head = received(head)
        let target: ProxyTarget
        switch asked(head) {
        case .tunnel:
            switch mode {
            case .proxy:
                beginConnect(head, context: context)
            case .decrypted:
                respond(
                    .methodNotAllowed, "Reqly doesn't open tunnels inside a decrypted connection.", context: context,
                    close: true)
            case .reverse:
                respond(
                    .methodNotAllowed, "A reverse proxy sends requests to one server, so it doesn't open tunnels.",
                    context: context, close: true)
            }
            return
        case .setupPage(let path):
            serveSetupPage(head, path: path, context: context)
            return
        case .server(let server):
            target = server
        }

        let (exchange, request) = record(head, to: target)
        if isLoop(target.authority) {
            reject(
                exchange, .loopDetected, status: .loopDetected, answeringHead: head.method == .HEAD, context: context)
            return
        }
        var forwarding = Forwarding(
            exchange: exchange, appKeepsAlive: isHTTP2 || head.isKeepAlive, appAskedForHead: head.method == .HEAD)
        let rules = engine.rules
        forwarding.plan = RulePlan(
            rules.matching(method: request.method, host: request.host, port: request.port, target: request.target))
        forwarding.network = rules.networkConditions(for: request.host)
        if forwarding.plan.localAnswer != nil {
            // Answered here, once the request has all arrived.
            state = .forwarding(forwarding)
            return
        }

        var serverHead = head
        serverHead.uri = target.originForm
        // Reqly talks HTTP/1.1 to servers, whichever version the app used.
        serverHead.version = .http1_1
        serverHead.headers.remove(name: "Proxy-Connection")
        if case .reverse(let route) = mode {
            // The app named the reverse proxy; the server wants its own name.
            serverHead.headers.replaceOrAdd(name: "Host", value: route.server.hostHeader)
        }
        var destination = Destination(scheme: scheme, authority: target.authority, originForm: target.originForm)
        if let (rule, remote) = forwarding.plan.mapRemote, let mapped = destination.mapped(to: remote) {
            destination = mapped
            serverHead.uri = mapped.originForm
            serverHead.headers.replaceOrAdd(name: "Host", value: mapped.hostHeader)
            engine.emit(
                .ruleApplied(exchange, AppliedRule(name: rule.name, kind: .mapRemote, detail: "Sent to \(mapped.url)")))
        }
        for applied in RuleActions.rewrite(&serverHead, with: forwarding.plan.requestRewrites) {
            engine.emit(.ruleApplied(exchange, applied))
        }
        if forwarding.plan.holdsResponse {
            // A body that isn't compressed can be read and changed.
            serverHead.headers.replaceOrAdd(name: "Accept-Encoding", value: "identity")
        }
        if isLoop(destination.authority) {
            reject(
                exchange, .loopDetected, status: .loopDetected, answeringHead: forwarding.appAskedForHead,
                context: context)
            return
        }
        forwarding.destination = destination
        if !forwarding.plan.responseScripts.isEmpty {
            // A script's onResponse gets the request too, as it went to the server.
            forwarding.scriptRequest = ScriptRequest(serverHead, destination: destination, body: Data())
        }
        if forwarding.plan.holdsRequest {
            forwarding.serverHead = serverHead
            forwarding.heldRequestBody = Data()
            state = .forwarding(forwarding)
            return
        }
        state = .forwarding(forwarding)
        sendHead(serverHead, to: destination, over: forwarding.network, for: exchange, context: context)
    }

    /// Sends a request's head to its server, over the open connection if it goes to the same one
    /// over the same network. A connection opened before slow network changed isn't reused.
    ///
    /// An HTTP/1.1 connection carries one exchange after another. Over HTTP/2, each exchange gets
    /// a stream of its own on a connection the requests to that server share.
    private func sendHead(
        _ serverHead: HTTPRequestHead, to destination: Destination, over network: NetworkProfile?,
        for exchange: ExchangeID, context: ChannelHandlerContext
    ) {
        if case .forwarding(var forwarding) = state {
            forwarding.serverAskedForHead = serverHead.method == .HEAD
            state = .forwarding(forwarding)
        }
        // HTTP/2 can't switch protocols, as WebSocket asks, and plain HTTP is HTTP/1.1.
        let switchesProtocols = serverHead.headers.contains(name: "Upgrade")
        let path = ServerPath(
            to: destination.authority, needsTunnel: destination.usesTLS || switchesProtocols,
            fromThisComputer: isFromThisComputer, engine: engine)
        var serverHead = serverHead
        if case .forwardingProxy(let proxy) = path {
            // A proxy takes plain HTTP requests with the full URL.
            serverHead.uri = "http://\(destination.hostHeader)\(serverHead.uri)"
            if let authorization = proxy.authorization {
                serverHead.headers.replaceOrAdd(name: "Proxy-Authorization", value: authorization)
            }
        }
        if let proxy = path.proxy {
            engine.emit(.upstreamProxy(exchange, proxy.address))
        }
        let generation = engine.connectionGeneration
        if let server, !server.isStream, server.authority == destination.authority,
            server.usesTLS == destination.usesTLS, server.network == network, server.path == path,
            server.generation == generation, server.isOpen
        {
            server.isReused = true
            engine.emit(.serverReused(exchange, address: server.address, tlsVersion: server.tlsVersion))
            engine.emit(.serverProtocol(exchange, "HTTP/1.1"))
            if let certificate = server.clientCertificate.presentedName {
                engine.emit(.clientCertificate(exchange, certificate))
            }
            server.send(.head(serverHead))
        } else {
            closeServer()
            let connection = ServerConnection(
                authority: destination.authority, usesTLS: destination.usesTLS, network: network,
                onlyHTTP1: !destination.usesTLS || switchesProtocols, path: path, generation: generation)
            connection.send(.head(serverHead))
            server = connection
            open(connection, for: exchange, context: context)
        }
    }

    /// Opens the way to the server: a stream on the HTTP/2 connection the requests to it share,
    /// or a connection of its own.
    private func open(_ connection: ServerConnection, for exchange: ExchangeID, context: ChannelHandlerContext) {
        guard !connection.onlyHTTP1 else {
            connect(connection, for: exchange, offeringHTTP2: false, pool: nil, context: context)
            return
        }
        let pool = engine.serverPool(on: context.eventLoop)
        switch pool.claim(connection.poolKey) {
        case .ready(let shared):
            reuse(shared, for: connection, exchange: exchange)
        case .wait:
            pool.wait(for: connection.poolKey) { [weak self] shared in
                guard let self, connection === self.server, let context = self.context else { return }
                if let shared, shared.isUsable {
                    self.reuse(shared, for: connection, exchange: exchange)
                } else if let shared, shared.hasNoRoomLeft {
                    // The connection is up, but the requests before this one took the room it had: the first
                    // to find it so opens another for the pool, and the rest wait for that one.
                    self.open(connection, for: exchange, context: context)
                } else {
                    // The server chose HTTP/1.1, or the connection failed: try one of its own.
                    self.connect(connection, for: exchange, offeringHTTP2: true, pool: nil, context: context)
                }
            }
        case .open:
            connect(connection, for: exchange, offeringHTTP2: true, pool: pool, context: context)
        case .openAlone:
            connect(connection, for: exchange, offeringHTTP2: false, pool: nil, context: context)
        }
    }

    /// Starts the exchange on a stream of a shared HTTP/2 connection.
    private func reuse(_ shared: HTTP2Connection, for connection: ServerConnection, exchange: ExchangeID) {
        connection.isReused = true
        engine.emit(.serverReused(exchange, address: shared.address, tlsVersion: shared.tlsVersion))
        engine.emit(.serverProtocol(exchange, "HTTP/2"))
        if let certificate = shared.clientCertificate.presentedName {
            engine.emit(.clientCertificate(exchange, certificate))
        }
        connection.tlsVersion = shared.tlsVersion
        openStream(on: shared, for: connection)
    }

    private func openStream(on shared: HTTP2Connection, for connection: ServerConnection) {
        guard let context else { return }
        connection.isStream = true
        connection.shared = shared
        connection.clientCertificate = shared.clientCertificate
        let owners = NIOLoopBound((client: self, connection: connection), eventLoop: context.eventLoop)
        let opened = context.eventLoop.makePromise(of: (any Channel).self)
        // The stream is open from now, as it's made a moment later, so the requests that come at once see it.
        // A connection the pool no longer shares, or never did, closes after its last stream, as does one to a
        // server the pool has another to with nothing on it.
        let pool = engine.serverPool(on: context.eventLoop)
        shared.openStreams += 1
        let closed = {
            shared.openStreams -= 1
            pool.closeIfIdle(shared)
        }
        shared.multiplexer.createStreamChannel(promise: opened) { stream in
            stream.eventLoop.makeCompletedFuture {
                try stream.pipeline.syncOperations.addHandlers([
                    HTTP2FramePayloadToHTTP1ClientCodec(httpProtocol: .https),
                    HTTP2RequestCleaner(),
                    ServerResponseHandler(client: owners.value.client, connection: owners.value.connection),
                ])
            }
        }
        opened.futureResult.assumeIsolated().whenComplete { result in
            switch result {
            case .success(let stream):
                shared.streamOpened(stream)
                stream.closeFuture.assumeIsolated().whenComplete { _ in closed() }
            case .failure:
                closed()
            }
            guard connection === self.server, self.context != nil else {
                if case .success(let stream) = result { stream.close(promise: nil) }
                return
            }
            switch result {
            case .success(let stream):
                connection.connected(to: stream)
            case .failure(let error):
                self.closeServer()
                self.fail(.cannotConnect(Self.describe(error)))
            }
        }
    }

    private func sendEnd(_ trailers: HTTPHeaders?, for exchange: ExchangeID, context: ChannelHandlerContext) {
        guard let server else { return }
        let sent = context.eventLoop.makePromise(of: Void.self)
        server.send(.end(trailers), flush: true, promise: sent)
        sent.futureResult.assumeIsolated().whenSuccess {
            // Once the response is over, the request's timing is too.
            guard case .forwarding(let current) = self.state, current.exchange == exchange else { return }
            self.engine.emit(.requestSent(exchange, at: Date()))
        }
    }

    private func beginConnect(_ head: HTTPRequestHead, context: ChannelHandlerContext) {
        guard let authority = Authority(head.uri[...], defaultPort: 443) else {
            respond(.badRequest, "Reqly couldn't read the address in this request.", context: context, close: true)
            return
        }
        let request = RequestHead(head, scheme: "https", authority: authority, target: head.uri)
        if isLoop(authority) {
            let exchange = engine.makeExchangeID()
            engine.emit(.requestHead(exchange, id, request, at: Date()))
            reject(exchange, .loopDetected, status: .loopDetected, context: context)
        } else if engine.shouldDecrypt(authority.host) {
            // No exchange for the tunnel itself: the requests inside it become the exchanges.
            state = .decryptRequested(PendingConnect(authority: authority, request: request, started: Date()))
        } else {
            let exchange = engine.makeExchangeID()
            engine.emit(.requestHead(exchange, id, request, at: Date()))
            if let (rule, block) = tunnelBlock(for: request) {
                blockTunnel(exchange, rule: rule, block: block, context: context)
            } else {
                state = .tunnelRequested(exchange, authority)
            }
        }
    }

    /// The Block rule that stops a tunnel before it opens. Inside a tunnel that isn't decrypted
    /// there are no methods or paths to see, so only a rule for the whole host does.
    private func tunnelBlock(for request: RequestHead) -> (Rule, Block)? {
        let rules = engine.rules.matching(method: request.method, host: request.host, port: request.port, target: "/")
        for rule in rules {
            guard case .block(let block) = rule.action else { continue }
            let path = rule.match.path.trimmingCharacters(in: .whitespaces)
            if path.isEmpty || path == "*" || path == "/*" {
                return (rule, block)
            }
        }
        return nil
    }

    private func blockTunnel(_ exchange: ExchangeID, rule: Rule, block: Block, context: ChannelHandlerContext) {
        engine.emit(.requestEnd(exchange, at: Date()))
        switch block {
        case .status(let code):
            if let refused = RuleActions.refusing(code, of: rule) {
                engine.emit(.ruleApplied(exchange, refused.applied))
                respond(.internalServerError, refused.note, context: context, close: true, recordingAs: exchange)
                return
            }
            engine.emit(
                .ruleApplied(exchange, AppliedRule(name: rule.name, kind: .block, detail: "Answered with \(code).")))
            let note = "Reqly blocked this connection with the rule “\(rule.name)”."
            respond(
                HTTPResponseStatus(statusCode: code), note, context: context, close: true, recordingAs: exchange,
                answeringConnect: true)
        case .closeConnection:
            engine.emit(
                .ruleApplied(exchange, AppliedRule(name: rule.name, kind: .block, detail: "Closed the connection.")))
            engine.emit(.failed(exchange, .blocked(rule: rule.name), at: Date()))
            state = .closed
            context.close(promise: nil)
        }
    }

    /// Takes the requests that wait, one part at a time, until one is to wait for the response to it. What
    /// isn't taken stays: when one of them closes the connection, as a Block rule may, it waits still, and is
    /// recorded as the connection ends.
    private func drainQueue(context: ChannelHandlerContext) {
        while let part = queued.first?.part {
            switch state {
            case .forwarding(let forwarding) where forwarding.requestEnded:
                return
            case .tunnelConnecting, .switching, .closed:
                return
            case .idle, .forwarding, .tunnelRequested, .decryptRequested:
                queued.removeFirst()
                handle(part, context: context)
            }
        }
    }

    // MARK: - Relaying requests

    /// Opens a connection of the exchange's own. Offering HTTP/2, the pipeline waits for the
    /// server to choose; a connection it shares goes to `pool`, for the requests that wait on it.
    /// They hear how the whole connection turned out, not how each address it tried did.
    private func connect(
        _ connection: ServerConnection, for exchange: ExchangeID, offeringHTTP2: Bool, pool: ServerPool?,
        context: ChannelHandlerContext
    ) {
        engine.emit(.serverConnecting(exchange, at: Date()))
        var tls: ServerTLS?
        if connection.usesTLS {
            guard let chosen = engine.clientTLS(for: connection.authority.host, offeringHTTP2: offeringHTTP2) else {
                pool?.opened(connection.poolKey, nil, serverChoseHTTP1: false)
                server = nil
                fail(.secureConnectionFailed("Reqly couldn't set up TLS."))
                return
            }
            tls = chosen
            // The exchange names the client certificate only once the server has asked for it.
            connection.clientCertificate = chosen.certificateUse
        }
        let negotiates = offeringHTTP2 && tls != nil
        let serverHostname = connection.authority.isIPAddress ? nil : connection.authority.host
        // The connection's tries share it, so the requests waiting on the pool hear from it once.
        let opening = ServerOpening(key: connection.poolKey, pool: pool)
        let owners = NIOLoopBound(
            (client: self, connection: connection, pool: pool, opening: opening), eventLoop: context.eventLoop)
        let connecting = ServerDialer.connect(
            to: connection.authority, path: connection.path, network: connection.network, on: context.eventLoop,
            resolved: { time in
                let (client, connection, _, _) = owners.value
                guard connection === client.server, client.context != nil else { return }
                client.engine.emit(.serverResolved(exchange, at: time))
            },
            configure: { [tls] channel in
                let pipeline = channel.pipeline.syncOperations
                try tls?.addHandler(to: channel, serverHostname: serverHostname)
                if negotiates {
                    let (client, connection, pool, opening) = owners.value
                    let negotiation = ServerNegotiationHandler(client: client, connection: connection, opening: opening)
                    try pipeline.addHandler(negotiation)
                    try pipeline.addHandler(
                        ApplicationProtocolNegotiationHandler { result, channel in
                            channel.eventLoop.makeCompletedFuture {
                                try client.serverChose(
                                    result, channel: channel, connection: connection, exchange: exchange,
                                    pool: pool, negotiation: negotiation)
                            }
                        })
                    return
                }
                let decoder = HTTPResponseDecoder(
                    leftOverBytesStrategy: .forwardBytes,
                    informationalResponseStrategy: .forward
                )
                try pipeline.addHandlers([
                    HTTPRequestEncoder(),
                    ByteToMessageHandler(decoder),
                    ServerResponseHandler(client: owners.value.client, connection: owners.value.connection),
                ])
            }
        )
        tls?.hold(until: connecting) { name in
            let (client, connection, _, _) = owners.value
            client.serverAskedForCertificate(name, on: connection, exchange: exchange)
        }
        connecting.assumeIsolated().whenComplete { result in
            if case .failure = result {
                // Every try failed, or the upstream proxy didn't open its tunnel.
                opening.finish(nil, serverChoseHTTP1: false)
            }
            self.serverConnectCompleted(connection, exchange: exchange, negotiates: negotiates, result: result)
        }
    }

    private func serverConnectCompleted(
        _ connection: ServerConnection,
        exchange: ExchangeID,
        negotiates: Bool,
        result: Result<any Channel, any Error>
    ) {
        guard connection === server, context != nil else {
            // The app moved on to another server, or went away, while this connection opened.
            // A connection that negotiates may still serve the requests waiting on it.
            if case .success(let channel) = result, !negotiates { channel.close(promise: nil) }
            return
        }
        switch result {
        case .success(let channel):
            // Before the parts go out: once they're written, the request is sent.
            engine.emit(.serverConnected(exchange, address: channel.remoteAddress?.addressAndPort, at: Date()))
            // Offering HTTP/2, the parts wait until the server has chosen.
            if !negotiates {
                engine.emit(.serverProtocol(exchange, "HTTP/1.1"))
                connection.connected(to: channel)
            }
        case .failure(let error):
            closeServer()
            fail(Self.connectFailure(for: error, certificate: connection.clientCertificate))
        }
    }

    /// The server asked for a client certificate, and Reqly presented the one named `name`.
    fileprivate func serverAskedForCertificate(_ name: String, on connection: ServerConnection, exchange: ExchangeID) {
        connection.clientCertificate = .presented(name)
        guard connection === server, context != nil else { return }
        engine.emit(.clientCertificate(exchange, name))
    }

    /// Why a connection to a server didn't open. `certificate` says whether Reqly has a client
    /// certificate for the server's host.
    static func connectFailure(for error: any Error, certificate: ClientCertificateUse) -> ExchangeFailure {
        if let error = error as? UpstreamProxyError {
            return .cannotConnect(error.reason)
        }
        if error is NIOSSLError || error is BoringSSLError {
            return serverFailure(for: error, certificate: certificate)
        }
        return .cannotConnect(describe(error))
    }

    /// The server chose a protocol in the TLS handshake: HTTP/2, to share through the pool, or
    /// HTTP/1.1, for this exchange alone.
    fileprivate func serverChose(
        _ result: ALPNResult, channel: any Channel, connection: ServerConnection, exchange: ExchangeID,
        pool: ServerPool?, negotiation: ServerNegotiationHandler
    ) throws {
        let pipeline = channel.pipeline.syncOperations
        let version = (try? pipeline.nioSSL_tlsVersion()) ?? nil
        let isCurrent = connection === server && context != nil
        if case .negotiated("h2") = result {
            // NIO tells of the frames it sends, among them the GOAWAY that says it's done with the connection, only
            // to a pipeline set up this way. Its multiplexer for new streams is the same either way.
            let framesSent = HTTP2FramesSent()
            try pipeline.addHandler(HTTP2ReadsAfterGoAway(framesSent: framesSent))
            _ = try pipeline.configureAsyncHTTP2Pipeline(
                mode: .client, streamDelegate: nil, frameDelegate: framesSent,
                configuration: NIOHTTP2Handler.Configuration(connection: Self.http2Configuration, stream: .init())
            ) { stream in
                // Servers don't start streams of their own here, since server push is off.
                stream.close(promise: nil)
                return stream.eventLoop.makeSucceededVoidFuture()
            }
            let multiplexer = try pipeline.handler(type: NIOHTTP2Handler.self).syncMultiplexer()
            let owningPool = pool ?? engine.serverPool(on: channel.eventLoop)
            let shared = HTTP2Connection(
                key: connection.poolKey, channel: channel, multiplexer: multiplexer, tlsVersion: version?.number,
                pool: owningPool)
            shared.clientCertificate = connection.clientCertificate
            try pipeline.addHandler(
                HTTP2ConnectionWatcher(connection: shared, pool: owningPool, framesSent: framesSent))
            negotiation.finish(pool == nil ? nil : shared, serverChoseHTTP1: false)
            pipeline.removeHandler(negotiation, promise: nil)
            // A connection opened outside the pool is shared too, if the pool has none to the server with room.
            owningPool.adopt(shared)
            guard isCurrent else {
                // The requests waiting for it may have streams on it already.
                owningPool.closeIfIdle(shared)
                return
            }
            serverSecured(version, from: connection)
            engine.emit(.serverProtocol(exchange, "HTTP/2"))
            openStream(on: shared, for: connection)
        } else {
            negotiation.finish(nil, serverChoseHTTP1: true)
            pipeline.removeHandler(negotiation, promise: nil)
            guard isCurrent else {
                channel.close(promise: nil)
                return
            }
            let decoder = HTTPResponseDecoder(
                leftOverBytesStrategy: .forwardBytes, informationalResponseStrategy: .forward)
            try pipeline.addHandlers([
                HTTPRequestEncoder(), ByteToMessageHandler(decoder),
                ServerResponseHandler(client: self, connection: connection),
            ])
            serverSecured(version, from: connection)
            engine.emit(.serverProtocol(exchange, "HTTP/1.1"))
            connection.connected(to: channel)
        }
    }

    /// Settings for HTTP/2 connections to servers: room for big headers, and no server push.
    ///
    /// NIO remembers the streams Reqly resets, for the frames the server sent on them before it heard, and takes
    /// a frame for a stream it has forgotten as the end of the connection. It remembers 32 unless told more, and
    /// Reqly may reset many more than that on a connection at once, as their heads come in the same read.
    ///
    /// Each stream may bring HTTP/2's first window, 64 KB, before Reqly asks for more, which holds a slow app's
    /// body back at the server. The connection as a whole may bring much more, as browsers let it: NIO asks for
    /// more on it as the bytes come, whether the streams take them or not, so its window holds nothing back, but
    /// over a long way to the server, where asking takes a round trip, its streams would share the 64 KB of one,
    /// as a body no app gets that Reqly leaves to come would with the responses after it.
    private static let http2Configuration: NIOHTTP2Handler.ConnectionConfiguration = {
        var configuration = NIOHTTP2Handler.ConnectionConfiguration()
        configuration.initialSettings = [
            HTTP2Setting(parameter: .maxConcurrentStreams, value: 100),
            HTTP2Setting(parameter: .maxHeaderListSize, value: 1 << 18),
            HTTP2Setting(parameter: .enablePush, value: 0),
        ]
        configuration.maximumRecentlyResetStreams = 1024
        configuration.targetWindowSize = 16 << 20
        return configuration
    }()

    /// Times the lookup of a server's name. An IP address needs no lookup, so it gets NIO's
    /// resolver, which turns it straight into an address.
    static func timedResolver(
        for authority: Authority,
        on loop: any EventLoop,
        resolved: @escaping @Sendable (Date) -> Void
    ) -> (any Resolver & Sendable)? {
        authority.isIPAddress ? nil : TimedResolver(loop: loop, resolved: resolved)
    }

    func serverRead(_ part: HTTPClientResponsePart, from connection: ServerConnection?) {
        guard isCurrentServer(connection), case .forwarding(var forwarding) = state, let context else { return }
        switch part {
        case .head(var head):
            if head.status.code < 200, head.status != .switchingProtocols {
                // An interim response such as 100 Continue: pass it on and keep waiting.
                context.writeAndFlush(wrapOutboundOut(.head(appHead(head))), promise: nil)
                return
            }
            forwarding.serverKeepsAlive =
                head.version.major >= 2 || Self.keepsAlive(head, toHead: forwarding.serverAskedForHead)
            forwarding.responseKeepsAlive = forwarding.serverKeepsAlive
            forwarding.switchingProtocols = head.status == .switchingProtocols
            forwarding.webSocket = WebSocketSettings(response: head)
            let serverSendsBody = !forwarding.serverAskedForHead && Self.statusHasBody(head.status.code)
            forwarding.serverSendsBody = serverSendsBody
            forwarding.serverStatus = head.status.code
            let serverEncoding = RuleActions.KeptEncoding(head, body: Data())
            for applied in RuleActions.rewrite(&head, with: forwarding.plan.responseRewrites) {
                engine.emit(.ruleApplied(forwarding.exchange, applied))
            }
            rewriteRedirect(&head)
            if forwarding.plan.holdsResponse, !forwarding.switchingProtocols {
                forwarding.heldResponse = (head, Data())
                state = .forwarding(forwarding)
                return
            }
            let code = head.status.code
            if !forwarding.switchingProtocols {
                let resets = Self.resetsContent(code, serverStatus: forwarding.serverStatus)
                forwarding.appGetsBody = !forwarding.appAskedForHead && Self.statusHasBody(code) && !resets
                // A 304 keeps its length, the one a 200 would have, and the exchange shows it, as an app on HTTP/2
                // gets it. For an app on HTTP/1, NIO leaves it out as it frames the response, which the exchange
                // doesn't show, as it doesn't show the chunks NIO may send a body in.
                if code == 204 {
                    // A 204 never has a length, whether the server gave it or a rule did. A 1xx never gets here:
                    // a server's interim response goes on as it comes, its 101 switches protocols, and a rule's 1xx
                    // is left out.
                    head.headers.remove(name: "Content-Length")
                    head.headers.remove(name: "Transfer-Encoding")
                } else if resets {
                    // A rule's 205 has no content, to HEAD too, so the server's body is left out, as for a rule's
                    // 204, and so are its length and encoding.
                    head.headers.remove(name: "Transfer-Encoding")
                    head.headers.replaceOrAdd(name: "Content-Length", value: "0")
                    serverEncoding?.remove(from: &head.headers, goingWith: Data())
                } else if forwarding.appGetsBody, !serverSendsBody {
                    // The server's response has no body: a rule gave its 304 or 204 a status that has one,
                    // or a breakpoint or a script sent the app's request as HEAD. Its length and encoding
                    // are for a body that doesn't come, so the app gets the empty one Reqly has.
                    head.headers.remove(name: "Transfer-Encoding")
                    head.headers.replaceOrAdd(name: "Content-Length", value: "0")
                    serverEncoding?.remove(from: &head.headers, goingWith: Data())
                }
                if !forwarding.appGetsBody || !serverSendsBody {
                    // The app's response ends with its head, however the server ends its own, so the app's
                    // connection stays open unless the head says to close.
                    forwarding.responseKeepsAlive =
                        forwarding.serverKeepsAlive || Self.keepsAlive(head, toHead: true)
                }
            }
            forwarding.responseStarted = true
            state = .forwarding(forwarding)
            engine.emit(.responseHead(forwarding.exchange, ResponseHead(head), at: Date()))
            context.write(wrapOutboundOut(.head(appHead(head))), promise: nil)
        case .body(let buffer):
            if forwarding.heldResponse != nil {
                forwarding.heldResponse?.body.append(contentsOf: buffer.readableBytesView)
                state = .forwarding(forwarding)
                return
            }
            // The app asked with HEAD, which a breakpoint or a script sent as another method, or a rule
            // gave the response a status that has no body, such as 204 or 304. The app gets no body, and
            // the exchange records what the app got.
            guard forwarding.appGetsBody else { return }
            engine.emit(.responseBody(forwarding.exchange, Data(buffer.readableBytesView)))
            context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
        case .end(let trailers):
            if let held = forwarding.heldResponse {
                forwarding.responseComplete = true
                state = .forwarding(forwarding)
                releaseHeldResponse(held, trailers: trailers, context: context)
                return
            }
            endResponse(trailers, context: context)
        }
    }

    /// Points a redirect to a reverse proxy's server back at the reverse proxy, so the app
    /// keeps going through it.
    private func rewriteRedirect(_ head: inout HTTPResponseHead) {
        guard case .reverse(let route) = mode, route.rewritesRedirects,
            let location = head.headers.first(name: "Location"),
            var components = URLComponents(string: location),
            let scheme = components.scheme?.lowercased(), let host = components.host?.lowercased()
        else { return }
        let port = components.port ?? (scheme == "https" ? 443 : 80)
        guard scheme == route.server.scheme, host == route.server.host, port == route.server.port else { return }
        components.scheme = "http"
        components.host = "localhost"
        components.port = route.localPort
        if let local = components.string {
            head.headers.replaceOrAdd(name: "Location", value: local)
        }
    }

    /// Whether the server keeps its connection open after the response `head` begins. NIO's decoder
    /// judges that before it knows a response to HEAD has no body, so to it one with no length ends
    /// with the connection; a response to HEAD always ends with its head, so its headers alone say.
    static func keepsAlive(_ head: HTTPResponseHead, toHead: Bool) -> Bool {
        guard toHead else { return head.isKeepAlive }
        let headers = HTTPHeaders(head.headers.map { ($0.name, $0.value) })
        return HTTPResponseHead(version: head.version, status: head.status, headers: headers).isKeepAlive
    }

    /// Whether a response with this status can have a body. A 1xx, a 204 and a 304 never have one.
    static func statusHasBody(_ code: UInt) -> Bool {
        code >= 200 && code != 204 && code != 304
    }

    /// Whether a response with this status is a 205 Reqly gives: a rule's, a script's or a breakpoint's, or its
    /// own, not the server's own status left as it was, which goes on as it came. A 205 asks the app to reset
    /// what it shows, and has no content (RFC 9110, section 15.3.6), so Reqly's has a length of 0, and no body.
    static func resetsContent(_ code: UInt, serverStatus: UInt?) -> Bool {
        code == 205 && serverStatus != 205
    }

    /// The head as the app gets it. HTTP/2 has no connection-level headers; its codec rejects
    /// them. An app on HTTP/1.1 gets an HTTP/2 server's response as HTTP/1.1.
    private func appHead(_ head: HTTPResponseHead) -> HTTPResponseHead {
        var head = head
        guard isHTTP2 else {
            if head.version.major >= 2 {
                head.version = .http1_1
            }
            return head
        }
        for name in ["Connection", "Keep-Alive", "Proxy-Connection", "Transfer-Encoding", "Upgrade"] {
            head.headers.remove(name: name)
        }
        return head
    }

    /// Ends the response the app is getting, and moves on to what comes next.
    private func endResponse(_ trailers: HTTPHeaders?, context: ChannelHandlerContext) {
        guard case .forwarding(var forwarding) = state else { return }
        forwarding.responseEnded = true
        state = .forwarding(forwarding)
        // Trailers come after a body, which the app's response doesn't have when the app asked with HEAD,
        // even if a breakpoint or a script sent the request as a GET whose response has them, or when a
        // rule, a script or a breakpoint gave it a 204 or a 304. The app gets none, and the exchange shows
        // none.
        let trailers = forwarding.appGetsBody ? trailers : nil
        if let trailers, !trailers.isEmpty {
            engine.emit(.responseTrailers(forwarding.exchange, Headers(trailers)))
        }
        engine.emit(.responseEnd(forwarding.exchange, at: Date()))
        let written = context.eventLoop.makePromise(of: Void.self)
        if forwarding.appAskedForHead, let encoder,
            let out = try? context.pipeline.syncOperations.context(handler: encoder)
        {
            // A response to HEAD has no body, so it ends with its head. The encoder never learns the
            // request's method: from a head with no length, or one that says the body is chunked, as
            // a server's to HEAD may, it would end the response with a last chunk, which the app would
            // read as the start of the next response. From the encoder's place, nothing more goes out.
            out.writeAndFlush(NIOAny(ByteBuffer()), promise: written)
        } else {
            context.writeAndFlush(wrapOutboundOut(.end(trailers)), promise: written)
        }
        // An HTTP/2 stream is closed by now, and has nothing more to do.
        guard case .forwarding = state else { return }
        finish(forwarding, written: written.futureResult, context: context)
    }

    /// Whether `connection` is the current exchange's way to its server. A connection Reqly closed while
    /// its server was still sending a body the app doesn't get may still pass on what it had read, and
    /// by then the connection may be gone, so those parts come from no connection, and belong to no
    /// exchange.
    private func isCurrentServer(_ connection: ServerConnection?) -> Bool {
        guard let connection else { return false }
        return connection === server
    }

    /// The TLS handshake with the server finished.
    func serverSecured(_ version: TLSVersion?, from connection: ServerConnection?) {
        guard let connection, connection === server, case .forwarding(let forwarding) = state else { return }
        connection.tlsVersion = version?.number
        engine.emit(.serverSecured(forwarding.exchange, tlsVersion: connection.tlsVersion, at: Date()))
    }

    func serverReadComplete(from connection: ServerConnection?) {
        guard isCurrentServer(connection), let context else { return }
        endWithoutTheServersBody(context: context)
        context.flush()
    }

    /// Ends the app's response, which ended with its head, while the server's body is still to come: the
    /// app asked with HEAD, which a breakpoint or a script sent as another method, or a rule gave the response
    /// a status that has no body. The app's next request mustn't wait on a body the app never gets, which may
    /// be long, or never end, so once the app's request has ended, and the server's body didn't end in the
    /// read its head came in, the exchange ends, and Reqly lets go of its server. A body that came with its
    /// head ends the exchange as any other does, and the connection stays.
    private func endWithoutTheServersBody(context: ChannelHandlerContext) {
        guard case .forwarding(let forwarding) = state, forwarding.requestEnded, forwarding.responseStarted,
            !forwarding.responseEnded, !forwarding.appGetsBody, forwarding.serverSendsBody
        else { return }
        if let connection = server {
            server = nil
            if connection.isStream {
                // A stream carries this exchange alone, and is left to bring the rest of the body, as a
                // stream that's reset counts against the resets a server allows on the connection the
                // requests to it share.
                connection.letGo()
            } else {
                // A connection carries one exchange after another, and closes with the rest of the body.
                connection.close()
            }
            readFromAppAgain()
        }
        endResponse(nil, context: context)
    }

    func serverInactive(_ connection: ServerConnection?) {
        guard isCurrentServer(connection) else { return }
        server = nil
        readFromAppAgain()
        guard isWaitingOnServer else { return }
        // A stream ends when its connection fails, and the connection knows why.
        if let failure = connection?.shared?.failure {
            fail(
                Self.serverFailure(
                    for: failure, certificate: connection?.clientCertificate ?? .noCertificate,
                    alertMayBeLost: mayHaveLostAlert(on: connection)))
        } else {
            fail(.serverClosed)
        }
    }

    /// The connection to the server failed, for example because its certificate isn't valid.
    func serverFailed(_ error: any Error, from connection: ServerConnection?) {
        guard isCurrentServer(connection) else { return }
        server = nil
        readFromAppAgain()
        if isWaitingOnServer {
            fail(
                Self.serverFailure(
                    for: error, certificate: connection?.clientCertificate ?? .noCertificate,
                    alertMayBeLost: mayHaveLostAlert(on: connection)))
        }
    }

    /// Whether a reset on `connection` may have taken the server's TLS alert with it, as it can on
    /// Windows. Only a secure connection this exchange opened, with no response yet, can have been
    /// turned down for its client certificate.
    private func mayHaveLostAlert(on connection: ServerConnection?) -> Bool {
        guard Sockets.resetDropsUnreadData, let connection, connection.usesTLS, !connection.isReused,
            case .forwarding(let forwarding) = state
        else { return false }
        return !forwarding.responseStarted
    }

    /// Whether the current exchange needs the server still. A request that's held hasn't gone
    /// to it yet, and a held response has all arrived.
    private var isWaitingOnServer: Bool {
        guard case .forwarding(let forwarding) = state else { return false }
        return forwarding.heldRequestBody == nil && !forwarding.responseComplete && forwarding.plan.localAnswer == nil
    }

    func serverWritabilityChanged(_ isWritable: Bool, from connection: ServerConnection?) {
        // A slow server: stop reading from the app until the server catches up.
        guard isCurrentServer(connection), let context else { return }
        Self.setReading(context.channel, isWritable)
    }

    /// Reads from the app again, once Reqly is done with its server. Reqly stops reading from the app while
    /// the server is slow to take what the app sends, until the server catches up, which a connection Reqly
    /// has let go of, or one that closed, never tells it, and the app's next request would go unread.
    private func readFromAppAgain() {
        guard let context, context.channel.isActive else { return }
        Self.setReading(context.channel, true)
    }

    private func finish(_ forwarding: Forwarding, written: EventLoopFuture<Void>, context: ChannelHandlerContext) {
        if forwarding.switchingProtocols, let channel = server?.channel {
            // The server agreed to switch protocols, as for a WebSocket. Bytes pass through untouched from now on.
            server = nil
            beginTunnel(
                forwarding.exchange, server: channel, reply: nil, webSocket: forwarding.webSocket, context: context)
            return
        }
        if !forwarding.serverKeepsAlive {
            closeServer()
        }
        if forwarding.appKeepsAlive, forwarding.responseKeepsAlive || isHTTP2, forwarding.requestEnded {
            state = .idle
            guard !queued.isEmpty else { return }
            // The response may have ended in the middle of a read from the server, as when the end of a stream on
            // HTTP/2 comes with something that ends the whole connection: NIO ends the stream before it reads on, so
            // the connection still looks as though it could take the next request, which would fail as the read goes
            // on. Once the read is done, the next request goes over a connection that's still there. The connection
            // to the app reads what comes meanwhile after the requests that wait.
            context.eventLoop.assumeIsolated().execute {
                guard case .idle = self.state, let context = self.context else { return }
                self.drainQueue(context: context)
            }
        } else {
            state = .closed
            written.assumeIsolated().whenComplete { _ in context.close(promise: nil) }
        }
    }

    // MARK: - Rules

    /// Answers the request here, for a Block or Map Local rule, now that it has all arrived.
    private func answerLocally(_ answer: RulePlan.LocalAnswer, for exchange: ExchangeID, context: ChannelHandlerContext)
    {
        let handler = NIOLoopBound(self, eventLoop: context.eventLoop)
        let engine = self.engine
        answer.reply(on: context.eventLoop) { reply, applied in
            let handler = handler.value
            guard case .forwarding(let current) = handler.state, current.exchange == exchange,
                let context = handler.context
            else { return }
            engine.emit(.ruleApplied(exchange, applied))
            switch reply {
            case .respond(let status, let contentType, let body):
                handler.respondLocally(status: status, contentType: contentType, body: body, context: context)
            case .closeConnection(let rule):
                engine.emit(.failed(exchange, .blocked(rule: rule), at: Date()))
                handler.state = .closed
                context.close(promise: nil)
            }
        }
    }

    /// Answers the app here, and records the answer the way a server's is recorded, framed as any
    /// whole response is. An answer to HEAD is the head a GET gets, with the length of its body, and
    /// no body, as a server's is; one with a status that has no body, such as 204 or 304, has none,
    /// and a 205 has a length of 0.
    private func respondLocally(status: Int, contentType: String, body: Data, context: ChannelHandlerContext) {
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: contentType)
        let head = HTTPResponseHead(version: .http1_1, status: HTTPResponseStatus(statusCode: status), headers: headers)
        deliver(head, body: body, trailers: nil, context: context)
    }

    /// Sends on a request that was held whole: rewritten, and paused if a breakpoint asks.
    private func releaseHeldRequest(_ body: Data, context: ChannelHandlerContext) {
        guard case .forwarding(let forwarding) = state, let head = forwarding.serverHead,
            let destination = forwarding.destination
        else { return }
        var body = body
        for applied in RuleActions.rewrite(&body, part: .request, with: forwarding.plan.requestRewrites) {
            engine.emit(.ruleApplied(forwarding.exchange, applied))
        }
        let scripts = forwarding.plan.requestScripts
        guard !scripts.isEmpty else {
            pauseOrSendRequest(head, body: body, to: destination, context: context)
            return
        }
        // Scripts run on threads of their own, while the request waits.
        let exchange = forwarding.exchange
        let engine = self.engine
        let handler = NIOLoopBound(self, eventLoop: context.eventLoop)
        let loop = context.eventLoop
        let request = ScriptRequest(head, destination: destination, body: body)
        Task {
            let result = await engine.runRequestScripts(scripts, on: request, for: exchange)
            loop.execute {
                handler.value.requestScriptsFinished(result, head: head, destination: destination, exchange: exchange)
            }
        }
    }

    private func requestScriptsFinished(
        _ result: ScriptedRequest, head: HTTPRequestHead, destination: Destination, exchange: ExchangeID
    ) {
        guard let context, case .forwarding(var forwarding) = state, forwarding.exchange == exchange else { return }
        switch result {
        case .answer(let answer):
            // A script answered, so the request never reaches the server.
            forwarding.heldRequestBody = nil
            state = .forwarding(forwarding)
            deliver(answer.head, body: answer.body, trailers: nil, context: context)
        case .send(let request):
            let (head, destination) = request.applied(to: head, destination: destination)
            if isLoop(destination.authority) {
                reject(
                    exchange, .loopDetected, status: .loopDetected, answeringHead: forwarding.appAskedForHead,
                    context: context)
                return
            }
            pauseOrSendRequest(head, body: request.body, to: destination, context: context)
        }
    }

    /// Pauses a whole request at its breakpoint, if it has one, or sends it on.
    private func pauseOrSendRequest(
        _ head: HTTPRequestHead, body: Data, to destination: Destination, context: ChannelHandlerContext
    ) {
        guard case .forwarding(let forwarding) = state else { return }
        guard let rule = forwarding.plan.requestBreakpoint else {
            sendHeldRequest(head, body: body, to: destination, context: context)
            return
        }
        let request = RequestHead(head, scheme: destination.scheme, authority: destination.authority, target: head.uri)
        let message = PausedMessage.request(request, body: body)
        pause(message, at: rule, context: context) { [self] decision in
            switch decision {
            case .resume(.request(let edited, let editedBody)):
                noteEdits(from: message, to: .request(edited, body: editedBody), at: rule)
                var head = head
                head.method = HTTPMethod(rawValue: edited.method)
                head.uri = edited.target
                head.headers = HTTPHeaders(edited.headers.map { ($0.name, $0.value) })
                let editedDestination = Destination(
                    scheme: edited.scheme, authority: Authority(host: edited.host, port: edited.port),
                    originForm: edited.target)
                sendHeldRequest(head, body: editedBody, to: editedDestination, context: context)
            case .resume(.response):
                sendHeldRequest(head, body: body, to: destination, context: context)
            case .cancel:
                fail(.cancelledAtBreakpoint(part: .request))
            }
        }
    }

    /// Sends a whole request, framed for its body as it is now.
    private func sendHeldRequest(
        _ head: HTTPRequestHead, body: Data, to destination: Destination, context: ChannelHandlerContext
    ) {
        guard case .forwarding(var forwarding) = state else { return }
        forwarding.heldRequestBody = nil
        forwarding.destination = destination
        if forwarding.scriptRequest != nil {
            forwarding.scriptRequest = ScriptRequest(head, destination: destination, body: body)
        }
        state = .forwarding(forwarding)
        var head = head
        head.headers.remove(name: "Transfer-Encoding")
        head.headers.remove(name: "Content-Length")
        if !body.isEmpty {
            head.headers.add(name: "Content-Length", value: String(body.count))
        }
        sendHead(head, to: destination, over: forwarding.network, for: forwarding.exchange, context: context)
        if !body.isEmpty {
            server?.send(.body(.byteBuffer(ByteBuffer(bytes: body))))
        }
        sendEnd(nil, for: forwarding.exchange, context: context)
    }

    /// Gives the app a response that was held whole: unpacked, rewritten, and paused if a
    /// breakpoint asks.
    private func releaseHeldResponse(
        _ held: (head: HTTPResponseHead, body: Data), trailers: HTTPHeaders?, context: ChannelHandlerContext
    ) {
        guard case .forwarding(let forwarding) = state else { return }
        var head = held.head
        var body = held.body
        // The server may compress the body anyway. Unpacked, its text can be changed, and its length
        // is the unpacked one. A response with no body, to HEAD or a 304, has nothing to unpack, so
        // it keeps the encoding its length is for, and so does a body Reqly can't unpack, such as zstd.
        let code = head.status.code
        let hasNoBody =
            forwarding.appAskedForHead || (100..<200).contains(code) || code == 204 || code == 304
            || Self.resetsContent(code, serverStatus: forwarding.serverStatus)
        let encoding = head.headers.first(name: "Content-Encoding").flatMap {
            hasNoBody || $0.lowercased() == "identity" ? nil : $0
        }
        let unpacked = encoding.flatMap { BodyDecoder.decode(body, contentEncoding: $0) }
        let kept = hasNoBody || (encoding != nil && unpacked == nil) ? RuleActions.KeptEncoding(head, body: body) : nil
        if let unpacked {
            body = unpacked
            head.headers.remove(name: "Content-Encoding")
            if head.headers.contains(name: "Content-Length") {
                head.headers.replaceOrAdd(name: "Content-Length", value: String(body.count))
            }
        }
        for applied in RuleActions.rewrite(&body, part: .response, with: forwarding.plan.responseRewrites) {
            engine.emit(.ruleApplied(forwarding.exchange, applied))
        }
        let scripts = forwarding.plan.responseScripts
        guard !scripts.isEmpty, let request = forwarding.scriptRequest else {
            pauseOrDeliver(head, body: body, kept: kept, trailers: trailers, context: context)
            return
        }
        let exchange = forwarding.exchange
        let engine = self.engine
        let handler = NIOLoopBound(self, eventLoop: context.eventLoop)
        let loop = context.eventLoop
        let response = ScriptResponse(head, body: body)
        let received = head
        Task {
            let changed = await engine.runResponseScripts(scripts, on: response, to: request, for: exchange)
            loop.execute {
                let handler = handler.value
                guard let context = handler.context, case .forwarding(let current) = handler.state,
                    current.exchange == exchange
                else { return }
                handler.pauseOrDeliver(
                    changed.applied(to: received), body: changed.body, kept: kept, trailers: trailers, context: context)
            }
        }
    }

    /// Pauses a whole response at its breakpoint, if it has one, or gives it to the app.
    private func pauseOrDeliver(
        _ head: HTTPResponseHead, body: Data, kept: RuleActions.KeptEncoding?, trailers: HTTPHeaders?,
        context: ChannelHandlerContext
    ) {
        guard case .forwarding(let forwarding) = state else { return }
        guard let rule = forwarding.plan.responseBreakpoint else {
            deliver(head, body: body, kept: kept, trailers: trailers, context: context)
            return
        }
        let message = PausedMessage.response(ResponseHead(head), body: body)
        pause(message, at: rule, context: context) { [self] decision in
            switch decision {
            case .resume(.response(let edited, let editedBody)):
                noteEdits(from: message, to: .response(edited, body: editedBody), at: rule)
                var head = head
                head.status = HTTPResponseStatus(statusCode: edited.status, reasonPhrase: edited.reason)
                head.headers = RuleActions.resumed(edited.headers, framedAs: head.headers)
                deliver(head, body: editedBody, kept: kept, trailers: trailers, context: context)
            case .resume(.request):
                deliver(head, body: body, kept: kept, trailers: trailers, context: context)
            case .cancel:
                fail(.cancelledAtBreakpoint(part: .response))
            }
        }
    }

    /// Sends a whole response to the app, framed for its body as it is now. A response to HEAD or
    /// a 304 has no body, so it keeps the server's Content-Length, and the Content-Encoding `kept`
    /// names until it goes on with a body. A response to HEAD with no length gets the length of the
    /// body it has, if any: the server's to a GET, one a breakpoint or a script gave it, or Reqly's own.
    /// A body Reqly couldn't unpack keeps the encoding `kept` names while it's the server's. A 205
    /// Reqly gives has a length of 0, and no body, nor an encoding `kept` names.
    private func deliver(
        _ head: HTTPResponseHead, body: Data, kept: RuleActions.KeptEncoding? = nil, trailers: HTTPHeaders?,
        context: ChannelHandlerContext
    ) {
        guard case .forwarding(var forwarding) = state else { return }
        var head = head
        let code = head.status.code
        let hasNoLength = (100..<200).contains(code) || code == 204
        let resets = Self.resetsContent(code, serverStatus: forwarding.serverStatus)
        let statusHasBody = Self.statusHasBody(code) && !resets
        let hasBody = statusHasBody && !forwarding.appAskedForHead
        // A server's response to HEAD has no body to measure, so one with no length keeps it, as it
        // would going on unheld, unless a breakpoint or a script gave it a body. It ends at its head.
        let hasBodyToMeasure = !forwarding.serverAskedForHead || !body.isEmpty
        let lengthFromBody =
            hasBody || (statusHasBody && !head.headers.contains(name: "Content-Length") && hasBodyToMeasure)
        head.headers.remove(name: "Transfer-Encoding")
        // A response to HEAD that gets the length of a body it was given loses the server's encoding
        // too. With the server's own body, which it doesn't send, it keeps it.
        if hasBody || (lengthFromBody && body != kept?.body) {
            kept?.remove(from: &head.headers, goingWith: body)
        }
        if hasNoLength {
            // A 1xx or a 204 never has a length, and an HTTP/2 app ends the stream over one.
            head.headers.remove(name: "Content-Length")
        } else if resets {
            // To HEAD too, and whatever body it was given, which is left out, as a 204's is.
            head.headers.replaceOrAdd(name: "Content-Length", value: "0")
            kept?.remove(from: &head.headers, goingWith: Data())
        } else if lengthFromBody {
            head.headers.replaceOrAdd(name: "Content-Length", value: String(body.count))
        }
        forwarding.appGetsBody = hasBody
        // Framed this way, the response ends on its own, however the server ended its own, so the app's
        // connection stays open unless the head says to close.
        forwarding.responseKeepsAlive = forwarding.serverKeepsAlive || Self.keepsAlive(head, toHead: true)
        forwarding.responseStarted = true
        state = .forwarding(forwarding)
        engine.emit(.responseHead(forwarding.exchange, ResponseHead(head), at: Date()))
        if hasBody, !body.isEmpty {
            engine.emit(.responseBody(forwarding.exchange, body))
        }
        context.write(wrapOutboundOut(.head(appHead(head))), promise: nil)
        if hasBody, !body.isEmpty {
            context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(bytes: body)))), promise: nil)
        }
        endResponse(trailers, context: context)
    }

    /// Holds the exchange at a breakpoint. `decided` runs on this event loop once you choose.
    private func pause(
        _ message: PausedMessage, at rule: Rule, context: ChannelHandlerContext,
        then decided: @escaping (PausedDecision) -> Void
    ) {
        guard case .forwarding(var forwarding) = state else { return }
        let exchange = forwarding.exchange
        forwarding.isPaused = true
        state = .forwarding(forwarding)
        onDecision = decided
        engine.emit(
            .ruleApplied(
                exchange,
                AppliedRule(name: rule.name, kind: .breakpoint, detail: "Paused the \(message.part.rawValue).")))
        let handler = NIOLoopBound(self, eventLoop: context.eventLoop)
        let loop = context.eventLoop
        engine.pause(exchange, message, breakpoint: rule.name) { decision in
            loop.execute {
                handler.value.decide(decision, for: exchange)
            }
        }
    }

    /// Records what you changed at a breakpoint, such as "You changed the status and the body."
    private func noteEdits(from original: PausedMessage, to edited: PausedMessage, at rule: Rule) {
        guard case .forwarding(let forwarding) = state, let detail = RuleActions.edits(from: original, to: edited)
        else {
            return
        }
        engine.emit(.ruleApplied(forwarding.exchange, AppliedRule(name: rule.name, kind: .breakpoint, detail: detail)))
    }

    private func decide(_ decision: PausedDecision, for exchange: ExchangeID) {
        guard case .forwarding(var forwarding) = state, forwarding.exchange == exchange, forwarding.isPaused,
            let onDecision
        else { return }
        forwarding.isPaused = false
        state = .forwarding(forwarding)
        self.onDecision = nil
        if case .resume(let message) = decision {
            engine.emit(.resumed(exchange, message.part))
        }
        onDecision(decision)
    }

    /// Lets go of the server connection, then closes it, and reads from the app again. Closing calls
    /// `serverInactive` right away, and by then the connection mustn't belong to this exchange anymore,
    /// or a response that just finished would be reported as cut off.
    private func closeServer() {
        guard let closing = server else { return }
        server = nil
        closing.close()
        readFromAppAgain()
    }

    /// Ends the current exchange with an error. An app that hasn't seen a response yet gets a
    /// 502 that explains why; otherwise the connection closes, because the response can't be finished.
    private func fail(_ failure: ExchangeFailure) {
        guard case .forwarding(let forwarding) = state, let context else { return }
        engine.emit(.failed(forwarding.exchange, failure, at: Date()))
        closeServer()
        if forwarding.responseStarted {
            state = .closed
            context.close(promise: nil)
        } else {
            respond(
                .badGateway, failure.message, context: context, close: true, answeringHead: forwarding.appAskedForHead)
        }
    }

    // MARK: - Tunnels

    private func openTunnel(_ exchange: ExchangeID, to authority: Authority, context: ChannelHandlerContext) {
        state = .tunnelConnecting(exchange, authority)
        engine.emit(.serverConnecting(exchange, at: Date()))
        let client = NIOLoopBound(self, eventLoop: context.eventLoop)
        let network = engine.rules.networkConditions(for: authority.host)
        // An encrypted tunnel goes through the upstream proxy's own tunnel, if there's one.
        let path = ServerPath(to: authority, needsTunnel: true, fromThisComputer: isFromThisComputer, engine: engine)
        if let proxy = path.proxy {
            engine.emit(.upstreamProxy(exchange, proxy.address))
        }
        let early = NIOLoopBound(EarlyBytesHandler(), eventLoop: context.eventLoop)
        ServerDialer.connect(
            to: authority, path: path, network: network, on: context.eventLoop,
            resolved: { time in
                guard case .tunnelConnecting = client.value.state else { return }
                client.value.engine.emit(.serverResolved(exchange, at: time))
            },
            configure: { channel in
                // A server that speaks first may do so before the tunnel is ready.
                try channel.pipeline.syncOperations.addHandler(early.value)
            }
        )
        .assumeIsolated()
        .whenComplete { result in
            guard case .tunnelConnecting = self.state, let context = self.context else {
                if case .success(let channel) = result { channel.close(promise: nil) }
                return
            }
            switch result {
            case .success(let channel):
                let address = channel.remoteAddress?.addressAndPort
                self.engine.emit(.serverConnected(exchange, address: address, at: Date()))
                self.engine.registerTunnel(
                    context.channel, host: authority.host, decrypted: false, network: network, path: path)
                let reply = ByteBuffer(string: "HTTP/1.1 200 Connection Established\r\n\r\n")
                if channel.isActive {
                    self.beginTunnel(exchange, server: channel, reply: reply, context: context)
                } else {
                    // Slow network can hold the round trip that opens the connection back past
                    // the end of a server that greets and hangs up at once.
                    self.endTunnel(exchange, reply: reply, said: early.value.takeHeld(), context: context)
                }
            case .failure(let error):
                // The app's own TLS goes through the tunnel; Reqly presents no certificate in it.
                let failure = Self.connectFailure(for: error, certificate: .noCertificate)
                self.engine.emit(.failed(exchange, failure, at: Date()))
                self.respond(.badGateway, failure.message, context: context, close: true)
            }
        }
    }

    /// Hands this connection over to a tunnel: from now on bytes pass between the app and the
    /// server untouched. `reply` goes to the app first, ahead of anything the server sent.
    private func beginTunnel(
        _ exchange: ExchangeID,
        server: any Channel,
        reply: ByteBuffer?,
        webSocket: WebSocketSettings? = nil,
        context: ChannelHandlerContext
    ) {
        guard let encoder, let decoder else {
            // An HTTP/2 stream can't become a tunnel.
            server.close(promise: nil)
            context.close(promise: nil)
            return
        }
        state = .switching
        let engine = self.engine
        let app = context.channel
        let appPipeline = context.pipeline.syncOperations
        let serverPipeline = server.pipeline.syncOperations
        let (appSide, serverSide) = GlueHandler.matchedPair(
            record: TunnelRecord(exchange: exchange, engine: engine, webSocket: webSocket))
        let serverEnd = EndHoldingHandler()
        var removals: [EventLoopFuture<Void>] = []
        do {
            if let reply {
                // From the encoder's place it goes out as it is.
                try appPipeline.context(handler: encoder).write(NIOAny(reply), promise: nil)
            }
            // The server closing waits until the tunnel is ready, in front of the server's decoder
            // if it has one, so the decoder still hands on what it holds and the tunnel sends it.
            let serverDecoder = try? serverPipeline.handler(type: ByteToMessageHandler<HTTPResponseDecoder>.self)
            try serverPipeline.addHandler(serverEnd, position: serverDecoder.map { .before($0) } ?? .last)
            try serverPipeline.addHandler(serverSide)
            try appPipeline.addHandler(appSide)
            // After a protocol switch the server connection still has HTTP handlers. Its decoder
            // goes last, so bytes the server already sent flow into the tunnel.
            if let encoder = try? serverPipeline.handler(type: HTTPRequestEncoder.self) {
                removals.append(serverPipeline.removeHandler(encoder))
            }
            if let handler = try? serverPipeline.handler(type: ServerResponseHandler.self) {
                removals.append(serverPipeline.removeHandler(handler))
            }
            if let serverDecoder {
                removals.append(serverPipeline.removeHandler(serverDecoder))
            }
            // Same on the app side: the decoder goes last, so bytes the app already sent flow into the tunnel.
            removals.append(appPipeline.removeHandler(encoder))
            removals.append(appPipeline.removeHandler(context: context))
            removals.append(appPipeline.removeHandler(decoder))
            // What held the bytes a tunnel's server sent before it was ready hands them on right
            // away, so it goes once the app's encoder has.
            if let early = try? serverPipeline.handler(type: EarlyBytesHandler.self) {
                removals.append(serverPipeline.removeHandler(early))
            }
        } catch {
            // A pipeline turns handlers away only once its connection has closed, and the app's
            // hasn't, so the server has gone.
            engine.emit(.failed(exchange, .serverClosed, at: Date()))
            server.close(promise: nil)
            app.close(promise: nil)
            return
        }
        EventLoopFuture.andAllSucceed(removals, on: app.eventLoop).assumeIsolated().whenComplete { result in
            switch result {
            case .success:
                // The decoders, and what held a server's early bytes, hand what they hold on to the
                // tunnel as they leave, with no read completing after it, so nothing flushes it but
                // this: the first message a WebSocket server sent with its 101, what an app sent
                // right behind its request, or the greeting of a server that speaks first. The
                // reply goes out with them.
                app.flush()
                server.flush()
                engine.emit(.tunnelOpened(exchange, at: Date()))
                // Now the server closing may end the tunnel.
                serverPipeline.removeHandler(serverEnd, promise: nil)
            case .failure:
                server.close(promise: nil)
                app.close(promise: nil)
            }
        }
    }

    /// Ends a tunnel whose server hung up before the tunnel was ready the way it would have ended
    /// had it been ready in time: the app gets `reply`, then what the server `said`, then the close.
    private func endTunnel(
        _ exchange: ExchangeID, reply: ByteBuffer, said: [ByteBuffer], context: ChannelHandlerContext
    ) {
        state = .closed
        guard let encoder, let out = try? context.pipeline.syncOperations.context(handler: encoder) else {
            context.close(promise: nil)
            return
        }
        let record = TunnelRecord(exchange: exchange, engine: engine)
        engine.emit(.tunnelOpened(exchange, at: Date()))
        var bytes = reply
        for piece in said {
            record.fromServer(piece)
            bytes.writeImmutableBuffer(piece)
        }
        record.close()
        // From the encoder's place they go out as they are.
        let written = context.eventLoop.makePromise(of: Void.self)
        out.writeAndFlush(NIOAny(bytes), promise: written)
        written.futureResult.assumeIsolated().whenComplete { _ in context.close(promise: nil) }
    }

    /// Answers the app's `CONNECT` itself and takes the TLS handshake over with a certificate for
    /// the host, so the requests inside can be read.
    private func openDecryptedTunnel(_ pending: PendingConnect, context: ChannelHandlerContext) {
        let tlsContext: NIOSSLContext
        do {
            tlsContext = try engine.serverTLS(for: pending.authority.host)
        } catch {
            let exchange = engine.makeExchangeID()
            let failure = ExchangeFailure.secureConnectionFailed("Reqly couldn't make a certificate for this host.")
            engine.emit(.requestHead(exchange, id, pending.request, at: pending.started))
            reject(exchange, failure, status: .badGateway, context: context)
            return
        }
        guard let encoder, let decoder else { return }
        state = .switching
        let app = context.channel
        engine.registerTunnel(app, host: pending.authority.host, decrypted: true)
        let pipeline = context.pipeline.syncOperations
        let tls = NIOSSLServerHandler(context: tlsContext)
        var removals: [EventLoopFuture<Void>] = []
        do {
            // The app starts its TLS handshake when it reads this, or started it right behind its
            // CONNECT, and then the TLS handler answers as soon as it has the handshake. So this
            // goes first, from the encoder's place, which sends it as it is, in plain text.
            let reply = ByteBuffer(string: "HTTP/1.1 200 Connection Established\r\n\r\n")
            try pipeline.context(handler: encoder).writeAndFlush(NIOAny(reply), promise: nil)
            try pipeline.addHandlers([
                tls, DecryptedTunnelHandler(engine: engine, connectionID: id, pending: pending),
            ])
            // The decoder goes last, so bytes the app already sent reach the TLS handler.
            removals.append(pipeline.removeHandler(encoder))
            removals.append(pipeline.removeHandler(context: context))
            removals.append(pipeline.removeHandler(decoder))
        } catch {
            app.close(promise: nil)
            return
        }
        EventLoopFuture.andAllSucceed(removals, on: app.eventLoop).assumeIsolated().whenComplete { result in
            if case .failure = result {
                app.close(promise: nil)
            }
        }
    }

    // MARK: - Answering the app directly

    private func reject(
        _ exchange: ExchangeID,
        _ failure: ExchangeFailure,
        status: HTTPResponseStatus,
        answeringHead: Bool = false,
        context: ChannelHandlerContext
    ) {
        engine.emit(.failed(exchange, failure, at: Date()))
        respond(status, failure.message, context: context, close: true, answeringHead: answeringHead)
    }

    /// Answers with Reqly's setup page for devices, or the certificate it offers. These are
    /// Reqly's own, so they aren't recorded as traffic.
    private func serveSetupPage(_ head: HTTPRequestHead, path: String, context: ChannelHandlerContext) {
        let path = String(path.prefix { $0 != "?" })
        guard head.method == .GET || head.method == .HEAD else {
            respond(.methodNotAllowed, "Reqly's setup page takes only GET requests.", context: context, close: true)
            return
        }
        let page = SetupPage(for: head, port: engine.listenPort, certificate: engine.rootCertificate)
        let answer = page.answer(for: path)
        let close = !head.isKeepAlive
        state = close ? .closed : .idle
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: answer.contentType)
        headers.add(name: "Content-Length", value: String(answer.body.count))
        headers.add(name: "Cache-Control", value: "no-store")
        for header in answer.headers {
            headers.add(name: header.name, value: header.value)
        }
        if close, !isHTTP2 {
            headers.add(name: "Connection", value: "close")
        }
        context.write(
            wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: answer.status, headers: headers))),
            promise: nil)
        if head.method != .HEAD {
            context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(bytes: answer.body)))), promise: nil)
        }
        let written = context.eventLoop.makePromise(of: Void.self)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: written)
        if close {
            written.futureResult.assumeIsolated().whenComplete { _ in context.close(promise: nil) }
        }
    }

    /// Answers the app itself, for a request Reqly can't or won't forward. With `exchange`, the
    /// answer is recorded as the exchange's response. An answer to HEAD is the head alone, with the
    /// length of the message a GET gets. One with a status that has no body, such as 204 or 304, is
    /// the head alone, with no length. A 2xx answer to `CONNECT` opens the tunnel, so it has no
    /// content, and no length either (RFC 9110, section 9.3.6): it's the status line alone.
    private func respond(
        _ status: HTTPResponseStatus, _ message: String, context: ChannelHandlerContext, close: Bool,
        recordingAs exchange: ExchangeID? = nil, answeringHead: Bool = false, answeringConnect: Bool = false
    ) {
        state = close ? .closed : .idle
        let opensTunnel = answeringConnect && (200..<300).contains(status.code)
        let hasBody = Self.statusHasBody(status.code) && !opensTunnel
        let body = ByteBuffer(string: message + "\n")
        var headers = HTTPHeaders()
        if !opensTunnel {
            headers.add(name: "Content-Type", value: "text/plain; charset=utf-8")
            if hasBody {
                headers.add(name: "Content-Length", value: String(body.readableBytes))
            }
            if close, !isHTTP2 {
                headers.add(name: "Connection", value: "close")
            }
        }
        let head = HTTPResponseHead(version: .http1_1, status: status, headers: headers)
        if let exchange {
            engine.emit(.responseHead(exchange, ResponseHead(head), at: Date()))
            if hasBody, !answeringHead {
                engine.emit(.responseBody(exchange, Data(body.readableBytesView)))
            }
            engine.emit(.responseEnd(exchange, at: Date()))
        }
        let written = context.eventLoop.makePromise(of: Void.self)
        if opensTunnel, let encoder, let out = try? context.pipeline.syncOperations.context(handler: encoder) {
            // The encoder would give a head with no length a chunked body. From the encoder's place, the head
            // goes out as it is.
            let line = ByteBuffer(string: "HTTP/1.1 \(status.code) \(status.reasonPhrase)\r\n\r\n")
            out.writeAndFlush(NIOAny(line), promise: written)
        } else {
            context.write(wrapOutboundOut(.head(head)), promise: nil)
            if hasBody, !answeringHead {
                context.write(wrapOutboundOut(.body(.byteBuffer(body))), promise: nil)
            }
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: written)
        }
        if close {
            written.futureResult.assumeIsolated().whenComplete { _ in context.close(promise: nil) }
        }
    }

    /// HTTP/2 lets an app send each cookie in a header of its own, as Safari does, but an
    /// HTTP/1.1 server expects them in one Cookie header (RFC 9113, section 8.2.3).
    static func joiningCookies(_ headers: HTTPHeaders) -> HTTPHeaders {
        let cookies = headers["Cookie"]
        guard cookies.count > 1 else { return headers }
        var joined = HTTPHeaders()
        var isJoined = false
        for (name, value) in headers {
            if name.lowercased() != "cookie" {
                joined.add(name: name, value: value)
            } else if !isJoined {
                joined.add(name: name, value: cookies.joined(separator: "; "))
                isJoined = true
            }
        }
        return joined
    }

    /// A short, plain explanation of why a connection to a server failed.
    static func describe(_ error: any Error) -> String {
        if let error = error as? NIOConnectionError {
            if error.connectionErrors.isEmpty {
                return "the name \(error.host) didn't resolve."
            }
            if let refused = error.connectionErrors.first?.error as? IOError, Sockets.isConnectionRefused(refused) {
                return "\(error.host) refused the connection."
            }
            return "\(error.host) didn't accept the connection."
        }
        if let error = error as? ChannelError, case .connectTimeout = error {
            return "the server didn't answer in time."
        }
        return String(describing: error)
    }

    /// Why the secure connection to a server failed, in plain words. `certificate` says whether
    /// Reqly has a client certificate for the server's host, and whether the server got it.
    /// `alertMayBeLost` says a reset may have dropped the server's alert before Reqly read it.
    static func serverFailure(
        for error: any Error, certificate: ClientCertificateUse, alertMayBeLost: Bool = false
    ) -> ExchangeFailure {
        let text = String(describing: error)
        if text.contains("CERTIFICATE_VERIFY_FAILED") || text.contains("unableToValidateCertificate") {
            return .serverCertificateInvalid("Your \(ThisComputer.name) doesn't trust the certificate the server sent.")
        }
        // A trusted certificate, but for other names. For a server reached by its IP address,
        // such as 127.0.0.1, the address is missing from the certificate.
        if let error = error as? NIOSSLExtraError, error == .failedToValidateHostname {
            return .serverCertificateInvalid("The certificate the server sent isn't for this host.")
        }
        // The server's alert says why it ended the handshake. Servers that turn a client
        // certificate down choose among several alerts to say so.
        switch certificate {
        case .presented:
            let rejections = [
                "CERTIFICATE_REQUIRED", "BAD_CERTIFICATE", "UNKNOWN_CA", "CERTIFICATE_UNKNOWN", "ACCESS_DENIED",
                "DECRYPT_ERROR", "UNSUPPORTED_CERTIFICATE", "CERTIFICATE_EXPIRED", "CERTIFICATE_REVOKED",
            ]
            if rejections.contains(where: { text.contains("ALERT_\($0)") }) {
                return .clientCertificateRejected
            }
        case .noCertificate:
            if text.contains("ALERT_CERTIFICATE_REQUIRED") || text.contains("ALERT_BAD_CERTIFICATE") {
                return .clientCertificateRequired
            }
            if text.contains("ALERT_HANDSHAKE_FAILURE") {
                // Servers on TLS 1.2 send this general alert when a client certificate they need
                // is missing, as well as for other problems.
                return .secureConnectionFailed(
                    "The secure handshake with the server failed. The server may require a client certificate, and Reqly has none for this host. Add one in Settings, under Client Certificates."
                )
            }
        case .ready:
            // Reqly has a certificate for the host, but the server never asked for it, so its
            // alert isn't about a client certificate.
            break
        }
        // On TLS 1.3, Reqly's side of the handshake is done, and the request on its way, before
        // the server has checked the client certificate. A server that turns it down sends an
        // alert and closes with the request unread in its socket, which resets the connection.
        // Windows drops what Reqly hadn't read yet when the reset arrives, the alert included,
        // so then only the reset is left to go by.
        if alertMayBeLost, brokeOffWithoutAlert(error) {
            switch certificate {
            case .presented:
                return .clientCertificateRejected
            case .noCertificate:
                return .secureConnectionFailed(
                    "The server closed the connection before it answered. The server may require a client certificate, and Reqly has none for this host. Add one in Settings, under Client Certificates."
                )
            case .ready:
                break
            }
        }
        if error is NIOSSLError || error is BoringSSLError {
            return .secureConnectionFailed("The secure handshake with the server failed.")
        }
        return .serverClosed
    }

    /// Whether the connection broke off with no TLS alert to say why: the server reset it, or
    /// it closed in the middle of TLS.
    static func brokeOffWithoutAlert(_ error: any Error) -> Bool {
        if let error = error as? NIOSSLError, case .uncleanShutdown = error {
            return true
        }
        if let error = error as? IOError {
            return Sockets.isConnectionReset(error)
        }
        return false
    }
}
