import AppSetup
import Foundation
import Testing

/// What the update check reads of apt's files and dpkg's answers: a repository's list of
/// packages, the sources apt reads, and dpkg-query's answer of what's installed.
@Suite struct AptFilesTests {
    /// A list as apt-repository.sh writes it, newest first, with another package between.
    static let list = """
        Package: reqly
        Version: 1.1.0~beta.2-1
        Architecture: amd64
        Maintainer: Reqly <hello@reqly.net>
        Description: see what your apps send and receive
         Reqly shows the HTTP and HTTPS requests your apps make.
         .
         Package: reqly
         Version: 9.9.9-1
        Filename: pool/main/r/reqly/reqly_1.1.0~beta.2-1_amd64.deb

        Package: reqly-other
        Version: 5.0.0-1

        package: reqly
        version: 1.0.1-1
        Architecture: amd64

        Package: reqly
        Version: 1.0.0-1
        Architecture: amd64

        Package: reqly
        Version: not a version

        """

    /// The newest reqly by dpkg's order, a release leaving out betas, and a beta counting them:
    /// never another package's, nor a line in a description.
    @Test func readsTheNewestInAList() {
        #expect(AptPackages.newest(in: Self.list, includesPrereleases: true)?.description == "1.1.0~beta.2-1")
        #expect(AptPackages.newest(in: Self.list, includesPrereleases: false)?.description == "1.0.1-1")
        #expect(
            AptPackages.newest(of: "reqly-other", in: Self.list, includesPrereleases: false)?.description == "5.0.0-1")
        #expect(AptPackages.newest(in: "", includesPrereleases: true) == nil)
        #expect(AptPackages.newest(in: "<html>Not Found</html>", includesPrereleases: true) == nil)
        // With a Windows line end, and no blank line at its end.
        let crlf = "Package: reqly\r\nVersion: 1.2.0-1\r\n\r\nPackage: reqly\r\nVersion: 1.1.0-1"
        #expect(AptPackages.newest(in: crlf, includesPrereleases: false)?.description == "1.2.0-1")
        // Betas only, for a release: none newer.
        #expect(AptPackages.newest(in: "Package: reqly\nVersion: 2.0.0~beta.1-1\n", includesPrereleases: false) == nil)
    }

    /// The source as Reqly's package writes it, on and switched off, as Software & Updates and
    /// Ubuntu's release upgrader leave it.
    @Test func readsReqlysOwnSource() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = """
            # Added by Reqly's package, which keeps it up to date through apt. To stop that, delete this
            # file; Reqly won't add it again. https://reqly.net/docs/install/
            # This source has Reqly's releases. To have its betas as well, change stable to beta below.
            # Reqly's package leaves a file you've changed as you left it.
            Types: deb
            URIs: https://apt.reqly.net
            Suites: stable
            Components: main
            Architectures: amd64
            Signed-By: /usr/share/keyrings/reqly-archive-keyring.pgp

            """
        #expect(AptSources.reqlys(in: folder.path) == .missing)
        try write(source, to: folder, "sources.list.d/reqly.sources")
        #expect(AptSources.reqlys(in: folder.path) == .on)
        try write(source + "Enabled: no\n", to: folder, "sources.list.d/reqly.sources")
        #expect(AptSources.reqlys(in: folder.path) == .off)
        for no in ["No", "false", "off", "0", "disable", "without"] {
            try write(source + "Enabled: \(no)\n", to: folder, "sources.list.d/reqly.sources")
            #expect(AptSources.reqlys(in: folder.path) == .off, "Enabled: \(no)")
        }
        try write(source + "Enabled: yes\n", to: folder, "sources.list.d/reqly.sources")
        #expect(AptSources.reqlys(in: folder.path) == .on)
    }

    /// Sources elsewhere: one in sources.list, a .list file's line and one commented out, a
    /// paragraph among others, and files apt doesn't read, with names it skips.
    @Test func readsEverySourceAptReads() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let ubuntu = """
            Types: deb
            URIs: http://ports.ubuntu.com/ubuntu-ports/
            Suites: noble noble-updates
            Components: main universe

            """
        try write(ubuntu, to: folder, "sources.list.d/ubuntu.sources")
        try write(
            "deb [signed-by=/k.pgp] https://apt.reqly.net stable main\n", to: folder, "sources.list.d/a.list.save")
        try write("deb https://apt.reqly.net stable main\n", to: folder, "sources.list.d/reqly.sources.distUpgrade")
        try write("deb https://apt.reqly.net stable main\n", to: folder, "sources.list.d/reqly~.list")
        try write(
            "Types: deb-src\nURIs: https://apt.reqly.net\nSuites: stable\n", to: folder, "sources.list.d/src.sources")
        try write("deb https://apt.reqly.net.example.com stable main\n", to: folder, "sources.list")
        #expect(AptSources.reqlys(in: folder.path) == .missing)

        try write(
            "# deb https://apt.reqly.net/ stable main # disabled on upgrade to noble\n", to: folder, "sources.list")
        #expect(AptSources.reqlys(in: folder.path) == .off)
        try write("#deb [arch=amd64 signed-by=/k.pgp] https://APT.reqly.net stable main\n", to: folder, "sources.list")
        #expect(AptSources.reqlys(in: folder.path) == .off)
        try write("deb [arch=amd64 signed-by=/k.pgp] https://APT.reqly.net stable main\n", to: folder, "sources.list")
        #expect(AptSources.reqlys(in: folder.path) == .on)

        try FileManager.default.removeItem(at: folder.appending(path: "sources.list"))
        try write(
            ubuntu + "\nTypes: deb deb-src\nURIs: http://mirror.example/ https://apt.reqly.net/\nSuites: beta\n",
            to: folder, "sources.list.d/ubuntu.sources")
        #expect(AptSources.reqlys(in: folder.path) == .on)
        // Off in one file and on in another: on.
        try write("Types: deb\nURIs: https://apt.reqly.net\nEnabled: no\n", to: folder, "sources.list.d/0-old.sources")
        #expect(AptSources.reqlys(in: folder.path) == .on)
        try write(ubuntu, to: folder, "sources.list.d/ubuntu.sources")
        #expect(AptSources.reqlys(in: folder.path) == .off)
        try write("deb https://apt.reqly.net stable main\n", to: folder, "sources.list.d/reqly.list")
        #expect(AptSources.reqlys(in: folder.path) == .on)
        #expect(AptSources.reqlys(in: folder.appending(path: "missing").path) == .missing)
    }

    /// What the app asks dpkg-query: reqly's state and version, a line for each instance, from
    /// dpkg's own database, which it never names, or from a test's stand-in for its folder.
    @Test func asksDpkgQueryForReqlysStateAndVersion() {
        let format = #"--showformat=${db:Status-Status}\t${Version}\n"#
        #expect(InstalledVersion.query() == ["--show", format, "reqly"])
        #expect(InstalledVersion.query(database: "/t/dpkg") == ["--admindir=/t/dpkg", "--show", format, "reqly"])
    }

    /// dpkg-query's answer: the newest version in a state that counts, as with its files in place,
    /// or more, of each instance, as for two architectures; none when it has none, as when it
    /// found nothing, or reqly was removed; unsettled while dpkg unpacks or removes it; and lines
    /// that aren't a state and a version left out.
    @Test func readsDpkgQuerysAnswer() {
        /// What the answer reads as: its newest version, “none” or “unsettled”.
        func read(_ output: String) -> String {
            switch InstalledVersion.Answer(output) {
            case .settled(let version): version?.description ?? "none"
            case .unsettled: "unsettled"
            }
        }
        for state in ["installed", "unpacked", "half-configured", "triggers-awaited", "triggers-pending"] {
            #expect(read("\(state)\t1.1.0-1\n") == "1.1.0-1", "\(state)")
        }
        for state in ["config-files", "not-installed", "Installed", "installed ", ""] {
            #expect(read("\(state)\t1.1.0-1\n") == "none", "\(state)")
        }
        #expect(read("not-installed\t\n") == "none")
        #expect(read("installed\t1.0.0~beta.1-1") == "1.0.0~beta.1-1")
        // Two architectures, as a package that's Multi-Arch: same may have, in either order.
        let two = "installed\t1.1.0-1\nunpacked\t1.2.0-1\n"
        #expect(read(two) == "1.2.0-1")
        let reversed = "unpacked\t1.2.0-1\ninstalled\t1.1.0-1\n"
        #expect(read(reversed) == "1.2.0-1")
        #expect(read("config-files\t1.2.0-1\ninstalled\t1.1.0-1\n") == "1.1.0-1")
        // Half-installed, as while dpkg unpacks an upgrade, with the version before, or one that
        // isn't in yet, or removes it: unsettled, whatever another instance has.
        #expect(read("half-installed\t1.1.0-1\n") == "unsettled")
        #expect(read("half-installed\t\n") == "unsettled")
        #expect(read("installed\t1.2.0-1\nhalf-installed\t1.1.0-1\n") == "unsettled")
        // Nothing found, which dpkg-query says on its standard error alone.
        #expect(read("") == "none")
        // Stray lines: a warning, words without a tab, a field too many, a version dpkg wouldn't
        // take.
        let stray = """
            dpkg-query: warning: parsing file 'status' near line 4 package 'reqly':
            installed 9.0.0-1
            half-installed 9.0.0-1
            installed\t9.0.0-1\tarm64
            half-installed\t9.0.0-1\tarm64
            installed\tnot a version
            installed\t1.1.0-1

            """
        #expect(read(stray) == "1.1.0-1")
    }

    /// Sources with a byte that isn't UTF-8, a Latin-1 comment, which apt reads past, as it
    /// reads the rest of the file.
    @Test func readsSourcesWithLatin1() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        func latin1(_ before: String, _ after: String) -> Data {
            var data = Data(before.utf8)
            data.append(0xE9)
            data.append(Data(after.utf8))
            return data
        }
        let list = folder.appending(path: "sources.list.d/reqly.list")
        try FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
        try latin1("# Ajout", "\ndeb https://apt.reqly.net stable main\n").write(to: list)
        #expect(AptSources.reqlys(in: folder.path) == .on)
        try FileManager.default.removeItem(at: list)
        let sources = folder.appending(path: "sources.list.d/reqly.sources")
        try latin1("# Ajout", "\nTypes: deb\nURIs: https://apt.reqly.net\nSuites: stable\nEnabled: no\n").write(
            to: sources)
        #expect(AptSources.reqlys(in: folder.path) == .off)
    }

    /// Whether this copy's program was replaced, as /proc/self/exe's link says once it ends in
    /// " (deleted)": a link of the test's own stands in for it.
    @Test func seesWhenTheProgramWasReplaced() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let link = folder.appending(path: "exe").path
        #expect(!InstalledVersion.programWasReplaced(link: link))
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/lib/reqly/reqly")
        #expect(!InstalledVersion.programWasReplaced(link: link))
        try FileManager.default.removeItem(atPath: link)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/lib/reqly/reqly (deleted)")
        #expect(InstalledVersion.programWasReplaced(link: link))
        // This test's own program hasn't been replaced.
        #expect(!InstalledVersion.programWasReplaced())
    }

    private func write(_ text: String, to folder: URL, _ path: String) throws {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
}
