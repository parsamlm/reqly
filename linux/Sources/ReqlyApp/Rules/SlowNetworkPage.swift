import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

/// Slow Network's page, the Rules window's last, as the Mac's: the kind's switch; "Network", with
/// the Profile, 3G, LTE, Lossy or Custom, and Download and Upload in kbit/s, Latency in ms and
/// Packet loss in %, each saying "No limit" or "None" at 0; then "Hosts", the hosts it slows, or
/// "Every host", each with Remove, and a row to add one. Choosing a profile sets its numbers, and
/// changing a number makes it Custom. Every change goes to the live session at once.
@MainActor
final class SlowNetworkPage {
    let widget: Widget
    let switchRow: Widget
    let profileRow: Widget
    let downloadRow: Widget
    let uploadRow: Widget
    let latencyRow: Widget
    let lossRow: Widget
    let hostList: Widget
    let everyHostRow: Widget
    let newHostRow: Widget
    /// The new host row's Add, off while it's empty.
    let addHostButton: Widget
    private weak var window: RulesWindow?
    private let presets: [NetworkProfile]
    /// The host rows, made again as the hosts change.
    private(set) var hostRows: [(host: String, row: Widget, remove: Widget)] = []
    private var isShowing = false
    /// The network as the page last showed it.
    private(set) var network: NetworkConditions?

