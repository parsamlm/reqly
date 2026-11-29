import Foundation
import GtkBinding

/// glibc's malloc, through the functions it has, looked up as Reqly runs. Left alone, it makes up
/// to 8 arenas for each processor, one for each thread that finds the others busy, and keeps what
/// a thread frees in that thread's arena for later: after a session of 100,000 requests was
/// cleared, 96 of them held hundreds of megabytes Reqly no longer used.
enum Malloc {
    /// How many arenas Reqly's threads share. In the speed part, 8 kept about 50 MB less than
    /// glibc's 96 at 100,000 requests and after Clear, and half the growth over four fills and
    /// Clears, with the window waiting no longer; 4 kept 10 MB less again, but the window's
    /// longest waits grew by 10 to 15 ms.
    static let arenas: Int32 = 8

    /// Caps malloc's arenas at ``arenas``, as `MALLOC_ARENA_MAX` does, unless the environment
    /// already caps them: see ``capsArenas(_:)``. Before Reqly's threads start, as they each take
    /// one.
    static func limitArenas() {
        typealias Option = @convention(c) (Int32, Int32) -> Int32
        guard !capsArenas(ProcessInfo.processInfo.environment),
            let mallopt = Newer.lookup("mallopt", as: Option.self)
        else { return }
        // M_ARENA_MAX, from malloc.h.
        _ = mallopt(-8, arenas)
    }

    /// Whether `environment` sets malloc's arenas itself, which Reqly then leaves as they are:
    /// `MALLOC_ARENA_MAX`, or `glibc.malloc.arena_max` in `GLIBC_TUNABLES`, such as
    /// `glibc.malloc.arena_max=2:glibc.malloc.trim_threshold=0`. glibc reads both as Reqly starts,
    /// and a `mallopt` after would put its own number in their place. Only a number glibc takes
    /// counts: it ignores an empty one, one that isn't a number, and 0, as arenas start at 1, and
    /// then Reqly caps them still.
    static func capsArenas(_ environment: [String: String]) -> Bool {
        if environment["MALLOC_ARENA_MAX"].flatMap(arenaCount) != nil {
            return true
        }
        let tunables = environment["GLIBC_TUNABLES"] ?? ""
        return tunables.split(separator: ":").contains { tunable in
            let parts = tunable.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return parts.count == 2 && parts[0] == "glibc.malloc.arena_max" && arenaCount(String(parts[1])) != nil
        }
    }

    /// The arenas `value` asks for, as glibc reads a tunable's number, in decimal or with 0x in
    /// hexadecimal, or `nil` where glibc ignores it.
    private static func arenaCount(_ value: String) -> UInt? {
        let lowered = value.lowercased()
        let count = lowered.hasPrefix("0x") ? UInt(lowered.dropFirst(2), radix: 16) : UInt(lowered, radix: 10)
        return count.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Gives malloc's free memory back to the system, as `malloc_trim(0)` does, and says whether
    /// it could.
    @discardableResult
    static func trim() -> Bool {
        typealias Trim = @convention(c) (Int) -> Int32
        guard let trim = Newer.lookup("malloc_trim", as: Trim.self) else { return false }
        _ = trim(0)
        return true
    }
}
