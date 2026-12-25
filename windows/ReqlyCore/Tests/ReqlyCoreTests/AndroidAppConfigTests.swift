import DeviceBridge
import Foundation
import Testing

/// The Windows app's copy of the snippets for your own Android app, which the Devices window shows
/// with Copy: the same text as the core's, character for character, since the Mac and Linux apps
/// and reqly.net show the core's.
@Suite struct AndroidAppConfigTests {
    /// windows/Reqly/Devices/AndroidAppConfig.cs.
    static let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Reqly/Devices/AndroidAppConfig.cs")

    @Test func windowsAppHasTheCoreSnippets() throws {
        let text = try String(contentsOf: Self.source, encoding: .utf8)
        let constants = Self.constants(in: text)
        #expect(constants["Path"] == AndroidAppConfig.path)
        #expect(constants["DebugBuilds"] == AndroidAppConfig.debugBuilds)
        #expect(constants["AllBuilds"] == AndroidAppConfig.allBuilds)
        #expect(constants["ManifestAttribute"] == AndroidAppConfig.manifestAttribute)
        #expect(constants["UserCertificates"] == AndroidAppConfig.userCertificates)
        #expect(
            constants.keys.sorted() == ["AllBuilds", "DebugBuilds", "ManifestAttribute", "Path", "UserCertificates"])
        let help = try #require(text.firstMatch(of: #/Uri Help = new\("([^"]*)"\);/#))
        #expect(String(help.output.1) == AndroidAppConfig.help.absoluteString)
    }

    /// Reading C# itself, so a copy that reads wrong can't pass: an escape this doesn't know is
    /// kept as it's written.
    @Test func readsCSharpStrings() {
        let text = #"""
            public const string One = "a\"b\\c";
            public const string Two =
                "<x>\n" +
                "    <y />";
            """#
        #expect(Self.constants(in: text) == ["One": #"a"b\c"#, "Two": "<x>\n    <y />"])
        #expect(Self.constants(in: #"public const string Tab = "a\tb";"#) == ["Tab": #"a\tb"#])
    }

    /// The file's string constants, each with its literals joined and their escapes read.
    static func constants(in text: String) -> [String: String] {
        var found: [String: String] = [:]
        for constant in text.matches(of: #/public const string (\w+) =([^;]*);/#) {
            found[String(constant.output.1)] = constant.output.2.matches(of: #/"((?:[^"\\]|\\.)*)"/#)
                .map { unescaped($0.output.1) }.joined()
        }
        return found
    }

    /// A C# string literal's text, with the escapes the file uses read: \n, \" and \\.
    static func unescaped(_ literal: Substring) -> String {
        var result = ""
        var isEscaping = false
        for character in literal {
            if isEscaping {
                switch character {
                case "n": result.append("\n")
                case "\"", "\\": result.append(character)
                default: result.append("\\\(character)")
                }
                isEscaping = false
            } else if character == "\\" {
                isEscaping = true
            } else {
                result.append(character)
            }
        }
        return result
    }
}
