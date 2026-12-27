import CGio
import Foundation

/// Reqly's icon in your panel's notification area: `org.kde.StatusNotifierItem` at
/// `/StatusNotifierItem`, under the name `org.kde.StatusNotifierItem-<pid>-1`, which it registers
/// with the watcher, `org.kde.StatusNotifierWatcher`, and its menu, a ``DBusMenu``, as KDE's
/// Plasma, Ubuntu's AppIndicator extension for GNOME and Cinnamon's panel show them. GTK 4 has
/// no notification area of its own.
///
/// The icon is a name in the icon theme, the package's in hicolor, which the panel looks up
/// itself, with `IconThemePath`, the folder Reqly writes its own icons to, for runs from the build
/// folder. It's a menu, `ItemIsMenu`: a click opens it, and Activate and SecondaryActivate, as
/// Cinnamon's click and GNOME's middle click send, open Reqly. The token a panel sends first
/// with `ProvideXdgActivationToken`, as Plasma's and GNOME's do, is for the window that click
/// brings forward.
///
/// It follows the watcher: it registers as soon as one is on the bus, again each time one comes
/// back, as GNOME's does after each lock of the screen, and again a few seconds after a watcher
/// that's still there didn't take it. The icon shows only while the watcher says a host, a panel,
/// shows icons, with a signal of its own, as KDE's does, or by the property's change alone, as
/// Cinnamon's does. Every call is asynchronous.
@MainActor
public final class StatusNotifierItem {
    /// Where the icon is.
    public enum State: Equatable, Sendable {
        /// Off the bus, as when the setting is off, or Reqly quits.
        case off
        /// On the bus, with no watcher, so no notification area, at least for now.
        case noWatcher
        /// Registering with the watcher that's there.
        case registering
        /// Registered, and whether a host shows icons.
        case registered(hostShows: Bool)
    }

    public static let path = "/StatusNotifierItem"
    public static let interface = "org.kde.StatusNotifierItem"
    public static let watcherName = "org.kde.StatusNotifierWatcher"
    public static let watcherPath = "/StatusNotifierWatcher"
    /// How long the watcher may take to answer: GNOME's extension answers only once GNOME Shell
    /// has started, as after a restart of the shell on X11, or a slow login.
    public static let registrationSeconds = 25.0
    /// How long Reqly waits before it asks a watcher that didn't take the item again.
    public static let retrySeconds = 3.0

    /// KDE's interface, which the spec's page lacks parts of: `IconThemePath` and
    /// `ProvideXdgActivationToken`. Only what Reqly gives is here, so `GetAll` lists no property
    /// without a value.
    static let introspection = """
        <node>
          <interface name="org.kde.StatusNotifierItem">
            <method name="Activate">
              <arg name="x" type="i" direction="in"/>
              <arg name="y" type="i" direction="in"/>
            </method>
            <method name="SecondaryActivate">
              <arg name="x" type="i" direction="in"/>
              <arg name="y" type="i" direction="in"/>
            </method>
            <method name="ContextMenu">
              <arg name="x" type="i" direction="in"/>
              <arg name="y" type="i" direction="in"/>
            </method>
            <method name="Scroll">
              <arg name="delta" type="i" direction="in"/>
              <arg name="orientation" type="s" direction="in"/>
            </method>
            <method name="ProvideXdgActivationToken">
              <arg name="token" type="s" direction="in"/>
            </method>
            <property name="Category" type="s" access="read"/>
            <property name="Id" type="s" access="read"/>
            <property name="Title" type="s" access="read"/>
            <property name="Status" type="s" access="read"/>
            <property name="WindowId" type="i" access="read"/>
            <property name="IconName" type="s" access="read"/>
            <property name="IconThemePath" type="s" access="read"/>
            <property name="ItemIsMenu" type="b" access="read"/>
            <property name="Menu" type="o" access="read"/>
            <property name="ToolTip" type="(sa(iiay)ss)" access="read"/>
            <signal name="NewTitle"/>
            <signal name="NewIcon"/>
            <signal name="NewToolTip"/>
            <signal name="NewStatus">
              <arg name="status" type="s"/>
            </signal>
          </interface>
        </node>
        """

