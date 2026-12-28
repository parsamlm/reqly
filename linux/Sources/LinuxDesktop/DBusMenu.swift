import CGio
import Foundation

/// A value of a menu entry's property, as DBusMenu sends them.
public enum DBusMenuValue: Equatable, Sendable {
    case string(String)
    case bool(Bool)
    case int(Int32)
}

/// An entry of the menu that a notification area's icon opens, as DBusMenu has it: a plain entry,
/// which can be a checkmark, or a separator. Each has an ID of its own, which clicks name; the
/// menu itself, which holds them, is 0.
public struct DBusMenuEntry: Equatable, Sendable {
    public var id: Int32
    /// The words, as Reqly writes them, which may hold a host's name. DBusMenu's own label takes an
    /// underscore as the mark of an access key, so each is doubled there: see ``label(_:)``.
    public var label: String
    public var isEnabled: Bool
    /// Whether the entry is a checkmark that's on, or off, or nil when it's no checkmark.
    public var isOn: Bool?
    public var isSeparator: Bool

    /// An entry you can choose, unless it's disabled, as a status line is.
    public static func entry(_ id: Int32, _ label: String, isEnabled: Bool = true, isOn: Bool? = nil) -> Self {
        Self(id: id, label: label, isEnabled: isEnabled, isOn: isOn, isSeparator: false)
    }

    public static func separator(_ id: Int32) -> Self {
        Self(id: id, label: "", isEnabled: true, isOn: nil, isSeparator: true)
    }

    /// DBusMenu's label for `words`: an underscore marks the access key, and "__" is one that
    /// shows. Reqly's menu has no access keys.
    public static func label(_ words: String) -> String {
        words.replacingOccurrences(of: "_", with: "__")
    }

    /// The entry's properties, without those at DBusMenu's defaults, which panels take as given: a
    /// standard entry, enabled, shown, and no checkmark.
    public var properties: [String: DBusMenuValue] {
        if isSeparator {
            return ["type": .string("separator")]
        }
        var properties: [String: DBusMenuValue] = ["label": .string(Self.label(label))]
        if !isEnabled {
            properties["enabled"] = .bool(false)
        }
        if let isOn {
            properties["toggle-type"] = .string("checkmark")
            properties["toggle-state"] = .int(isOn ? 1 : 0)
        }
        return properties
    }
}

/// A whole menu, one level of entries, as DBusMenu's methods read it: `GetLayout`,
/// `GetGroupProperties` and `GetProperty`, honouring the ids, names and depth they ask for, and
/// what changed from one menu to the next, for the signals.
public struct DBusMenuLayout: Equatable, Sendable {
    public var entries: [DBusMenuEntry]

    public init(_ entries: [DBusMenuEntry]) {
        self.entries = entries
    }

    /// A node of `GetLayout`'s answer: an entry, or the menu, with its properties and children.
    public struct Node: Equatable, Sendable {
        public var id: Int32
        public var properties: [String: DBusMenuValue]
        public var children: [Node]
    }

    /// An entry's properties, by its ID, in `GetGroupProperties`' answer and `ItemsPropertiesUpdated`.
    public struct Group: Equatable, Sendable {
        public var id: Int32
        public var properties: [String: DBusMenuValue]

        public init(id: Int32, properties: [String: DBusMenuValue]) {
            self.id = id
            self.properties = properties
        }
    }

    /// The properties an entry no longer has, which go back to their defaults.
    public struct Removed: Equatable, Sendable {
        public var id: Int32
        public var names: [String]

        public init(id: Int32, names: [String]) {
            self.id = id
            self.names = names
        }
    }

    /// What `ItemsPropertiesUpdated` says: the properties that changed, and those that went.
    public struct Changes: Equatable, Sendable {
        public var updated: [Group]
        public var removed: [Removed]
        public var isEmpty: Bool { updated.isEmpty && removed.isEmpty }
    }

    /// The menu's own properties: its entries open as a menu.
    public static let rootProperties: [String: DBusMenuValue] = ["children-display": .string("submenu")]

    /// Whether `id` is the menu's or one of its entries'.
    public func contains(_ id: Int32) -> Bool {
        id == 0 || entries.contains { $0.id == id }
    }

