import NIOCore
import ReqlyModel

/// Asks whether a device on the network may send its traffic through Reqly, once it sends the
/// start of a request, then lets it in or closes it.
///
/// A connection alone asks nothing: any computer on the network that probes the port connects,
/// then closes without a word or sends something that isn't HTTP. Those close, or are closed,
/// without a question, and leave nothing behind. What a device sends first waits here, unread by
/// anything else, and goes on only once the device is let in.
///
/// It asks only once the connection is active, too. NIO sets a new connection up on one event
/// loop and makes it active from another, so on a busy Mac an answer that comes at once, as it
/// does for a device that's already allowed, could find the connection not yet active and turn
/// the device away.
final class DeviceAdmissionHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    private let client: ClientAddress
    private let admit: @Sendable (ClientAddress) async -> Bool
    /// Lets the device in: reports the connection, before anything it sent goes on.
    private let open: @Sendable () -> Void
    /// What the device sent, held until it's let in.
    private var held: ByteBuffer?
    private var isAsking = false

    init(
        client: ClientAddress, admit: @escaping @Sendable (ClientAddress) async -> Bool,
        open: @escaping @Sendable () -> Void
    ) {
        self.client = client
        self.admit = admit
        self.open = open
    }

    func channelActive(context: ChannelHandlerContext) {
        context.fireChannelActive()
        // A device's connection doesn't read by itself, so this reads what it sends first.
        context.read()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var bytes = unwrapInboundIn(data)
        if held == nil {
            held = bytes
        } else {
            held?.writeBuffer(&bytes)
        }
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        guard !isAsking else { return }
        switch held.flatMap({ Self.startsRequest($0.readableBytesView) }) {
        case nil:
            context.read()
        case false?:
            context.close(promise: nil)
        case true?:
            ask(context: context)
        }
    }

    private func ask(context: ChannelHandlerContext) {
        isAsking = true
        let channel = context.channel
        let bound = NIOLoopBound(context, eventLoop: context.eventLoop)
        let (client, admit, open) = (self.client, self.admit, self.open)
        Task {
            let isAllowed = await admit(client)
            channel.eventLoop.execute {
                // A connection that isn't active anymore is one the device closed while it waited.
                guard isAllowed, channel.isActive else {
                    channel.close(promise: nil)
                    return
                }
                open()
                // What the device sent goes on as this leaves, before anything it sends next.
                let context = bound.value
                context.pipeline.syncOperations.removeHandler(context: context, promise: nil)
                channel.setOption(ChannelOptions.autoRead, value: true).whenFailure { _ in
                    channel.close(promise: nil)
                }
            }
        }
    }

    func removeHandler(context: ChannelHandlerContext, removalToken: ChannelHandlerContext.RemovalToken) {
        if let held {
            self.held = nil
            context.fireChannelRead(wrapInboundOut(held))
            context.fireChannelReadComplete()
        }
        context.leavePipeline(removalToken: removalToken)
    }

    /// Whether what a device sent first starts a request, as apps send them through a proxy: a
    /// method, such as `GET` or `CONNECT`, then a space. A few line breaks before it are looked
    /// past, as HTTP asks of a server and as Reqly reads requests once the device is in. `nil`
    /// while all of it could still be the start of a request, so there's too little to tell.
    static func startsRequest(_ bytes: ByteBufferView) -> Bool? {
        let breaks = bytes.prefix(while: { $0 == UInt8(ascii: "\r") || $0 == UInt8(ascii: "\n") })
        guard breaks.count <= mostLineBreaks else { return false }
        let request = bytes.dropFirst(breaks.count)
        let method = request.prefix(while: { Self.isMethodByte($0) })
        guard method.count <= longestMethod else { return false }
        guard method.endIndex < request.endIndex else { return nil }
        return !method.isEmpty && request[method.endIndex] == UInt8(ascii: " ")
    }

    /// More line breaks than apps send before a request, which is an empty line or two at most.
    private static let mostLineBreaks = 8

    /// Longer than any method apps send, the longest of which is `UPDATEREDIRECTREF`.
    private static let longestMethod = 32

    /// The marks that HTTP lets a method have, besides letters and digits.
    private static let methodMarks = Set("!#$%&'*+-.^_`|~".utf8)

    private static func isMethodByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"):
            true
        default:
            methodMarks.contains(byte)
        }
    }
}
