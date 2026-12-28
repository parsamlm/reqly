import CGio
import CGtk
import Foundation
import GtkBinding
import ReqlyModel

/// Who sends Reqly's notifications to the desktop. GLib's GNotification chooses as the first goes:
/// the portal in a sandbox, GTK's org.gtk.Notifications where the desktop serves it, as GNOME
/// Shell does, and otherwise the desktop's org.freedesktop.Notifications, as on Plasma, Cinnamon
/// and Xfce. GNOME's way stays GLib's. Reqly sends to the desktop's server itself: GLib up to 2.86
/// ignores the token Plasma sends as you click, which the live window needs to come to the
/// front, and gives a notification the server's own timeout, so Plasma's for a paused request
/// goes after 5 s, and says so, after which GLib forgets it, and Plasma's list keeps it, without
/// its action, after the request has gone on and after Reqly quits.
enum NotificationServer: Equatable, Sendable {
    case glib, freedesktop

    /// The way, as GLib would choose it: with `environment`, Reqly's own, where
    /// GNOTIFICATION_BACKEND chooses one of GLib's by name, and GIO_USE_PORTALS the portal.
    static func choose(gtkServerRuns: Bool, environment: [String: String], isSandboxed: Bool) -> NotificationServer {
        let namesOne = !(environment["GNOTIFICATION_BACKEND"] ?? "").isEmpty
        let wantsThePortal = environment["GIO_USE_PORTALS"]?.hasPrefix("1") ?? false
        return gtkServerRuns || isSandboxed || namesOne || wantsThePortal ? .glib : .freedesktop
    }

    /// Whether Reqly runs in Flatpak's sandbox or Snap's, where GLib sends through the portal.
    static func isSandboxed(environment: [String: String]) -> Bool {
        FileManager.default.fileExists(atPath: "/.flatpak-info") || environment["SNAP"] != nil
    }
}

extension Attention {
    /// The app's action that shows it, which its notification's default action runs: show-paused,
    /// with the request's ID, review-device, with the device's, show-live, which brings the live
    /// window back, as a launch does, or show-updates, which shows Settings › General.
    var action: String {
        switch subject {
        case .paused: "show-paused"
        case .deviceWaiting: "review-device"
        case .stillRunning: "show-live"
        case .updateOut: "show-updates"
        }
    }

    /// The action's parameter, a floating GVariant, which the call it's handed to takes, or nil
    /// for none.
    func actionTarget() -> OpaquePointer? {
        switch subject {
        case .paused(let id, _, _): return g_variant_new_uint64(guint64(id.rawValue))
        case .deviceWaiting(let id, _): return g_variant_new_string(id)
        case .stillRunning, .updateOut: return nil
        }
    }

    /// How long its notification shows, in milliseconds, as the desktop's notification server
    /// takes it: a paused request's until it's answered, 0, as a request held holds up its app,
    /// and a device's and the others' as long as the desktop's own, -1. Not by its urgency,
    /// critical, which Cinnamon would show over every later notification until it's answered,
    /// without its list's entry.
    var notificationTimeout: Int32 {
        switch subject {
        case .paused: 0
        case .deviceWaiting, .stillRunning, .updateOut: -1
        }
    }
}

/// What Reqly has sent to the desktop's org.freedesktop.Notifications server: each notification
/// by Reqly's ID, with the server's own once it answers, until it's answered here or gone there.
struct SentNotifications: Equatable, Sendable {
    struct Sent: Equatable, Sendable {
        var attention: Attention
        /// The Notify call that sent it, to tell its answer from an earlier one's.
        var call: Int
        /// The server's ID for it, once the server has answered, or the one it takes the place of.
        var serverID: UInt32?
    }

    private(set) var notifications: [String: Sent] = [:]
    private var calls = 0
    /// The server there now, by its unique name on the bus, once the bus has said.
    private(set) var server: String?
    /// Whether the bus has said who has the server's name, or that nobody has.
    private var heardOfServer = false
    /// The token the server sent for each notification as you clicked it, by the server's ID,
    /// until the click itself comes, as Plasma sends both.
    private var tokens: [UInt32: String] = [:]

    /// Sends `attention`'s notification: the call's number, and the server's ID of the one it
    /// takes the place of, or 0 for none.
    mutating func send(_ attention: Attention) -> (call: Int, replaces: UInt32) {
        calls += 1
        let replaces = notifications[attention.id]?.serverID
        notifications[attention.id] = Sent(attention: attention, call: calls, serverID: replaces)
        return (calls, replaces ?? 0)
    }

