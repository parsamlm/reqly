import CGio
import Foundation

// What the notification area's item, its menu and the session's lock share of GDBus, as do the
// self-check's stand-ins for a panel and logind: objects Reqly serves, names it owns or follows,
// signals it hears, and calls whose answers come later, each with a Swift closure for GDBus to
// call. GDBus calls them in the main context, on the main
// thread, where Reqly registered them, so each runs as main-actor code: MainActor.assumeIsolated
// checks that, and traps if it's not so.

/// A pointer carried into the main actor's code, which Swift can't check: GDBus hands it over on
/// the main thread, and it's used there.
struct BusValue<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// A Swift closure handed to GDBus as a callback's context.
final class BusHook<Body: Sendable>: Sendable {
    let body: Body
    init(_ body: Body) { self.body = body }

    /// Retained, for GDBus to release with ``busRelease``.
    func retained() -> UnsafeMutableRawPointer { Unmanaged.passRetained(self).toOpaque() }

    static func from(_ context: UnsafeMutableRawPointer?) -> Body {
        Unmanaged<BusHook<Body>>.fromOpaque(context!).takeUnretainedValue().body
    }
}

/// Releases a hook GDBus held.
let busRelease: GDestroyNotify = { context in
    Unmanaged<AnyObject>.fromOpaque(context!).release()
}

// MARK: - Objects Reqly serves

/// A method call to one of Reqly's objects: which interface and method, its parameters, and the
/// invocation to answer, which takes the answer, or an error.
public struct BusCall: @unchecked Sendable {
    /// Who called, by their unique name on the bus.
    public let sender: String
    public let interface: String
    public let method: String
    public let parameters: OpaquePointer?
    let invocation: OpaquePointer?

    /// Answers with `value`, a floating tuple, or with nothing.
    public func returns(_ value: OpaquePointer? = nil) {
        g_dbus_method_invocation_return_value(invocation, value)
    }

    /// Answers with D-Bus's InvalidArgs, as for an id the menu doesn't have.
    public func refuses(_ message: String) {
        g_dbus_method_invocation_return_dbus_error(invocation, "org.freedesktop.DBus.Error.InvalidArgs", message)
    }
}

/// What an object does with its calls and gives for its properties, by interface and name.
public struct BusObject: Sendable {
    let call: @MainActor (BusCall) -> Void
    let property: @MainActor (_ interface: String, _ name: String) -> OpaquePointer?

    /// `property` gives a floating value, or nil for a property the object doesn't have.
    public init(
        call: @escaping @MainActor (BusCall) -> Void,
        property: @escaping @MainActor (_ interface: String, _ name: String) -> OpaquePointer?
    ) {
        self.call = call
        self.property = property
    }
}

private let objectCall: GDBusInterfaceMethodCallFunc = {
    _, sender, _, interface, method, parameters, invocation, context
    in
    let object = BusHook<BusObject>.from(context)
    let call = BusCall(
        sender: sender.map { String(cString: $0) } ?? "", interface: interface.map { String(cString: $0) } ?? "",
        method: method.map { String(cString: $0) } ?? "", parameters: parameters, invocation: invocation)
    MainActor.assumeIsolated { object.call(call) }
}

private let objectProperty: GDBusInterfaceGetPropertyFunc = { _, _, _, interface, name, error, context in
    let object = BusHook<BusObject>.from(context)
    let interface = interface.map { String(cString: $0) } ?? ""
    let name = name.map { String(cString: $0) } ?? ""
    let value = MainActor.assumeIsolated { BusValue(object.property(interface, name)) }.value
    if value == nil {
        g_set_error_literal(
            error, g_dbus_error_quark(), Int32(G_DBUS_ERROR_UNKNOWN_PROPERTY.rawValue), "Reqly has no \(name).")
    }
    return value
}

/// The one table of callbacks every object shares, which GDBus reads for as long as the objects
/// are on the bus. Nothing changes it once it's made.
nonisolated(unsafe) private let objectTable: UnsafeMutablePointer<GDBusInterfaceVTable> = {
    let table = UnsafeMutablePointer<GDBusInterfaceVTable>.allocate(capacity: 1)
    table.initialize(to: GDBusInterfaceVTable())
    table.pointee.method_call = objectCall
    table.pointee.get_property = objectProperty
    return table
}()

