import CGio
import CGtk
import Foundation
import GtkBinding

/// The frame part's stand-in for a desktop's org.freedesktop.Notifications server, as Plasma's,
/// Cinnamon's and Xfce's are, on a D-Bus of its own: it keeps what it's sent, and signals as a
/// server does as a notification expires, as you dismiss it, and as you click it, with Plasma's
/// token first.
@MainActor
final class NotificationsStandIn {
    /// A notification as it came.
    struct Notified: Equatable {
        var id: UInt32
        /// The ID of the one it takes the place of, or 0.
        var replaces: UInt32
        var appName: String
        var summary: String
        var body: String
        var actions: [String]
        var desktopEntry: String?
        var urgency: UInt8?
        var timeout: Int32
    }

    /// What it was sent, in order.
    private(set) var notified: [Notified] = []
    /// The IDs it was asked to close, in order.
    private(set) var closed: [UInt32] = []
    /// Whether it keeps its answers to Notify until ``answerHeld()``, as a busy server may.
    var holdsAnswers = false
    /// The Notify calls it hasn't answered yet, with the ID each gets.
    private var held: [(invocation: OpaquePointer, id: UInt32)] = []
    /// How many Notify calls it hasn't answered yet.
    var heldCount: Int { held.count }

    private let connection: OpaquePointer
    private var object: UInt32 = 0
    private var lastID: UInt32 = 0

    private static let path = "/org/freedesktop/Notifications"

    /// Connects to the bus at `address` and takes the server's name there, letting another take it
    /// from it, or `replacing` the server that has it.
    init(address: String, replacing: Bool = false) throws {
        connection = try Self.connect(to: address)
        var error: UnsafeMutablePointer<GError>?
        guard let node = g_dbus_node_info_new_for_xml(Self.interface, &error) else {
            throw SelfCheck.Failure("the stand-in's interface doesn't parse: \(message(error))")
        }
        defer { g_dbus_node_info_unref(node) }
        let called = closure { [weak self] arguments in self?.called(arguments) }
        object = g_dbus_connection_register_object_with_closures(
            connection, Self.path, g_dbus_node_info_lookup_interface(node, DesktopNotifications.name), called, nil,
            nil, &error)
        guard object != 0 else {
            throw SelfCheck.Failure("the stand-in couldn't serve notifications: \(message(error))")
        }
        let reply = g_dbus_connection_call_sync(
            connection, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
            // Of DBUS_NAME_FLAG_ALLOW_REPLACEMENT, 1, REPLACE_EXISTING, 2, and DO_NOT_QUEUE, 4.
            Self.variant("('\(DesktopNotifications.name)', uint32 \(replacing ? 6 : 5))"), nil, G_DBUS_CALL_FLAGS_NONE,
            5000, nil, &error)
        guard let reply else {
            throw SelfCheck.Failure("the stand-in couldn't take \(DesktopNotifications.name): \(message(error))")
        }
        g_variant_unref(reply)
    }

    isolated deinit {
        g_object_unref(raw(connection))
    }

    /// Its unique name on the bus.
    var uniqueName: String? {
        GtkBinding.string(g_dbus_connection_get_unique_name(connection))
    }

    /// A connection of its own to the bus at `address`, which the caller closes and releases.
    static func connect(to address: String) throws -> OpaquePointer {
        var error: UnsafeMutablePointer<GError>?
        let flags = GDBusConnectionFlags(
            rawValue: G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT.rawValue
                | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION.rawValue)
        guard let connection = g_dbus_connection_new_for_address_sync(address, flags, nil, nil, &error) else {
            throw SelfCheck.Failure("couldn't reach the notifications' bus: \(message(error))")
        }
        return connection
    }

    /// Says that the notification `id` has gone, for `reason`: 1 as it expired, 2 as you
    /// dismissed it.
    func close(_ id: UInt32, reason: UInt32) {
        emit("NotificationClosed", "(uint32 \(id), uint32 \(reason))")
    }

    /// Says that you clicked the notification `id`: Plasma's token for the click first, if
    /// there's one, then its default action.
    func click(_ id: UInt32, token: String?) {
        if let token {
            emit("ActivationToken", "(uint32 \(id), '\(token)')")
        }
        emit("ActionInvoked", "(uint32 \(id), 'default')")
    }

    /// Answers the Notify calls it kept.
    func answerHeld() {
        for (invocation, id) in held {
            reply(invocation, "(uint32 \(id),)")
        }
        held = []
    }

