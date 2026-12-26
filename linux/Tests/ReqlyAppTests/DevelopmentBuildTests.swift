import Foundation
import ReqlyBuild
import Testing

@testable import ReqlyApp

/// A development build's ID, and its desktop file and icons in linux/packaging, beside the
/// package's, which a copy installed by hand uses.
@Suite struct DevelopmentBuildTests {
    /// linux/packaging, in the checkout these tests were built from.
    static let packaging = Icons.builtFrom.deletingLastPathComponent()

    @MainActor @Test func takesItsIDFromTheBuild() {
        #expect(App.id == Build.current.appID)
        #expect(App.isDevelopmentBuild == Build.current.isDevelopment)
    }

    /// The development build's desktop file is the package's, but for its name, its program, its
    /// icon and its window's class, which are its own, so the two never mix in a menu or a dock,
    /// and `reqly`, the package's program, is never a development build's.
    @Test func hasADesktopFileOfItsOwn() throws {
        func lines(_ name: String) throws -> [String] {
            try String(contentsOf: Self.packaging.appending(path: name), encoding: .utf8)
                .split(separator: "\n").map(String.init).filter { !$0.hasPrefix("#") }
        }
        let package = try lines("net.reqly.Reqly.desktop")
        let development = try lines("net.reqly.Reqly.Devel.desktop")
        let isOwn = { (line: String) in
            ["Name=", "Exec=", "Icon=", "StartupWMClass="].contains { line.hasPrefix($0) }
        }
        #expect(development.filter { !isOwn($0) } == package.filter { !isOwn($0) })
        #expect(
            development.filter(isOwn) == [
                "Name=Reqly (Development)", "Exec=reqly-devel %F", "Icon=net.reqly.Reqly.Devel",
                "StartupWMClass=net.reqly.Reqly.Devel",
            ])
        #expect(
            package.filter(isOwn) == [
                "Name=Reqly", "Exec=reqly %F", "Icon=net.reqly.Reqly", "StartupWMClass=net.reqly.Reqly",
            ])
    }

    /// Its icon is at each of the sizes the package's is, in the hicolor theme's folders.
    @Test func hasAnIconAtEachSize() throws {
        for size in [16, 24, 32, 48, 64, 128, 256, 512] {
            let folder = Icons.builtFrom.appending(path: "hicolor/\(size)x\(size)/apps")
            for name in ["net.reqly.Reqly.png", "net.reqly.Reqly.Devel.png"] {
                let data = try Data(contentsOf: folder.appending(path: name))
                // A PNG's width and height, big-endian, after its signature and the header's start.
                let numbers = [16, 20].map { start in data[start..<start + 4].reduce(0) { $0 << 8 | Int($1) } }
                #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]) && numbers == [size, size], "\(name), \(size)")
            }
        }
    }
}
