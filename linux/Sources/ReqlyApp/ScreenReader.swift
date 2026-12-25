import CGio
import CGtk
import Foundation
import GtkBinding
import LinuxApps

/// Whether a screen reader runs: as the accessibility bus says, by org.a11y.Status's
/// ScreenReaderEnabled, which the desktop turns on with its screen reader, as GNOME does from
/// its `screen-reader-enabled` setting and Plasma from its own; or as your processes show, by
/// Orca's, as Orca started by a command, such as `orca --replace`, leaves the bus's word as it
/// was. Reqly asks the bus as it starts, then follows its changes, and looks for Orca each time
/// it's asked. While one runs, a toast with a button, such as Show or Undo, stays until it's used
/// or closed, as Tab may take a while to reach it, and every toast shows at once: see
/// ``DetailsBlocks/toast(_:from:button:isUrgent:onButton:)``.
@MainActor
enum ScreenReader {
    static let bus = "org.a11y.Bus"
    static let path = "/org/a11y/bus"
    static let interface = "org.a11y.Status"
    static let property = "ScreenReaderEnabled"

    /// Whether one runs, as the bus last said, or as Orca's process shows.
    static var isRunning: Bool { isTurnedOn || orcaRuns(as: getuid()) }

    /// Whether the bus last said one runs: not until it has.
    private(set) static var isTurnedOn = false
    private static var connection: OpaquePointer?
    private static var subscription: UInt32 = 0
    /// Counts the questions, so an answer that comes after a later change is dropped.
    private static var asked = 0

    /// Follows it on `connection`, the session bus's, from now on.
    static func follow(on connection: OpaquePointer) {
        guard self.connection == nil else { return }
        g_object_ref(raw(connection))
        self.connection = connection
        subscription = g_dbus_connection_signal_subscribe(
            connection, bus, "org.freedesktop.DBus.Properties", "PropertiesChanged", path, interface,
            G_DBUS_SIGNAL_FLAGS_NONE, propertiesChangedCall, nil, nil)
        ask()
    }

    /// Asks the bus, which answers in a while, or never, as when nothing serves it.
    private static func ask() {
        guard let connection else { return }
        asked += 1
        let turn = asked
        let (callback, context) = whenReady { _, result in answered(result, turn: turn) }
        g_dbus_connection_call(
            connection, bus, path, "org.freedesktop.DBus.Properties", "Get",
            tuple([g_variant_new_string(interface), g_variant_new_string(property)]), nil, G_DBUS_CALL_FLAGS_NONE,
            -1, nil, callback, context)
    }

    private static func answered(_ result: OpaquePointer?, turn: Int) {
        guard let connection, let reply = g_dbus_connection_call_finish(connection, result, nil) else { return }
        defer { g_variant_unref(reply) }
        guard turn == asked, string(g_variant_get_type_string(reply)) == "(v)" else { return }
        let boxed = g_variant_get_child_value(reply, 0)
        defer { g_variant_unref(boxed) }
        let value = g_variant_get_variant(boxed)
        defer { g_variant_unref(value) }
        if g_variant_classify(value) == G_VARIANT_CLASS_BOOLEAN {
            isTurnedOn = g_variant_get_boolean(value) != 0
        }
    }

    /// The bus's PropertiesChanged for org.a11y.Status: the new value, or a question for it, when
    /// it only says the value changed.
    fileprivate static func changed(_ parameters: OpaquePointer) {
        guard string(g_variant_get_type_string(parameters)) == "(sa{sv}as)" else { return }
        let values = g_variant_get_child_value(parameters, 1)
        defer { g_variant_unref(values) }
        if let value = g_variant_lookup_value(values, property, nil) {
            defer { g_variant_unref(value) }
            if g_variant_classify(value) == G_VARIANT_CLASS_BOOLEAN {
                // An answer still to come is older.
                asked += 1
                isTurnedOn = g_variant_get_boolean(value) != 0
            }
            return
        }
        let invalidated = g_variant_get_child_value(parameters, 2)
        defer { g_variant_unref(invalidated) }
        let names = (0..<g_variant_n_children(invalidated)).compactMap { index -> String? in
            let name = g_variant_get_child_value(invalidated, index)
            defer { g_variant_unref(name) }
            return string(g_variant_get_string(name, nil))
        }
        if names.contains(property) {
            ask()
        }
    }

    /// Whether Orca runs as `uid`, as `proc` shows: Orca names its process "orca" as it starts,
    /// however it was started. Not another user's, such as the login screen's own, nor a program
    /// that is itself called orca, such as the ORCA chemistry program: Orca is a Python script,
    /// run by Python.
    nonisolated static func orcaRuns(as uid: UInt32, in proc: String = "/proc") -> Bool {
        Processes.all(in: proc).contains { pid in
            let comm = try? String(contentsOfFile: "\(proc)/\(pid)/comm", encoding: .utf8)
            guard comm == "orca\n", Processes.uid(of: pid, in: proc) == uid else { return false }
            // One that hides its program still counts.
            return Processes.program(of: pid, in: proc).map { !$0.hasSuffix("/orca") } ?? true
        }
    }
}

// GDBus calls it in the main context, where Reqly subscribed.
private let propertiesChangedCall: GDBusSignalCallback = { _, _, _, _, _, parameters, _ in
    guard let parameters else { return }
    let unchecked = Unchecked(parameters)
    MainActor.assumeIsolated { ScreenReader.changed(unchecked.value) }
}

/// A tuple of GVariants, such as a call's parameters, which takes the floating children.
private func tuple(_ children: [OpaquePointer?]) -> OpaquePointer {
    children.withUnsafeBufferPointer { g_variant_new_tuple($0.baseAddress, gsize($0.count)) }
}
