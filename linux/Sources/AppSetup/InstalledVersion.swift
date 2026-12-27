import Foundation

/// Whether a newer Reqly has been installed under the one that's running, as when apt upgrades
/// Reqly while it's open: dpkg-query says the package's version is newer than this copy's, and
/// the program this copy runs has been replaced, as `/proc/self/exe` says, ending in
/// ` (deleted)`. Quitting and opening Reqly again runs the new one. The app runs dpkg-query, the
/// way Debian has programs ask dpkg what's installed, and this reads its answer.
public enum InstalledVersion {
    /// The states dpkg-query names in which a package counts as installed, or being installed:
    /// with its files in place, or more. Not half-installed, nor config-files once it's removed,
    /// nor not-installed.
    static let states: Set = ["installed", "unpacked", "half-configured", "triggers-awaited", "triggers-pending"]

    /// dpkg-query's arguments that ask for `package`'s state and version, a line for each of its
    /// instances, as for each architecture: from dpkg's own database, or from `database`, a test's
    /// stand-in for its folder, which dpkg-query reads as it reads dpkg's, with the journal in
    /// `updates/` that an install still under way writes.
    public static func query(of package: String = "reqly", database: String? = nil) -> [String] {
        (database.map { ["--admindir=\($0)"] } ?? []) + [
            "--show", #"--showformat=${db:Status-Status}\t${Version}\n"#, package,
        ]
    }

    /// The newest version in dpkg-query's answer, `output`, in a state that counts, or nil when
    /// there's none, as when the package is removed, or only its settings are left. A line that
    /// isn't a state and a version, with a tab between them, is left out.
    public static func newest(inAnswer output: String) -> DebianVersion? {
        var newest: DebianVersion?
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 2, states.contains(String(parts[0])), let version = DebianVersion(String(parts[1]))
            else { continue }
            if newest.map({ $0 < version }) ?? true {
                newest = version
            }
        }
        return newest
    }

    /// Whether the program this process runs has been replaced or deleted since it started, as
    /// the link `/proc/self/exe`, or a test's in its place, says.
    public static func programWasReplaced(link: String = "/proc/self/exe") -> Bool {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else { return false }
        return target.hasSuffix(" (deleted)")
    }
}
