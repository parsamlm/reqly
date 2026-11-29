/// Ubuntu's firewall, ufw, as far as an ordinary user can tell: whether it's on, from its
/// configuration file, which anyone may read, though its rules, and so whether it lets Reqly's
/// port through, only root may. ufw comes switched off, Ubuntu 26.04's too; while it's on, it
/// blocks devices on the network until you allow Reqly's port.
public enum Ufw {
    /// Where ufw keeps whether it's on.
    public static let configFile = "/etc/ufw/ufw.conf"

    /// Whether ufw is on, as `file` says, or `false` where there's no ufw, or its file can't be
    /// read.
    public static func isEnabled(configFile file: String = configFile) -> Bool {
        LinuxFile.text(file, limit: 64 * 1024).map(isEnabled(config:)) ?? false
    }

    /// Whether ufw is on, as the text of its configuration file says: `ENABLED=yes`, quoted or
    /// not, in any case, with the last such line counting, as the shell that reads it would.
    static func isEnabled(config: String) -> Bool {
        var enabled = false
        for line in config.split(whereSeparator: \.isNewline) {
            let text = line.drop { $0 == " " || $0 == "\t" }
            guard !text.hasPrefix("#"), let equals = text.firstIndex(of: "=") else { continue }
            guard text[..<equals].trimmingSpaces == "ENABLED" else { continue }
            var value = text[text.index(after: equals)...].trimmingSpaces
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            enabled = value.lowercased() == "yes"
        }
        return enabled
    }
}

extension Substring {
    /// Without the spaces and tabs around it.
    fileprivate var trimmingSpaces: String {
        let isSpace: (Character) -> Bool = { $0 == " " || $0 == "\t" }
        return String(drop(while: isSpace).reversed().drop(while: isSpace).reversed())
    }
}