    /// The properties of `id`, the menu's or an entry's, or nil for an ID the menu doesn't have.
    public func properties(of id: Int32) -> [String: DBusMenuValue]? {
        id == 0 ? Self.rootProperties : entries.first { $0.id == id }?.properties
    }

    /// `GetLayout(parentId, recursionDepth, propertyNames)`: `parent`'s node, the menu's for 0,
    /// with its children as deep as `depth` goes, all of them for -1 and none for 0, each with
    /// only the properties `names` lists, or all of them when it lists none. Nil for an ID the
    /// menu doesn't have.
    public func node(_ parent: Int32, depth: Int32, names: [String]) -> Node? {
        guard let properties = properties(of: parent) else { return nil }
        let children =
            parent == 0 && depth != 0
            ? entries.map { Node(id: $0.id, properties: Self.only(names, of: $0.properties), children: []) } : []
        return Node(id: parent, properties: Self.only(names, of: properties), children: children)
    }

    /// `GetGroupProperties(ids, propertyNames)`: the properties of each of `ids` the menu has, in
    /// their order, or of the menu and every entry when it lists none, each with only those
    /// `names` lists, or all of them when it lists none.
    public func groupProperties(_ ids: [Int32], names: [String]) -> [Group] {
        let asked = ids.isEmpty ? [0] + entries.map(\.id) : ids
        return asked.compactMap { id in
            properties(of: id).map { Group(id: id, properties: Self.only(names, of: $0)) }
        }
    }

    /// What changed from `old`, as `ItemsPropertiesUpdated` says it, or nil when the entries
    /// themselves changed, their IDs, order or kinds, which only `LayoutUpdated` can say.
    public func changes(since old: DBusMenuLayout) -> Changes? {
        guard entries.map(\.id) == old.entries.map(\.id), entries.map(\.isSeparator) == old.entries.map(\.isSeparator)
        else { return nil }
        return changesToKept(since: old)
    }

    /// What changed from `old` in the entries both menus have, by their IDs, as
    /// `ItemsPropertiesUpdated` says it, whether or not other entries came or went. GNOME's
    /// AppIndicator extension reads only the kinds of the entries it has again after
    /// `LayoutUpdated`, and Plasma only the properties an entry has, not those that went back to
    /// their defaults, so these go first, as their own signal.
    public func changesToKept(since old: DBusMenuLayout) -> Changes {
        var changes = Changes(updated: [], removed: [])
        for new in entries {
            guard let before = old.entries.first(where: { $0.id == new.id }), new != before else { continue }
            let properties = new.properties
            let previous = before.properties
            let updated = properties.filter { previous[$0.key] != $0.value }
            if !updated.isEmpty {
                changes.updated.append(Group(id: new.id, properties: updated))
            }
            let removed = previous.keys.filter { properties[$0] == nil }.sorted()
            if !removed.isEmpty {
                changes.removed.append(Removed(id: new.id, names: removed))
            }
        }
        return changes
    }

    private static func only(_ names: [String], of properties: [String: DBusMenuValue]) -> [String: DBusMenuValue] {
        names.isEmpty ? properties : properties.filter { names.contains($0.key) }
    }
}

/// When the next signal may go, at most one each `seconds`: a change that comes sooner waits, and
/// the changes that come while one waits go with it. Times are seconds, from any clock that only
/// goes forward.
public struct RateLimit: Equatable, Sendable {
    public let seconds: Double
    /// When the last signal went.
    public private(set) var lastSent: Double?
    /// Whether a signal waits to go.
    public private(set) var isWaiting = false

    public init(seconds: Double) {
        self.seconds = seconds
    }

    /// Something changed at `now`: how long to wait before the signal goes, 0 for at once, or nil
    /// when one waits already, which takes this change too.
    public mutating func changed(at now: Double) -> Double? {
        guard !isWaiting else { return nil }
        isWaiting = true
        guard let lastSent else { return 0 }
        return max(0, lastSent + seconds - now)
    }

    /// The signal went at `now`.
    public mutating func sent(at now: Double) {
        isWaiting = false
        lastSent = now
    }
}

