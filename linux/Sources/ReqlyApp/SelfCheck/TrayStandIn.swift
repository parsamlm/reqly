import CGio
import CGtk
import Foundation
import GtkBinding
import LinuxDesktop

/// The tray part's stand-in for a panel: org.kde.StatusNotifierWatcher, with a host that shows
/// icons, as GNOME's AppIndicator extension, Plasma and Cinnamon serve it, on the session bus, on
/// a connection of its own, and only while the part runs, so every other part finds no
/// notification area. It keeps who registered, and the signals Reqly's item and menu send, and
/// asks them what panels ask. Reqly answers on the main thread the stand-in runs on, so each call
/// it makes to Reqly waits without holding the thread up.
@MainActor
final class TrayStandIn {
    /// An item that registered: the name it gave, and who sent it, by their unique name.
    struct Registration: Equatable {
        var service: String
        var sender: String
    }

    /// A signal Reqly's item or menu sent, with its parameters as GLib prints them, and when the
    /// stand-in heard it, in monotonic microseconds.
    struct Heard {
        var name: String
        var parameters: String
        var at: Int
    }

    /// How a watcher says a host came or went: with a signal for each, as KDE's does, or by
    /// changing IsStatusNotifierHostRegistered, which its GDBus skeleton says with
    /// PropertiesChanged, as Cinnamon's xapp-sn-watcher does, with a signal only as one comes.
    enum Watcher {
        case kde, cinnamon
    }

    /// Who registered, in order.
    private(set) var registrations: [Registration] = []
    /// What the items and menus on the bus sent, in order.
    private(set) var heard: [Heard] = []
    /// Whether a host shows icons, as IsStatusNotifierHostRegistered says.
    private(set) var hostRegistered: Bool
    /// How many registrations it was asked for, answered or not.
    private(set) var asked = 0
    /// How long the next registration waits for its answer, as GNOME's extension's does until
    /// GNOME Shell has started, or nil for none.
    var answersNextLate: Double?
    /// Whether the next registration is refused, when its answer goes.
    var refusesNext = false
    private let address: String
    private var connection: OpaquePointer?
    private var objects: [UInt32] = []
    private var subscriptions: [UInt32] = []

    /// Connects to the session bus at `address` and takes the watcher's name there, as a panel
    /// does as it starts, with a host registered, or none.
    init(address: String, hostRegistered: Bool = true) throws {
        self.address = address
        self.hostRegistered = hostRegistered
        try comeBack()
    }

    /// Its unique name on the bus, while it's there.
    var uniqueName: String? {
        connection.flatMap { GtkBinding.string(g_dbus_connection_get_unique_name($0)) }
    }

    /// Comes back to the bus, connecting again if it vanished, serves the watcher and takes its
    /// name, as a panel does as it starts.
    func comeBack() throws {
        if connection == nil {
            let connection = try NotificationsStandIn.connect(to: address)
            self.connection = connection
            let hear: @MainActor (String, OpaquePointer?) -> Void = { [weak self] name, parameters in
                let printed = parameters.flatMap { takeString(g_variant_print($0, 0)) } ?? ""
                self?.heard.append(Heard(name: name, parameters: printed, at: monotonicMicroseconds()))
            }
            subscriptions = [
                busSubscribe(to: DBusMenu.interface, at: DBusMenu.path, on: connection, hear),
                busSubscribe(to: StatusNotifierItem.interface, at: StatusNotifierItem.path, on: connection, hear),
            ]
        }
        guard let connection else { return }
        if objects.isEmpty {
            do {
                objects = try busRegister(
                    BusObject(
                        call: { [weak self] call in self?.called(call) },
                        property: { [weak self] _, name in self?.property(name) }),
                    at: StatusNotifierItem.watcherPath, introspection: Self.introspection, on: connection)
            } catch {
                throw SelfCheck.Failure("the stand-in couldn't serve the watcher: \(error.message)")
            }
        }
        // Of DBUS_NAME_FLAG_DO_NOT_QUEUE, 4. The bus answers 1 to the name's new owner.
        let answer = try busDaemon("RequestName", "('\(StatusNotifierItem.watcherName)', uint32 4)")
        defer { g_variant_unref(answer) }
        guard variantChild(answer, 0, { g_variant_get_uint32($0) }) == 1 else {
            throw SelfCheck.Failure("the stand-in couldn't take \(StatusNotifierItem.watcherName)")
        }
    }

    /// Lets the watcher's name go, as GNOME's extension does as the screen locks, in its order:
    /// it says no host shows icons while it still has the name, then lets the name go, then stops
    /// serving the watcher, so a reader that asks it about a host as it hears the signal gets no
    /// answer.
    func leave() throws {
        guard let connection else { return }
        busEmit(
            "StatusNotifierHostUnregistered", of: StatusNotifierItem.watcherName, from: StatusNotifierItem.watcherPath,
            on: connection)
        g_variant_unref(try busDaemon("ReleaseName", "('\(StatusNotifierItem.watcherName)',)"))
        busUnregister(objects, on: connection)
        objects = []
    }

