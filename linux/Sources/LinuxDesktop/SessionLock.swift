import CGio
import Foundation

/// Whether your login session is locked, as logind's `LockedHint` says on the system bus, or on
/// the bus at an address a test run names, as the self-check's stand-in for logind's. GNOME Shell
/// sets it as it locks and unlocks the screen. GNOME's AppIndicator extension, and with it the
/// notification area, goes while the screen is locked, so Reqly hidden in the panel waits for it
/// rather than showing its window over the lock. When logind can't be reached, or doesn't say,
/// the session counts as unlocked. Every call is asynchronous.
@MainActor
public final class SessionLock {
    public static let logindName = "org.freedesktop.login1"
    /// logind's object for the session of whoever asks.
    public static let sessionPath = "/org/freedesktop/login1/session/auto"
    public static let sessionInterface = "org.freedesktop.login1.Session"

    /// The stand-in's bus, or nil for the system bus.
    public let address: String?
    /// Whether the session is locked, as logind last said.
    public private(set) var isLocked = false
    /// Whether logind answered the last time it was asked, for the self-check.
    public private(set) var logindAnswered = false
    /// The lock changed, or logind said so again.
    public var onChange: (@MainActor () -> Void)?

    private var connection: OpaquePointer?
    private var subscription: UInt32 = 0
    private var isConnecting = false
    /// What waits for the connection, to read once it's there.
    private var waiting: [@MainActor (Bool) -> Void] = []

    public init(address: String? = nil) {
        self.address = address
    }

    /// Stops following the lock, and lets the connection go: the system bus's is GLib's shared one,
    /// which this only held a reference to.
    public func close() {
        guard let connection else { return }
        if subscription != 0 {
            g_dbus_connection_signal_unsubscribe(connection, subscription)
            subscription = 0
        }
        g_object_unref(UnsafeMutableRawPointer(connection))
        self.connection = nil
    }

    /// Reads `LockedHint` again, connecting first the first time, then runs `body` with whether
    /// the session is locked.
    public func read(_ body: (@MainActor (Bool) -> Void)? = nil) {
        guard let connection else {
            if let body {
                waiting.append(body)
            }
            connect()
            return
        }
        busRead(
            "LockedHint", of: Self.sessionInterface, at: Self.sessionPath, on: Self.logindName, over: connection
        ) { [weak self] answer in
            guard let self else { return }
            let wasLocked = isLocked
            switch answer {
            case .success(let value):
                logindAnswered = true
                isLocked = variantBool(value) ?? false
            case .failure:
                logindAnswered = false
                isLocked = false
            }
            body?(isLocked)
            if isLocked != wasLocked {
                onChange?()
            }
        }
    }

    private func connect() {
        guard !isConnecting else { return }
        isConnecting = true
        let connected: @MainActor (OpaquePointer?) -> Void = { [weak self] connection in
            guard let self else {
                if let connection {
                    g_object_unref(UnsafeMutableRawPointer(connection))
                }
                return
            }
            isConnecting = false
            guard let connection else {
                // No logind: the session counts as unlocked.
                logindAnswered = false
                isLocked = false
                let waiting = waiting
                self.waiting = []
                waiting.forEach { $0(false) }
                return
            }
            // A system bus that restarts would end Reqly with it otherwise.
            g_dbus_connection_set_exit_on_close(connection, 0)
            self.connection = connection
            // Any session's change, as the signal names the session's own path rather than
            // auto's: reading again tells whether it was this one's.
            subscription = busSubscribe(
                to: "org.freedesktop.DBus.Properties", at: nil, arg0: Self.sessionInterface, on: connection
            ) { [weak self] name, _ in
                if name == "PropertiesChanged" {
                    self?.read()
                }
            }
            let waiting = waiting
            self.waiting = []
            read { locked in waiting.forEach { $0(locked) } }
        }
        let hook = BusHook<ConnectedBody>(connected).retained()
        if let address {
            let flags = GDBusConnectionFlags(
                rawValue: G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT.rawValue
                    | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION.rawValue)
            g_dbus_connection_new_for_address(address, flags, nil, nil, addressConnected, hook)
        } else {
            g_bus_get(G_BUS_TYPE_SYSTEM, nil, systemBusConnected, hook)
        }
    }
}

private typealias ConnectedBody = @MainActor (OpaquePointer?) -> Void

private let systemBusConnected: GAsyncReadyCallback = { _, result, context in
    let body = Unmanaged<BusHook<ConnectedBody>>.fromOpaque(context!).takeRetainedValue().body
    var error: UnsafeMutablePointer<GError>?
    let connection = BusValue(g_bus_get_finish(result, &error))
    if let error {
        g_error_free(error)
    }
    MainActor.assumeIsolated { body(connection.value) }
}

private let addressConnected: GAsyncReadyCallback = { _, result, context in
    let body = Unmanaged<BusHook<ConnectedBody>>.fromOpaque(context!).takeRetainedValue().body
    var error: UnsafeMutablePointer<GError>?
    let connection = BusValue(g_dbus_connection_new_for_address_finish(result, &error))
    if let error {
        g_error_free(error)
    }
    MainActor.assumeIsolated { body(connection.value) }
}