/// The menu of Reqly's icon in the notification area, `com.canonical.dbusmenu` at `/MenuBar`, as
/// libdbusmenu serves menus, and Plasma, GNOME's AppIndicator extension and Cinnamon read them.
/// Its methods honour the ids, names and depth asked for; `Event` and `EventGroup` are taken
/// alike, as Cinnamon sends the second. A change to the menu goes out as
/// `ItemsPropertiesUpdated`, and as `LayoutUpdated` when its entries change, at once, or at most
/// once a second for those that can come in a burst, such as the traffic's, so it can't flood the
/// bus.
@MainActor
public final class DBusMenu {
    public static let path = "/MenuBar"
    public static let interface = "com.canonical.dbusmenu"

    static let introspection = """
        <node>
          <interface name="com.canonical.dbusmenu">
            <method name="GetLayout">
              <arg name="parentId" type="i" direction="in"/>
              <arg name="recursionDepth" type="i" direction="in"/>
              <arg name="propertyNames" type="as" direction="in"/>
              <arg name="revision" type="u" direction="out"/>
              <arg name="layout" type="(ia{sv}av)" direction="out"/>
            </method>
            <method name="GetGroupProperties">
              <arg name="ids" type="ai" direction="in"/>
              <arg name="propertyNames" type="as" direction="in"/>
              <arg name="properties" type="a(ia{sv})" direction="out"/>
            </method>
            <method name="GetProperty">
              <arg name="id" type="i" direction="in"/>
              <arg name="name" type="s" direction="in"/>
              <arg name="value" type="v" direction="out"/>
            </method>
            <method name="Event">
              <arg name="id" type="i" direction="in"/>
              <arg name="eventId" type="s" direction="in"/>
              <arg name="data" type="v" direction="in"/>
              <arg name="timestamp" type="u" direction="in"/>
            </method>
            <method name="EventGroup">
              <arg name="events" type="a(isvu)" direction="in"/>
              <arg name="idErrors" type="ai" direction="out"/>
            </method>
            <method name="AboutToShow">
              <arg name="id" type="i" direction="in"/>
              <arg name="needUpdate" type="b" direction="out"/>
            </method>
            <method name="AboutToShowGroup">
              <arg name="ids" type="ai" direction="in"/>
              <arg name="updatesNeeded" type="ai" direction="out"/>
              <arg name="idErrors" type="ai" direction="out"/>
            </method>
            <property name="Version" type="u" access="read"/>
            <property name="TextDirection" type="s" access="read"/>
            <property name="Status" type="s" access="read"/>
            <property name="IconThemePath" type="as" access="read"/>
            <signal name="LayoutUpdated">
              <arg name="revision" type="u"/>
              <arg name="parent" type="i"/>
            </signal>
            <signal name="ItemsPropertiesUpdated">
              <arg name="updatedProps" type="a(ia{sv})"/>
              <arg name="removedProps" type="a(ias)"/>
            </signal>
          </interface>
        </node>
        """

    private let connection: OpaquePointer
    /// The menu as it is now, which the methods read.
    public private(set) var layout: DBusMenuLayout
    /// The menu as the panels last heard of it.
    private var told: DBusMenuLayout
    /// The layout's revision, which goes up as its entries change.
    public private(set) var revision: UInt32 = 1
    private var limit = RateLimit(seconds: 1)
    /// What tells the panels once the second has passed, while a change waits.
    private var waiting: Task<Void, Never>?
    private var registrations: [UInt32] = []
    /// Each signal sent, by its name, for the self-check.
    public private(set) var signalsSent: [String] = []
    /// A click on an entry, by its ID, with the time the panel gave, X11's.
    public var onClick: (@MainActor (_ id: Int32, _ timestamp: UInt32) -> Void)?
    /// The menu is about to open, so what it shows should be as it is now.
    public var onAboutToShow: (@MainActor () -> Void)?

    public init(connection: OpaquePointer, layout: DBusMenuLayout) {
        self.connection = connection
        self.layout = layout
        told = layout
    }

    /// Whether the menu is on the bus.
    public var isRegistered: Bool { !registrations.isEmpty }

    /// Puts the menu on the bus, at ``path``.
    public func register() throws(GLibError) {
        guard registrations.isEmpty else { return }
        let object = BusObject(
            call: { [weak self] call in self?.answer(call) },
            property: { [weak self] _, name in self?.property(name) })
        registrations = try busRegister(object, at: Self.path, introspection: Self.introspection, on: connection)
        told = layout
        limit = RateLimit(seconds: 1)
    }

