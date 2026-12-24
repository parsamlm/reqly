import DeviceBridge
import Glibc
import ReqlyModel
import Synchronization

/// Finds which app on this computer opened a connection to Reqly, with no privileges: the kernel
/// says which user, socket and cgroup it belongs to, the cgroup's unit names the app, and the
/// process that has the socket open says which program, or which Android emulator, it is. Its
/// name comes from the app's desktop entry.
///
/// Ask while the connection is open: a closed socket has no owner, and a quick client, such as
/// curl, may have ended by the time the core asks, a moment after it accepts the connection. So
/// the lookup reads the process that has the socket first, before the desktop entries name it,
/// and the entries and the cgroups are read as the lookup is made, before the first connection.
/// A lookup takes a fraction of a millisecond once they're read.
public final class AppLookup: Sendable {
    /// A connection, by its two ports.
    private struct Connection: Hashable {
        var clientPort: Int
        var proxyPort: Int
    }

    /// A process in a cgroup, which a later process can't be mistaken for, since it started at
    /// another time, with the desktop entries it was credited with.
    private struct Credited: Hashable {
        var cgroup: UInt64
        var pid: Int32
        var started: UInt64
        var entries: Int
    }

    private struct State {
        /// What each open connection was credited to, with its socket's inode, which tells it from
        /// a later connection on the same ports.
        var connections: [Connection: (inode: UInt64, origin: Origin?)] = [:]
        var credits: [Credited: Origin?] = [:]
        /// The process that had the last socket found in each cgroup, which is likely to have the
        /// next, as Firefox's main process has them all.
        var holders: [UInt64: Int32] = [:]
    }

    public let entries: DesktopEntries
    public let cgroups: CgroupIndex
    /// Where processes are described: `/proc`.
    private let proc: String
    private let state = Mutex(State())

    public init(
        entries: DesktopEntries = DesktopEntries(), cgroups: CgroupIndex = CgroupIndex(), proc: String = "/proc"
    ) {
        self.entries = entries
        self.cgroups = cgroups
        self.proc = proc
        // Reads the desktop entries and your cgroups now, so the first connection doesn't wait
        // for them.
        Task.detached(priority: .utility) { [entries, cgroups] in
            cgroups.walkYourSlice(uid: getuid())
            _ = entries.version
        }
    }

    /// What opened the connection from `clientPort` to `proxyPort` on this computer: an app, a
    /// command-line tool, or an Android emulator. `nil` when the connection has closed, or
    /// nothing says what opened it.
    public func origin(clientPort: Int, proxyPort: Int) -> Origin? {
        guard let owner = SocketOwner.ofConnection(clientPort: clientPort, proxyPort: proxyPort), owner.inode != 0
        else { return nil }
        let connection = Connection(clientPort: clientPort, proxyPort: proxyPort)
        if let known = state.withLock({ $0.connections[connection] }), known.inode == owner.inode {
            return known.origin
        }
        let origin = origin(of: owner) {
            SocketOwner.ofConnection(clientPort: clientPort, proxyPort: proxyPort)?.inode == owner.inode
        }
        state.withLock { state in
            if state.connections.count > 512 {
                state.connections.removeAll()
            }
            state.connections[connection] = (owner.inode, origin)
        }
        return origin
    }

    /// What opened the socket the kernel says `owner` owns. `isOpen` says whether the socket is
    /// still open, as the kernel says when it's asked again: see
    /// ``creditedProcess(holder:hidden:isOpen:)``.
    public func origin(of owner: SocketOwner, isOpen: () -> Bool = { true }) -> Origin? {
        origin(of: owner, isOpen: isOpen) { Processes.holder(ofSocket: $0, among: $1, in: $2) }
    }

