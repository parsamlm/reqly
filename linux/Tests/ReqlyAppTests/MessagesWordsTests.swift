import Foundation
import ReqlyModel
import Testing

@testable import ReqlyApp

@Suite struct MessagesWordsTests {
    static let start = Date(timeIntervalSince1970: 1_790_000_000)
    static let messages = [
        WebSocketMessage(direction: .sent, kind: .text, time: start + 1.5, data: Data(#"{"subscribe":"Lisbon"}"#.utf8)),
        WebSocketMessage(direction: .received, kind: .text, time: start + 2, data: Data(#"{"sky":"Clear"}"#.utf8)),
        WebSocketMessage(
            direction: .received, kind: .binary, time: start + 2.25, data: Data([0x00, 0x01, 0xFE, 0xFF])),
        WebSocketMessage(direction: .sent, kind: .ping, time: start + 3, data: Data("are you there".utf8)),
        WebSocketMessage(direction: .received, kind: .close, time: start + 4, data: Data("bye".utf8), closeCode: 1000),
    ]

    /// The filter keeps the messages that went the way chosen and whose text has the words in it,
    /// ignoring case and the spaces around them; a message with no text matches only no words.
    @Test func filtersMessages() {
        #expect(MessageFilter().showsAll)
        #expect(MessageFilter().shown(Self.messages) == [0, 1, 2, 3, 4])
        #expect(MessageFilter(direction: .sent).shown(Self.messages) == [0, 3])
        #expect(MessageFilter(direction: .received).shown(Self.messages) == [1, 2, 4])
        #expect(MessageFilter(text: "  CLEAR ").shown(Self.messages) == [1])
        #expect(MessageFilter(text: "lisbon", direction: .received).shown(Self.messages).isEmpty)
        // The close's reason is its text; the ping's words and the binary's bytes aren't.
        #expect(MessageFilter(text: "bye").shown(Self.messages) == [4])
        #expect(MessageFilter(text: "there").shown(Self.messages).isEmpty)
        #expect(MessageFilter(text: "   ").showsAll)
        // From a place on, for the messages that came since.
        #expect(MessageFilter(direction: .received).shown(Self.messages, from: 2) == [2, 4])
        #expect(MessageFilter().shown(Self.messages, from: 5).isEmpty)
    }

    /// What the page shows in the list's place.
    @Test func saysWhatThePageShows() {
        typealias State = MessagesWords.State
        #expect(State(isLoaded: false, count: 0, shownCount: 0, isOpen: true) == .loading)
        #expect(State(isLoaded: true, count: 0, shownCount: 0, isOpen: true).words == "No messages yet.")
        #expect(
            State(isLoaded: true, count: 0, shownCount: 0, isOpen: false).words
                == "The connection didn't carry any messages.")
        #expect(State(isLoaded: true, count: 3, shownCount: 0, isOpen: false).words == "No messages match.")
        #expect(State(isLoaded: true, count: 3, shownCount: 2, isOpen: true) == .shown)
        #expect(State.shown.words == nil && State.loading.words == nil)
        #expect(MessagesWords.title(count: 1_204, locale: Locale(identifier: "en_US")) == "Messages, 1,204")
    }

    /// A row's words, as the Mac's rows say them, and each part of it.
    @Test func wordsARow() {
        let english = Locale(identifier: "en_US")
        #expect(MessagesWords.row(Self.messages[0]) == #"Sent text, {"subscribe":"Lisbon"}"#)
        #expect(MessagesWords.row(Self.messages[2]) == "Received binary, 00 01 fe ff")
        #expect(MessagesWords.row(Self.messages[3]) == "Sent ping, are you there")
        #expect(MessagesWords.row(Self.messages[4]) == "Received close, 1000 Normal · bye")
        // Its place among the rows shown, counted from 1.
        #expect(MessagesWords.place(0, of: 5, locale: english) == "1 of 5")
        #expect(MessagesWords.place(2_499, of: 12_000, locale: english) == "2,500 of 12,000")
        #expect(MessagesWords.kind(.pong) == "Pong")
        #expect(MessagesWords.arrow(.sent) == "Sent by the app")
        #expect(MessagesWords.arrow(.received) == "Received from the server")
        #expect(MessagesWords.offset(Self.messages[0], started: Self.start, locale: english) == "+1.50 s")
        #expect(MessagesWords.offset(Self.messages[0], started: Self.start + 1.25, locale: english) == "+250 ms")
        // A message from before the request's start, as a clock that moved back may make, is at +0.
        #expect(MessagesWords.offset(Self.messages[0], started: Self.start + 9, locale: english) == "+0 ms")
    }

    /// The chosen message's line, to the millisecond, in the locale's own clock.
    @Test func linesTheChosenMessage() {
        let utc = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_790_000_000.123)
        let message = WebSocketMessage(direction: .sent, kind: .text, time: date, data: Data("hi".utf8))
        let english = MessagesWords.detail(number: 2, message, locale: Locale(identifier: "en_US"), timeZone: utc)
        #expect(english.hasPrefix("Message 3 · Sent · Text · "))
        #expect(english.contains(".123"))
        let british = MessagesWords.detail(number: 0, message, locale: Locale(identifier: "en_GB"), timeZone: utc)
        #expect(british.hasPrefix("Message 1 · Sent · Text · "))
        #expect(!british.contains("AM") && !british.contains("PM"))
        #expect(MessagesWords.time(date, locale: Locale(identifier: "en_GB"), timeZone: utc).hasSuffix(".123"))
    }

    /// How much of a long message Reqly kept, what an empty one says, and what Copy Message copies.
    @Test func wordsTheMessage() {
        let english = Locale(identifier: "en_US")
        let cut = WebSocketMessage(
            direction: .received, kind: .text, time: Self.start, data: Data(repeating: 0x41, count: 4096),
            size: 1_048_576)
        #expect(MessagesWords.kept(cut, locale: english) == "Reqly kept the first 4,096 bytes of 1,048,576 bytes.")
        #expect(MessagesWords.kept(Self.messages[0]) == nil)
        let silent = WebSocketMessage(direction: .received, kind: .close, time: Self.start, data: Data())
        #expect(MessagesWords.empty(silent) == "This close message has no reason.")
        #expect(MessagesWords.empty(Self.messages[0]) == "This message is empty.")
        #expect(MessagesWords.copyText(Self.messages[0]) == #"{"subscribe":"Lisbon"}"#)
        #expect(MessagesWords.copyText(Self.messages[2]) == "00 01 FE FF")
        #expect(MessagesWords.copyText(Self.messages[3]) == "61 72 65 20 79 6F 75 20 74 68 65 72 65")
    }

    /// Ctrl+C copies the message, with Caps Lock on too, when it comes as a capital C; Shift or Alt
    /// with it, or C alone, doesn't.
    @Test func copiesWithControlC() {
        let (c, capitalC, control, shift, capsLock, alt): (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (
            0x63, 0x43, 1 << 2, 1 << 0, 1 << 1, 1 << 3
        )
        #expect(MessagesKeys.copies(c, state: control))
        #expect(MessagesKeys.copies(capitalC, state: control | capsLock))
        #expect(MessagesKeys.copies(c, state: control | capsLock))
        #expect(!MessagesKeys.copies(capitalC, state: control | shift))
        #expect(!MessagesKeys.copies(c, state: control | alt))
        #expect(!MessagesKeys.copies(c, state: 0))
        #expect(!MessagesKeys.copies(0x76, state: control))
    }

    /// A read that ends while the request says it has more reads again: when it brought some, or
    /// when a message came while it was under way, though it brought none; never again for the
    /// count it was asked for, when it brought none.
    @Test func readsAgainForMessagesThatCame() {
        // None yet, and one came during a read that found none.
        #expect(MessageReads.readsAgain(count: 1, have: 0, got: 0, askedAt: 0))
        // Some read, and more said meanwhile.
        #expect(MessageReads.readsAgain(count: 6, have: 4, got: 2, askedAt: 4))
        // Every one read.
        #expect(!MessageReads.readsAgain(count: 4, have: 4, got: 4, askedAt: 4))
        // None to read yet, though the request says so: no loop of empty reads.
        #expect(!MessageReads.readsAgain(count: 2, have: 0, got: 0, askedAt: 2))
        #expect(!MessageReads.readsAgain(count: 0, have: 0, got: 0, askedAt: 0))
    }
}