    /// Goes without a word, as Cinnamon's watcher did as it crashed: its connection closes.
    func vanish() {
        guard let connection else { return }
        for subscription in subscriptions {
            g_dbus_connection_signal_unsubscribe(connection, subscription)
        }
        subscriptions = []
        busUnregister(objects, on: connection)
        objects = []
        g_dbus_connection_close_sync(connection, nil, nil)
        g_object_unref(raw(connection))
        self.connection = nil
    }

    /// Says a host has come, or that none shows icons any more, as `watcher`'s does.
    func setHost(_ registered: Bool, as watcher: Watcher = .kde) {
        hostRegistered = registered
        guard let connection else { return }
        if watcher == .cinnamon {
            let changed = Self.variant(
                "('\(StatusNotifierItem.watcherName)', {'IsStatusNotifierHostRegistered': <\(registered)>}, @as [])")
            busEmit(
                "PropertiesChanged", of: "org.freedesktop.DBus.Properties", from: StatusNotifierItem.watcherPath,
                with: changed, on: connection)
            g_variant_unref(changed)
            guard registered else { return }
        }
        busEmit(
            registered ? "StatusNotifierHostRegistered" : "StatusNotifierHostUnregistered",
            of: StatusNotifierItem.watcherName, from: StatusNotifierItem.watcherPath, on: connection)
    }

    /// Forgets the signals it heard.
    func forgetHeard() {
        heard = []
    }

    /// Calls `method` of `interface` on `destination`'s object at `path`, as a panel does, with
    /// `parameters` in GLib's text for a GVariant, and gives the answer as `read` reads it, or
    /// why there's none.
    func call<Answer: Sendable>(
        _ method: String, of interface: String, at path: String, on destination: String, with parameters: String = "()",
        _ read: @escaping @MainActor (OpaquePointer) -> Answer
    ) async -> Result<Answer, SelfCheck.Failure> {
        guard let connection else { return .failure(SelfCheck.Failure("the stand-in isn't on the bus")) }
        let value = Self.variant(parameters)
        defer { g_variant_unref(value) }
        return await withCheckedContinuation { done in
            busCall(method, of: interface, at: path, on: destination, with: value, over: connection) { answer in
                switch answer {
                case .success(let reply): done.resume(returning: .success(read(reply)))
                case .failure(let error): done.resume(returning: .failure(SelfCheck.Failure(error.message)))
                }
            }
        }
    }

    /// Whether anyone has `name` on the bus.
    func hasOwner(_ name: String) throws -> Bool {
        let answer = try busDaemon("NameHasOwner", "('\(name)',)")
        defer { g_variant_unref(answer) }
        return variantChild(answer, 0) { variantBool($0) } == true
    }

    /// The unique name that has `name` on the bus, or nil when nobody has it.
    func owner(of name: String) -> String? {
        guard let answer = try? busDaemon("GetNameOwner", "('\(name)',)") else { return nil }
        defer { g_variant_unref(answer) }
        return variantChild(answer, 0) { variantString($0) }
    }

    /// Asks the bus itself, which answers at once, so this waits for its answer, which the caller
    /// unrefs.
    private func busDaemon(_ method: String, _ parameters: String) throws -> OpaquePointer {
        guard let connection else { throw SelfCheck.Failure("the stand-in isn't on the bus") }
        let value = Self.variant(parameters)
        defer { g_variant_unref(value) }
        var error: UnsafeMutablePointer<GError>?
        guard
            let reply = g_dbus_connection_call_sync(
                connection, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", method, value,
                nil, G_DBUS_CALL_FLAGS_NONE, 5000, nil, &error)
        else { throw SelfCheck.Failure("the bus didn't answer \(method): \(message(error))") }
        return reply
    }

