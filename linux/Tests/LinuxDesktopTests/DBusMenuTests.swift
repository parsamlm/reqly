import CGio
import LinuxDesktop
import Testing

/// The notification area's menu as DBusMenu's methods read it, without a bus: the properties each
/// entry gives, the ids, names and depth the methods honour, the changes the signals carry, and
/// how often they may go; and on the tests' own bus, the signals the menu sends.
@Suite struct DBusMenuTests {
    static let menu = DBusMenuLayout([
        .entry(1, "Capturing on Port 9090", isEnabled: false),
        .entry(2, "Stop Capturing"),
        .separator(3),
        .entry(4, "Breakpoints", isOn: true),
        .entry(5, "Slow Network", isEnabled: false, isOn: false),
    ])

    /// Defaults are left out, as libdbusmenu leaves them: an entry you can choose has only its
    /// label.
    @Test func leavesOutDefaults() {
        #expect(DBusMenuEntry.entry(2, "Stop Capturing").properties == ["label": .string("Stop Capturing")])
        #expect(
            DBusMenuEntry.entry(1, "Not Capturing", isEnabled: false).properties == [
                "label": .string("Not Capturing"), "enabled": .bool(false),
            ])
        #expect(DBusMenuEntry.separator(3).properties == ["type": .string("separator")])
        #expect(
            DBusMenuEntry.entry(4, "Breakpoints", isOn: true).properties == [
                "label": .string("Breakpoints"), "toggle-type": .string("checkmark"), "toggle-state": .int(1),
            ])
        #expect(DBusMenuEntry.entry(5, "Slow Network", isOn: false).properties["toggle-state"] == .int(0))
    }

    /// An underscore marks an access key in DBusMenu's labels, so one in Reqly's words, as in a
    /// host's name, is doubled to show as it is.
    @Test func doublesUnderscores() {
        #expect(DBusMenuEntry.label("api_v2.example.com") == "api__v2.example.com")
        #expect(DBusMenuEntry.label("__init__") == "____init____")
        #expect(DBusMenuEntry.label("Reqly") == "Reqly")
        #expect(DBusMenuEntry.entry(9, "my_host").properties["label"] == .string("my__host"))
    }

    /// GetLayout, as GNOME's extension asks first: the menu with every entry, each with only the
    /// properties it names; then deeper and shallower, and an entry's own node.
    @Test func honoursLayoutsIdsNamesAndDepth() throws {
        let gnome = try #require(Self.menu.node(0, depth: -1, names: ["type", "children-display"]))
        #expect(gnome.id == 0 && gnome.properties == ["children-display": .string("submenu")])
        #expect(gnome.children.map(\.id) == [1, 2, 3, 4, 5])
        #expect(gnome.children.map(\.properties) == [[:], [:], ["type": .string("separator")], [:], [:]])

        let all = try #require(Self.menu.node(0, depth: 1, names: []))
        #expect(all.children[1].properties == ["label": .string("Stop Capturing")])
        #expect(all.children.allSatisfy { $0.children.isEmpty })

        let shallow = try #require(Self.menu.node(0, depth: 0, names: []))
        #expect(shallow.children.isEmpty && shallow.properties == DBusMenuLayout.rootProperties)

        let entry = try #require(Self.menu.node(4, depth: -1, names: ["toggle-state"]))
        #expect(entry.id == 4 && entry.properties == ["toggle-state": .int(1)] && entry.children.isEmpty)
        #expect(Self.menu.node(99, depth: -1, names: []) == nil)
    }

    /// GetGroupProperties: the ids asked for, in their order, the unknown left out, or every one
    /// when none is; and only the names asked for, or every one when none is.
    @Test func honoursGroupPropertiesIdsAndNames() {
        let asked = Self.menu.groupProperties([5, 99, 2], names: [])
        #expect(asked.map(\.id) == [5, 2])
        #expect(
            asked[0].properties == [
                "label": .string("Slow Network"), "enabled": .bool(false), "toggle-type": .string("checkmark"),
                "toggle-state": .int(0),
            ])
        #expect(Self.menu.groupProperties([], names: []).map(\.id) == [0, 1, 2, 3, 4, 5])
        let labels = Self.menu.groupProperties([1, 3], names: ["label"])
        #expect(labels.map(\.properties) == [["label": .string("Capturing on Port 9090")], [:]])
        #expect(Self.menu.contains(0) && Self.menu.contains(5) && !Self.menu.contains(99))
    }

    /// What ItemsPropertiesUpdated carries: the properties that changed, and those that went back
    /// to their defaults; or nil when the entries themselves changed, for LayoutUpdated.
    @Test func saysWhatChanged() throws {
        var after = Self.menu
        after.entries[0].label = "Not Capturing"
        after.entries[1].label = "Start Capturing"
        after.entries[4].isEnabled = true
        let changes = try #require(after.changes(since: Self.menu))
        #expect(
            changes.updated == [
                DBusMenuLayout.Group(id: 1, properties: ["label": .string("Not Capturing")]),
                DBusMenuLayout.Group(id: 2, properties: ["label": .string("Start Capturing")]),
            ])
        #expect(changes.removed == [DBusMenuLayout.Removed(id: 5, names: ["enabled"])])
        #expect(Self.menu.changes(since: Self.menu)?.isEmpty == true)

        var longer = Self.menu
        longer.entries.append(.entry(6, "Reqly 1.1.0 Is Available…"))
        #expect(longer.changes(since: Self.menu) == nil)
        var reordered = Self.menu
        reordered.entries.swapAt(0, 1)
        #expect(reordered.changes(since: Self.menu) == nil)
    }

    /// As an entry comes, the changes to the entries the menu keeps, by their IDs, with what went
    /// back to its default, which LayoutUpdated alone doesn't carry to GNOME's extension or Plasma.
    @Test func saysWhatChangedInTheEntriesKeptAsOthersCome() {
        var after = Self.menu
        after.entries[0].label = "Not Capturing"
        after.entries[4].isEnabled = true
        after.entries.insert(.entry(6, "Reqly 1.1.0 Is Available…"), at: 4)
        #expect(after.changes(since: Self.menu) == nil)
        let kept = after.changesToKept(since: Self.menu)
        #expect(kept.updated == [DBusMenuLayout.Group(id: 1, properties: ["label": .string("Not Capturing")])])
        #expect(kept.removed == [DBusMenuLayout.Removed(id: 5, names: ["enabled"])])
        #expect(Self.menu.changesToKept(since: after).isEmpty == false)
        #expect(after.changesToKept(since: after).isEmpty)
    }

    /// On the bus: an update that brings an entry, with changes to entries the menu keeps, sends
    /// ItemsPropertiesUpdated with those first, then LayoutUpdated; one with only an entry gone,
    /// LayoutUpdated alone.
    @MainActor @Test func sendsTheKeptEntriesChangesBeforeLayoutUpdated() throws {
        let address = try #require(TestEnvironment.sessionBus)
        let flags = GDBusConnectionFlags(
            rawValue: G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT.rawValue
                | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION.rawValue)
        let connection = try #require(g_dbus_connection_new_for_address_sync(address, flags, nil, nil, nil))
        defer {
            g_dbus_connection_close_sync(connection, nil, nil)
            g_object_unref(UnsafeMutableRawPointer(connection))
        }
        let menu = DBusMenu(connection: connection, layout: Self.menu)
        try menu.register()
        defer { menu.unregister() }
        var after = Self.menu
        after.entries[0].label = "Not Capturing"
        after.entries[4].isEnabled = true
        after.entries.append(.entry(6, "Reqly 1.1.0 Is Available…"))
        menu.update(after)
        #expect(menu.signalsSent == ["ItemsPropertiesUpdated", "LayoutUpdated"])
        #expect(menu.revision == 2)
        var shorter = after
        shorter.entries.removeLast()
        menu.update(shorter, atOnce: true)
        #expect(menu.signalsSent == ["ItemsPropertiesUpdated", "LayoutUpdated", "LayoutUpdated"])
    }

    /// At most one signal a second: the first goes at once, one that comes sooner waits for the
    /// rest of the second, and those that come while it waits go with it.
    @Test func sendsAtMostOnceASecond() {
        var limit = RateLimit(seconds: 1)
        #expect(limit.changed(at: 100) == 0)
        limit.sent(at: 100)
        let wait = limit.changed(at: 100.25)
        #expect(wait.map { abs($0 - 0.75) < 0.0001 } == true)
        #expect(limit.changed(at: 100.5) == nil)
        #expect(limit.changed(at: 100.9) == nil)
        limit.sent(at: 101)
        #expect(!limit.isWaiting && limit.lastSent == 101)
        #expect(limit.changed(at: 103) == 0)
        limit.sent(at: 103)
        #expect(limit.changed(at: 103) == 1)
    }

    /// The tooltip's text is a subset of HTML, so `&` and `<` are written out.
    @MainActor @Test func writesTheTooltipOut() {
        #expect(StatusNotifierItem.tooltipText("Capturing on port 9090") == "Capturing on port 9090")
        #expect(StatusNotifierItem.tooltipText("a < b & c") == "a &lt; b &amp; c")
    }
}
