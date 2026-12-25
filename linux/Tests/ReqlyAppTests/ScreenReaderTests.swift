import Foundation
import Testing

@testable import ReqlyApp

@Suite struct ScreenReaderTests {
    /// Orca counts as a screen reader that runs, as its process shows it, however it was started,
    /// though the accessibility bus may not say so: but not another user's, such as the login
    /// screen's, nor a program that only has orca in its name.
    @Test func findsOrcaAmongYourProcesses() throws {
        let proc = NSTemporaryDirectory() + "reqly-screen-reader-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: proc) }
        func process(_ pid: Int, comm: String, uid: UInt32) throws {
            let folder = "\(proc)/\(pid)"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try Data("\(comm)\n".utf8).write(to: URL(filePath: folder + "/comm"))
            try Data("Name:\t\(comm)\nUid:\t\(uid)\t\(uid)\t\(uid)\t\(uid)\n".utf8).write(
                to: URL(filePath: folder + "/status"))
        }
        try process(10, comm: "bash", uid: 1000)
        try process(11, comm: "orca", uid: 120)
        try process(12, comm: "orca-notes", uid: 1000)
        try FileManager.default.createDirectory(atPath: proc + "/self", withIntermediateDirectories: true)
        let before = ScreenReader.orcaRuns(as: 1000, in: proc)
        try process(13, comm: "orca", uid: 1000)
        #expect(!before && ScreenReader.orcaRuns(as: 1000, in: proc) && !ScreenReader.orcaRuns(as: 1001, in: proc))
    }
}