    private let connection: OpaquePointer
    /// The item's name on the bus, with Reqly's process ID, so two Reqlys, such as the package's
    /// and a development build, never share one.
    public let busName = "org.kde.StatusNotifierItem-\(getpid())-1"
    /// The app ID, which the panel names the item by.
    public let id: String
    public let title: String
    /// The icon's name in the icon theme, and the folder that holds it too.
    public let iconName: String
    public let iconThemePath: String
    public let menu: DBusMenu
    public private(set) var state = State.off {
        didSet {
            if state != oldValue {
                onChange?()
            }
        }
    }
    /// What went wrong last, such as a watcher that refused the item.
    public private(set) var problem: String?
    /// What the icon says under the pointer, after Reqly's name: whether Reqly captures.
    public var tooltip: String {
        didSet {
            if tooltip != oldValue, state != .off {
                busEmit("NewToolTip", of: Self.interface, from: Self.path, on: connection)
                signalsSent.append("NewToolTip")
            }
        }
    }
    /// How many times a watcher has taken the item, for the self-check.
    public private(set) var registered = 0
    /// Each signal the item sent, by its name, for the self-check.
    public private(set) var signalsSent: [String] = []
    /// A click on the icon itself: Activate or SecondaryActivate.
    public var onActivate: (@MainActor () -> Void)?
    /// The token a panel sent for the window its next click brings forward.
    public var onToken: (@MainActor (String) -> Void)?
    /// The state changed.
    public var onChange: (@MainActor () -> Void)?

    private var objects: [UInt32] = []
    private var ownership: UInt32 = 0
    private var watch: UInt32 = 0
    private var hostSignals: UInt32 = 0
    private var hostProperty: UInt32 = 0
    /// Counts each start and stop, so an answer that comes after the item stopped, or started
    /// again, changes nothing.
    private var generation = 0
    /// Counts each registration, and each time the watcher goes or another takes its name, so an
    /// answer from a watcher that has gone, or to an earlier registration, changes nothing. Not
    /// the watcher's unique name: GNOME's extension serves each of its watchers from GNOME Shell's
    /// own connection.
    private var attempt = 0
    /// Whether the watcher that's there has taken the item, so its answer about a host counts.
    private var isTaken = false

    public init(
        connection: OpaquePointer, id: String, title: String = "Reqly", iconName: String, iconThemePath: String,
        tooltip: String, menu: DBusMenu
    ) {
        self.connection = connection
        self.id = id
        self.title = title
        self.iconName = iconName
        self.iconThemePath = iconThemePath
        self.tooltip = tooltip
        self.menu = menu
    }

    /// Whether the icon shows: a watcher has it, and a host shows icons.
    public var showsIcon: Bool { state == .registered(hostShows: true) }

    /// Puts the item and its menu on the bus, takes its name, and follows the watcher.
    public func start() throws(GLibError) {
        guard state == .off else { return }
        generation += 1
        let generation = generation
        do {
            objects = try busRegister(
                BusObject(
                    call: { [weak self] call in self?.answer(call) },
                    property: { [weak self] _, name in self?.property(name) }),
                at: Self.path, introspection: Self.introspection, on: connection)
            try menu.register()
        } catch {
            busUnregister(objects, on: connection)
            objects = []
            throw error
        }
        state = .noWatcher
        // The watcher's word that a host came or went, which IsStatusNotifierHostRegistered says.
        hostSignals = busSubscribe(to: Self.watcherName, at: Self.watcherPath, on: connection) { [weak self] name, _ in
            guard let self, self.generation == generation, name.hasPrefix("StatusNotifierHost") else { return }
            readHost()
        }
        // Cinnamon's watcher only changes the property as its last panel applet goes, which its
        // GDBus skeleton says with PropertiesChanged.
        hostProperty = busSubscribe(
            to: "org.freedesktop.DBus.Properties", at: Self.watcherPath, arg0: Self.watcherName, on: connection
        ) { [weak self] name, parameters in
            guard let self, self.generation == generation, name == "PropertiesChanged",
                Self.namesHost(parameters)
            else { return }
            readHost()
        }
        ownership = busOwn(busName, on: connection) { [weak self] owned in
            guard let self, self.generation == generation else { return }
            guard owned != nil else {
                problem = "Reqly couldn't take the name \(busName) on the session bus."
                attempt += 1
                isTaken = false
                state = .noWatcher
                return
            }
            if watch == 0 {
                watch = busWatch(Self.watcherName, on: connection) { [weak self] owner in
                    guard let self, self.generation == generation else { return }
                    attempt += 1
                    if owner != nil {
                        register()
                    } else {
                        isTaken = false
                        state = .noWatcher
                    }
                }
            }
        }
    }

    /// Takes the item and its menu off the bus and lets its name go, so the icon goes at once, as
    /// the watcher sees the name go.
    public func stop() {
        guard state != .off else { return }
        generation += 1
        if watch != 0 {
            g_bus_unwatch_name(watch)
            watch = 0
        }
        for subscription in [hostSignals, hostProperty] where subscription != 0 {
            g_dbus_connection_signal_unsubscribe(connection, subscription)
        }
        hostSignals = 0
        hostProperty = 0
        if ownership != 0 {
            g_bus_unown_name(ownership)
            ownership = 0
        }
        busUnregister(objects, on: connection)
        objects = []
        menu.unregister()
        isTaken = false
        state = .off
    }

