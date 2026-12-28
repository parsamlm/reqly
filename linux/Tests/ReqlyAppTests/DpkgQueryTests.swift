import AppSetup
import Foundation
import LinuxTrust
import Testing

@testable import ReqlyApp

/// How the update check asks dpkg-query which Reqly is installed: the system's own, of stand-ins
/// for dpkg's database, and stand-ins for dpkg-query itself, scripts a test gives as its PATH.
@Suite struct DpkgQueryTests {
    /// The system's dpkg-query, of a stand-in for dpkg's database: reqly installed, removed with
    /// its settings kept, not known, an install still under way, which only dpkg's journal has, as
    /// its files go in and once they're in, two architectures, and a folder that isn't there.
    @Test func asksTheSystemsDpkgQuery() throws {
        let folder = try dpkgScratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = folder.appending(path: "dpkg")
        try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
        let query = DpkgQuery(database: database.path)
        /// What it answers: the newest version, “none”, “unsettled”, or why it failed.
        func answer(_ query: DpkgQuery) -> String {
            switch query.run() {
            case .success(.settled(let version)): version?.description ?? "none"
            case .success(.unsettled): "unsettled"
            case .failure(let failure): "\(failure)"
            }
        }
        try SelfCheck.writeRecord("install ok installed", "1.1.0-1", in: database)
        #expect(answer(query) == "1.1.0-1")
        try SelfCheck.writeRecord("deinstall ok config-files", "1.1.0-1", in: database)
        #expect(answer(query) == "none")
        try SelfCheck.writeRecord(nil, in: database)
        #expect(answer(query) == "none")
        // 1.2.0 on its way in over 1.1.0, in the journal dpkg writes before its status file:
        // half-installed, with 1.1.0's version, as its files go in, then unpacked once they're in.
        try SelfCheck.writeRecord("install ok installed", "1.1.0-1", in: database)
        try SelfCheck.writeJournal("install reinstreq half-installed", "1.1.0-1", in: database)
        #expect(answer(query) == "unsettled")
        try SelfCheck.writeJournal("install ok unpacked", "1.2.0-1", in: database)
        #expect(answer(query) == "1.2.0-1")
        // Two architectures, as a package that's Multi-Arch: same may have.
        try SelfCheck.writeRecord(nil, in: database)
        let two = [("amd64", "install ok installed", "1.3.0-1"), ("arm64", "install ok unpacked", "1.4.0-1")].map {
            arch, state, version in
            """
            Package: reqly
            Status: \(state)
            Architecture: \(arch)
            Multi-Arch: same
            Maintainer: Reqly <hello@reqly.net>
            Version: \(version)
            Description: see what your apps send and receive

            """
        }
        try Data(two.joined(separator: "\n").utf8).write(to: database.appending(path: "status"))
        #expect(answer(query) == "1.4.0-1")
        #expect(answer(DpkgQuery(database: folder.appending(path: "nowhere").path)) == "none")
    }

    /// dpkg-query runs from the system's folders, with an environment of Reqly's own, and nothing
    /// of the one Reqly runs with, which may name another database: its PATH and LC_ALL alone, and
    /// the PWD its shell, a stand-in's, adds.
    @Test func runsWithAnEnvironmentOfItsOwn() throws {
        #expect(DpkgQuery().path == "/usr/bin:/bin" && DpkgQuery().database == nil)
        #expect(DpkgQuery().environment == ["PATH": "/usr/bin:/bin", "LC_ALL": "C.UTF-8"])
        let folder = try dpkgScratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let seen = folder.appending(path: "environment")
        let tools = try standInDpkgQuery("/usr/bin/env > '\(seen.path)'\nprintf 'installed\\t1.1.0-1\\n'", in: folder)
        let others = ProcessInfo.processInfo.environment.keys.filter { !["PATH", "LC_ALL", "PWD"].contains($0) }
        #expect(!others.isEmpty, "the tests run with no other variables, so this shows nothing")
        #expect(try DpkgQuery(path: tools).run().get() == .settled(DebianVersion("1.1.0-1")))
        let lines = try String(contentsOf: seen, encoding: .utf8).split(separator: "\n")
        #expect(lines.filter { !$0.hasPrefix("PWD=") }.sorted() == ["LC_ALL=C.UTF-8", "PATH=\(tools)"])
    }