    private func called(_ call: BusCall) {
        let name = variantChild(call.parameters, 0) { variantString($0) } ?? ""
        switch call.method {
        case "RegisterStatusNotifierItem":
            asked += 1
            let refuses = refusesNext
            refusesNext = false
            guard let late = answersNextLate else {
                answer(call, name, refuses: refuses)
                return
            }
            answersNextLate = nil
            // Even once it has left, as its connection stays.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(late * 1000)))
                self?.answer(call, name, refuses: refuses)
            }
        case "RegisterStatusNotifierHost":
            call.returns()
            setHost(true)
        default:
            call.refuses("The watcher has no \(call.method).")
        }
    }

    /// Refuses the item `name`, or takes it, as the watcher does, and says so.
    private func answer(_ call: BusCall, _ name: String, refuses: Bool) {
        guard !refuses else {
            call.refuses("The stand-in refuses this one.")
            return
        }
        registrations.append(Registration(service: name, sender: call.sender))
        call.returns()
        if let connection {
            busEmit(
                "StatusNotifierItemRegistered", of: StatusNotifierItem.watcherName,
                from: StatusNotifierItem.watcherPath, with: variantTuple([g_variant_new_string(name)]),
                on: connection)
        }
    }

    private func property(_ name: String) -> OpaquePointer? {
        switch name {
        case "RegisteredStatusNotifierItems":
            variantArray(of: "s", registrations.map { g_variant_new_string($0.service) })
        case "IsStatusNotifierHostRegistered": g_variant_new_boolean(cBool(hostRegistered))
        case "ProtocolVersion": g_variant_new_int32(0)
        default: nil
        }
    }

    /// A GVariant from GLib's text for it, such as "(int32 0, 'clicked')", which the caller unrefs.
    static func variant(_ text: String) -> OpaquePointer {
        var error: UnsafeMutablePointer<GError>?
        guard let value = g_variant_parse(nil, text, nil, nil, &error) else {
            preconditionFailure("\(text) isn't a GVariant: \(message(error))")
        }
        return value
    }

    private static let introspection = """
        <node>
          <interface name="org.kde.StatusNotifierWatcher">
            <method name="RegisterStatusNotifierItem"><arg name="service" type="s" direction="in"/></method>
            <method name="RegisterStatusNotifierHost"><arg name="service" type="s" direction="in"/></method>
            <property name="RegisteredStatusNotifierItems" type="as" access="read"/>
            <property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
            <property name="ProtocolVersion" type="i" access="read"/>
            <signal name="StatusNotifierItemRegistered"><arg type="s"/></signal>
            <signal name="StatusNotifierItemUnregistered"><arg type="s"/></signal>
            <signal name="StatusNotifierHostRegistered"/>
            <signal name="StatusNotifierHostUnregistered"/>
          </interface>
        </node>
        """
}

/// The tray part's stand-in for logind, on a D-Bus of its own: your session, at the path that
/// means the caller's own, and whether it's locked, which it says has changed as logind does,
/// from the session's own path.
@MainActor
final class LogindStandIn {
    /// The session's own path, as logind names a session "_32" for its ID, 2, escaped.
    static let ownPath = "/org/freedesktop/login1/session/_32"

    private(set) var isLocked = false
    private let connection: OpaquePointer
    private var objects: [UInt32] = []

    /// Connects to the bus at `address` and takes logind's name there.
    init(address: String) throws {
        connection = try NotificationsStandIn.connect(to: address)
        do {
            objects = try busRegister(
                BusObject(
                    call: { call in call.refuses("The stand-in's session has no \(call.method).") },
                    property: { [weak self] _, name in
                        name == "LockedHint" ? g_variant_new_boolean(cBool(self?.isLocked ?? false)) : nil
                    }),
                at: SessionLock.sessionPath, introspection: Self.introspection, on: connection)
        } catch {
            throw SelfCheck.Failure("the stand-in couldn't serve a session: \(error.message)")
        }
        let request = TrayStandIn.variant("('\(SessionLock.logindName)', uint32 4)")
        defer { g_variant_unref(request) }
        var error: UnsafeMutablePointer<GError>?
        guard
            let reply = g_dbus_connection_call_sync(
                connection, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                request, nil, G_DBUS_CALL_FLAGS_NONE, 5000, nil, &error)
        else { throw SelfCheck.Failure("the stand-in couldn't take \(SessionLock.logindName): \(message(error))") }
        g_variant_unref(reply)
    }

    /// Locks or unlocks the session, and, if it `says`, says so, as logind's PropertiesChanged
    /// does, from the session's own path, not the one that means the caller's.
    func setLocked(_ locked: Bool, says: Bool = true) {
        isLocked = locked
        guard says else { return }
        let changed = TrayStandIn.variant(
            "('\(SessionLock.sessionInterface)', {'LockedHint': <\(locked)>}, @as [])")
        defer { g_variant_unref(changed) }
        g_dbus_connection_emit_signal(
            connection, nil, Self.ownPath, "org.freedesktop.DBus.Properties", "PropertiesChanged", changed, nil)
    }

    /// Leaves the bus.
    func stop() {
        busUnregister(objects, on: connection)
        objects = []
        g_dbus_connection_close_sync(connection, nil, nil)
    }

    isolated deinit {
        g_object_unref(raw(connection))
    }

    private static let introspection = """
        <node>
          <interface name="org.freedesktop.login1.Session">
            <property name="LockedHint" type="b" access="read"/>
          </interface>
        </node>
        """
}
