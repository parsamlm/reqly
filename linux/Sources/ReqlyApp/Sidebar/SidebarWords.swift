// What a device's row in the sidebar says, as the Mac's, apart from the window, so the words have
// tests of their own.

enum SidebarWords {
    /// The tooltip of a device's arrow, which folds its apps and hosts away or back, such as
    /// "Collapse Pixel 9" or "Expand Pixel 9".
    static func foldTip(_ device: String, isFolded: Bool) -> String {
        isFolded ? "Expand \(device)" : "Collapse \(device)"
    }

    /// Rename…'s question, such as "Rename Pixel 9".
    static func renameHeading(_ device: String) -> String { "Rename \(device)" }
    static let renameBody = "Its traffic shows with this name."

    /// Whether `text` names a device: anything but spaces.
    static func isName(_ text: String) -> Bool {
        text.contains { !$0.isWhitespace }
    }
}
