import Foundation

/// Whether a newer Reqly has been installed under the one that's running, as when apt upgrades
/// Reqly while it's open: dpkg's record says the package's version is newer than this copy's,
/// and the program this copy runs has been replaced, as `/proc/self/exe` says, ending in
/// ` (deleted)`. Quitting and opening Reqly again runs the new one.
public enum InstalledVersion {
    /// The version of `package` that dpkg's record, `/var/lib/dpkg/status` or a test's, says is
    /// installed, or being installed: with its files in place, or more. Nil when the record
    /// doesn't have it, as for a development build, or it's been removed.
    public static func recorded(of package: String = "reqly", statusFile: String = "/var/lib/dpkg/status")
        -> DebianVersion?
    {
        guard let text = Deb822.read(statusFile) else { return nil }
        let states: Set = ["installed", "unpacked", "half-configured", "triggers-awaited", "triggers-pending"]
        var newest: DebianVersion?
        for fields in Deb822.paragraphs(text) where fields["package"] == package {
            // Status: what's wanted, whether something went wrong, then the state.
            guard let state = fields["status"]?.split(separator: " ").last, states.contains(String(state)),
                let version = fields["version"].flatMap({ DebianVersion($0) })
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

    /// The version installed under this copy, `running`, when it's newer and has replaced this
    /// copy's program, or nil. The record, of a few MB, is read only once the link, which is
    /// quick to read, says the program was replaced, as it seldom is.
    public static func newer(
        than running: DebianVersion, statusFile: String = "/var/lib/dpkg/status", link: String = "/proc/self/exe"
    ) -> DebianVersion? {
        guard programWasReplaced(link: link), let recorded = recorded(statusFile: statusFile), running < recorded
        else { return nil }
        return recorded
    }
}