    /// No dpkg-query in its PATH, or a file by that name it can't run: no answer, and why.
    @Test func givesNoneWithoutDpkgQuery() throws {
        let folder = try dpkgScratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let empty = folder.appending(path: "empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(DpkgQuery(path: empty.path).run() == .failure(.missing(path: empty.path)))
        let notRunnable = folder.appending(path: "not-runnable")
        try FileManager.default.createDirectory(at: notRunnable, withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: notRunnable.appending(path: "dpkg-query"))
        #expect(DpkgQuery(path: notRunnable.path).run() == .failure(.missing(path: notRunnable.path)))
        // A file it may run, which Linux can't, with neither a program's header nor a script's.
        let tools = try standInDpkgQuery("", in: folder)
        try writeProgram(Data([0x00, 0x01, 0x02, 0x03]), at: URL(filePath: tools).appending(path: "dpkg-query"))
        #expect(DpkgQuery(path: tools).run() == .failure(.couldNotStart(ENOEXEC)))
        let missing = DpkgQuery.Failure.missing(path: "/usr/bin:/bin")
        #expect(missing.description == "there's no dpkg-query in /usr/bin:/bin")
    }

    /// One that runs past its time limit is stopped, with no answer.
    @Test func stopsADpkgQueryThatRunsTooLong() throws {
        let folder = try dpkgScratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try standInDpkgQuery("exec /bin/sleep 30", in: folder)
        let started = Date()
        #expect(DpkgQuery(path: tools, timeLimit: 0.5).run() == .failure(.timedOut(0.5)))
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(DpkgQuery().timeLimit == 5)
    }

    /// A package it doesn't know, which it says with status 1, is no answer, not a failure; any
    /// other status, or 1 with other words, is a failure, with what it said.
    @Test func tellsNothingFoundFromAFailure() throws {
        let folder = try dpkgScratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let unknown = try standInDpkgQuery(
            "echo 'dpkg-query: no packages found matching reqly' >&2\nexit 1", in: folder)
        #expect(DpkgQuery(path: unknown).run() == .success(.settled(nil)))
        let said = "dpkg-query: error: parsing file 'status'"
        let broken = try standInDpkgQuery("echo \"\(said)\" >&2\nexit 2", in: folder)
        #expect(DpkgQuery(path: broken).run() == .failure(.failed(status: 2, errors: said)))
        let other = try standInDpkgQuery(
            "printf 'installed\\t1.1.0-1\\n'\necho 'something else' >&2\nexit 1", in: folder)
        #expect(DpkgQuery(path: other).run() == .failure(.failed(status: 1, errors: "something else")))
    }
}

/// A new, empty folder for one test.
func dpkgScratchFolder() throws -> URL {
    let folder = URL(filePath: NSTemporaryDirectory()).appending(path: "reqly-dpkg-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// A stand-in for dpkg-query: a shell script that runs `body`, in a folder of its own in
/// `folder`, which a test gives the query as its PATH, so it finds other programs only by their
/// full paths. Gives the folder.
func standInDpkgQuery(_ body: String, in folder: URL) throws -> String {
    let tools = folder.appending(path: "tools-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    try writeProgram(Data("#!/bin/sh\n\(body)\n".utf8), at: tools.appending(path: "dpkg-query"))
    return tools.path
}

/// Writes `contents` to `file` as a program you can run, through a shell of its own, which reads
/// them on its input, so this process never has the file open for writing. The tests run side by
/// side in one process, and others start programs all the time: one started while this process
/// had the file open gets a copy of that descriptor, which it holds until it runs its own program,
/// and running the file meanwhile fails with "Text file busy". Once the shell that wrote it has
/// ended, nothing has it open for writing.
func writeProgram(_ contents: Data, at file: URL) throws {
    let ended = try ToolRun(
        path: "/bin/sh", arguments: ["-c", #"cat > "$1" && chmod 755 "$1""#, "sh", file.path],
        environment: ["PATH": "/usr/bin:/bin"], input: contents, timeLimit: 30
    ).run()
    try #require(ended.status == 0, "Couldn't write \(file.path): \(ended.errorText)")
}