    /// Takes the menu off the bus. A signal that waited doesn't go.
    public func unregister() {
        waiting?.cancel()
        waiting = nil
        busUnregister(registrations, on: connection)
        registrations = []
    }

    /// Changes the menu, and tells the panels, `atOnce`, as a panel open on the menu should show
    /// what you chose there, or else now or once a second has passed since they last heard, as for
    /// the traffic, which changes with each request.
    public func update(_ new: DBusMenuLayout, atOnce: Bool = false) {
        guard new != layout else { return }
        if new.changes(since: layout) == nil {
            revision += 1
        }
        layout = new
        guard isRegistered else { return }
        guard !atOnce else {
            tell()
            return
        }
        guard let wait = limit.changed(at: Self.now()) else { return }
        guard wait > 0 else {
            tell()
            return
        }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
            guard !Task.isCancelled else { return }
            self?.tell()
        }
    }

    /// Tells the panels what changed since they last heard: the properties of the entries they
    /// know, then, if the entries changed, that they should read the layout again. A change that
    /// waited goes with it.
    private func tell() {
        waiting?.cancel()
        waiting = nil
        limit.sent(at: Self.now())
        guard isRegistered else { return }
        let before = told
        told = layout
        let changes = layout.changesToKept(since: before)
        if !changes.isEmpty {
            sendChanges(changes)
        }
        if layout.changes(since: before) == nil {
            busEmit(
                "LayoutUpdated", of: Self.interface, from: Self.path,
                with: variantTuple([g_variant_new_uint32(revision), g_variant_new_int32(0)]), on: connection)
            signalsSent.append("LayoutUpdated")
        }
    }

    private func sendChanges(_ changes: DBusMenuLayout.Changes) {
        let updated = changes.updated.map { Self.group($0) }
        let removed = changes.removed.map { removed in
            variantTuple([
                g_variant_new_int32(removed.id), variantArray(of: "s", removed.names.map { g_variant_new_string($0) }),
            ])
        }
        busEmit(
            "ItemsPropertiesUpdated", of: Self.interface, from: Self.path,
            with: variantTuple([variantArray(of: "(ia{sv})", updated), variantArray(of: "(ias)", removed)]),
            on: connection)
        signalsSent.append("ItemsPropertiesUpdated")
    }

    private static func now() -> Double {
        ProcessInfo.processInfo.systemUptime
    }

    // MARK: - What the panels ask

    private func property(_ name: String) -> OpaquePointer? {
        switch name {
        case "Version": g_variant_new_uint32(3)
        case "TextDirection": g_variant_new_string("ltr")
        case "Status": g_variant_new_string("normal")
        case "IconThemePath": variantArray(of: "s", [])
        default: nil
        }
    }

    private func answer(_ call: BusCall) {
        let parameters = call.parameters
        switch (call.method, variantType(parameters)) {
        case ("GetLayout", "(iias)"):
            let parent = variantChild(parameters, 0) { variantInt32($0) ?? 0 }
            let depth = variantChild(parameters, 1) { variantInt32($0) ?? -1 }
            let names = variantChild(parameters, 2) { strings($0) }
            guard let node = layout.node(parent, depth: depth, names: names) else {
                call.refuses("The menu has no item \(parent).")
                return
            }
            call.returns(variantTuple([g_variant_new_uint32(revision), Self.node(node)]))
        case ("GetGroupProperties", "(aias)"):
            let ids = variantChild(parameters, 0) { ids($0) }
            let names = variantChild(parameters, 1) { strings($0) }
            let groups = layout.groupProperties(ids, names: names).map { Self.group($0) }
            call.returns(variantTuple([variantArray(of: "(ia{sv})", groups)]))
        case ("GetProperty", "(is)"):
            let id = variantChild(parameters, 0) { variantInt32($0) ?? 0 }
            let name = variantChild(parameters, 1) { variantString($0) ?? "" }
            guard let value = layout.properties(of: id)?[name] else {
                call.refuses("The menu's item \(id) has no \(name).")
                return
            }
            call.returns(variantTuple([g_variant_new_variant(Self.value(value))]))
        case ("Event", "(isvu)"):
            guard let event = Self.event(parameters), layout.contains(event.id) else {
                call.refuses("The menu has no such item.")
                return
            }
            call.returns()
            handle(event)
        case ("EventGroup", "(a(isvu))"):
            let events = variantChild(parameters, 0) { events in variantChildren(events) { Self.event($0) } }
                .compactMap { $0 }
            let unknown = events.map(\.id).filter { !layout.contains($0) }
            // DBusMenu's spec, as libdbusmenu has it: an error when none of the ids is the menu's.
            guard events.isEmpty || unknown.count < events.count else {
                call.refuses("None of the ids in the events list is in the menu.")
                return
            }
            call.returns(variantTuple([variantArray(of: "i", unknown.map { g_variant_new_int32($0) })]))
            for event in events where layout.contains(event.id) {
                handle(event)
            }
        case ("AboutToShow", "(i)"):
            let id = variantChild(parameters, 0) { variantInt32($0) ?? 0 }
            guard layout.contains(id) else {
                call.refuses("The menu has no item \(id).")
                return
            }
            if id == 0 {
                onAboutToShow?()
            }
            call.returns(variantTuple([g_variant_new_boolean(0)]))
        case ("AboutToShowGroup", "(ai)"):
            let asked = variantChild(parameters, 0) { ids($0) }
            if asked.contains(0) {
                onAboutToShow?()
            }
            let unknown = asked.filter { !layout.contains($0) }
            let errors = variantArray(of: "i", unknown.map { g_variant_new_int32($0) })
            call.returns(variantTuple([variantArray(of: "i", []), errors]))
        default:
            call.refuses("The menu has no method \(call.method) that takes those values.")
        }
    }

    /// A click, from `Event` or `EventGroup`, once the panel has had its answer. Panels send
    /// "opened", "closed" and "hovered" too, which change nothing.
    private func handle(_ event: (id: Int32, name: String, timestamp: UInt32)) {
        guard event.name == "clicked", event.id != 0 else { return }
        onClick?(event.id, event.timestamp)
    }

    /// An event's id, name and time, from its (isvu).
    private static func event(_ value: OpaquePointer?) -> (id: Int32, name: String, timestamp: UInt32)? {
        guard variantType(value) == "(isvu)" else { return nil }
        let id = variantChild(value, 0) { variantInt32($0) ?? 0 }
        let name = variantChild(value, 1) { variantString($0) ?? "" }
        let timestamp = variantChild(value, 3) { g_variant_get_uint32($0) }
        return (id, name, timestamp)
    }

    // MARK: - Values

    private static func value(_ value: DBusMenuValue) -> OpaquePointer {
        switch value {
        case .string(let text): g_variant_new_string(text)
        case .bool(let isOn): g_variant_new_boolean(isOn ? 1 : 0)
        case .int(let number): g_variant_new_int32(number)
        }
    }

    /// Properties as a{sv}, in their names' order, so the same menu always reads the same.
    private static func dictionary(_ properties: [String: DBusMenuValue]) -> OpaquePointer {
        variantArray(
            of: "{sv}",
            properties.sorted { $0.key < $1.key }.map { name, value in
                g_variant_new_dict_entry(g_variant_new_string(name), g_variant_new_variant(Self.value(value)))
            })
    }

    /// A node as (ia{sv}av), its children each in a variant.
    private static func node(_ node: DBusMenuLayout.Node) -> OpaquePointer {
        variantTuple([
            g_variant_new_int32(node.id), dictionary(node.properties),
            variantArray(of: "v", node.children.map { g_variant_new_variant(Self.node($0)) }),
        ])
    }

    private static func group(_ group: DBusMenuLayout.Group) -> OpaquePointer {
        variantTuple([g_variant_new_int32(group.id), dictionary(group.properties)])
    }
}

/// An `as`'s strings, and an `ai`'s numbers.
private func strings(_ value: OpaquePointer) -> [String] {
    variantChildren(value) { variantString($0) }.compactMap { $0 }
}

private func ids(_ value: OpaquePointer) -> [Int32] {
    variantChildren(value) { variantInt32($0) }.compactMap { $0 }
}
