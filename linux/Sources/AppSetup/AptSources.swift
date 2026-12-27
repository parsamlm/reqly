import Foundation

/// Whether apt has Reqly's repository as a source on this computer, as Settings › General says
/// with an update: on, so the system's updates install it; off, as Software & Updates and Ubuntu's
/// release upgrader leave it, with `Enabled: no`, or as a line commented out; or missing, as with
/// `add_repository=no` in `/etc/default/reqly`, or once you've deleted it.
public enum AptSource: Sendable, Equatable {
    case on
    case off
    case missing
}

public enum AptSources {
    /// Reqly's repository.
    public static let host = "apt.reqly.net"

    /// Whether the sources apt reads in `folder`, `/etc/apt` or a test's, have Reqly's repository:
    /// `sources.list`, and the `.list` and `.sources` files in `sources.list.d` with names apt
    /// reads, of letters, digits, `_`, `.` and `-`. On when any source that's on names it, off
    /// when only sources that are off do, and missing when none does.
    public static func reqlys(in folder: String = "/etc/apt") -> AptSource {
        var found = AptSource.missing
        for file in files(in: folder) {
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
            let states = file.hasSuffix(".sources") ? deb822(text) : oneLine(text)
            if states.contains(.on) {
                return .on
            }
            if states.contains(.off) {
                found = .off
            }
        }
        return found
    }

    /// The files apt reads in `folder`, sources.list first.
    static func files(in folder: String) -> [String] {
        let parts = "\(folder)/sources.list.d"
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: parts)) ?? []).filter { name in
            (name.hasSuffix(".list") || name.hasSuffix(".sources"))
                && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) }
        }
        return ["\(folder)/sources.list"] + names.sorted().map { "\(parts)/\($0)" }
    }

    /// The states of the sources in a `.sources` file that name Reqly's repository: each
    /// paragraph with `deb` among its `Types:` and the repository among its `URIs:`, off when its
    /// `Enabled:` says so, in any of the ways apt reads as no.
    static func deb822(_ text: String) -> [AptSource] {
        Deb822.paragraphs(text).compactMap { fields in
            let types = (fields["types"] ?? "").split(whereSeparator: \.isWhitespace)
            let uris = (fields["uris"] ?? "").split(whereSeparator: \.isWhitespace)
            guard types.contains("deb"), uris.contains(where: { names(String($0)) }) else { return nil }
            let enabled = (fields["enabled"] ?? "yes").lowercased()
            return ["no", "false", "without", "off", "disable", "0"].contains(enabled) ? .off : .on
        }
    }

    /// The states of the sources in sources.list or a `.list` file that name Reqly's repository:
    /// each `deb` line, on, and each one commented out, off.
    static func oneLine(_ text: String) -> [AptSource] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            var words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            var state = AptSource.on
            while let first = words.first, first.hasPrefix("#") {
                state = .off
                words[0] = String(first.dropFirst())
                if words[0].isEmpty {
                    words.removeFirst()
                }
            }
            guard words.first == "deb" else { return nil }
            words.removeFirst()
            // Options, such as [signed-by=...], come before the address, in brackets.
            if words.first?.hasPrefix("[") == true {
                guard let end = words.firstIndex(where: { $0.hasSuffix("]") }) else { return nil }
                words.removeSubrange(...end)
            }
            guard let uri = words.first, names(uri) else { return nil }
            return state
        }
    }

    /// Whether an address in a source is Reqly's repository, over HTTPS or HTTP, with a path after
    /// it or not.
    static func names(_ uri: String) -> Bool {
        guard let components = URLComponents(string: uri), let scheme = components.scheme?.lowercased(),
            ["https", "http"].contains(scheme)
        else { return false }
        return components.host?.lowercased() == host
    }
}
