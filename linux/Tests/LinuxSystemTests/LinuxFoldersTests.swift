import Foundation
import LinuxSystem
import ReqlyBuild
import Testing

@Suite struct LinuxFoldersTests {
    /// The package's build keeps its files where Reqly always has.
    @Test func followsTheXDGFolders() {
        let set = LinuxFolders(
            environment: ["HOME": "/home/ana", "XDG_CONFIG_HOME": "/c", "XDG_STATE_HOME": "/s", "XDG_DATA_HOME": "/d"],
            build: .package)
        #expect(set.config.path == "/c/reqly")
        #expect(set.state.path == "/s/reqly")
        #expect(set.data.path == "/d/reqly")
        #expect(set.secretsFolder.path == "/d/reqly")
        #expect(set.proxyRestoreFile.path == "/s/reqly/ProxyRestore.json")
        #expect(set.rootFile.path == "/d/reqly/Certificate.dat")
        #expect(set.secretsFile.path == "/d/reqly/Secrets.json")
        // Relative and empty paths don't count.
        let unset = LinuxFolders(
            environment: ["HOME": "/home/ana", "XDG_STATE_HOME": "state", "XDG_CONFIG_HOME": ""], build: .package)
        #expect(unset.config.path == "/home/ana/.config/reqly")
        #expect(unset.state.path == "/home/ana/.local/state/reqly")
        #expect(unset.data.path == "/home/ana/.local/share/reqly")
    }

    /// A development build keeps its settings, its state and its secrets in folders of its own,
    /// and the certificate where the package's build does, by the same rules.
    @Test func keepsADevelopmentBuildsOwnFilesApart() {
        let set = LinuxFolders(
            environment: ["HOME": "/home/ana", "XDG_CONFIG_HOME": "/c", "XDG_STATE_HOME": "/s", "XDG_DATA_HOME": "/d"],
            build: .development)
        #expect(set.config.path == "/c/reqly-devel")
        #expect(set.state.path == "/s/reqly-devel")
        #expect(set.data.path == "/d/reqly")
        #expect(set.secretsFolder.path == "/d/reqly-devel")
        #expect(set.proxyRestoreFile.path == "/s/reqly-devel/ProxyRestore.json")
        #expect(set.rootFile.path == "/d/reqly/Certificate.dat")
        #expect(set.secretsFile.path == "/d/reqly-devel/Secrets.json")
        let unset = LinuxFolders(
            environment: ["HOME": "/home/ana", "XDG_STATE_HOME": "state", "XDG_DATA_HOME": ""], build: .development)
        #expect(unset.config.path == "/home/ana/.config/reqly-devel")
        #expect(unset.state.path == "/home/ana/.local/state/reqly-devel")
        #expect(unset.data.path == "/home/ana/.local/share/reqly")
        #expect(unset.secretsFile.path == "/home/ana/.local/share/reqly-devel/Secrets.json")
        // Without a build named, this program's.
        let current = LinuxFolders(environment: ["HOME": "/home/ana"])
        #expect(current.config.lastPathComponent == Build.current.folderName)
    }
}
