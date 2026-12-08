import Foundation
import Testing

@testable import LinuxApps

@Suite struct UfwTests {
    /// /etc/ufw/ufw.conf as Ubuntu installs it, switched off, then on.
    private let installed = """
        # /etc/ufw/ufw.conf
        #

        # Set to yes to start on boot. If setting this remotely, be sure to add a rule
        # to allow your remote connection before starting ufw. Eg: 'ufw allow 22/tcp'
        ENABLED=no

        # Please use the 'ufw' command to set the loglevel. Eg: 'ufw logging medium'.
        # See 'man ufw' for details.
        LOGLEVEL=low
        """

    @Test func readsWhetherUfwIsOn() {
        #expect(!Ufw.isEnabled(config: installed))
        #expect(Ufw.isEnabled(config: installed.replacingOccurrences(of: "ENABLED=no", with: "ENABLED=yes")))
        // Quoted, in another case, with spaces, as a shell would still read it.
        #expect(Ufw.isEnabled(config: "ENABLED=\"yes\""))
        #expect(Ufw.isEnabled(config: "  ENABLED = 'YES'  "))
        // The last line counts.
        #expect(!Ufw.isEnabled(config: "ENABLED=yes\nENABLED=no"))
        // Commented out, or another setting's name.
        #expect(!Ufw.isEnabled(config: "# ENABLED=yes"))
        #expect(!Ufw.isEnabled(config: "IPV6_ENABLED=yes"))
        #expect(!Ufw.isEnabled(config: ""))
    }

    @Test func readsTheFileOrTakesUfwAsOff() throws {
        let fixture = try Fixture()
        let file = try fixture.write("/etc/ufw/ufw.conf", "ENABLED=yes\nLOGLEVEL=low\n")
        #expect(Ufw.isEnabled(configFile: file))
        // No ufw at all, as on Debian.
        #expect(!Ufw.isEnabled(configFile: fixture.path("/etc/ufw/missing.conf")))
    }
}
