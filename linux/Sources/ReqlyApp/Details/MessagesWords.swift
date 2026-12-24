import CoreInterface
import Foundation
import ReqlyModel

/// Which way the messages the Messages page shows went: All, Sent or Received, as the Mac's
/// switch has them.
enum MessageDirection: String, CaseIterable, Sendable {
    case all = "All"
    case sent = "Sent"
    case received = "Received"
}

/// What the Messages page shows of a WebSocket's messages: those that went `direction`, whose
/// text has `text` in it, ignoring case, as the Mac's filter does. A message with no text, such
/// as a binary one, matches only while the filter's text is empty.
struct MessageFilter: Equatable, Sendable {
    var text = ""
    var direction = MessageDirection.all

    /// Whether the filter shows every message.
    var showsAll: Bool { query.isEmpty && direction == .all }

    func matches(_ message: WebSocketMessage) -> Bool {
        switch direction {
        case .all: break
        case .sent: if message.direction != .sent { return false }
        case .received: if message.direction != .received { return false }
        }
        guard !query.isEmpty else { return true }
        return message.text?.localizedCaseInsensitiveContains(query) == true
    }

    /// The numbers of `messages` that match, from `from` on, in order.
    func shown(_ messages: [WebSocketMessage], from: Int = 0) -> [Int] {
        (from..<max(from, messages.count)).filter { matches(messages[$0]) }
    }

    private var query: String { text.trimmingCharacters(in: .whitespaces) }
}

/// When the Messages page reads its messages again, as one read finishes: the request says it
/// has more than the page has now, and the read brought some, so there may be more behind them,
/// or the request said more while the read was under way, so a message that came then is read,
/// even when the read brought none. A read that brought none for the count it was asked for
/// isn't repeated: the request says more only as more come.
enum MessageReads {
    static func readsAgain(count: Int, have: Int, got: Int, askedAt: Int) -> Bool {
        count > have && (got > 0 || count > askedAt)
    }
}

/// What the Messages page writes, in the Mac's words (M/Features/Inspector/MessagesTab.swift).
enum MessagesWords {
    /// What the page shows in place of the list, or `nil` while it shows the list or the spinner.
    enum State: Equatable, Sendable {
        /// Until the messages are first read: a spinner.
        case loading
        /// There are none: the connection is still open, or it closed with none.
        case noneYet
        case noneCarried
        /// There are some, but the filter shows none.
        case noneMatch
        case shown

        init(isLoaded: Bool, count: Int, shownCount: Int, isOpen: Bool) {
            if !isLoaded {
                self = .loading
            } else if count == 0 {
                self = isOpen ? .noneYet : .noneCarried
            } else {
                self = shownCount == 0 ? .noneMatch : .shown
            }
        }

        var words: String? {
            switch self {
            case .loading, .shown: nil
            case .noneYet: "No messages yet."
            case .noneCarried: "The connection didn't carry any messages."
            case .noneMatch: "No messages match."
            }
        }
    }

    /// The page's title with its count, as screen readers hear it: "Messages, 3".
    static func title(count: Int, locale: Locale = .current) -> String {
        "Messages, \(Format.count(count, locale: locale))"
    }

    static func kind(_ kind: WebSocketMessage.Kind) -> String {
        switch kind {
        case .text: "Text"
        case .binary: "Binary"
        case .close: "Close"
        case .ping: "Ping"
        case .pong: "Pong"
        }
    }

    static func direction(_ direction: WebSocketMessage.Direction) -> String {
        direction == .sent ? "Sent" : "Received"
    }

    /// The arrow's tooltip and name.
    static func arrow(_ direction: WebSocketMessage.Direction) -> String {
        direction == .sent ? "Sent by the app" : "Received from the server"
    }

    /// A row as screen readers hear it, as one: "Sent text, {"subscribe":"Lisbon"}".
    static func row(_ message: WebSocketMessage) -> String {
        "\(direction(message.direction)) \(kind(message.kind).lowercased()), \(message.preview)"
    }

    /// Where a row is among those the list shows, as screen readers hear it after the row:
    /// "3 of 17", counted from 1. It's no "Message 3", as the line under the list numbers the
    /// message among all of them, which a filter may not show.
    static func place(_ place: Int, of count: Int, locale: Locale = .current) -> String {
        "\(Format.count(place + 1, locale: locale)) of \(Format.count(count, locale: locale))"
    }

    /// How long after the request started the message went: "+1.50 s".
    static func offset(_ message: WebSocketMessage, started: Date, locale: Locale = .current) -> String {
        "+" + Format.duration(max(0, message.time.timeIntervalSince(started)), locale: locale)
    }

    /// When the message went, to the millisecond, in the locale's own clock: "10:41:07.123", or
    /// "10:41:07.123 AM", as the offset's tooltip and the chosen message's line say it.
    static func time(_ date: Date, locale: Locale = TimeLocale.current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = TimeLocale.gregorian(locale)
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("jmmssSSS")
        return formatter.string(from: date)
    }

    /// The chosen message's line: "Message 3 · Sent · Text · 10:41:07.123", counted from 1.
    static func detail(
        number: Int, _ message: WebSocketMessage, locale: Locale = TimeLocale.current, timeZone: TimeZone = .current
    ) -> String {
        "Message \(Format.count(number + 1, locale: locale)) · \(direction(message.direction)) · "
            + "\(kind(message.kind)) · \(time(message.time, locale: locale, timeZone: timeZone))"
    }

    /// "Reqly kept the first 4,096 bytes of 1,048,576.", for a message cut short, or `nil`.
    static func kept(_ message: WebSocketMessage, locale: Locale = .current) -> String? {
        guard message.size > message.data.count else { return nil }
        return "Reqly kept the first \(BodyWords.bytes(message.data.count, locale: locale)) of "
            + "\(BodyWords.bytes(message.size, locale: locale))."
    }

    /// What the body's line says of an empty message.
    static func empty(_ message: WebSocketMessage) -> String {
        message.kind == .close ? "This close message has no reason." : "This message is empty."
    }

    /// What Copy Message copies: the text, or else the bytes in hex, as the Mac's.
    static func copyText(_ message: WebSocketMessage) -> String {
        message.text ?? message.data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}