    /// The server's answer to `call`, for the notification `id`, from `sender`, by its unique
    /// name: its ID for it. Gives the ID of a notification the sender shows that Reqly no longer
    /// wants, to close there: this one, if it was withdrawn or sent again meanwhile, or the one it
    /// should have taken the place of. A server that has given up the name, and still runs,
    /// answers calls it took before, which the one there now, if there is one, hasn't shown: such
    /// a notification is forgotten, and its ID given, to close there, as the next server may give
    /// it to another app's.
    mutating func answered(_ id: String, call: Int, serverID: UInt32, from sender: String? = nil) -> UInt32? {
        if heardOfServer, let sender, sender != server {
            failed(id, call: call)
            return serverID
        }
        guard var notification = notifications[id], notification.call == call else {
            return notifications[id]?.serverID == serverID ? nil : serverID
        }
        let before = notification.serverID
        notification.serverID = serverID
        notifications[id] = notification
        return before.flatMap { $0 == serverID ? nil : $0 }
    }

    /// The server didn't take `call`, for the notification `id`: it's forgotten, unless it took
    /// the place of one the server still shows.
    mutating func failed(_ id: String, call: Int) {
        guard let notification = notifications[id], notification.call == call, notification.serverID == nil else {
            return
        }
        notifications[id] = nil
    }

    /// Withdraws the notification `id`, as what it's about is answered: the server's ID, to
    /// close, once it has one.
    mutating func withdraw(_ id: String) -> UInt32? {
        guard let notification = notifications.removeValue(forKey: id) else { return nil }
        if let serverID = notification.serverID {
            tokens[serverID] = nil
        }
        return notification.serverID
    }

    /// The server closed `serverID`, for `reason`: 1 as it expired, which Plasma's list keeps,
    /// without its action, until it's closed as it's answered, 2 as you dismissed it, and 3 as
    /// it was closed.
    mutating func closed(_ serverID: UInt32, reason: UInt32) {
        tokens[serverID] = nil
        guard reason != 1, let id = notificationID(of: serverID) else { return }
        notifications[id] = nil
    }

    /// The server is `owner` now, by its unique name, or there's none. One that went, as Plasma's
    /// does as it starts again, went with what it showed: its IDs, which the next gives out
    /// afresh, mean nothing now. Each notification is kept, to send again in place of none, and
    /// withdraw closing nothing. The bus hands over the answers of a server that goes before it
    /// says it went, so those that come after are the next one's, which takes the calls the
    /// first didn't answer.
    mutating func serverIs(_ owner: String?) {
        if let server, server != owner {
            for id in notifications.keys {
                notifications[id]?.serverID = nil
            }
            tokens = [:]
        }
        server = owner
        heardOfServer = true
    }

    /// The token the server sent as you clicked `serverID`, if it's Reqly's.
    mutating func tokenCame(_ serverID: UInt32, _ token: String) {
        // An empty token is none, which the window couldn't use.
        guard !token.isEmpty, notificationID(of: serverID) != nil else { return }
        tokens[serverID] = token
    }

    /// You clicked `serverID`: what it's about, and the token the server sent for the click, if
    /// it sent one. Nil when it isn't Reqly's.
    mutating func clicked(_ serverID: UInt32) -> (attention: Attention, token: String?)? {
        guard let id = notificationID(of: serverID), let notification = notifications[id] else { return nil }
        return (notification.attention, tokens.removeValue(forKey: serverID))
    }

    private func notificationID(of serverID: UInt32) -> String? {
        notifications.first { $0.value.serverID == serverID }?.key
    }
}

/// What the desktop's notification server says, as its signals.
enum NotificationSignal: Equatable, Sendable {
    case closed(UInt32, reason: UInt32)
    case invoked(UInt32, action: String)
    case token(UInt32, String)
}

/// Reqly's notifications, sent to the desktop's org.freedesktop.Notifications server itself, as
/// GLib sends a GNotification there, with what GLib leaves out: see ``NotificationServer``. Each
/// says it's from Reqly, by its name and desktop entry, and its default action shows what it's
/// about; the token the server sends as you click it brings the live window to the front, as a
/// GNotification's does on GNOME. A paused request's stays until it's answered. Each is closed
/// as it's answered, and as Reqly quits, even once it has expired.
@MainActor
final class DesktopNotifications {
    static let name = "org.freedesktop.Notifications"
    private static let path = "/org/freedesktop/Notifications"

    /// How many of the server's signals it has heard, for the self-check.
    private(set) var heard = 0

