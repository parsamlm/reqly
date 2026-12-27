import LinuxDesktop

/// What Reqly notes as it runs, such as why something failed, on its standard error, which
/// `--log-file` sends to a file, as the watcher's notes go.
enum AppLog {
    static func write(_ message: String) {
        StandardError.write(lines(message))
    }

    /// `message` as the log has it: each of its lines after "Reqly: ", so no line of a note, such
    /// as an error's second line, passes for Swift's or another program's in a crash's issue.
    static func lines(_ message: String) -> String {
        message.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { "Reqly: \($0)\n" }.joined()
    }
}
