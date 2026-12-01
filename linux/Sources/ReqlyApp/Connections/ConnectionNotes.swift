import CoreInterface

extension AppModel {
    /// The connections' status notes, while Reqly captures: " · Via proxy.example.com:8080" while
    /// the upstream proxy is in use, and " · 1 reverse proxy" while reverse proxies listen, each
    /// with the Mac's sentence for the tooltip and screen readers.
    var connectionsNotes: [StatusNote] { ConnectionWords.notes(connections, isCapturing: isCapturing) }

    /// Asks the live session about the reverse proxies again each time capturing starts or stops,
    /// as they listen only while it captures, as the Mac's status bar asks. Called each time the
    /// connections open; it follows from the first.
    func followCapturingForConnections() {
        guard !ConnectionsFollower.isFollowing else { return }
        ConnectionsFollower.isFollowing = true
        var last = capture
        observe { [weak self] in
            guard let self, capture != last else { return }
            last = capture
            guard capture == .capturing || capture == .stopped else { return }
            readConnectionsAgain()
        }
    }

    /// Asks the live session for the connections again, with why each reverse proxy that's on
    /// isn't listening. An answer older than one that came already is dropped.
    func readConnectionsAgain() {
        guard let session, connections != nil else { return }
        ConnectionsFollower.reads += 1
        let read = ConnectionsFollower.reads
        Task { [weak self] in
            let state = await session.connections()
            guard read == ConnectionsFollower.reads else { return }
            self?.connections = state
        }
    }
}

/// Whether the app follows capturing for the connections, which it does once, and how many times
/// it has asked for them again.
@MainActor
private enum ConnectionsFollower {
    static var isFollowing = false
    static var reads = 0
}
