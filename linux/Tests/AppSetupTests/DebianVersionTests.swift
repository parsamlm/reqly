import AppSetup
import Foundation
import Testing

/// Debian's versions, in dpkg's order: every pair of DebianVersions.txt's versions, as dpkg
/// --compare-versions answered on Ubuntu 24.04, Ubuntu 26.04 and Debian 13, which
/// linux/scripts/check-debian-versions.sh wrote and CI checks again in each.
@Suite struct DebianVersionTests {
    /// The answers, as "<a> <lt|eq|gt> <b>".
    static let answers: [(String, String, String)] = {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "DebianVersions.txt")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").filter { !$0.hasPrefix("#") }.compactMap { line in
            let words = line.split(separator: " ").map(String.init)
            return words.count == 3 ? (words[0], words[1], words[2]) : nil
        }
    }()

    @Test func ordersAsDpkgDoes() throws {
        // 39 versions, each with every other.
        #expect(Self.answers.count == 741)
        for (a, answer, b) in Self.answers {
            let left = try #require(DebianVersion(a), "\(a) doesn't read")
            let right = try #require(DebianVersion(b), "\(b) doesn't read")
            let compared = DebianVersion.compare(left, right)
            let said = compared < 0 ? "lt" : compared == 0 ? "eq" : "gt"
            #expect(said == answer, "\(a) \(said) \(b), where dpkg says \(answer)")
            // And the other way round.
            let back = DebianVersion.compare(right, left)
            #expect(back == -compared.signum(), "\(b) against \(a)")
        }
    }

    /// Reqly's own: CI's before a beta, a beta before its release candidate, and both before
    /// the release, then the next.
    @Test func ordersReqlysVersions() throws {
        let ordered = [
            "1.0.0~~ci7-1", "1.0.0~~ci42-1", "1.0.0~beta.1-1", "1.0.0~beta.2-1", "1.0.0~beta.10-1", "1.0.0~rc.1-1",
            "1.0.0-1", "1.0.1~~ci3-1", "1.0.1-1", "1.1.0~beta.1-1", "1.1.0-1", "1.10.0-1",
        ].map { DebianVersion($0)! }
        #expect(ordered == ordered.sorted())
        #expect(zip(ordered, ordered.dropFirst()).allSatisfy { $0 < $1 })
    }

    /// The app's version, as the package's version names it: the first hyphen a tilde, then -1.
    @Test func readsTheAppsVersion() throws {
        #expect(DebianVersion(appVersion: "1.0.0")?.description == "1.0.0-1")
        #expect(DebianVersion(appVersion: "1.0.0-beta.1")?.description == "1.0.0~beta.1-1")
        #expect(DebianVersion(appVersion: "1.1.0-rc.2")?.description == "1.1.0~rc.2-1")
        #expect(DebianVersion(appVersion: "1.0.0-dev")?.description == "1.0.0~dev-1")
        #expect(DebianVersion(appVersion: "1.0.0-beta-2")?.description == "1.0.0~beta-2-1")
        for bad in ["", "beta", "1.0~1", "1:1.0", "1.0 0"] {
            #expect(DebianVersion(appVersion: bad) == nil, "\(bad) reads")
        }
        // And back, as Settings and the notification say it.
        #expect(DebianVersion("1.1.0-1")?.appVersion == "1.1.0")
        #expect(DebianVersion("1.1.0~beta.1-1")?.appVersion == "1.1.0-beta.1")
        #expect(DebianVersion("2:1.1.0~rc.1-3")?.appVersion == "1.1.0-rc.1")
        #expect(DebianVersion("1.0.0~~ci42-1")?.appVersion == "1.0.0-ci42")
        #expect(DebianVersion("1.1.0~beta.1-1")?.isPrerelease == true)
        #expect(DebianVersion("1.0.0~~ci42-1")?.isPrerelease == true)
        #expect(DebianVersion("1.1.0-1~bpo1")?.isPrerelease == false)
    }

    /// Its parts, and what dpkg wouldn't take.
    @Test func readsTheParts() throws {
        let version = try #require(DebianVersion(" 2:1.4+dfsg-1-3ubuntu1 "))
        #expect(version.epoch == 2 && version.upstream == "1.4+dfsg-1" && version.revision == "3ubuntu1")
        #expect(version.description == "2:1.4+dfsg-1-3ubuntu1")
        let plain = try #require(DebianVersion("1.0"))
        #expect(plain.epoch == 0 && plain.upstream == "1.0" && plain.revision.isEmpty)
        #expect(DebianVersion("1.0") == DebianVersion("1.0-0"))
        for bad in ["", "-1", "a1.0-1", "1.0-", ":1.0", "x:1.0", "1.0 1", "1.0_1-1", "1.0-1:2", "1.0/1"] {
            #expect(DebianVersion(bad) == nil, "\(bad) reads")
        }
        // An upstream version has hyphens only before a revision, and colons only after an epoch.
        #expect(DebianVersion("1.0-1-~").map { [$0.upstream, $0.revision] } == ["1.0-1", "~"])
        #expect(DebianVersion("1:2:3-1").map { [$0.upstream, $0.revision] } == ["2:3", "1"])
    }
}
