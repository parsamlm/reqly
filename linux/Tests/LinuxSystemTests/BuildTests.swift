import CoreInterface
import Foundation
import LinuxApps
import LinuxDesktop
import LinuxSystem
import LinuxTrust
import ReqlyBuild
import ReqlyModel
import Testing

/// What a development build names after its own app ID, where it keeps its files, and the
/// certificate it shares with the package's build, which names and keeps everything as Reqly
/// always has.
@Suite struct BuildTests {
    /// Only a program built with REQLY_PACKAGE is the package's build, and what's named after the
    /// build follows it.
    @Test func isThePackagesBuildOnlyWithTheSwitch() {
        #if REQLY_PACKAGE
            #expect(Build.current == .package)
        #else
            #expect(Build.current == .development)
        #endif
        #expect(Build.package.appID == "net.reqly.Reqly" && Build.package.folderName == "reqly")
        #expect(Build.development.appID == "net.reqly.Reqly.Devel" && Build.development.folderName == "reqly-devel")
        #expect(Build.development.isDevelopment && !Build.package.isDevelopment)
        #expect(Build.all == [.package, .development])
        #expect(Build.certificateFolderName == "reqly")
        #expect(ProxyGuard.appName == Build.current.appID)
        #expect(Crediting.reqlyID == Build.current.appID && SystemParts.linuxReqly.bundleID == Build.current.appID)
        #expect(SecretServiceKeyring.Item.secrets == .secrets(for: .current))
        #expect(LoginEntry.fileName == LoginEntry.fileName(for: .current))
    }

    /// A development build's login entry, watchers and keyring's secrets are named after its app
    /// ID, beside the package's, which are named as they always were.
    @Test func namesADevelopmentBuildsOwnAfterItsAppID() {
        #expect(LoginEntry.fileName(for: .development) == "net.reqly.Reqly.Devel-restore-proxy.desktop")
        #expect(LoginEntry.fileName(for: .package) == "net.reqly.Reqly-restore-proxy.desktop")
        #expect(ProxyGuard.watcherUnit(pid: 7, started: 1, build: .development) == "net.reqly.Reqly.Devel-restore-7")
        #expect(ProxyGuard.watcherUnit(pid: 7, started: 1, build: .package) == "net.reqly.Reqly-restore-7")
        #expect(
            SecretServiceKeyring.Item.secrets(for: .package)
                == SecretServiceKeyring.Item(
                    schema: "net.reqly.Reqly.Secrets", attribute: "secrets", value: "connections",
                    label: "Reqly Secrets"))
        #expect(
            SecretServiceKeyring.Item.secrets(for: .development)
                == SecretServiceKeyring.Item(
                    schema: "net.reqly.Reqly.Devel.Secrets", attribute: "secrets", value: "connections",
                    label: "Reqly Secrets (Development)"))
        #expect(
            SecretServiceKeyring.Item.certificate
                == SecretServiceKeyring.Item(
                    schema: "net.reqly.Reqly.Certificate", attribute: "certificate", value: "root",
                    label: "Reqly Certificate Authority"))
    }

    /// A development build keeps its settings, its state and its secrets in folders of its own,
    /// and shares the certificate's files with the package's build: the key's file, used when
    /// there's no keyring, the certificate anyone may read, the computer's list with it added, and
    /// the record of where it's trusted.
    @Test func sharesOnlyTheCertificate() {
        let environment = ["HOME": "/home/ana"]
        let development = LinuxFolders(environment: environment, build: .development)
        let package = LinuxFolders(environment: environment, build: .package)
        #expect(development.config.path == "/home/ana/.config/reqly-devel")
        #expect(development.state.path == "/home/ana/.local/state/reqly-devel")
        #expect(development.proxyRestoreFile.path == "/home/ana/.local/state/reqly-devel/ProxyRestore.json")
        #expect(development.secretsFile.path == "/home/ana/.local/share/reqly-devel/Secrets.json")
        #expect(
            LoginEntry(environment: environment, build: .development).folderNote?.path
                == "/home/ana/.local/state/reqly-devel/MadeAutostartFolder")
        #expect(package.secretsFile.path == "/home/ana/.local/share/reqly/Secrets.json")
        #expect(development.rootFile == package.rootFile && development.data == package.data)
        let store = SystemParts.linuxRootStore(file: development.rootFile)
        let files = [store.file, store.pemFile, store.bundleFile, store.recordFile].map(\.path)
        let names = ["Certificate.dat", "Reqly CA.pem", "ca-certificates.crt", "CertificateRecord.json"]
        #expect(files == names.map { "/home/ana/.local/share/reqly/\($0)" })
        #expect((store.keys.keyring as? SecretServiceKeyring)?.item == .certificate)
    }
}
