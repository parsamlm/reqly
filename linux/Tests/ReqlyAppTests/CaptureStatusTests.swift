import LinuxDesktop
import Testing

@testable import ReqlyApp

@Suite struct CaptureStatusTests {
    static func status(
        _ capture: AppModel.Capture, proxySet: ProxyParts = [], chrome: ChromeProxySetting = .gnome,
        terminals: [String] = [], openedTerminals: Bool = false, problem: String? = nil
    ) -> String {
        CaptureStatus(
            capture: capture, port: 9090, problem: problem, proxySet: proxySet, chrome: chrome,
            terminalsKeepingProxy: terminals, openedTerminalsKeepProxy: openedTerminals
        ).text
    }

    @Test func saysWhichDesktopsProxyPointsAtReqly() {
        #expect(
            Self.status(.capturing, proxySet: .gnome)
                == "Capturing on port 9090 · Proxy set for GNOME · Apps keep connections they already had open, "
                + "so restart Firefox to capture all of its traffic")
        #expect(
            Self.status(.capturing, proxySet: [.gnome, .kde], chrome: .kde)
                == "Capturing on port 9090 · Proxy set for GNOME and KDE · Apps keep connections they already had "
                + "open, so restart Firefox to capture all of its traffic")
    }

    @Test func asksForARestartWhereChromeDoesntReadTheSetting() {
        let restart =
            "Capturing on port 9090 · Proxy set for GNOME · Restart apps you opened earlier, or start "
            + "them from Open Terminal"
        #expect(Self.status(.capturing, proxySet: .gnome, chrome: .none) == restart)
        // On KDE, Chrome reads KDE's setting, so GNOME's alone isn't enough.
        #expect(Self.status(.capturing, proxySet: .gnome, chrome: .kde) == restart)
    }

    /// Capturing's state apart from the rest, the desktop's proxy and what to do, which the status
    /// line puts after its notes. "Desktop proxy not set" is short, and stays with the state, as
    /// the Mac's "Mac proxy not set" and Windows' "PC proxy not set" come before their notes.
    @Test func keepsTheStateApart() {
        let gnome = CaptureStatus(
            capture: .capturing, port: 9090, problem: nil, proxySet: .gnome, chrome: .gnome,
            terminalsKeepingProxy: [], openedTerminalsKeepProxy: false)
        #expect(gnome.parts.status == "Capturing on port 9090")
        #expect(
            gnome.parts.rest
                == "Proxy set for GNOME · Apps keep connections they already had open, so restart Firefox to "
                + "capture all of its traffic")
        let stopped = CaptureStatus(
            capture: .stopped, port: 9090, problem: nil, proxySet: [], chrome: .gnome,
            terminalsKeepingProxy: ["Ptyxis"], openedTerminalsKeepProxy: false)
        #expect(stopped.parts.status == "Not capturing · Port 9090")
        #expect(stopped.parts.rest == "Ptyxis tabs opened while capturing still point at Reqly, so open a new window")
        let unset = CaptureStatus(
            capture: .capturing, port: 9090, problem: nil, proxySet: [], chrome: .gnome, terminalsKeepingProxy: [],
            openedTerminalsKeepProxy: false)
        #expect(unset.parts.status == "Capturing on port 9090 · Desktop proxy not set" && unset.parts.rest == nil)
        let problem = CaptureStatus(
            capture: .stopped, port: 9090, problem: "Reqly couldn't start capturing.", proxySet: [], chrome: .gnome,
            terminalsKeepingProxy: ["Ptyxis"], openedTerminalsKeepProxy: false)
        #expect(problem.parts.status == "Reqly couldn't start capturing." && problem.parts.rest == nil)
    }

    @Test func saysWhenTheDesktopsProxyIsLeftAlone() {
        #expect(Self.status(.capturing) == "Capturing on port 9090 · Desktop proxy not set")
    }

    @Test func namesTheTerminalsThatKeepTheProxyOnceCapturingStops() {
        #expect(Self.status(.stopped) == "Not capturing · Port 9090")
        // A new tab copies the variables of the tab it's opened from, so a new window it is.
        #expect(
            Self.status(.stopped, terminals: ["GNOME Terminal"])
                == "Not capturing · Port 9090 · GNOME Terminal tabs opened while capturing still point at Reqly, "
                + "so open a new window")
        #expect(
            Self.status(.stopped, terminals: ["GNOME Terminal", "Ptyxis"])
                == "Not capturing · Port 9090 · GNOME Terminal and Ptyxis tabs opened while capturing still point "
                + "at Reqly, so open a new window")
        // The terminals Open Terminal opened keep the variables too, as Konsole's do on KDE.
        #expect(
            Self.status(.stopped, openedTerminals: true)
                == "Not capturing · Port 9090 · The terminals Reqly opened still point at Reqly, so open a new window")
        #expect(
            Self.status(.stopped, terminals: ["GNOME Terminal"], openedTerminals: true)
                == "Not capturing · Port 9090 · GNOME Terminal tabs opened while capturing, and the terminals Reqly "
                + "opened, still point at Reqly, so open a new window")
        #expect(CaptureStatus.terminalsFollowingGNOME.map(\.name) == ["GNOME Terminal", "Ptyxis", "GNOME Console"])
    }

    @Test func showsTheSessionsProblemAndTheStepsBetween() {
        let problem = "Reqly couldn't start capturing. Another app already uses port 9090."
        #expect(Self.status(.stopped, terminals: ["Ptyxis"], problem: problem) == problem)
        #expect(Self.status(.starting) == "Starting…")
        #expect(Self.status(.stopping) == "Stopping…")
    }

    @Test func readsWhoseSettingChromeFollowsAsChromeDoes() {
        #expect(ChromeProxySetting(currentDesktop: "ubuntu:GNOME") == .gnome)
        #expect(ChromeProxySetting(currentDesktop: "GNOME") == .gnome)
        #expect(ChromeProxySetting(currentDesktop: "X-Cinnamon") == .gnome)
        #expect(ChromeProxySetting(currentDesktop: "Budgie:GNOME") == .gnome)
        #expect(ChromeProxySetting(currentDesktop: "MATE") == .gnome)
        #expect(ChromeProxySetting(currentDesktop: "KDE") == .kde)
        #expect(ChromeProxySetting(currentDesktop: "XFCE") == .none)
        #expect(ChromeProxySetting(currentDesktop: "LXQt") == .none)
        #expect(ChromeProxySetting(currentDesktop: "labwc:wlroots") == .none)
        #expect(ChromeProxySetting(currentDesktop: nil) == .none)
        // The first name Chrome knows decides.
        #expect(ChromeProxySetting(currentDesktop: "XFCE:GNOME") == .none)
    }

    @Test func findsThePartsThatPointAtReqly() {
        let yours = DesktopProxySettings(gnome: GNOMEProxy(), kde: KDEProxy(fileExists: true))
        #expect(ProxyParts(yours) == [.gnome, .kde])
        #expect(ProxyParts(DesktopProxySettings.noProxy) == .gnome)
        #expect(ProxyParts(yours, pointingAtReqlyOn: 9090) == [])
        let capturing = yours.capturing(port: 9090)
        #expect(ProxyParts(capturing, pointingAtReqlyOn: 9090) == [.gnome, .kde])
        #expect(ProxyParts(capturing, pointingAtReqlyOn: 9191) == [])
        var gnomeOnly = capturing
        gnomeOnly.kde = yours.kde
        #expect(ProxyParts(gnomeOnly, pointingAtReqlyOn: 9090) == .gnome)
        #expect(ProxyParts([.gnome, .kde]).settings == "GNOME's and KDE's proxy settings")
        #expect(ProxyParts.kde.settings == "KDE's proxy setting")
        #expect(ProxyParts().settings == nil)
    }
}