    init(window: RulesWindow) {
        self.window = window
        presets = window.session?.networkPresets() ?? NetworkProfile.presets
        widget = adw_preferences_page_new()
        adw_preferences_page_set_title(cast(widget), RuleKind.slowNetwork.title)

        let top = adw_preferences_group_new()!
        switchRow = adw_switch_row_new()
        adw_preferences_row_set_title(cast(switchRow), RuleKind.slowNetwork.title)
        adw_action_row_set_subtitle(cast(switchRow), RuleKind.slowNetwork.explanation)
        adw_preferences_group_add(cast(top), switchRow)
        adw_preferences_page_add(cast(widget), cast(top))

        let network = adw_preferences_group_new()!
        adw_preferences_group_set_title(cast(network), "Network")
        adw_preferences_group_set_description(cast(network), SlowNetworkWords.networkNote)
        profileRow = adw_combo_row_new()
        adw_preferences_row_set_title(cast(profileRow), "Profile")
        let names = withCStrings(SlowNetworkWords.profileNames(presets)) { gtk_string_list_new($0) }!
        adw_combo_row_set_model(cast(profileRow), cast(names))
        g_object_unref(raw(names))
        sayChoice(of: profileRow)
        adw_preferences_group_add(cast(network), profileRow)
        downloadRow = Self.numberRow("Download", unit: "kbit/s", step: 10, zero: SlowNetworkWords.noLimit)
        uploadRow = Self.numberRow("Upload", unit: "kbit/s", step: 10, zero: SlowNetworkWords.noLimit)
        latencyRow = Self.numberRow("Latency", unit: "ms", step: 10, zero: SlowNetworkWords.none, upper: 60_000)
        lossRow = Self.numberRow("Packet loss", unit: "%", step: 0.5, zero: SlowNetworkWords.none, upper: 100)
        adw_spin_row_set_digits(cast(lossRow), 1)
        for row in [downloadRow, uploadRow, latencyRow, lossRow] {
            adw_preferences_group_add(cast(network), row)
        }
        adw_preferences_page_add(cast(widget), cast(network))

        let hosts = adw_preferences_group_new()!
        adw_preferences_group_set_title(cast(hosts), "Hosts")
        adw_preferences_group_set_description(cast(hosts), SlowNetworkWords.hostsNote)
        hostList = gtk_list_box_new()
        gtk_list_box_set_selection_mode(cast(hostList), GTK_SELECTION_NONE)
        gtk_widget_add_css_class(hostList, "boxed-list")
        setAccessibleLabel(hostList, "Hosts")
        everyHostRow = adw_action_row_new()
        adw_preferences_row_set_title(cast(everyHostRow), SlowNetworkWords.everyHost)
        gtk_widget_add_css_class(everyHostRow, "dim-label")
        gtk_list_box_row_set_activatable(cast(everyHostRow), 0)
        newHostRow = adw_entry_row_new()
        adw_preferences_row_set_title(cast(newHostRow), "Add a Host")
        gtk_widget_add_css_class(newHostRow, "monospace")
        // Add, as on the Mac, rather than libadwaita's own button, which says Apply.
        addHostButton = gtk_button_new_with_label("Add")
        gtk_widget_add_css_class(addHostButton, "flat")
        gtk_widget_set_valign(addHostButton, GTK_ALIGN_CENTER)
        gtk_widget_set_sensitive(addHostButton, 0)
        adw_entry_row_add_suffix(cast(newHostRow), addHostButton)
        gtk_list_box_append(cast(hostList), everyHostRow)
        gtk_list_box_append(cast(hostList), newHostRow)
        adw_preferences_group_add(cast(hosts), hostList)
        adw_preferences_page_add(cast(widget), cast(hosts))

        connect(switchRow, "notify::active") { [weak self] in
            guard let self, !isShowing else { return }
            let isOn = adw_switch_row_get_active(cast(switchRow)) != 0
            Task { await self.window?.changeRules { await $0.setRuleKindOn(.slowNetwork, isOn: isOn) } }
        }
        connect(profileRow, "notify::selected") { [weak self] in
            guard let self, !isShowing, let network = self.network else { return }
            let index = Int(adw_combo_row_get_selected(cast(profileRow)))
            var changed = network
            changed.profile = SlowNetworkWords.choosing(index, from: presets, current: network.profile)
            save(changed)
        }
        let numbers: [(Widget, (inout NetworkProfile, Double) -> Void)] = [
            (downloadRow, { $0.downloadBytesPerSecond = SlowNetworkWords.bytesPerSecond(kilobits: Int($1)) }),
            (uploadRow, { $0.uploadBytesPerSecond = SlowNetworkWords.bytesPerSecond(kilobits: Int($1)) }),
            (latencyRow, { $0.latency = max(Int($1), 0) }),
            (lossRow, { $0.packetLoss = SlowNetworkWords.packetLoss(percent: $1) }),
        ]
        for (row, set) in numbers {
            connect(row, "notify::value") { [weak self] in
                guard let self, !isShowing, let network = self.network else { return }
                let value = adw_spin_row_get_value(cast(row))
                var changed = network
                changed.profile = SlowNetworkWords.changing(network.profile) { set(&$0, value) }
                save(changed)
            }
        }
        connect(newHostRow, "entry-activated") { [weak self] in self?.addHost() }
        connect(addHostButton, "clicked") { [weak self] in self?.addHost() }
        connect(newHostRow, "changed") { [weak self] in
            guard let self else { return }
            let text = string(gtk_editable_get_text(cast(newHostRow))) ?? ""
            gtk_widget_set_sensitive(addHostButton, cBool(SlowNetworkWords.host(text) != nil))
        }
    }

    /// A number's row, with its unit under its title, and `zero`, such as "No limit", in place of
    /// 0.
    private static func numberRow(
        _ title: String, unit: String, step: Double, zero: String, upper: Double = 10_000_000
    ) -> Widget {
        let row = RuleEditor.spinRow(0, upper, step: step)
        adw_preferences_row_set_title(cast(row), title)
        adw_action_row_set_subtitle(cast(row), unit)
        RuleEditor.nameNumberField(of: row)
        // libadwaita's spin rows take only digits, which would keep the word out.
        adw_spin_row_set_numeric(cast(row), 0)
        // A word where the number is 0. GTK reads the word back as 0, as a number it can't read.
        connect(row, "output") { (arguments: Arguments) in
            guard adw_spin_row_get_value(cast(row)) == 0 else {
                arguments.returns(false)
                return
            }
            if string(gtk_editable_get_text(cast(row))) != zero {
                gtk_editable_set_text(cast(row), zero)
            }
            arguments.returns(true)
        }
        // GTK shows a value again only as it changes, and it was 0 before the word was there.
        adw_spin_row_set_value(cast(row), step)
        adw_spin_row_set_value(cast(row), 0)
        return row
    }

