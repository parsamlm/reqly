import AppSetup
import Foundation
import Testing

/// What the update check reads of apt's and dpkg's files: a repository's list of packages, the
/// sources apt reads, and dpkg's record of what's installed.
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

    /// dpkg's record: the version installed, or on its way in, of reqly alone.
    @Test func readsDpkgsRecord() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = folder.appending(path: "status")
        func status(_ state: String, _ version: String = "1.1.0-1") -> String {
            """
            Package: libreqly
            Status: install ok installed
            Version: 9.0.0-1

            Package: reqly
            Status: \(state)
            Priority: optional
            Architecture: arm64
            Version: \(version)
            Description: see what your apps send and receive
             Version: 8.0.0-1

            """
        }
        #expect(InstalledVersion.recorded(statusFile: record.path) == nil)
        for state in [
            "install ok installed", "install ok unpacked", "install ok half-configured",
            "install ok triggers-pending", "install ok triggers-awaited", "hold ok installed",
        ] {
            try Data(status(state).utf8).write(to: record)
            #expect(InstalledVersion.recorded(statusFile: record.path)?.description == "1.1.0-1", "\(state)")
        }
        for state in ["deinstall ok config-files", "purge ok not-installed", "install ok half-installed"] {
            try Data(status(state).utf8).write(to: record)
            #expect(InstalledVersion.recorded(statusFile: record.path) == nil, "\(state)")
        }
        try Data(status("install ok installed", "1.0.0~beta.1-1").utf8).write(to: record)
        #expect(InstalledVersion.recorded(statusFile: record.path)?.description == "1.0.0~beta.1-1")
        // Another package's Maintainer in Latin-1, a byte that isn't UTF-8, as a third party's
        // package may have, leaves the rest of the record as it reads.
        var latin1 = Data("Package: libother\nStatus: install ok installed\nMaintainer: J".utf8)
        latin1.append(0xF6)
        latin1.append(Data("rg <j@example.com>\nVersion: 2.0-1\n\n".utf8))
        try (latin1 + Data(status("install ok installed").utf8)).write(to: record)
        #expect(InstalledVersion.recorded(statusFile: record.path)?.description == "1.1.0-1")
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

    /// A newer version under this copy only once its program has been replaced, as
    /// /proc/self/exe's link says: a link of the test's own stands in for it.
    @Test func findsANewerVersionUnderThisCopy() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = folder.appending(path: "status").path
        let link = folder.appending(path: "exe").path
        try Data("Package: reqly\nStatus: install ok installed\nVersion: 1.1.0-1\n".utf8).write(
            to: URL(filePath: record))
        let running = try #require(DebianVersion("1.0.0-1"))
        #expect(!InstalledVersion.programWasReplaced(link: link))
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/lib/reqly/reqly")
        #expect(!InstalledVersion.programWasReplaced(link: link))
        #expect(InstalledVersion.newer(than: running, statusFile: record, link: link) == nil)
        try FileManager.default.removeItem(atPath: link)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/lib/reqly/reqly (deleted)")
        #expect(InstalledVersion.programWasReplaced(link: link))
        #expect(InstalledVersion.newer(than: running, statusFile: record, link: link)?.description == "1.1.0-1")
        // The same version, or an older one, as after a downgrade, isn't newer.
        #expect(InstalledVersion.newer(than: DebianVersion("1.1.0-1")!, statusFile: record, link: link) == nil)
        #expect(InstalledVersion.newer(than: DebianVersion("1.2.0-1")!, statusFile: record, link: link) == nil)
        // Removed, with its program gone too.
        try Data("Package: reqly\nStatus: deinstall ok config-files\nVersion: 1.1.0-1\n".utf8).write(
            to: URL(filePath: record))
        #expect(InstalledVersion.newer(than: running, statusFile: record, link: link) == nil)
        // This test's own program hasn't been replaced.
        #expect(!InstalledVersion.programWasReplaced())
    }

    /// dpkg's record, of a few MB, is read only once the link says the program was replaced, as
    /// it seldom is: the kernel, through inotify, says whether anything opened it.
    @Test func readsTheRecordOnlyOnceTheProgramWasReplaced() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = folder.appending(path: "status").path
        let link = folder.appending(path: "exe").path
        try Data("Package: reqly\nStatus: install ok installed\nVersion: 1.1.0-1\n".utf8).write(
            to: URL(filePath: record))
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/lib/reqly/reqly")
        let watch = inotify_init1(Int32(IN_NONBLOCK))
        try #require(watch >= 0)
        defer { Glibc.close(watch) }
        try #require(inotify_add_watch(watch, record, UInt32(IN_OPEN)) >= 0)
        var events = [UInt8](repeating: 0, count: 4096)
        func opened() -> Bool { Glibc.read(watch, &events, events.count) > 0 }
        let running = try #require(DebianVersion("1.0.0-1"))
        #expect(InstalledVersion.newer(than: running, statusFile: record, link: link) == nil)
        #expect(!opened(), "the record was read with the program still there")
        try FileManager.default.removeItem(atPath: link)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/lib/reqly/reqly (deleted)")
        #expect(InstalledVersion.newer(than: running, statusFile: record, link: link)?.description == "1.1.0-1")
        #expect(opened(), "the record wasn't read with the program replaced")
    }

    private func write(_ text: String, to folder: URL, _ path: String) throws {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
}
