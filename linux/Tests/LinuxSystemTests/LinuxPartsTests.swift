import CoreInterface
import Foundation
import LinuxApps
import LinuxDesktop
import LinuxSystem
import LinuxTrust
import ReqlyBuild
import ReqlyModel
import Testing

/// Sessions with Linux's own parts, through the stand-ins test runs of the app ask for, so the
/// computer's proxy settings, certificates and keyring are never touched.
@Suite struct LinuxPartsTests {
    /// Settings someone had before Reqly: GNOME through their office's proxy, and KDE's file.
    static let yours = DesktopProxySettings(
        gnome: GNOMEProxy(
            mode: .set("manual"), httpHost: .set("proxy.office.example"), httpPort: .set(3128),
            httpsHost: .set("proxy.office.example"), httpsPort: .set(3128)),
        kde: KDEProxy(fileExists: true, proxyType: "1", httpProxy: "http://proxy.office.example 3128"))

    /// The whole of it, as a test run of the app goes: the session points the stand-in for your
    /// desktop's proxy setting at Reqly, a request from this process goes through Reqly to a
    /// server on this computer, the app lookup names this process as what sent it, and stopping
    /// puts your settings back as they were.
    @Test func capturesARequestNamesThisProcessAndPutsYourSettingsBack() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let standIn = folder.appending(path: "Desktop proxy settings.json")
        let restore = folder.appending(path: "State/ProxyRestore.json")
        let desktop = DesktopProxyStandIn(file: standIn)
        try desktop.write(Self.yours)
        let server = try OkServer()
        defer { server.stop() }