    /// Shows `rules`: the switch, the profile, its numbers and the hosts.
    func show(_ rules: RulesState) {
        isShowing = true
        defer { isShowing = false }
        adw_switch_row_set_active(cast(switchRow), cBool(rules.set.kindsOn.contains(.slowNetwork)))
        let network = rules.set.network
        guard network != self.network else { return }
        showNetwork(network)
    }

    /// Shows `network`: its profile, its numbers and its hosts.
    private func showNetwork(_ network: NetworkConditions) {
        let wasShowing = isShowing
        isShowing = true
        defer { isShowing = wasShowing }
        self.network = network
        let profile = network.profile
        let index = UInt32(SlowNetworkWords.profileIndex(profile, presets: presets))
        if adw_combo_row_get_selected(cast(profileRow)) != index {
            adw_combo_row_set_selected(cast(profileRow), index)
        }
        let values: [(Widget, Double)] = [
            (downloadRow, Double(SlowNetworkWords.kilobits(profile.downloadBytesPerSecond))),
            (uploadRow, Double(SlowNetworkWords.kilobits(profile.uploadBytesPerSecond))),
            (latencyRow, Double(max(profile.latency, 0))), (lossRow, SlowNetworkWords.percent(profile.packetLoss)),
        ]
        for (row, value) in values where adw_spin_row_get_value(cast(row)) != value {
            adw_spin_row_set_value(cast(row), value)
        }
        if hostRows.map(\.host) != network.hosts {
            showHosts(network.hosts)
        }
    }

    /// The hosts, each in a row of its own, made again, above the row that adds one.
    private func showHosts(_ hosts: [String]) {
        let focus = gtk_widget_get_root(hostList).flatMap { gtk_root_get_focus($0) }
        let focusedHost = hostRows.firstIndex { row in
            focus.map { $0 == row.row || gtk_widget_is_ancestor($0, row.row) != 0 } ?? false
        }
        for row in hostRows {
            gtk_list_box_remove(cast(hostList), row.row)
        }
        hostRows = []
        for (index, host) in hosts.enumerated() {
            let row = adw_action_row_new()!
            adw_preferences_row_set_use_markup(cast(row), 0)
            adw_preferences_row_set_title(cast(row), host)
            gtk_widget_add_css_class(row, "monospace")
            let remove = gtk_button_new_from_icon_name("list-remove-symbolic")!
            gtk_widget_add_css_class(remove, "flat")
            gtk_widget_set_valign(remove, GTK_ALIGN_CENTER)
            gtk_widget_set_tooltip_text(remove, "Remove")
            setAccessibleLabel(remove, "Remove \(host)")
            adw_action_row_add_suffix(cast(row), remove)
            connect(remove, "clicked") { [weak self] in self?.removeHost(host) }
            gtk_list_box_insert(cast(hostList), row, Int32(index + 1))
            hostRows.append((host, row, remove))
        }
        gtk_widget_set_visible(everyHostRow, cBool(hosts.isEmpty))
        // A row that had the focus went: the one now in its place has it, or the row that adds one.
        if let focusedHost {
            let next = hostRows.indices.contains(focusedHost) ? hostRows[focusedHost].remove : hostRows.last?.remove
            gtk_widget_grab_focus(next ?? newHostRow)
        }
    }

    private func addHost() {
        guard let network else { return }
        let text = string(gtk_editable_get_text(cast(newHostRow))) ?? ""
        guard SlowNetworkWords.host(text) != nil else { return }
        gtk_editable_set_text(cast(newHostRow), "")
        var changed = network
        changed.hosts = SlowNetworkWords.adding(text, to: network.hosts)
        save(changed)
    }

    private func removeHost(_ host: String) {
        guard let network else { return }
        var changed = network
        changed.hosts.removeAll { $0 == host }
        save(changed)
    }

    /// Saves `network` in the live session at once. The page shows it meanwhile, its profile
    /// Custom once a number changed, and the next change builds on it.
    private func save(_ network: NetworkConditions) {
        showNetwork(network)
        Task { await window?.changeRules { await $0.setNetwork(network) } }
    }
}
