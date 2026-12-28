import Foundation
import Testing

@testable import LinuxUpdates

/// The update check's fetch, against the stand-in for apt.reqly.net on 127.0.0.1, whose throwaway
/// authority only these fetches trust: never apt.reqly.net itself.
@Suite struct UpdateFetchTests {
    static let list = "Package: reqly\nVersion: 1.1.0-1\nArchitecture: amd64\n"

    /// A folder for the stand-in's authority, which the test deletes.
    static func folder() -> URL {
        URL(filePath: NSTemporaryDirectory()).appending(path: "reqly-updates-\(UUID().uuidString)")
    }

    /// The list, over HTTPS, with Reqly's User-Agent, as the Mac sends it, for the list's path, as
    /// it is, with no content coding.
    @Test func fetchesTheListOverHTTPS() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let standIn = try await FeedStandIn.start(answer: .answer(status: 200, body: Self.list), folder: folder)
        let address = standIn.address(suite: "beta", arch: "arm64")
        let fetched = await UpdateFetch.fetch(address, userAgent: "Reqly/1.0.0", trust: standIn.authorityFile)
        await standIn.stop()
        #expect(try fetched.get() == Data(Self.list.utf8))
        #expect(
            standIn.requests == [
                FeedStandIn.Request(
                    path: "/dists/beta/main/binary-arm64/Packages", host: "127.0.0.1:\(standIn.port)",
                    userAgent: "Reqly/1.0.0", acceptEncoding: "identity")
            ])
        #expect(!FileManager.default.fileExists(atPath: standIn.authorityFile))
    }

    /// The system's roots don't trust the stand-in's authority, so without it the handshake fails,
    /// and the server never hears a request.
    @Test func checksTheCertificateAgainstTheSystemsRoots() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let standIn = try await FeedStandIn.start(answer: .answer(status: 200, body: Self.list), folder: folder)
        let fetched = await UpdateFetch.fetch(standIn.address(), userAgent: "Reqly/1.0.0")
        await standIn.stop()
        guard case .failure(.unreachable) = fetched else {
            Issue.record("a server nothing trusts gave \(fetched)")
            return
        }
        #expect(standIn.requests.isEmpty)
    }

    /// The certificate must name the server's host among its DNS names. One for the address the
    /// connection reached alone, which swift-nio-ssl takes for any name, as a public authority may
    /// issue one for its owner's address, says nothing of the name: the request never goes.
    @Test func checksTheCertificateNamesTheHost() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let byAddress = try await FeedStandIn.start(answer: .answer(status: 200, body: Self.list), folder: folder)
        let named = URL(string: "https://localhost:\(byAddress.port)/dists/stable/main/binary-amd64/Packages")!
        var fetched = await UpdateFetch.fetch(named, userAgent: "Reqly/1.0.0", trust: byAddress.authorityFile)
        await byAddress.stop()
        #expect(fetched == .failure(.unreachable("the server's certificate names no name, not localhost")))
        #expect(byAddress.requests.isEmpty, "a certificate for 127.0.0.1 alone passed for localhost")

        // A certificate that names localhost does.
        let byName = try await FeedStandIn.start(
            answer: .answer(status: 200, body: Self.list), folder: folder, name: "localhost")
        let address = URL(string: "https://localhost:\(byName.port)/dists/stable/main/binary-amd64/Packages")!
        fetched = await UpdateFetch.fetch(address, userAgent: "Reqly/1.0.0", trust: byName.authorityFile)
        await byName.stop()
        #expect(try fetched.get() == Data(Self.list.utf8))
        #expect(byName.requests.map(\.host) == ["localhost:\(byName.port)"])
    }

    /// A host by the certificate's names: itself, in any case, or a wildcard for its first label.
    @Test func matchesNames() {
        #expect(UpdateFetch.names("apt.reqly.net", among: ["apt.reqly.net"]))
        #expect(UpdateFetch.names("APT.reqly.net.", among: ["www.example.com", "Apt.Reqly.Net"]))
        #expect(UpdateFetch.names("apt.reqly.net", among: ["*.reqly.net"]))
        #expect(!UpdateFetch.names("apt.reqly.net", among: []))
        #expect(!UpdateFetch.names("apt.reqly.net", among: ["reqly.net", "apt.reqly.net.example.com"]))
        #expect(!UpdateFetch.names("a.apt.reqly.net", among: ["*.reqly.net"]))
        #expect(!UpdateFetch.names("reqly.net", among: ["*.net", "*.reqly.net"]))
        #expect(!UpdateFetch.names("apt.reqly.net", among: ["a*.reqly.net", "*"]))
    }

    /// Another status than 200 is the server's answer, which says nothing of the list.
    @Test func saysWhatTheServerAnswered() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let standIn = try await FeedStandIn.start(answer: .answer(status: 404, body: "Not Found"), folder: folder)
        var fetched = await UpdateFetch.fetch(standIn.address(), userAgent: "Reqly/1.0.0", trust: standIn.authorityFile)
        #expect(fetched == .failure(.answered(404)))
        standIn.answer = .answer(status: 503, body: "")
        fetched = await UpdateFetch.fetch(standIn.address(), userAgent: "Reqly/1.0.0", trust: standIn.authorityFile)
        #expect(fetched == .failure(.answered(503)))
        await standIn.stop()
    }

    /// A list in a content coding, such as gzip, which Reqly asks the server not to send and
    /// doesn't read, isn't taken for the list, which it would read as one without Reqly in it.
    /// identity is the list as it is.
    @Test func refusesAContentCoding() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let standIn = try await FeedStandIn.start(answer: .answer(status: 200, body: Self.list), folder: folder)
        standIn.contentEncoding = "gzip"
        var fetched = await UpdateFetch.fetch(standIn.address(), userAgent: "Reqly/1.0.0", trust: standIn.authorityFile)
        #expect(fetched == .failure(.unreachable("the server sent the list in gzip, which Reqly doesn't read")))
        standIn.contentEncoding = "identity"
        fetched = await UpdateFetch.fetch(standIn.address(), userAgent: "Reqly/1.0.0", trust: standIn.authorityFile)
        #expect(try fetched.get() == Data(Self.list.utf8))
        // Another status says what the server answered, whatever the coding of its body.
        standIn.contentEncoding = "gzip"
        standIn.answer = .answer(status: 503, body: "")
        fetched = await UpdateFetch.fetch(standIn.address(), userAgent: "Reqly/1.0.0", trust: standIn.authorityFile)
        #expect(fetched == .failure(.answered(503)))
        await standIn.stop()
        #expect(standIn.requests.map(\.acceptEncoding) == ["identity", "identity", "identity"])
    }

    /// Nothing listening, a server that never answers, given a limit of a second here, and an
    /// answer far larger than a list are each unreachable.
    @Test func givesUpOnWhatDoesntAnswer() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let standIn = try await FeedStandIn.start(answer: .nothing, folder: folder)
        let started = ContinuousClock.now
        var fetched = await UpdateFetch.fetch(
            standIn.address(), userAgent: "Reqly/1.0.0", trust: standIn.authorityFile, limit: .seconds(1))
        let waited = ContinuousClock.now - started
        guard case .failure(.unreachable(let why)) = fetched else {
            Issue.record("a server that never answers gave \(fetched)")
            return
        }
        #expect(why.contains("no answer within 1 seconds"))
        #expect(waited >= .milliseconds(900) && waited < .seconds(5), "it gave up after \(waited)")

        standIn.answer = .answer(status: 200, body: String(repeating: "x", count: UpdateFetch.largest + 1))
        fetched = await UpdateFetch.fetch(standIn.address(), userAgent: "Reqly/1.0.0", trust: standIn.authorityFile)
        #expect(fetched == .failure(.unreachable("the answer is larger than a list of packages")))

        let address = standIn.address()
        await standIn.stop()
        fetched = await UpdateFetch.fetch(address, userAgent: "Reqly/1.0.0", trust: standIn.authorityFile)
        guard case .failure(.unreachable) = fetched else {
            Issue.record("a port where nothing listens gave \(fetched)")
            return
        }
    }

    /// A file: address is read as it is, as a test run's feed may be.
    @Test func readsAFile() async throws {
        let folder = Self.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Packages")
        try Data(Self.list.utf8).write(to: file)
        #expect(try await UpdateFetch.fetch(file, userAgent: "Reqly/1.0.0").get() == Data(Self.list.utf8))
        let missing = await UpdateFetch.fetch(folder.appending(path: "Missing"), userAgent: "Reqly/1.0.0")
        guard case .failure(.unreachable) = missing else {
            Issue.record("a missing file gave \(missing)")
            return
        }
        let plain = await UpdateFetch.fetch(URL(string: "http://127.0.0.1:1/Packages")!, userAgent: "Reqly/1.0.0")
        #expect(plain == .failure(.unreachable("http://127.0.0.1:1/Packages isn't an https: address")))
    }

    @Test func writesPEM() {
        let pem = FeedStandIn.pem([UInt8](repeating: 0xAB, count: 100))
        let lines = pem.split(separator: "\n")
        #expect(lines.first == "-----BEGIN CERTIFICATE-----" && lines.last == "-----END CERTIFICATE-----")
        let body = lines.dropFirst().dropLast()
        #expect(body.map(\.count) == [64, 64, 8])
        #expect(Data(base64Encoded: body.joined()) == Data(repeating: 0xAB, count: 100))
    }
}
