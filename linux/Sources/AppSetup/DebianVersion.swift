import Foundation

/// A Debian package's version, as dpkg and apt order them (Debian Policy 5.6.12):
/// `[epoch:]upstream_version[-debian_revision]`, such as `1.0.0-1`, `1.0.0~beta.1-1` or
/// `2:1.4+dfsg-3`. The epoch counts first, then the upstream version, then the revision, each
/// compared as dpkg compares them: runs of letters and other characters by their code, letters
/// before the rest, and a tilde before anything, even the end; and runs of digits as numbers. So
/// `1.0.0~beta.1-1` comes before `1.0.0-1`, and CI's `1.0.0~~ci42-1` before both.
///
/// Reqly for Linux's own version, ``init(appVersion:)``, is its app version with the first `-`
/// made a `~` and `-1` after it, as its package's is: `1.0.0-beta.1` is `1.0.0~beta.1-1`. Only
/// Linux reads Debian versions; the core's `AppVersion` stays as the Mac and Windows have it.
public struct DebianVersion: Sendable, Comparable, CustomStringConvertible {
    public let epoch: Int
    public let upstream: String
    /// The Debian revision, empty when the version has none, which counts as `0` would.
    public let revision: String

    /// The version in `text`, with spaces around it taken off, or nil when dpkg wouldn't take it:
    /// an epoch that isn't a number, an empty upstream version or revision, one that doesn't start
    /// with a digit, or a character a version can't have.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        var rest = Substring(text)
        var epoch = 0
        if let colon = rest.firstIndex(of: ":") {
            let digits = rest[..<colon]
            guard !digits.isEmpty, digits.allSatisfy(\.isASCIIDigit), let number = Int(digits) else { return nil }
            epoch = number
            rest = rest[rest.index(after: colon)...]
        }
        var revision = Substring("")
        if let hyphen = rest.lastIndex(of: "-") {
            revision = rest[rest.index(after: hyphen)...]
            rest = rest[..<hyphen]
            guard !revision.isEmpty else { return nil }
        }
        guard let first = rest.first, first.isASCIIDigit,
            rest.allSatisfy({ $0.isASCIIAlphanumeric || ".+~-:".contains($0) }),
            revision.allSatisfy({ $0.isASCIIAlphanumeric || ".+~".contains($0) })
        else { return nil }
        self.epoch = epoch
        upstream = String(rest)
        self.revision = String(revision)
    }

    /// The package's version for Reqly's app version `version`, such as `1.0.0-1` for `1.0.0` and
    /// `1.0.0~beta.1-1` for `1.0.0-beta.1`, or nil when it isn't one.
    public init?(appVersion version: String) {
        guard !version.contains("~"), !version.contains(":") else { return nil }
        let upstream =
            if let hyphen = version.firstIndex(of: "-") {
                version[..<hyphen] + "~" + version[version.index(after: hyphen)...]
            } else {
                Substring(version)
            }
        self.init("\(upstream)-1")
    }

    /// The version as Reqly's app version writes it, without the epoch or the revision, and with
    /// the first `~` a `-` again, as linux/scripts/package.sh reads it: `1.1.0` for `1.1.0-1`,
    /// `1.1.0-beta.1` for `1.1.0~beta.1-1`, and `1.0.0-ci42` for CI's `1.0.0~~ci42-1`.
    public var appVersion: String {
        let upstream = upstream.replacing("~~", with: "~", maxReplacements: 1)
        guard let tilde = upstream.firstIndex(of: "~") else { return upstream }
        return upstream[..<tilde] + "-" + upstream[upstream.index(after: tilde)...]
    }

    /// Whether it's a beta, a release candidate or another version before a release, such as CI's:
    /// one with a tilde in its upstream version.
    public var isPrerelease: Bool { upstream.contains("~") }

    public var description: String {
        (epoch == 0 ? "" : "\(epoch):") + upstream + (revision.isEmpty ? "" : "-\(revision)")
    }

    /// dpkg's order: below zero when `a` comes first, zero when they're the same version, as
    /// `1.0` and `1.00` are, and above zero when `b` comes first.
    public static func compare(_ a: DebianVersion, _ b: DebianVersion) -> Int {
        if a.epoch != b.epoch {
            return a.epoch < b.epoch ? -1 : 1
        }
        let upstream = compare(parts: Array(a.upstream.utf8), Array(b.upstream.utf8))
        return upstream != 0 ? upstream : compare(parts: Array(a.revision.utf8), Array(b.revision.utf8))
    }

    public static func < (a: DebianVersion, b: DebianVersion) -> Bool { compare(a, b) < 0 }

    /// The same version, as dpkg compares them, though they may be written apart, as `1.0` and
    /// `1.00`.
    public static func == (a: DebianVersion, b: DebianVersion) -> Bool { compare(a, b) == 0 }

    /// dpkg's verrevcmp: the parts that aren't digits, character by character, then the digits
    /// after them as a number, and so on to the end of both.
    private static func compare(parts a: [UInt8], _ b: [UInt8]) -> Int {
        var i = 0
        var j = 0
        while i < a.count || j < b.count {
            while (i < a.count && !isDigit(a[i])) || (j < b.count && !isDigit(b[j])) {
                let left = order(i < a.count ? a[i] : nil)
                let right = order(j < b.count ? b[j] : nil)
                if left != right {
                    return left < right ? -1 : 1
                }
                i += 1
                j += 1
            }
            while i < a.count, a[i] == UInt8(ascii: "0") { i += 1 }
            while j < b.count, b[j] == UInt8(ascii: "0") { j += 1 }
            var firstDifference = 0
            while i < a.count, j < b.count, isDigit(a[i]), isDigit(b[j]) {
                if firstDifference == 0 {
                    firstDifference = Int(a[i]) - Int(b[j])
                }
                i += 1
                j += 1
            }
            if i < a.count, isDigit(a[i]) { return 1 }
            if j < b.count, isDigit(b[j]) { return -1 }
            if firstDifference != 0 {
                return firstDifference < 0 ? -1 : 1
            }
        }
        return 0
    }

    /// Where a character goes among those that aren't digits: the end, and a digit after them, at
    /// 0, a tilde before it, letters after it by their code, and the rest after the letters.
    private static func order(_ character: UInt8?) -> Int {
        guard let character else { return 0 }
        if isDigit(character) { return 0 }
        if (character | 0x20) >= UInt8(ascii: "a") && (character | 0x20) <= UInt8(ascii: "z") { return Int(character) }
        if character == UInt8(ascii: "~") { return -1 }
        return Int(character) + 256
    }

    private static func isDigit(_ character: UInt8) -> Bool {
        character >= UInt8(ascii: "0") && character <= UInt8(ascii: "9")
    }
}

extension Character {
    fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
    fileprivate var isASCIIAlphanumeric: Bool { isASCII && (isLetter || isNumber) }
}