    private let connection: OpaquePointer
    /// Reqly's app ID, as its desktop entry's name.
    private let desktopEntry: String
    /// Runs a notification's default action, as you click it.
    private let activate: @MainActor (Attention) -> Void
    private var sent = SentNotifications()
    private var subscription: UInt32 = 0
    private var hasWarned = false
    /// The watch on who has the server's name.
    private var watch: UInt32 = 0

    /// Sends on `connection`, the session bus's, which it keeps, as `desktopEntry`, and runs
    /// `activate` as you click a notification.
    init(connection: OpaquePointer, desktopEntry: String, activate: @escaping @MainActor (Attention) -> Void) {
        g_object_ref(raw(connection))
        self.connection = connection
        self.desktopEntry = desktopEntry
        self.activate = activate
        subscription = g_dbus_connection_signal_subscribe(
            connection, Self.name, Self.name, nil, Self.path, nil, G_DBUS_SIGNAL_FLAGS_NONE, notificationSignalCall,
            Box<NotificationSignalBody>({ [weak self] signal in self?.hear(signal) }).retained(), releaseContext)
        watch = g_bus_watch_name_on_connection_with_closures(
            connection, Self.name, G_BUS_NAME_WATCHER_FLAGS_NONE,
            closure { [weak self] arguments in self?.sent.serverIs(arguments.string(2)) },
            closure { [weak self] _ in self?.sent.serverIs(nil) })
    }

    isolated deinit {
        g_bus_unwatch_name(watch)
        g_dbus_connection_signal_unsubscribe(connection, subscription)
        g_object_unref(raw(connection))
    }

    /// Whether anyone has `name` on `connection`'s bus, or nil when the bus didn't say in a
    /// second, as a busy one may not.
    static func nameHasOwner(_ name: String, on connection: OpaquePointer) -> Bool? {
        let reply = g_dbus_connection_call_sync(
            connection, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
            tuple([g_variant_new_string(name)]), nil, G_DBUS_CALL_FLAGS_NONE, 1000, nil, nil)
        guard let reply else { return nil }
        defer { g_variant_unref(reply) }
        let answer = g_variant_get_child_value(reply, 0)
        defer { g_variant_unref(answer) }
        return g_variant_get_boolean(answer) != 0
    }

    /// The server's ID for the notification `id`, once it has answered, for the self-check.
    func serverID(of id: String) -> UInt32? {
        sent.notifications[id]?.serverID
    }

    /// The server there now, by its unique name, for the self-check.
    var server: String? { sent.server }

    /// Sends `attention`'s notification, in place of the one before about the same.
    func send(_ attention: Attention) {
        let (call, replaces) = sent.send(attention)
        let actions = withCStrings(["default", ""]) { g_variant_new_strv($0, -1) }
        // Of Reqly's urgency, normal, as GLib gives a GNotification of high priority.
        let hints = dictionary([
            ("desktop-entry", g_variant_new_string(desktopEntry)), ("urgency", g_variant_new_byte(1)),
        ])
        let parameters = tuple([
            g_variant_new_string("Reqly"), g_variant_new_uint32(replaces), g_variant_new_string(""),
            g_variant_new_string(attention.title), g_variant_new_string(attention.body), actions, hints,
            g_variant_new_int32(attention.notificationTimeout),
        ])
        let id = attention.id
        let (callback, context) = whenReady { [weak self] _, result in self?.answered(id, call: call, result) }
        // As a message, as the answer's says who sent it.
        let notify = g_dbus_message_new_method_call(Self.name, Self.path, Self.name, "Notify")
        g_dbus_message_set_body(notify, parameters)
        g_dbus_connection_send_message_with_reply(
            connection, notify, G_DBUS_SEND_MESSAGE_FLAGS_NONE, -1, nil, nil, callback, context)
        g_object_unref(raw(notify))
    }

    /// Closes the notification `id`, as what it's about is answered, or Reqly quits.
    func withdraw(_ id: String) {
        if let serverID = sent.withdraw(id) {
            close(serverID)
        }
    }

    private func answered(_ id: String, call: Int, _ result: OpaquePointer?) {
        var error: UnsafeMutablePointer<GError>?
        guard let reply = g_dbus_connection_send_message_with_reply_finish(connection, result, &error) else {
            failed(id, call: call, message(error))
            return
        }
        defer { g_object_unref(raw(reply)) }
        guard g_dbus_message_to_gerror(reply, &error) == 0 else {
            failed(id, call: call, message(error))
            return
        }
        let body = g_dbus_message_get_body(reply)
        let type = body.flatMap { string(g_variant_get_type_string($0)) } ?? "nothing"
        guard let body, type == "(u)" else {
            failed(id, call: call, "the server answered with \(type), not an ID")
            return
        }
        let serverID = g_variant_get_child_value(body, 0)
        defer { g_variant_unref(serverID) }
        let sender = string(g_dbus_message_get_sender(reply))
        if let unwanted = sent.answered(id, call: call, serverID: g_variant_get_uint32(serverID), from: sender) {
            close(unwanted, at: sender)
        }
    }