    /// Registers with the watcher that's on the bus, by the item's name. When it doesn't take the
    /// item, or doesn't answer in time, Reqly asks it again a few seconds later, for as long as
    /// it's there. Only the answer to this registration counts, from the watcher it went to: one
    /// that answers after another has taken its name, as GNOME's extension waits behind a watcher
    /// that had the name first, changes nothing.
    private func register() {
        let generation = generation
        attempt += 1
        let attempt = attempt
        isTaken = false
        state = .registering
        busCall(
            "RegisterStatusNotifierItem", of: Self.watcherName, at: Self.watcherPath, on: Self.watcherName,
            with: variantTuple([g_variant_new_string(busName)]), over: connection, seconds: Self.registrationSeconds
        ) { [weak self] answer in
            guard let self, self.generation == generation, self.attempt == attempt, state == .registering else {
                return
            }
            switch answer {
            case .success:
                registered += 1
                problem = nil
                isTaken = true
                readHost()
            case .failure(let error):
                problem = error.message
                state = .noWatcher
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(Self.retrySeconds))
                    // Not once the watcher has gone, or another has come, which registers itself.
                    guard let self, self.generation == generation, self.attempt == attempt, state == .noWatcher
                    else { return }
                    register()
                }
            }
        }
    }

    /// Whether PropertiesChanged, (sa{sv}as), says IsStatusNotifierHostRegistered changed, with its
    /// value or without.
    private static func namesHost(_ parameters: OpaquePointer?) -> Bool {
        guard variantType(parameters) == "(sa{sv}as)" else { return false }
        let name = "IsStatusNotifierHostRegistered"
        let changed = variantChild(parameters, 1) { changed in
            variantChildren(changed) { entry in variantChild(entry, 0) { variantString($0) } }
        }
        let invalidated = variantChild(parameters, 2) { names in variantChildren(names) { variantString($0) } }
        return changed.contains(name) || invalidated.contains(name)
    }

    /// Reads whether a host shows icons, once the watcher has taken the item. A watcher that
    /// doesn't say counts as one with a host. The answer counts only from the watcher that took
    /// the item, while it's still there.
    private func readHost() {
        let generation = generation
        let attempt = attempt
        busRead(
            "IsStatusNotifierHostRegistered", of: Self.watcherName, at: Self.watcherPath, on: Self.watcherName,
            over: connection
        ) { [weak self] answer in
            guard let self, self.generation == generation, self.attempt == attempt, isTaken else { return }
            switch answer {
            case .success(let value): state = .registered(hostShows: variantBool(value) ?? true)
            case .failure: state = .registered(hostShows: true)
            }
        }
    }

    // MARK: - What the panels ask

    /// The tooltip's text as the spec has it, a subset of HTML, so `&` and `<` are written out.
    public static func tooltipText(_ words: String) -> String {
        words.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    }

    private func property(_ name: String) -> OpaquePointer? {
        switch name {
        case "Category": g_variant_new_string("ApplicationStatus")
        case "Id": g_variant_new_string(id)
        case "Title": g_variant_new_string(title)
        case "Status": g_variant_new_string("Active")
        case "WindowId": g_variant_new_int32(0)
        case "IconName": g_variant_new_string(iconName)
        case "IconThemePath": g_variant_new_string(iconThemePath)
        case "ItemIsMenu": g_variant_new_boolean(1)
        case "Menu": g_variant_new_object_path(DBusMenu.path)
        case "ToolTip":
            variantTuple([
                g_variant_new_string(""), variantArray(of: "(iiay)", []), g_variant_new_string(title),
                g_variant_new_string(Self.tooltipText(tooltip)),
            ])
        default: nil
        }
    }

    private func answer(_ call: BusCall) {
        switch (call.method, variantType(call.parameters)) {
        case ("Activate", "(ii)"), ("SecondaryActivate", "(ii)"):
            call.returns()
            onActivate?()
        case ("ProvideXdgActivationToken", "(s)"):
            let token = variantChild(call.parameters, 0) { variantString($0) ?? "" }
            call.returns()
            if !token.isEmpty {
                onToken?(token)
            }
        case ("ContextMenu", "(ii)"), ("Scroll", "(is)"):
            // The menu opens from the panel itself, and scrolling changes nothing.
            call.returns()
        default:
            call.refuses("Reqly's item has no method \(call.method) that takes those values.")
        }
    }
}