/// Puts `object` on `connection` at `path`, as each interface in `introspection` describes it,
/// and gives its registrations, to unregister with ``busUnregister(_:on:)``.
@MainActor
public func busRegister(
    _ object: BusObject, at path: String, introspection: String, on connection: OpaquePointer
) throws(GLibError) -> [UInt32] {
    var error: UnsafeMutablePointer<GError>?
    guard let node = g_dbus_node_info_new_for_xml(introspection, &error) else {
        throw GLibError.taking(error, or: "Reqly couldn't read its own D-Bus interface")
    }
    defer { g_dbus_node_info_unref(node) }
    var registrations: [UInt32] = []
    var index = 0
    while let interface = node.pointee.interfaces?[index] {
        index += 1
        let hook = BusHook(object).retained()
        let id = g_dbus_connection_register_object(connection, path, interface, objectTable, hook, busRelease, &error)
        guard id != 0 else {
            busUnregister(registrations, on: connection)
            throw GLibError.taking(error, or: "Reqly couldn't put \(path) on the session bus")
        }
        registrations.append(id)
    }
    return registrations
}

@MainActor
public func busUnregister(_ registrations: [UInt32], on connection: OpaquePointer) {
    for id in registrations {
        g_dbus_connection_unregister_object(connection, id)
    }
}

// MARK: - Names

private typealias NameBody = @MainActor (_ owner: String?) -> Void

private let nameAcquired: GBusNameAcquiredCallback = { _, _, context in
    let body = BusHook<NameBody>.from(context)
    MainActor.assumeIsolated { body("") }
}

private let nameLost: GBusNameLostCallback = { _, _, context in
    let body = BusHook<NameBody>.from(context)
    MainActor.assumeIsolated { body(nil) }
}

private let nameAppeared: GBusNameAppearedCallback = { _, _, owner, context in
    let body = BusHook<NameBody>.from(context)
    let owner = owner.map { String(cString: $0) } ?? ""
    MainActor.assumeIsolated { body(owner) }
}

private let nameVanished: GBusNameVanishedCallback = { _, _, context in
    let body = BusHook<NameBody>.from(context)
    MainActor.assumeIsolated { body(nil) }
}

/// Asks for `name` on `connection`: `body` runs with "" once it's Reqly's, and with nil when it
/// can't be, or goes. Gives the request, to let go of with g_bus_unown_name.
@MainActor
func busOwn(_ name: String, on connection: OpaquePointer, _ body: @escaping @MainActor (_ owned: String?) -> Void)
    -> UInt32
{
    let hook = BusHook<NameBody>(body).retained()
    return g_bus_own_name_on_connection(
        connection, name, G_BUS_NAME_OWNER_FLAGS_DO_NOT_QUEUE, nameAcquired, nameLost, hook, busRelease)
}

/// Follows `name` on `connection`: `body` runs with its owner's unique name as it's there, at
/// once if it is, and with nil as it goes, or isn't. Gives the watch, to end with
/// g_bus_unwatch_name.
@MainActor
func busWatch(_ name: String, on connection: OpaquePointer, _ body: @escaping @MainActor (_ owner: String?) -> Void)
    -> UInt32
{
    let hook = BusHook<NameBody>(body).retained()
    return g_bus_watch_name_on_connection(
        connection, name, G_BUS_NAME_WATCHER_FLAGS_NONE, nameAppeared, nameVanished, hook, busRelease)
}

// MARK: - Signals

private typealias SignalBody = @MainActor (_ name: String, _ parameters: BusValue<OpaquePointer?>) -> Void

private let signalCall: GDBusSignalCallback = { _, _, _, _, name, parameters, context in
    let body = BusHook<SignalBody>.from(context)
    let name = name.map { String(cString: $0) } ?? ""
    let parameters = BusValue(parameters)
    MainActor.assumeIsolated { body(name, parameters) }
}

/// Hears the signals on `interface` at `path`, any path when it's nil, with `arg0` first when
/// that's given, from anyone on the bus. `body` gets each signal's name and parameters, which
/// last only while it runs. Gives the subscription, to end with
/// g_dbus_connection_signal_unsubscribe.
@MainActor
public func busSubscribe(
    to interface: String, at path: String?, arg0: String? = nil, on connection: OpaquePointer,
    _ body: @escaping @MainActor (_ name: String, _ parameters: OpaquePointer?) -> Void
) -> UInt32 {
    let hook = BusHook<SignalBody> { name, parameters in body(name, parameters.value) }.retained()
    return g_dbus_connection_signal_subscribe(
        connection, nil, interface, nil, path, arg0, G_DBUS_SIGNAL_FLAGS_NONE, signalCall, hook, busRelease)
}

/// Sends the signal `member` of `interface` from `path`, to everyone listening, with `parameters`,
/// a floating tuple, or none.
@MainActor
public func busEmit(
    _ member: String, of interface: String, from path: String, with parameters: OpaquePointer? = nil,
    on connection: OpaquePointer
) {
    g_dbus_connection_emit_signal(connection, nil, path, interface, member, parameters, nil)
}

// MARK: - Calls

private typealias ReplyBody = @MainActor (Result<BusValue<OpaquePointer>, GLibError>) -> Void