    /// Leaves the bus.
    func stop() {
        for (invocation, _) in held {
            g_object_unref(raw(invocation))
        }
        held = []
        if object != 0 {
            g_dbus_connection_unregister_object(connection, object)
            object = 0
        }
        g_dbus_connection_close_sync(connection, nil, nil)
    }

    private func called(_ call: Arguments) {
        let invocation: OpaquePointer = cast(call.object(6))
        let parameters = call.variant(5)
        switch call.string(4) ?? "" {
        case "Notify":
            guard let parameters else {
                reply(invocation, nil)
                return
            }
            let replaces = Self.uint32(parameters, 1)
            lastID += 1
            let id = replaces != 0 ? replaces : lastID
            notified.append(Self.notified(parameters, id: id))
            if holdsAnswers {
                held.append((invocation, id))
            } else {
                reply(invocation, "(uint32 \(id),)")
            }
        case "CloseNotification":
            if let parameters {
                closed.append(Self.uint32(parameters, 0))
            }
            reply(invocation, nil)
        default:
            reply(invocation, nil)
        }
    }

    /// Notify's parameters, (susssasa{sv}i), as a notification with the ID `id`.
    private static func notified(_ parameters: OpaquePointer, id: UInt32) -> Notified {
        let actions = g_variant_get_child_value(parameters, 5)
        defer { g_variant_unref(actions) }
        var words: [String] = []
        // The array is the caller's to free, and its strings the variant's.
        if let list = g_variant_get_strv(actions, nil) {
            var index = 0
            while let word = list[index] {
                words.append(String(cString: word))
                index += 1
            }
            g_free(UnsafeMutableRawPointer(list))
        }
        let hints = g_variant_get_child_value(parameters, 6)
        defer { g_variant_unref(hints) }
        let entry = g_variant_lookup_value(hints, "desktop-entry", nil)
        defer { entry.map { g_variant_unref($0) } }
        let urgency = g_variant_lookup_value(hints, "urgency", nil)
        defer { urgency.map { g_variant_unref($0) } }
        let timeout = g_variant_get_child_value(parameters, 7)
        defer { g_variant_unref(timeout) }
        return Notified(
            id: id, replaces: uint32(parameters, 1), appName: string(parameters, 0), summary: string(parameters, 3),
            body: string(parameters, 4),
            actions: words, desktopEntry: entry.flatMap { GtkBinding.string(g_variant_get_string($0, nil)) },
            urgency: urgency.map { g_variant_get_byte($0) }, timeout: g_variant_get_int32(timeout))
    }

    private func emit(_ name: String, _ text: String) {
        let parameters = Self.variant(text)
        defer { g_variant_unref(parameters) }
        var error: UnsafeMutablePointer<GError>?
        if g_dbus_connection_emit_signal(
            connection, nil, Self.path, DesktopNotifications.name, name, parameters, &error) == 0
        {
            g_error_free(error)
        }
    }

    private func reply(_ invocation: OpaquePointer, _ text: String?) {
        let value = text.map(Self.variant)
        g_dbus_method_invocation_return_value(invocation, value)
        value.map { g_variant_unref($0) }
    }

    /// A GVariant from GLib's text for it, such as "(uint32 0,)", which the caller unrefs.
    private static func variant(_ text: String) -> OpaquePointer {
        var error: UnsafeMutablePointer<GError>?
        guard let value = g_variant_parse(nil, text, nil, nil, &error) else {
            preconditionFailure("\(text) isn't a GVariant: \(message(error))")
        }
        return value
    }

    private static func string(_ tuple: OpaquePointer, _ index: gsize) -> String {
        let value = g_variant_get_child_value(tuple, index)
        defer { g_variant_unref(value) }
        return GtkBinding.string(g_variant_get_string(value, nil)) ?? ""
    }

    private static func uint32(_ tuple: OpaquePointer, _ index: gsize) -> UInt32 {
        let value = g_variant_get_child_value(tuple, index)
        defer { g_variant_unref(value) }
        return g_variant_get_uint32(value)
    }

    private static let interface = """
        <node>
          <interface name="org.freedesktop.Notifications">
            <method name="Notify">
              <arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/>
              <arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/>
              <arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/>
            </method>
            <method name="CloseNotification"><arg type="u" direction="in"/></method>
            <signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
            <signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
            <signal name="ActivationToken"><arg type="u"/><arg type="s"/></signal>
          </interface>
        </node>
        """
}