    /// The same, with `findHolder` to find which of some processes, in a `/proc`, has a socket
    /// open, and which hide their open files, as ``Processes/holder(ofSocket:among:in:)`` does, or
    /// as the tests make up: they run as root, who can read every process's open files.
    func origin(
        of owner: SocketOwner, isOpen: () -> Bool,
        findHolder: (_ inode: UInt64, _ among: [Int32], _ proc: String) -> (pid: Int32?, hidden: [Int32])
    ) -> Origin? {
        let path = owner.cgroupID.flatMap { cgroups.path(of: $0, uid: owner.uid) }
        let unit = path.map(SystemdUnit.init(cgroupPath:)) ?? SystemdUnit(name: "", kind: .other)
        let members = path.map(cgroups.processes(in:)) ?? []

        // The process that has the socket: the cgroup's, the likeliest first, then any.
        let likely = owner.cgroupID.flatMap { id in state.withLock { $0.holders[id] } }
        var order: [Int32] = []
        for pid in [likely, unit.pid].compactMap({ $0 }) + members.sorted() where !order.contains(pid) {
            order.append(pid)
        }
        var (holder, hidden) = findHolder(owner.inode, order, proc)
        hidden = Self.mayHold(hidden, uid: owner.uid, in: proc)
        // A socket keeps the cgroup it was made in, so its process may have moved since, as a
        // command started as a GNOME Terminal window opens does. Another user's processes can't
        // be read.
        if holder == nil, hidden.isEmpty, owner.uid == getuid() || getuid() == 0 {
            let tried = Set(order)
            let rest = Processes.all(in: proc).filter { !tried.contains($0) }
            holder = findHolder(owner.inode, rest, proc).pid
        }
        if let holder, let id = owner.cgroupID {
            state.withLock { state in
                if state.holders.count > 1_000 {
                    state.holders.removeAll()
                }
                state.holders[id] = holder
            }
        }
        let pid = Self.creditedProcess(holder: holder, hidden: hidden, isOpen: isOpen)
        // Read at once, before anything that may wait, such as the desktop entries: a quick
        // client may end any moment.
        let started = pid.flatMap { Processes.startTime(of: $0, in: proc) }
        let process = pid.flatMap { Processes.read($0, in: proc) }

        let credited = pid.flatMap { pid in
            started.map {
                // Found again once its cgroup's folder is known, if it wasn't this time.
                Credited(cgroup: path == nil ? 0 : owner.cgroupID ?? 0, pid: pid, started: $0, entries: entries.version)
            }
        }
        if let credited, let known = state.withLock({ $0.credits[credited] }) {
            return known
        }
        // Your own service whose process has gone, such as a command `systemd-run` ran, is named
        // by its unit only by chance, as `run-p12651-i12951.service`.
        if process == nil, case .service = unit.kind, owner.uid == getuid() {
            return nil
        }
        let origin = origin(of: process, unit: unit, members: members)
        if let credited, !(process?.path.map(EmulatorProcesses.isEmulatorWiFi) ?? false) {
            // The emulators netsimd works for come and go, so its device is found afresh each time.
            state.withLock { state in
                if state.credits.count > 1_000 {
                    state.credits.removeAll()
                }
                state.credits[credited] = origin
            }
        }
        return origin
    }

    /// The process a socket is credited to: the one found with it open, or else the only one of
    /// its cgroup's processes that hides its open files, such as ssh-agent, which still shows its
    /// name, but only while the socket is still open, since some process has it then, and none of
    /// the others does. Once it has closed, the process that had it has ended, as a quick curl may
    /// have by the time Reqly looks, and the hidden one is another, such as the sshd-session of the
    /// ssh login curl ran in, or a desktop session's keyring, so nothing is credited.
    static func creditedProcess(holder: Int32?, hidden: [Int32], isOpen: () -> Bool) -> Int32? {
        if let holder {
            return holder
        }
        return hidden.count == 1 && isOpen() ? hidden[0] : nil
    }

    /// The processes among `hidden`, which hide their open files, that may have a socket of
    /// user `uid`'s: that user's own. Another user's can't, such as GDM's root session worker in
    /// a login's session scope, where some desktops leave the apps they start.
    static func mayHold(_ hidden: [Int32], uid: UInt32, in proc: String) -> [Int32] {
        hidden.filter { Processes.uid(of: $0, in: proc) == uid }
    }

    private func origin(of process: RunningProcess?, unit: SystemdUnit, members: [Int32]) -> Origin? {
        if let process,
            let device = Crediting.device(of: process, emulators: { [proc] in Self.emulators(in: proc) })
        {
            // An emulator's own process isn't an app: the app runs inside it, out of sight.
            return Origin(device: device)
        }
        let leader = (unit.pid.flatMap { members.contains($0) ? $0 : nil } ?? members.min()).flatMap {
            Processes.program(of: $0, in: proc)
        }
        var flatpakID: String?
        if case .flatpak(let id) = unit.kind {
            flatpakID = id
        } else if let process, process.path?.hasPrefix("/app/") == true {
            flatpakID = Processes.flatpakID(of: process.pid, in: proc)
        }
        let source = Crediting.source(
            unit: unit, process: process, leader: leader, entries: entries, flatpakID: flatpakID)
        return source.map { Origin(source: $0) }
    }

    /// The arguments of each Android emulator that's running.
    private static func emulators(in proc: String) -> [[String]] {
        Processes.all(in: proc).compactMap { pid in
            guard let arguments = Processes.arguments(of: pid, in: proc), let program = arguments.first,
                EmulatorProcesses.isEmulator(program)
            else { return nil }
            return arguments
        }
    }
}
