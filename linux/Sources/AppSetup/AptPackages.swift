import Foundation

/// An apt repository's list of packages, its `Packages` file, such as
/// `https://apt.reqly.net/dists/stable/main/binary-amd64/Packages`: a paragraph for each package
/// and version, with its `Package:`, `Version:` and other fields.
public enum AptPackages {
    /// The newest version of `package` the list has, or nil when it has none. A release of Reqly
    /// leaves out betas and other versions before a release, with a tilde in them, as it does on
    /// Windows; a beta, `includesPrereleases`, counts them too.
    public static func newest(of package: String = "reqly", in text: String, includesPrereleases: Bool)
        -> DebianVersion?
    {
        var newest: DebianVersion?
        for paragraph in Deb822.paragraphs(text) where paragraph["package"] == package {
            guard let version = paragraph["version"].flatMap({ DebianVersion($0) }),
                includesPrereleases || !version.isPrerelease
            else { continue }
            if newest.map({ $0 < version }) ?? true {
                newest = version
            }
        }
        return newest
    }
}

/// The paragraphs of a file in Debian's control format, deb822, as apt's lists, dpkg's record
/// and apt's `.sources` files are: `Name: value` fields, a line that starts with a space or a tab
/// going on with the one before it, and a blank line between paragraphs. Each field is by its name
/// in lowercase, as names count in any case, with the lines of a field that goes on joined by a
/// newline. Lines that start with `#` are comments, which `.sources` files have. It reads bytes,
/// not characters, as dpkg's record has a few MB.
enum Deb822 {
    /// The file at `path` as text, or nil when it can't be read. Bytes that aren't UTF-8, such as
    /// a Latin-1 name in another package's paragraph or in a comment, read as U+FFFD, as apt and
    /// dpkg read past them, rather than losing the whole file.
    static func read(_ path: String) -> String? {
        FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) }
    }

    static func paragraphs(_ text: String) -> [[String: String]] {
        let space = UInt8(ascii: " ")
        let tab = UInt8(ascii: "\t")
        var paragraphs: [[String: String]] = []
        var fields: [String: String] = [:]
        var last: String?
        for line in text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            let line = line.last == UInt8(ascii: "\r") ? line.dropLast() : line[...]
            if line.allSatisfy({ $0 == space || $0 == tab }) {
                if !fields.isEmpty {
                    paragraphs.append(fields)
                }
                fields = [:]
                last = nil
            } else if line.first == UInt8(ascii: "#") {
                continue
            } else if line.first == space || line.first == tab {
                if let last {
                    fields[last, default: ""] += "\n" + trimmed(line)
                }
            } else if let colon = line.firstIndex(of: UInt8(ascii: ":")) {
                let name = trimmed(line[..<colon]).lowercased()
                fields[name] = trimmed(line[line.index(after: colon)...])
                last = name
            } else {
                last = nil
            }
        }
        if !fields.isEmpty {
            paragraphs.append(fields)
        }
        return paragraphs
    }

    /// The bytes as text, without the spaces and tabs around them.
    private static func trimmed(_ bytes: Substring.UTF8View.SubSequence) -> String {
        String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}
