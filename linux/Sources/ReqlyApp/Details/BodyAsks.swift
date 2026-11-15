/// When the details ask the session to present a part's body: once for each size the page has it
/// at, and one at a time, so each presentation lands after the one before and shows, newer than
/// what shows. As a body grows faster than it's presented, the sizes it had meanwhile are skipped:
/// once a presentation lands, the next is asked for the size the page has then.
struct BodyAsks {
    /// The size the page has the body at, and the size last asked for.
    private var wanted: Int?
    private var asked: Int?
    /// Whether a presentation is on its way.
    private(set) var isAsking = false

    /// The page has the body at `size`. Whether to ask for a presentation now.
    mutating func want(_ size: Int) -> Bool {
        wanted = size
        return askNext()
    }

    /// The presentation asked for landed, or failed. Whether to ask again, as the body grew
    /// meanwhile.
    mutating func landed() -> Bool {
        isAsking = false
        return askNext()
    }

    /// The body has a new view, which needs a presentation even at the size last asked for.
    mutating func forget() {
        asked = nil
    }

    /// The body is to be presented again at the size the page has it, as read with other `.proto`
    /// files: now, or once the presentation on its way lands. Whether to ask now.
    mutating func again() -> Bool {
        asked = nil
        return askNext()
    }

    private mutating func askNext() -> Bool {
        guard !isAsking, let wanted, wanted != asked else { return false }
        asked = wanted
        isAsking = true
        return true
    }
}

/// When a body is to be read again, as with other `.proto` files or as another message type,
/// though it hasn't grown: each time it's asked, the count goes up, and a presentation shows
/// whole, though it looks the same as what shows, once it was asked for after the latest of those
/// that has shown. One asked for before, on its way as the files changed, doesn't use it up.
struct BodyReads {
    /// How many times the body was asked to be read again.
    private(set) var asked = 0
    /// The count the presentation shown last was asked for at.
    private var shown = 0

    mutating func askAgain() {
        asked += 1
    }

    /// Whether a presentation asked for at `count` is read anew, as asked since the one that shows.
    func isNewer(_ count: Int) -> Bool {
        count > shown
    }

    /// A presentation asked for at `count` shows.
    mutating func show(_ count: Int) {
        shown = max(shown, count)
    }
}