    /// The server didn't take `call`, for the notification `id`, as `words` say.
    private func failed(_ id: String, call: Int, _ words: String) {
        sent.failed(id, call: call)
        // Once, as GLib warns of a GNotification it couldn't send, without the self-check's
        // failing on a warning of GLib's.
        if !hasWarned {
            hasWarned = true
            AppLog.write("couldn't send a notification: \(words)")
        }
    }

    /// Closes `serverID` at the server, or at `sender`, by its unique name, the server that
    /// showed it.
    private func close(_ serverID: UInt32, at sender: String? = nil) {
        // With no callback, GDBus sends it as a call that wants no reply: a server that closed it
        // already says so with an error.
        g_dbus_connection_call(
            connection, sender ?? Self.name, Self.path, Self.name, "CloseNotification",
            tuple([g_variant_new_uint32(serverID)]), nil, G_DBUS_CALL_FLAGS_NONE, -1, nil, nil, nil)
    }

    private func hear(_ signal: NotificationSignal) {
        heard += 1
        switch signal {
        case .closed(let serverID, let reason):
            sent.closed(serverID, reason: reason)
        case .token(let serverID, let token):
            sent.tokenCame(serverID, token)
        case .invoked(let serverID, let action):
            guard action == "default", let click = sent.clicked(serverID) else { return }
            // Plasma's, from your click, which the window presented next takes. Cinnamon sends
            // none, and brings forward a Reqly window of its own choosing, and X11 can't take one
            // with no time in it, so on X11 the window presented next takes X's time now in its
            // place.
            let kept = click.token.map { ActivationToken.keep($0) } ?? false
            if !kept {
                ActivationToken.keepTimeNow()
            }
            activate(click.attention)
        }
    }
}

private typealias NotificationSignalBody = @MainActor (NotificationSignal) -> Void

// GDBus calls it in the main context, where Reqly subscribed.
private let notificationSignalCall: GDBusSignalCallback = { _, _, _, _, name, parameters, context in
    let body = Box<NotificationSignalBody>.from(context)
    guard let signal = notificationSignal(string(name) ?? "", parameters) else { return }
    MainActor.assumeIsolated { body(signal) }
}

/// The server's signal `name`, with its `parameters`, or nil for one Reqly doesn't follow.
private func notificationSignal(_ name: String, _ parameters: OpaquePointer?) -> NotificationSignal? {
    guard let parameters, let type = string(g_variant_get_type_string(parameters)) else { return nil }
    func child(_ index: gsize) -> OpaquePointer { g_variant_get_child_value(parameters, index) }
    func uint32(_ index: gsize) -> UInt32 {
        let value = child(index)
        defer { g_variant_unref(value) }
        return g_variant_get_uint32(value)
    }
    func text(_ index: gsize) -> String {
        let value = child(index)
        defer { g_variant_unref(value) }
        return string(g_variant_get_string(value, nil)) ?? ""
    }
    switch (name, type) {
    case ("NotificationClosed", "(uu)"): return .closed(uint32(0), reason: uint32(1))
    case ("ActionInvoked", "(us)"): return .invoked(uint32(0), action: text(1))
    case ("ActivationToken", "(us)"): return .token(uint32(0), text(1))
    default: return nil
    }
}

/// A tuple of GVariants, such as a call's parameters, which takes the floating children.
private func tuple(_ children: [OpaquePointer?]) -> OpaquePointer {
    children.withUnsafeBufferPointer { g_variant_new_tuple($0.baseAddress, gsize($0.count)) }
}

/// A dictionary of variants, a{sv}, from its keys and values, which takes the floating values.
private func dictionary(_ entries: [(String, OpaquePointer?)]) -> OpaquePointer {
    let children: [OpaquePointer?] = entries.map { key, value in
        g_variant_new_dict_entry(g_variant_new_string(key), g_variant_new_variant(value))
    }
    // With no type, as there's an entry, from which GLib takes it.
    return children.withUnsafeBufferPointer { g_variant_new_array(nil, $0.baseAddress, gsize($0.count)) }
}
