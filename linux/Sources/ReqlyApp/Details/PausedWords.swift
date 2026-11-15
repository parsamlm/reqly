import Foundation
import Presentation
import ReqlyModel

/// What the paused editor says, as the Mac's does, with Linux's key, and which of its headers you
/// changed: none of it needs a window, so the unit tests read it.
enum PausedWords {
    /// The banner over the editor, and over the list while the details don't show what's held:
    /// "Request paused by breakpoint “API”".
    static func title(_ part: MessagePart, breakpoint: String) -> String {
        "\(part.title) paused by breakpoint “\(breakpoint)”"
    }

    /// The live window's banner, under the list's header bar, while the details don't show what's
    /// held: short, so its Show stays beside it in GNOME's narrowest window, as libadwaita 1.5
    /// leaves no room under the header bar for a banner whose button goes under its words.
    static func banner(_ part: MessagePart, held: Int) -> String {
        held > 1 ? "\(held) paused by breakpoints" : "\(part.title) paused"
    }

    /// The line under it: what to do, and how many more are held.
    static func waiting(_ part: MessagePart, others: Int) -> String {
        let waiting = "The \(part.rawValue) is waiting. Edit it, then continue."
        switch others {
        case ..<1: return waiting
        case 1: return waiting + " 1 more is paused."
        default: return waiting + " \(others) more are paused."
        }
    }

    /// The button that stops it.
    static func cancel(_ part: MessagePart) -> String {
        "Cancel \(part.title)"
    }

    /// The bar's hint while there's no problem: GNOME's Ctrl+Return, where the Mac says ⌘↩.
    static let hint = "Ctrl+Return to continue"

    /// A body that isn't text, which goes on as it came, with its exact size, as on the Mac.
    static func binary(_ bytes: Int, locale: Locale = .current) -> String {
        let size = bytes == 1 ? "1 byte" : "\(Format.count(bytes, locale: locale)) bytes"
        return "This body isn't text: \(size). It goes on as it is."
    }

    static let headersNote = "Reqly sets Content-Length from the body."

    /// What a changed header's value says to screen readers, as its color says it on screen.
    static let changed = "Changed"

    /// The request's line under its path: its host, and the app that sent it, as on the Mac.
    static func origin(host: String, app: String?) -> String {
        app.map { "\(host) · \($0)" } ?? host
    }

    /// Whether you changed a header: one you added, or one whose name or value isn't what it was.
    /// `origin` is its place among the headers as they came, or `nil` for one you added.
    static func isChanged(_ header: PausedEdit.Header, origin: Int?, in originals: [PausedEdit.Header]) -> Bool {
        guard let origin, originals.indices.contains(origin) else { return true }
        return originals[origin] != header
    }
}