        let log = EventLog()
        let options = OpenOptions(
            sessionsFolder: folder.appending(path: "Sessions").path, setsSystemProxy: true,
            proxyRestoreFile: restore.path, proxySettingsStandIn: standIn.path, findsApps: true,
            rootStandIn: folder.appending(path: "Root.plist").path)
        let host = try await SessionHost.open(options, system: .linux, send: log.record)
        let started = try result(await call(host, #"{"call":"startCapturing","port":0}"#))
        let port = try #require(started["port"] as? Int)
        let pointed = try desktop.read()
        #expect(pointed.pointsAtReqly(port: port))
        #expect(pointed.gnome?.mode.value == "manual" && pointed.gnome?.httpHost.value == GNOMEProxy.reqlyHost)
        #expect(pointed.kde?.httpProxy == KDEProxy.reqlyProxy(port: port))
        #expect(FileManager.default.fileExists(atPath: restore.path))

        // The connection stays open, as an app's to its proxy does, since the kernel names a
        // socket's owner only while it's open.
        let client = try await onOwnThread { try Loopback.connect(to: port) }
        defer { close(client) }
        let origin = "127.0.0.1:\(server.port)"
        let answer = await onOwnThread {
            Loopback.write("GET http://\(origin)/forecast HTTP/1.1\r\nHost: \(origin)\r\n\r\n", to: client)
            return Loopback.read(from: client) { $0.hasSuffix("\r\n\r\nok") }
        }
        #expect(answer.hasPrefix("HTTP/1.1 200") && answer.hasSuffix("ok"), "\(answer.prefix(300))")

        let id = try #require(
            await log.wait { event in
                (event["steps"] as? [[String: Any]])?.contains { $0["inserted"] != nil } == true
            }.flatMap { event in
                (event["steps"] as? [[String: Any]])?.compactMap { $0["inserted"] as? [[String: Any]] }.first?
                    .first?["id"] as? Int
            })
        // The app shows once the connection's owner is found, and the response once it's in.
        var row: [String: Any]?
        for _ in 0..<100 {
            let rows = try result(await call(host, #"{"call":"rows","ids":[\#(id)]}"#))["rows"] as? [[String: Any]]
            if let first = rows?.first, first["app"] != nil, first["status"] as? Int == 200 {
                row = first
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let found = try #require(row, "The request wasn't recorded with its app and response.")
        let program = try FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")
        #expect(found["appPath"] as? String == program)
        #expect(found["app"] as? String == URL(filePath: program).lastPathComponent)
        #expect(found["host"] as? String == "127.0.0.1" && found["port"] as? Int == server.port)
        #expect(found["target"] as? String == "/forecast")

        _ = try result(await call(host, #"{"call":"stopCapturing"}"#))
        #expect(try desktop.read() == Self.yours)
        #expect(!FileManager.default.fileExists(atPath: restore.path))
        await host.close()
    }

    /// The requests you write and resend are Reqly's, as Linux names apps: by its desktop ID,
    /// which names its icon, as the app it's credited as, and its program. A request the running
    /// Reqly sends through its own port is credited the same, so they share a row, whether
    /// Reqly's entry names its program with no folder, as the package's does, or a link to it, and
    /// though the entry has this build's name, as a development build's is Reqly (Development).
    @Test func creditsTheRequestsYouWriteToReqlyByItsDesktopID() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try OkServer()
        defer { server.stop() }
        let program = try FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")
        let reqly = Source(name: "Reqly", bundleID: Build.current.appID, path: program)
        #expect(SystemParts.linux.reqly == reqly)
        #expect(SystemParts.linux(adb: "/nowhere/adb").reqly == reqly)
        let link = folder.appending(path: "bin/reqly")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: program)
        let running = try #require(Processes.read(getpid()))
        for (index, exec) in [URL(filePath: program).lastPathComponent, link.path].enumerated() {
            let applications = folder.appending(path: "applications-\(index)")
            try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
            let entry = applications.appending(path: "\(Build.current.appID).desktop")
            try "[Desktop Entry]\nType=Application\nName=\(Build.current.name)\nExec=\"\(exec)\" %F\n".write(
                to: entry, atomically: true, encoding: .utf8)
            let entries = DesktopEntries(folders: [.init(path: applications.path)], locales: [], searchPath: [])
            #expect(Crediting.source(of: running, entries: entries) == SystemParts.linux.reqly, "\(exec)")
        }
        let options = OpenOptions(sessionsFolder: folder.appending(path: "Sessions").path, findsApps: false)
        let host = try await SessionHost.open(options, system: .linux, send: { _ in })
        // Each shows in the list once it's recorded.
        func shown(_ ids: [ExchangeID]) async throws -> [Source?] {
            for _ in 0..<500 {
                let rows = await host.rows(ids)
                if rows.count == ids.count {
                    return rows.map(\.source)
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            return []
        }
        let sent = try await host.send(RequestDraft(url: "http://127.0.0.1:\(server.port)/forecast"))
        #expect(try await shown([sent]) == [reqly])
        let again = try await host.resend(sent)
        #expect(try await shown([sent, again]) == [reqly, reqly])
        await host.close()
    }

    /// Without a stand-in, the switch is the desktop's own, with the guard that puts your
    /// settings back if Reqly ends while it captures. Making it changes nothing.
    @Test func switchesTheDesktopsOwnSettingsWithTheGuard() throws {
        let restore = URL(filePath: "/nowhere/ProxyRestore.json")
        let own = try #require(SystemParts.linux.proxySwitch(restore, nil) as? DesktopProxySwitch)
        #expect(own.guardian.restoreFile == restore)
        #expect(
            SystemParts.linux.proxySwitch(restore, URL(filePath: "/nowhere/standIn.json"))
                is UserProxySwitch<DesktopProxyStandIn>)
    }

    /// The certificate's key goes in the keyring, or the file the session names, with its other
    /// files beside it; the helper is the installed one unless a development build names its own.
    @Test func keepsTheCertificateBesideTheFileTheSessionNames() throws {
        let file = LinuxFolders(environment: ["HOME": "/home/ana"]).rootFile
        #expect(file.path == "/home/ana/.local/share/reqly/Certificate.dat")
        let store = try #require(SystemParts.linux.rootStore?(file) as? LinuxRootStore)
        #expect(store.file == file && store.keys.file == file)
        #expect(store.pemFile.path == "/home/ana/.local/share/reqly/Reqly CA.pem")
        #expect(store.helper.path == TrustHelper.installedPath)
        let development = try #require(
            SystemParts.linux(trustHelper: "/src/linux/packaging/reqly-trust").rootStore?(file) as? LinuxRootStore)
        #expect(development.helper.path == "/src/linux/packaging/reqly-trust")

        // The app's own store, which shows and changes each place, is the session's.
        let apps = SystemParts.linuxRootStore(file: file, trustHelper: "/src/linux/packaging/reqly-trust")
        #expect(apps.file == development.file && apps.pemFile == development.pemFile)
        #expect(apps.bundleFile == development.bundleFile && apps.helper.path == development.helper.path)
        #expect(apps.keys.keyring is SecretServiceKeyring && !apps.helper.asksInTerminal)
        #expect(SystemParts.linuxRootStore(file: file).helper.path == TrustHelper.installedPath)
    }

    /// A test run's secrets go in a plain file, in the same JSON as Windows'; the app's go in the
    /// keyring, or in a file only you can read.
    @Test func keepsSecretsInTheKeyringOrTheirFile() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Secrets.json")
        let secrets = ["Reqly Upstream Proxy/password": Data("hunter2".utf8)]
        let plain = try #require(SystemParts.linux.secrets(file, false) as? KeyringSecrets)
        #expect(plain.file == file && !plain.isProtected)
        try plain.save(secrets)
        #expect(try SystemParts.linux.secrets(file, false).load() == secrets)
        #expect(try String(contentsOf: file, encoding: .utf8) == #"{"Reqly Upstream Proxy/password":"aHVudGVyMg=="}"#)

        let protected = try #require(SystemParts.linux.secrets(file, true) as? KeyringSecrets)
        #expect(protected.isProtected)
        #expect((protected.keyring as? SecretServiceKeyring)?.item == .secrets)
    }

    /// The Devices window gets this computer's addresses from LinuxApps. 192.0.2.1 is kept for
    /// examples, so no network has it, and no neighbor's hardware address is known for it.
    @Test func givesThisComputersAddresses() {
        let addresses = SystemParts.linux.networkAddresses()
        #expect(addresses == NetworkAddresses.current().map { .init(interface: $0.interface, address: $0.address) })
        for address in addresses {
            #expect(address.address.split(separator: ".").count == 4 && !address.address.hasPrefix("127."))
        }
        #expect(SystemParts.linux.hardwareAddress("192.0.2.1") == nil)
    }

    /// Reverse proxies keep to the lowest port Linux lets an ordinary user listen on.
    @Test func readsTheLowestPortLinuxAllows() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "ip_unprivileged_port_start")
        let path = file.path(percentEncoded: false)
        for (written, lowest) in [("1024\n", 1024), ("80\n", 80), ("0\n", 1), ("70000", 65535), ("none", 1024)] {
            try Data(written.utf8).write(to: file)
            #expect(SystemParts.lowestPort(file: path) == lowest, "\(written)")
        }
        #expect(SystemParts.lowestPort(file: folder.appending(path: "missing").path(percentEncoded: false)) == 1024)
        // This computer's, which Docker sets to 0.
        #expect(SystemParts.linux.lowestPort() == SystemParts.lowestPort())
        #expect((1...65535).contains(SystemParts.linux.lowestPort()))
    }
}
