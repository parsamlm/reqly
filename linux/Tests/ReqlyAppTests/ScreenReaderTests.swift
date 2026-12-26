import Foundation
import Testing

@testable import ReqlyApp

@Suite struct ScreenReaderTests {
    /// Orca counts as a screen reader that runs, as its process shows it, however it was started,
    /// though the accessibility bus may not say so: but not another user's, such as the login
    /// screen's, nor a program that only has orca in its name, nor one that is itself called orca,
    /// such as the ORCA chemistry program, as Orca is a script that Python runs.
    @Test func findsOrcaAmongYourProcesses() throws {
        let proc = NSTemporaryDirectory() + "reqly-screen-reader-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: proc) }
        func process(_ pid: Int, comm: String, uid: UInt32, program: String? = nil) throws {
            let folder = "\(proc)/\(pid)"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try Data("\(comm)\n".utf8).write(to: URL(filePath: folder + "/comm"))
            try Data("Name:\t\(comm)\nUid:\t\(uid)\t\(uid)\t\(uid)\t\(uid)\n".utf8).write(
                to: URL(filePath: folder + "/status"))
            if let program {
                try FileManager.default.createSymbolicLink(atPath: folder + "/exe", withDestinationPath: program)
            }
        }
        try process(10, comm: "bash", uid: 1000, program: "/usr/bin/bash")
        try process(11, comm: "orca", uid: 120, program: "/usr/bin/python3.12")
        try process(12, comm: "orca-notes", uid: 1000)
        try process(13, comm: "orca", uid: 1000, program: "/opt/orca_6_0_1/orca")
        try FileManager.default.createDirectory(atPath: proc + "/self", withIntermediateDirectories: true)
        let before = ScreenReader.orcaRuns(as: 1000, in: proc)
        try process(14, comm: "orca", uid: 1000, program: "/usr/bin/python3.12")
        #expect(!before && ScreenReader.orcaRuns(as: 1000, in: proc) && !ScreenReader.orcaRuns(as: 1001, in: proc))
    }

    /// Orca counts, too, when its program can't be read.
    @Test func findsOrcaThatHidesItsProgram() throws {
        let proc = NSTemporaryDirectory() + "reqly-screen-reader-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: proc) }
        let folder = "\(proc)/20"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data("orca\n".utf8).write(to: URL(filePath: folder + "/comm"))
        try Data("Name:\torca\nUid:\t1000\t1000\t1000\t1000\n".utf8).write(to: URL(filePath: folder + "/status"))
        #expect(ScreenReader.orcaRuns(as: 1000, in: proc))
    }
}
