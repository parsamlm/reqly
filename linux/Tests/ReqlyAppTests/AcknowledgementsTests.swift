import Foundation
import Testing

@testable import ReqlyApp

@Suite struct AcknowledgementsTests {
    @Test func readsThePackagesCopyOrTheCheckouts() {
        #expect(Acknowledgements.file(program: "/usr/lib/reqly/reqly") == Acknowledgements.installed)
        #expect(Acknowledgements.installed.path == "/usr/share/reqly/acknowledgements.json")
        #expect(Acknowledgements.file(program: "/build/release/reqly") == Acknowledgements.builtFrom)
        #expect(Acknowledgements.file(program: "/home/you/.local/bin/reqly-devel") == Acknowledgements.builtFrom)
        #expect(Acknowledgements.builtFrom.path.hasSuffix("/linux/packaging/acknowledgements.json"))
    }

    /// A development build installed by hand, built where its checkout isn't, as in Docker, reads
    /// the copy linux/README.md's steps install in its own data folder. The package's never does.
    @Test func readsItsOwnCopyWhereTheCheckoutIsnt() {
        let gone = URL(filePath: "/nonexistent/linux/packaging/acknowledgements.json")
        let own = URL(filePath: "/home/you/.local/share/reqly-devel/acknowledgements.json")
        let devel = "/home/you/.local/bin/reqly-devel"
        #expect(Acknowledgements.file(program: devel, checkout: gone, own: own) == own)
        #expect(Acknowledgements.file(program: devel, own: own) == Acknowledgements.builtFrom)
        let package = "/usr/lib/reqly/reqly"
        #expect(Acknowledgements.file(program: package, checkout: gone, own: own) == Acknowledgements.installed)
        #expect(Acknowledgements.ownCopy.path.hasSuffix("/reqly-devel/acknowledgements.json"))
    }

    /// The repository's list, which tools/acknowledgements.py writes, as the app reads it: every
    /// package with its license and notices, and From your system with each library's license.
    @Test func readsTheRepositorysList() throws {
        let list = try #require(Acknowledgements.read(Acknowledgements.builtFrom))
        #expect(list.packages.count > 10)
        #expect(list.packages.contains { $0.name == "Swift" } && list.packages.contains { $0.name == "ICU" })
        for package in list.packages {
            #expect(!package.version.isEmpty && !package.license.isEmpty && !package.notices.isEmpty, "\(package.name)")
        }
        #expect(list.system.title == "From your system")
        #expect(list.system.libraries.contains { $0.name == "GTK 4" && $0.files == ["libgtk-4.so.1"] })
        #expect(list.system.libraries.allSatisfy { !$0.license.isEmpty && !$0.files.isEmpty })
        #expect(Acknowledgements.read(URL(filePath: "/nonexistent/acknowledgements.json")) == nil)
    }

    /// A page's text: each notice under its title, a blank line between, where the titles are
    /// counted in Unicode scalars, as GTK's text buffer counts, past text that has more of them
    /// than characters.
    @Test func laysOutAPackagesNotices() {
        let package = Acknowledgements.Package(
            name: "planted", version: "1.0.0", url: "https://example.com/planted/tree", license: "MIT License",
            notices: [
                .init(title: "LICENSE", text: "Copyright Michae\u{0308}l 🇮🇷\n"),
                .init(title: "NOTICE.txt", text: "Notice"),
            ])
        let text = package.text
        #expect(text.words == "LICENSE\n\nCopyright Michae\u{0308}l 🇮🇷\n\nNOTICE.txt\n\nNotice")
        let scalars = Array(text.words.unicodeScalars)
        let titles = text.titles.map { String(String.UnicodeScalarView(scalars[$0])) }
        #expect(titles == ["LICENSE", "NOTICE.txt"])
        #expect(package.summary == "Version 1.0.0 · MIT License")
        #expect(package.shortURL == "example.com/planted/tree")
    }
}
