import Foundation
import ReqlyModel

/// Slow Network's page, without its window: the profiles, the numbers as the page shows them, in
/// kbit/s, ms and %, with 0 for no limit, and the hosts, as on the Mac. Speeds are kept in bytes a
/// second, and shown × 8 / 1000.
enum SlowNetworkWords {
    /// The profile you make by changing a preset's numbers.
    static let custom = "Custom"
    /// What a speed, the latency and the packet loss say at 0.
    static let noLimit = "No limit"
    static let none = "None"
    static let networkNote =
        "Latency is the time a round trip to the server takes, and opening a connection takes one too. Each lost "
        + "packet holds the connection up for a round trip."
    static let hostsNote =
        "With no hosts listed, every host is slowed down. Changes apply to new connections, and Reqly closes the "
        + "encrypted connections a change affects, so apps reconnect over the new network. Such as "
        + "api.weatherly.dev or *.weatherly.dev."
    static let everyHost = "Every host"

    /// The Profile row's choices: the presets, then Custom.
    static func profileNames(_ presets: [NetworkProfile]) -> [String] {
        presets.map(\.name) + [custom]
    }

    /// Which of ``profileNames(_:)`` `profile` is: its preset's, by name, or Custom.
    static func profileIndex(_ profile: NetworkProfile, presets: [NetworkProfile]) -> Int {
        presets.firstIndex { $0.name == profile.name } ?? presets.count
    }

    /// The profile once you choose `index`: a preset sets all its numbers; Custom keeps the
    /// numbers as they are.
    static func choosing(_ index: Int, from presets: [NetworkProfile], current: NetworkProfile) -> NetworkProfile {
        if presets.indices.contains(index) {
            return presets[index]
        }
        var profile = current
        profile.name = custom
        return profile
    }

    /// The profile with a number changed: Custom, unless the change changed nothing.
    static func changing(_ profile: NetworkProfile, _ change: (inout NetworkProfile) -> Void) -> NetworkProfile {
        var changed = profile
        change(&changed)
        guard changed != profile else { return profile }
        changed.name = custom
        return changed
    }

    /// A speed in kbit/s, as networks are described, for one in bytes a second; 0 for no limit.
    static func kilobits(_ bytesPerSecond: Int?) -> Int {
        bytesPerSecond.map { $0 * 8 / 1000 } ?? 0
    }

    /// A speed in bytes a second for one in kbit/s; none for 0, no limit.
    static func bytesPerSecond(kilobits: Int) -> Int? {
        kilobits > 0 ? kilobits * 1000 / 8 : nil
    }

    /// The packet loss in %, for a share from 0 to 1, and back.
    static func percent(_ packetLoss: Double) -> Double {
        (packetLoss * 1000).rounded() / 10
    }

    static func packetLoss(percent: Double) -> Double {
        min(max(percent, 0), 100) / 100
    }

    /// A host you add, lowercased and trimmed, or nothing for one that's only spaces.
    static func host(_ text: String) -> String? {
        let host = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return host.isEmpty ? nil : host
    }

    /// `hosts` with `text` added, once.
    static func adding(_ text: String, to hosts: [String]) -> [String] {
        guard let host = host(text), !hosts.contains(host) else { return hosts }
        return hosts + [host]
    }
}