private let replyCall: GAsyncReadyCallback = { source, result, context in
    let body = Unmanaged<BusHook<ReplyBody>>.fromOpaque(context!).takeRetainedValue().body
    var error: UnsafeMutablePointer<GError>?
    let reply = g_dbus_connection_call_finish(OpaquePointer(source), result, &error)
    let answer: Result<BusValue<OpaquePointer>, GLibError> =
        reply.map { .success(BusValue($0)) } ?? .failure(GLibError.taking(error, or: "D-Bus gave no answer"))
    MainActor.assumeIsolated { body(answer) }
    if let reply {
        g_variant_unref(reply)
    }
}

/// Calls `method` of `interface` on `destination`'s object at `path`, with `parameters`, a
/// floating tuple, or none, and runs `body` with the answer, a tuple that lasts while it runs, or
/// with why there's none, within `seconds`.
@MainActor
public func busCall(
    _ method: String, of interface: String, at path: String, on destination: String, with parameters: OpaquePointer?,
    over connection: OpaquePointer, seconds: Double = 5,
    _ body: @escaping @MainActor (Result<OpaquePointer, GLibError>) -> Void
) {
    let hook = BusHook<ReplyBody> { answer in body(answer.map(\.value)) }.retained()
    g_dbus_connection_call(
        connection, destination, path, interface, method, parameters, nil, G_DBUS_CALL_FLAGS_NO_AUTO_START,
        Int32(seconds * 1000), nil, replyCall, hook)
}

/// Reads the property `name` of `interface` on `destination`'s object at `path`, through
/// org.freedesktop.DBus.Properties, and runs `body` with its value, which lasts while it runs.
@MainActor
public func busRead(
    _ name: String, of interface: String, at path: String, on destination: String, over connection: OpaquePointer,
    _ body: @escaping @MainActor (Result<OpaquePointer, GLibError>) -> Void
) {
    let parameters = variantTuple([g_variant_new_string(interface), g_variant_new_string(name)])
    busCall(
        "Get", of: "org.freedesktop.DBus.Properties", at: path, on: destination, with: parameters, over: connection
    ) { answer in
        switch answer {
        case .success(let reply):
            // (v), with the value inside.
            let boxed = g_variant_get_child_value(reply, 0)
            defer { g_variant_unref(boxed) }
            let value = g_variant_get_variant(boxed)!
            defer { g_variant_unref(value) }
            body(.success(value))
        case .failure(let error):
            body(.failure(error))
        }
    }
}

// MARK: - Values

/// A tuple of GVariants, which takes the floating children.
public func variantTuple(_ children: [OpaquePointer?]) -> OpaquePointer {
    children.withUnsafeBufferPointer { g_variant_new_tuple($0.baseAddress, gsize($0.count)) }
}

/// An array of GVariants of `type`, such as "i" or "(ia{sv})", which takes the floating children.
public func variantArray(of type: String, _ children: [OpaquePointer?]) -> OpaquePointer {
    let elementType = g_variant_type_new(type)
    defer { g_variant_type_free(elementType) }
    return children.withUnsafeBufferPointer { g_variant_new_array(elementType, $0.baseAddress, gsize($0.count)) }
}

/// A child of a tuple or an array, which lasts while `body` runs.
public func variantChild<T>(_ container: OpaquePointer?, _ index: Int, _ body: (OpaquePointer) -> T) -> T {
    let value = g_variant_get_child_value(container, gsize(index))!
    defer { g_variant_unref(value) }
    return body(value)
}

/// A tuple's or an array's children, each as `body` reads it.
public func variantChildren<T>(_ container: OpaquePointer?, _ body: (OpaquePointer) -> T) -> [T] {
    guard let container else { return [] }
    return (0..<Int(g_variant_n_children(container))).map { variantChild(container, $0, body) }
}

/// What a GVariant holds, when it's of `type`, such as "i" or "s".
public func variantInt32(_ value: OpaquePointer) -> Int32? {
    g_variant_is_of_type(value, g_variant_type_checked_("i")) != 0 ? g_variant_get_int32(value) : nil
}

public func variantString(_ value: OpaquePointer) -> String? {
    g_variant_is_of_type(value, g_variant_type_checked_("s")) != 0
        ? String(cString: g_variant_get_string(value, nil)) : nil
}

public func variantBool(_ value: OpaquePointer) -> Bool? {
    g_variant_is_of_type(value, g_variant_type_checked_("b")) != 0 ? g_variant_get_boolean(value) != 0 : nil
}

/// The type string of `value`, such as "(iisvu)".
public func variantType(_ value: OpaquePointer?) -> String {
    value.flatMap { g_variant_get_type_string($0) }.map { String(cString: $0) } ?? ""
}
