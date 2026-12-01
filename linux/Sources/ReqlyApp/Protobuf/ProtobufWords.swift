import BodyKit
import CoreInterface
import Foundation

/// What Settings › Protobuf and a protobuf body's message type menu say, in the Mac's words, with
/// Linux's Open Containing Folder for the Mac's Show in Finder.
enum ProtobufWords {
    // MARK: - Settings › Protobuf

    static let noFiles = "No .proto files yet. Without them, fields show by their numbers."
    static let footer =
        "Reqly reads protobuf and gRPC bodies with these files, to show each field's name and type. Add a folder to "
        + "include the files that others import. Reqly reads the files again each time it opens, or when you click "
        + "Reload."
    static let reloadTooltip = "Read the files again, after you change them"
    /// The most problems the page lists, as on the Mac.
    static let problemLimit = 200

    /// How many `.proto` files a source holds, as its row says: "1 file", "12 files", or "Missing"
    /// for one that's gone or has none.
    static func count(_ source: ProtobufState.Source, locale: Locale = .current) -> String {
        switch source.count {
        case nil, 0?: "Missing"
        case 1?: "1 file"
        case let count?: "\(count.formatted(.number.locale(locale))) files"
        }
    }

    /// A problem's place, such as "forecast.proto, line 12", or only the file for one with no line.
    static func place(of problem: ProtoFileProblem) -> String {
        problem.line > 0 ? "\(problem.file), line \(problem.line)" : problem.file
    }

    /// A path with your home folder as ~, as a source's row shows it.
    static func shortPath(_ path: String, home: String = ProcessInfo.processInfo.environment["HOME"] ?? "") -> String {
        guard !home.isEmpty, home != "/" else { return path }
        let home = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == home {
            return "~"
        }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: - The message type menu

    /// The menu's button: the last part of the type the body was read as, such as "Forecast", or
    /// "No Schema" for a body read by field number.
    static func button(readAs type: String?) -> String {
        guard let type else { return "No Schema" }
        return type.split(separator: ".").last.map(String.init) ?? type
    }

    /// The button's tooltip, which screen readers hear as its description.
    static func tooltip(readAs type: String?) -> String {
        type.map { "Read as \($0). Choose another message type." } ?? "Fields show by number. Choose a message type."
    }

    /// The most types the menu lists in itself; past that, they go in a submenu for each package.
    static let inlineLimit = 24
    static let noPackage = "No Package"

    /// The types as the menu lists them: in one list, with no name, for 24 or fewer; or else in a
    /// list for each package, by the package's name, with the types without one last, under "No
    /// Package". Each keeps the order the files gave.
    static func groups(_ types: [String]) -> [(package: String?, types: [String])] {
        guard types.count > inlineLimit else { return types.isEmpty ? [] : [(nil, types)] }
        var packages: [String: [String]] = [:]
        for type in types {
            packages[type.split(separator: ".").dropLast().joined(separator: "."), default: []].append(type)
        }
        let named = packages.filter { !$0.key.isEmpty }.sorted { $0.key < $1.key }
        let loose = packages[""].map { [(package: Optional(noPackage), types: $0)] } ?? []
        return named.map { (package: Optional($0.key), types: $0.value) } + loose
    }

    /// What shows under a body read by field number: how to see the fields' names.
    static func hint(hasMessageTypes: Bool) -> String {
        hasMessageTypes
            ? "Fields show by number. Choose the body's message type to see their names."
            : "Fields show by number. Add the .proto files to see their names and types."
    }
}
