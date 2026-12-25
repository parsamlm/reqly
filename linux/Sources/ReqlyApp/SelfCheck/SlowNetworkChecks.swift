import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

extension SelfCheck {
    /// Slow Network's page: its profiles, Custom, "No limit" and the hosts.
    static let slowNetworkParts: [Part] = [
        Part(name: "slow-network", seconds: 120) { try await $0.checkSlowNetwork() }
    ]

    /// Slow Network's page in the Rules window: its switch and the status line; LTE sets its
    /// numbers, 0 says "None"; a number changed makes the profile Custom; a speed of 0 says "No
    /// limit" and limits nothing; hosts, lowercased, trimmed and kept once, removed, and "Every
    /// host" while there are none; a latency that holds a request up through Reqly, and none once
    /// it's off. Pictures in light and dark. GTK warns of nothing meanwhile.
    func checkSlowNetwork() async throws {
        try await startWithNoRules()
        let traffic = try await startTraffic()
        defer { traffic.server.stop() }
        do {
            try await withoutGTKWarnings("Slow Network's page") { try await self.checkSlowNetworkPage(traffic) }
        } catch {
            await tidyRules()
            try? await stopTraffic()
            throw error
        }
        await tidyRules()
        try await stopTraffic()
    }

    private func checkSlowNetworkPage(_ traffic: Traffic) async throws {
        let rules = try await openRules(on: .slowNetwork)
        let page = rules.slowNetwork!
        let network = { self.model.rules?.set.network ?? NetworkConditions() }
        try require(network().profile == .threeG, "Slow Network starts as \(network().profile.name)")
        try require(
            adw_combo_row_get_selected(cast(page.profileRow)) == 0, "the Profile row doesn't say 3G as it starts")
        let words = RulesCheckKit.words(in: page.widget)
        for wanted in [
            RuleKind.slowNetwork.explanation, SlowNetworkWords.networkNote, SlowNetworkWords.hostsNote,
            SlowNetworkWords.everyHost,
        ] {
            try require(words.contains(wanted), "Slow Network's page doesn't say “\(wanted)”: \(words)")
        }
        try require(
            RulesCheckKit.text(page.downloadRow) == "780", "3G's download says \(RulesCheckKit.text(page.downloadRow))")
        try require(
            RulesCheckKit.text(page.lossRow) == SlowNetworkWords.none,
            "3G's packet loss says \(RulesCheckKit.text(page.lossRow))")

        // Its switch, and the status line's note.
        adw_switch_row_set_active(cast(page.switchRow), 1)
        try await until("Slow Network to turn on") { self.model.rules?.set.kindsOn.contains(.slowNetwork) == true }
        try await until("the status line to say so") {
            self.window.statusWords?.text.contains(" · Slow Network: 3G") == true
        }

        // A preset sets its numbers.
        adw_combo_row_set_selected(cast(page.profileRow), 1)
        try await until("LTE's numbers") { network().profile == .lte }
        let lte = [page.downloadRow, page.uploadRow, page.latencyRow, page.lossRow].map(RulesCheckKit.text)
        try require(lte == ["12000", "4000", "50", SlowNetworkWords.none], "LTE's rows say \(lte)")

        // A number changed makes it Custom.
        adw_spin_row_set_value(cast(page.downloadRow), 500)
        try await until("the profile to be Custom") {
            network().profile.name == SlowNetworkWords.custom && network().profile.downloadBytesPerSecond == 62_500
        }
        try require(
            adw_combo_row_get_selected(cast(page.profileRow)) == 3, "the Profile row doesn't say Custom")
        // A speed of 0 limits nothing.
        adw_spin_row_set_value(cast(page.uploadRow), 0)
        try await until("the upload not to be limited") { network().profile.uploadBytesPerSecond == nil }
        try require(
            RulesCheckKit.text(page.uploadRow) == SlowNetworkWords.noLimit,
            "an upload of 0 says “\(RulesCheckKit.text(page.uploadRow))”")
        adw_spin_row_set_value(cast(page.lossRow), 2.5)
        try await until("the packet loss to be 2.5 %") { abs(network().profile.packetLoss - 0.025) < 0.0001 }
        note(
            "profiles: 3G first; LTE \(lte.joined(separator: ", ")); 500 kbit/s down made it Custom, "
                + "62500 bytes a second; 0 up says “\(SlowNetworkWords.noLimit)”; 2.5 % loss")

        // The numbers' fields, as screen readers have them: by their names, rather than their numbers.
        _ = try await AccessibilityTree.read(depth: 60, children: 200)
        let tree = try await AccessibilityTree.read(depth: 60, children: 200)
        let fields = tree.nodes.filter { $0.role == "spin button" }
        for name in ["Download", "Upload", "Latency", "Packet loss"] {
            try require(
                fields.contains { $0.name == name },
                "screen readers have Slow Network's number fields as \(fields.map(\.name))")
        }
        note("number fields, as screen readers have them: " + fields.map { "“\($0.name)”" }.joined(separator: ", "))
        // And the profile chosen, which Orca says only as the row's description where GTK gives
        // it no value, as before GTK 4.20.2, and otherwise as its value.
        let profile = tree.nodes.first { $0.role == "combo box" && $0.name == "Profile" }
        let line = profile?.line.trimmingCharacters(in: .whitespaces) ?? "nothing"
        if !choiceIsValue(isRow: true) {
            try require(
                profile?.description == SlowNetworkWords.custom, "screen readers have the Profile row as \(line)")
            note("the Profile row, as screen readers have it without a value: \(line)")
        } else {
            let value = profile?.attributes["valuetext"]
            try require(
                value == SlowNetworkWords.custom,
                "screen readers have the Profile row as \(line), its value “\(value ?? "none")”")
            note("the Profile row, as screen readers have it: \(line), its value “\(value ?? "")”")
        }

        // Hosts, with Add, off while there's no host, and with Enter.
        let add = page.addHostButton
        try require(string(gtk_button_get_label(cast(add))) == "Add", "the host row's button isn't Add")
        try require(gtk_widget_get_sensitive(add) == 0, "Add is on with no host typed")
        RulesCheckKit.type("  API.Weatherly.dev ", in: page.newHostRow)
        try require(gtk_widget_get_sensitive(add) != 0, "Add is off with a host typed")
        emit(raw(add), "clicked")
        try await until("the host to be added") { network().hosts == ["api.weatherly.dev"] }
        try require(gtk_widget_get_sensitive(add) == 0, "Add stays on once the host is added")
        RulesCheckKit.type("api.weatherly.dev", in: page.newHostRow)
        emit(raw(page.newHostRow), "entry-activated")
        RulesCheckKit.type("*.weatherly.dev", in: page.newHostRow)
        emit(raw(page.newHostRow), "entry-activated")
        try await until("the second host") { network().hosts == ["api.weatherly.dev", "*.weatherly.dev"] }
        try require(gtk_widget_get_visible(page.everyHostRow) == 0, "Every host shows with hosts listed")
        try await until("the status line to name the hosts") {
            self.window.statusWords?.description.contains("traffic to 2 hosts") == true
        }
        await settle(rules.window)
        try await picturesInBothStyles("slow-network", of: rules.window, settling: rules.window)
        let remove = try present(page.hostRows.first?.remove, "a host has no Remove")
        emit(raw(remove), "clicked")
        try await until("the host to go") { network().hosts == ["*.weatherly.dev"] }
        emit(raw(try present(page.hostRows.first?.remove, "no Remove")), "clicked")
        try await until("the last host to go") { network().hosts.isEmpty }
        try require(gtk_widget_get_visible(page.everyHostRow) != 0, "Every host doesn't show with no hosts")
        note("hosts: “  API.Weatherly.dev ” added as api.weatherly.dev, once; *.weatherly.dev; each removed")

        // A latency holds requests up through Reqly, and Slow Network off lets them go at once.
        adw_combo_row_set_selected(cast(page.profileRow), 3)
        adw_spin_row_set_value(cast(page.downloadRow), 0)
        adw_spin_row_set_value(cast(page.lossRow), 0)
        adw_spin_row_set_value(cast(page.latencyRow), 600)
        try await until("a latency of 600 ms, and nothing else") {
            let profile = network().profile
            return profile.latency == 600 && profile.packetLoss == 0 && profile.downloadBytesPerSecond == nil
                && profile.uploadBytesPerSecond == nil
        }
        let url = traffic.server.url(.ok)
        let slow = try await timed { _ = try await traffic.client.send(url) }
        adw_switch_row_set_active(cast(page.switchRow), 0)
        try await until("Slow Network to turn off") {
            self.model.rules?.set.kindsOn.contains(.slowNetwork) == false
        }
        let fast = try await timed { _ = try await traffic.client.send(url) }
        note(String(format: "through Reqly: %.2f s with a latency of 600 ms, %.2f s with Slow Network off", slow, fast))
        try require(slow >= 0.5, String(format: "with a latency of 600 ms, a request took %.2f s", slow))
        try require(fast < 0.5, String(format: "with Slow Network off, a request took %.2f s", fast))
        try await until("the status line's note to go") {
            self.window.statusWords?.text.contains("Slow Network") == false
        }
    }

    /// How long `body` takes, in seconds.
    private func timed(_ body: () async throws -> Void) async throws -> Double {
        let start = monotonicMicroseconds()
        try await body()
        return Double(monotonicMicroseconds() - start) / 1_000_000
    }
}
