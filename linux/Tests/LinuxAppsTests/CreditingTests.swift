import Foundation
import ReqlyBuild
import ReqlyModel
import Testing

@testable import LinuxApps

@Suite struct CreditingTests {
    private let user = "/user.slice/user-1000.slice/user@1000.service/app.slice"

    /// Desktop entries for the apps in these tests, with their programs in the fixture.
    private func entries(_ fixture: Fixture) throws -> DesktopEntries {
        try fixture.write("/usr/share/code/code", "", executable: true)
        try fixture.write("/usr/bin/gnome-calculator", "", executable: true)
        try fixture.write("/usr/bin/gnome-tweaks", "", executable: true)
        try fixture.write("/usr/bin/curl", "", executable: true)
        try fixture.write("/usr/bin/git", "", executable: true)
        let applications = "/usr/share/applications"
        try fixture.write(
            applications + "/code.desktop",
            "[Desktop Entry]\nType=Application\nName=Visual Studio Code\nExec=\(fixture.path("/usr/share/code/code")) %F"
        )
        try fixture.write(
            applications + "/org.gnome.Calculator.desktop",
            "[Desktop Entry]\nType=Application\nName=Calculator\nExec=gnome-calculator")
        try fixture.write(
            applications + "/org.gnome.tweaks.desktop",
            "[Desktop Entry]\nType=Application\nName=Tweaks\nExec=gnome-tweaks")
        try fixture.write(
            applications + "/org.gnome.Terminal.desktop",
            "[Desktop Entry]\nType=Application\nName=Terminal\nExec=gnome-terminal\nCategories=GNOME;GTK;System;TerminalEmulator;"
        )
        try fixture.write(
            applications + "/org.mozilla.Thunderbird.desktop",
            "[Desktop Entry]\nType=Application\nName=Thunderbird\nExec=/usr/bin/flatpak run org.mozilla.Thunderbird\nX-Flatpak=org.mozilla.Thunderbird"
        )
        try fixture.write(
            applications + "/firefox_firefox.desktop",
            "[Desktop Entry]\nType=Application\nName=Firefox Web Browser\nExec=/snap/bin/firefox %u\nX-SnapInstanceName=firefox"
        )
        return DesktopEntries(
            folders: [.init(path: fixture.path(applications))], locales: [], searchPath: [fixture.path("/usr/bin")])
    }

    private func process(_ path: String?, _ arguments: [String]? = nil, pid: Int32 = 10) -> RunningProcess {
        RunningProcess(
            pid: pid, path: path, name: path.map { String($0.split(separator: "/").last ?? "") } ?? "?",
            arguments: arguments ?? [path ?? ""])
    }

    /// What comes from Reqly's own unit is what Reqly started, such as the shell of a terminal
    /// that stayed in it, so each program is itself, even one outside a `bin` folder.
    @Test func creditsWhatReqlysUnitHoldsToItself() throws {
        let fixture = try Fixture()
        let entries = try entries(fixture)
        let helper = "/usr/lib/git-core/git-remote-http"
        let unit = SystemdUnit(cgroupPath: user + "/app-net.reqly.Reqly@3f2a9c41b7d84e1f9d3c2b1a0e9f8d7c.service")
        #expect(unit.desktopID == "net.reqly.Reqly")
        let source = Crediting.source(
            unit: unit, process: process(helper, [helper, "origin", "http://example.com/x.git"]),
            leader: "/home/you/.local/bin/reqly", entries: entries)
        #expect(source == Source(name: "git-remote-http", path: helper))
    }

    /// Both of Reqly's builds are Reqly, whichever runs: the package's, `net.reqly.Reqly`, and a
    /// development build, `net.reqly.Reqly.Devel`, each with an entry and units of its own. What
    /// either's unit holds is itself, either's program is that build's Reqly, in its own unit or a
    /// terminal's, and a script beside either is itself. The requests you write are this build's.
    @Test func creditsBothBuildsAsReqly() throws {
        #expect(Crediting.reqlyIDs == ["net.reqly.Reqly", "net.reqly.Reqly.Devel"])
        #expect(Crediting.reqlyID == Build.current.appID)
        let fixture = try Fixture()
        let installed = try fixture.write("/usr/lib/reqly/reqly", "", executable: true)
        let built = try fixture.write("/home/you/Projects/Reqly/linux/.build/debug/reqly", "", executable: true)
        try fixture.write(
            "/usr/share/applications/net.reqly.Reqly.desktop",
            "[Desktop Entry]\nType=Application\nName=Reqly\nExec=\"\(installed)\" %F")
        try fixture.write(
            "/usr/share/applications/net.reqly.Reqly.Devel.desktop",
            "[Desktop Entry]\nType=Application\nName=Reqly (Development)\nExec=\"\(built)\" %F")
        let entries = try entries(fixture)
        let helper = "/usr/lib/git-core/git-remote-http"
        let terminal = SystemdUnit(
            cgroupPath: user + "/app-org.gnome.Terminal.slice/vte-spawn-9a7e2a23-1d3f-480b-99d3-4aed76c39d2b.scope")
        for (id, name, program) in [
            ("net.reqly.Reqly", "Reqly", installed), ("net.reqly.Reqly.Devel", "Reqly (Development)", built),
        ] {
            let own = SystemdUnit(cgroupPath: user + "/app-gnome-\(id)-5000.scope")
            #expect(own.desktopID == id)
            #expect(
                Crediting.source(
                    unit: own, process: process(helper, [helper, "origin", "http://example.com/x.git"]),
                    leader: program, entries: entries) == Source(name: "git-remote-http", path: helper), "\(id)")
            for unit in [own, terminal] {
                #expect(
                    Crediting.source(unit: unit, process: process(program), leader: program, entries: entries)
                        == Source(name: name, bundleID: id, path: program), "\(id), \(unit.name)")
                let folder = (program as NSString).deletingLastPathComponent
                let script = process("/usr/bin/python3.12", ["python3", "-u", folder + "/ws.py"])
                #expect(
                    Crediting.source(unit: unit, process: script, leader: script.path, entries: entries)
                        == Source(name: "python3.12", path: "/usr/bin/python3.12"), "\(id), \(unit.name)")
            }
        }
    }

    /// The package's Reqly and a development build installed by hand, as linux/README.md installs
    /// it, are each credited to their own entry: the package's names `reqly`, its launcher in
    /// /usr/bin, which runs /usr/lib/reqly/reqly, and the development build's names its own
    /// program, `~/.local/bin/reqly-devel`, by its full path. `~/.local/bin` comes first on the
    /// search path, as GNOME's has it once you log in again, and has no `reqly` of its own.
    @Test func creditsEachInstalledBuildToItsOwnEntry() throws {
        let fixture = try Fixture()
        try fixture.write("/usr/bin/reqly", "#!/bin/sh\nexec /usr/lib/reqly/reqly \"$@\"\n", executable: true)
        let installed = try fixture.write("/usr/lib/reqly/reqly", "", executable: true)
        let development = try fixture.write("/home/you/.local/bin/reqly-devel", "", executable: true)
        try fixture.write(
            "/usr/share/applications/net.reqly.Reqly.desktop",
            "[Desktop Entry]\nType=Application\nName=Reqly\nExec=reqly %F")
        try fixture.write(
            "/home/you/.local/share/applications/net.reqly.Reqly.Devel.desktop",
            "[Desktop Entry]\nType=Application\nName=Reqly (Development)\nExec=\"\(development)\" %F")
        let entries = DesktopEntries(
            folders: ["/home/you/.local/share/applications", "/usr/share/applications"].map {
                .init(path: fixture.path($0))
            }, locales: [], searchPath: [fixture.path("/home/you/.local/bin"), fixture.path("/usr/bin")])
        let terminal = SystemdUnit(
            cgroupPath: user + "/app-org.gnome.Terminal.slice/vte-spawn-9a7e2a23-1d3f-480b-99d3-4aed76c39d2b.scope")
        for (id, name, program) in [
            ("net.reqly.Reqly", "Reqly", installed), ("net.reqly.Reqly.Devel", "Reqly (Development)", development),
        ] {
            for unit in [SystemdUnit(cgroupPath: user + "/app-gnome-\(id)-5000.scope"), terminal] {
                #expect(
                    Crediting.source(unit: unit, process: process(program), leader: program, entries: entries)
                        == Source(name: name, bundleID: id, path: program), "\(id), \(unit.name)")
            }
        }
    }

    /// The Reqly that's running is this build, even when its program matches the other build's
    /// entry by its name, as a development build's `reqly` in a build folder matches the package's,
    /// which runs `reqly`, and it's named as the requests you write are, so they share a row, even
    /// when this build's own entry, installed too, calls it something else. Another copy with that
    /// name is still the entry's Reqly.
    @Test func creditsTheRunningReqlyToThisBuild() throws {
        let running = try #require(Crediting.runningReqly)
        let name = (running as NSString).lastPathComponent
        let other = Build.all.first { $0 != .current }!.appID
        let fixture = try Fixture()
        try fixture.write("/usr/bin/\(name)", "#!/bin/sh\n", executable: true)
        try fixture.write(
            "/usr/share/applications/\(other).desktop",
            "[Desktop Entry]\nType=Application\nName=Reqly\nExec=\(name) %F")
        let applications = ["/home/you/.local/share/applications", "/usr/share/applications"]
        func entries() -> DesktopEntries {
            DesktopEntries(
                folders: applications.map { .init(path: fixture.path($0)) }, locales: [],
                searchPath: [fixture.path("/usr/bin")])
        }
        let copy = "/home/you/Projects/Reqly/linux/.build/debug/\(name)"
        let terminal = SystemdUnit(
            cgroupPath: user + "/app-org.gnome.Terminal.slice/vte-spawn-9a7e2a23-1d3f-480b-99d3-4aed76c39d2b.scope")
        let reqly = Source(name: "Reqly", bundleID: Crediting.reqlyID, path: running)
        #expect(Crediting.reqly == reqly)
        #expect(entries().entry(for: process(running))?.id == other)
        #expect(
            Crediting.source(unit: terminal, process: process(running), leader: running, entries: entries())
                == reqly)
        #expect(
            Crediting.source(of: process(copy), entries: entries())
                == Source(name: "Reqly", bundleID: other, path: copy))

        for exec in ["/home/you/.local/bin/reqly-this", running] {
            try fixture.write(
                "/home/you/.local/share/applications/\(Crediting.reqlyID).desktop",
                "[Desktop Entry]\nType=Application\nName=Reqly (This Build)\nExec=\(exec) %F")
            #expect(
                Crediting.source(unit: terminal, process: process(running), leader: running, entries: entries())
                    == reqly, "\(exec)")
        }
    }

    @Test func creditsATerminalsCommandToItself() throws {
        let fixture = try Fixture()
        let entries = try entries(fixture)
        let curl = process(fixture.path("/usr/bin/curl"), ["curl", "https://example.com"])
        for path in [
            user + "/app-org.gnome.Terminal.slice/vte-spawn-9a7e2a23-1d3f-480b-99d3-4aed76c39d2b.scope",
            user + "/app-org.gnome.Terminal.slice/gnome-terminal-server.service",
            user + "/ptyxis-spawn-97c42b46-774a-42c3-8261-0b3d8140777b.scope",
            user + "/app-org.kde.konsole@fc3fe4fe6cdd4ae08ae1b29d02b6247a.service",
            "/user.slice/user-1000.slice/session-20.scope",
        ] {
            let source = Crediting.source(
                unit: SystemdUnit(cgroupPath: path), process: curl, leader: "/usr/bin/bash", entries: entries)
            #expect(source == Source(name: "curl", path: fixture.path("/usr/bin/curl")), "\(path)")
        }
        // An app started from a terminal is the app.
        let calculator = Crediting.source(
            unit: SystemdUnit(cgroupPath: user + "/ptyxis-spawn-97c42b46-774a-42c3-8261-0b3d8140777b.scope"),
            process: process(fixture.path("/usr/bin/gnome-calculator")), leader: nil, entries: entries)
        #expect(
            calculator
                == Source(
                    name: "Calculator", bundleID: "org.gnome.Calculator",
                    path: fixture.path("/usr/bin/gnome-calculator")))
        // A terminal unit whose command hides itself names nothing.
        #expect(
            Crediting.source(
                unit: SystemdUnit(
                    cgroupPath: user
                        + "/app-org.gnome.Terminal.slice/vte-spawn-9a7e2a23-1d3f-480b-99d3-4aed76c39d2b.scope"),
                process: nil, leader: nil, entries: entries) == nil)
        // A terminal known only by its entry's category.
        let terminalApp = SystemdUnit(
            name: "app-gnome-org.gnome.Terminal-5.scope", kind: .app(desktopID: "org.gnome.Terminal"))
        #expect(
            Crediting.source(unit: terminalApp, process: curl, leader: nil, entries: entries)
                == Source(name: "curl", path: fixture.path("/usr/bin/curl")))
    }

    @Test func creditsAnAppsProcessesToTheApp() throws {
        let fixture = try Fixture()
        let entries = try entries(fixture)
        let code = SystemdUnit(cgroupPath: user + "/app-gnome-code-4000.scope")
        let vscode = Source(name: "Visual Studio Code", bundleID: "code", path: fixture.path("/usr/share/code/code"))
        let leader = fixture.path("/usr/share/code/code")
        // Its program, and a helper in its folder, are the app.
        #expect(Crediting.source(unit: code, process: process(leader), leader: leader, entries: entries) == vscode)
        #expect(
            Crediting.source(
                unit: code, process: process(fixture.path("/usr/share/code/chrome_crashpad_handler")), leader: leader,
                entries: entries) == vscode)
        // A tool it started, such as git, counts as itself.
        #expect(
            Crediting.source(
                unit: code, process: process(fixture.path("/usr/bin/git")), leader: leader, entries: entries)
                == Source(name: "git", path: fixture.path("/usr/bin/git")))
        // A process that hides itself, in the app's unit, is the app.
        #expect(Crediting.source(unit: code, process: process(nil), leader: leader, entries: entries) == vscode)
        #expect(Crediting.source(unit: code, process: nil, leader: nil, entries: entries) == vscode)
        // An app run by an interpreter: the unit's first process is python3, and so is the
        // process with the socket.
        let tweaks = SystemdUnit(cgroupPath: user + "/app-gnome-org.gnome.tweaks-4100.scope")
        let python = process("/usr/bin/python3.12", ["python3", fixture.path("/usr/bin/gnome-tweaks")])
        #expect(
            Crediting.source(unit: tweaks, process: python, leader: "/usr/bin/python3.12", entries: entries)
                == Source(name: "Tweaks", bundleID: "org.gnome.tweaks", path: fixture.path("/usr/bin/gnome-tweaks")))
    }

    /// An app a wrapper starts with the system's interpreter, from the app's own folder, is the
    /// app, by the folder its script is in: in the app's own unit, as GNOME starts apps, and in a
    /// login's, where Cinnamon on X11, Xfce and MATE leave the apps their menus start. So is a
    /// helper script an app keeps in its folder, as VS Code does, from a terminal too.
    @Test func creditsAnInterpretersScriptToTheAppWhoseFolderItIsIn() throws {
        let fixture = try Fixture()
        try fixture.write("/opt/ghidra/ghidraRun", "#!/bin/bash\n", executable: true)
        try fixture.write("/opt/foo/foo", "#!/bin/sh\n", executable: true)
        try fixture.write(
            "/usr/share/applications/ghidra.desktop",
            "[Desktop Entry]\nType=Application\nName=Ghidra\nExec=\(fixture.path("/opt/ghidra/ghidraRun"))")
        try fixture.write(
            "/usr/share/applications/foo.desktop",
            "[Desktop Entry]\nType=Application\nName=Foo\nExec=\(fixture.path("/opt/foo/foo"))")
        let entries = try entries(fixture)
        let java = "/usr/lib/jvm/java-21-openjdk-amd64/bin/java"
        let jar = fixture.path("/opt/ghidra/Ghidra/Framework/Utility/lib/Utility.jar")
        let ghidra = process(java, [java, "-Xmx2g", "-cp", jar, "ghidra.Ghidra"])
        let foo = process("/usr/bin/python3.12", ["python3", fixture.path("/opt/foo/lib/main.py")])
        let apps = [
            (ghidra, "ghidra", Source(name: "Ghidra", bundleID: "ghidra", path: fixture.path("/opt/ghidra/ghidraRun"))),
            (foo, "foo", Source(name: "Foo", bundleID: "foo", path: fixture.path("/opt/foo/foo"))),
        ]
        let login = SystemdUnit(cgroupPath: "/user.slice/user-1000.slice/session-5.scope")
        for (process, id, app) in apps {
            let own = SystemdUnit(cgroupPath: user + "/app-gnome-\(id)-77.scope")
            for unit in [login, own] {
                #expect(
                    Crediting.source(unit: unit, process: process, leader: "/usr/bin/bash", entries: entries) == app,
                    "\(unit.name)")
            }
        }

        let script = try fixture.write("/usr/share/code/resources/app/helper.py", "")
        let python = process("/usr/bin/python3.12", ["python3", script])
        let vscode = Source(name: "Visual Studio Code", bundleID: "code", path: fixture.path("/usr/share/code/code"))
        let code = SystemdUnit(cgroupPath: user + "/app-gnome-code-4000.scope")
        #expect(Crediting.source(unit: code, process: python, leader: vscode.path, entries: entries) == vscode)
        let terminal = SystemdUnit(
            cgroupPath: user + "/app-org.gnome.Terminal.slice/vte-spawn-9a7e2a23-1d3f-480b-99d3-4aed76c39d2b.scope")
        #expect(Crediting.source(unit: terminal, process: python, leader: "/usr/bin/bash", entries: entries) == vscode)
    }

    /// Reqly is only its own program, as the requests you write never come through its port: a
    /// script or a program you keep beside Reqly's is itself, wherever it's run from, Reqly's own
    /// unit too. Reqly's program is the one it runs, with links followed, as the requests you
    /// write name it, though its entry names a link to it, even a link with another name. That's
    /// so in another app's unit too, as VS Code's holds what you run in its terminal.
    @Test func creditsToReqlyOnlyItsOwnProgram() throws {
        let fixture = try Fixture()
        let folder = fixture.path("/home/you/reqly-s5")
        try fixture.write("/home/you/reqly-s5/reqly", "", executable: true)
        try fixture.link("/home/you/bin/reqly", to: folder + "/reqly")
        try fixture.write("/home/you/reqly-s5/ua/ws/wsclient.py", "")
        try fixture.write("/home/you/reqly-s5/tools/client", "", executable: true)
        try fixture.write(
            "/usr/share/applications/net.reqly.Reqly.desktop",
            "[Desktop Entry]\nType=Application\nName=Reqly\nExec=\"\(fixture.path("/home/you/bin/reqly"))\" %F")
        let entries = try entries(fixture)
        #expect(entries.entry(id: "net.reqly.Reqly")?.program == fixture.path("/home/you/bin/reqly"))
        let itself = Source(name: "python3.12", path: "/usr/bin/python3.12")
        let reqly = Source(name: "Reqly", bundleID: "net.reqly.Reqly", path: folder + "/reqly")
        let units = [
            SystemdUnit(
                cgroupPath: user + "/app-org.gnome.Terminal.slice/vte-spawn-9a7e2a23-1d3f-480b-99d3-4aed76c39d2b.scope"),
            SystemdUnit(cgroupPath: "/user.slice/user-1000.slice/session-20.scope"),
            SystemdUnit(cgroupPath: user + "/s5-wsclient.service"),
            SystemdUnit(cgroupPath: user + "/app-gnome-net.reqly.Reqly-5000.scope"),
        ]
        for unit in units {
            for client in [folder + "/ws.py", folder + "/ua/ws/wsclient.py"] {
                let source = Crediting.source(
                    unit: unit, process: process("/usr/bin/python3.12", ["python3", "-u", client]),
                    leader: "/usr/bin/python3.12", entries: entries)
                #expect(source == itself, "\(unit.name): \(client)")
            }
            let client = folder + "/tools/client"
            #expect(
                Crediting.source(unit: unit, process: process(client), leader: client, entries: entries)
                    == Source(name: "client", path: client), "\(unit.name)")
            #expect(
                Crediting.source(unit: unit, process: process(folder + "/reqly"), leader: nil, entries: entries)
                    == reqly, "\(unit.name)")
        }

        // The entry names a link to a program of another name, such as one with its version.
        let other = try Fixture()
        let versioned = try other.write("/home/you/reqly-s5/reqly-1.2", "", executable: true)
        try other.link("/home/you/bin/reqly", to: versioned)
        try other.write(
            "/usr/share/applications/net.reqly.Reqly.desktop",
            "[Desktop Entry]\nType=Application\nName=Reqly\nExec=\"\(other.path("/home/you/bin/reqly"))\" %F")
        let linked = try self.entries(other)
        let code = SystemdUnit(cgroupPath: user + "/app-gnome-code-4000.scope")
        let vscode = other.path("/usr/share/code/code")
        for (unit, leader) in units.map({ ($0, versioned) }) + [(code, vscode)] {
            #expect(
                Crediting.source(unit: unit, process: process(versioned), leader: leader, entries: linked)
                    == Source(name: "Reqly", bundleID: "net.reqly.Reqly", path: versioned), "\(unit.name)")
        }
    }

    /// Any copy of Reqly is Reqly, by its desktop ID, as on the Mac, even one its entry doesn't
    /// name: `~/.local/bin`'s when the entry names `reqly` with no folder, as the package's does,
    /// and the search path has none, as a desktop's may not; a build folder's while the entry
    /// names the one you put in a folder of your own; and the Reqly that's running, whatever its
    /// program is called, which is this build's Reqly, though the entry is the package's. So it is
    /// in another app's unit, as VS Code's holds what you run in its terminal. A script or a
    /// program you keep in Reqly's folder is still itself, and so is a script with the name of
    /// Reqly's program, which an interpreter runs, given with its folder or without, as
    /// `python3 -m reqly` is.
    @Test func creditsAnyCopyOfReqlyToReqly() throws {
        let running = try #require(Processes.program(of: getpid()))
        for exec in ["reqly", "/home/you/reqly-s5/reqly"] {
            let fixture = try Fixture()
            let folder = fixture.path("/home/you/reqly-s5")
            try fixture.write("/home/you/reqly-s5/reqly", "", executable: true)
            let local = try fixture.write("/home/you/.local/bin/reqly", "", executable: true)
            let build = try fixture.write(
                "/home/you/Projects/Reqly/linux/.build/aarch64-unknown-linux-gnu/debug/reqly", "", executable: true)
            let client = try fixture.write("/home/you/reqly-s5/tools/client", "", executable: true)
            // A script named like Reqly's program: its name is the script's, its program python3.
            let named = try fixture.write("/home/you/reqly-s5/tools/reqly", "#!/usr/bin/python3\n", executable: true)
            let namedScript = RunningProcess(
                pid: 12, path: "/usr/bin/python3.12", name: "reqly", arguments: ["python3", named])
            let namedItself = Source(name: "reqly", path: "/usr/bin/python3.12")
            // Scripts named reqly with no folder, which match the package's Exec=reqly by name.
            let interpreted = [
                (["python3", "-m", "reqly"], "python3", "/usr/bin/python3.12"),
                (["python3", "reqly"], "python3", "/usr/bin/python3.12"),
                (["node", "reqly"], "node", "/usr/bin/node"),
            ].map { arguments, name, path in
                (RunningProcess(pid: 13, path: path, name: name, arguments: arguments), Source(name: name, path: path))
            }
            let program = exec.hasPrefix("/") ? fixture.path(exec) : exec
            try fixture.write(
                "/usr/share/applications/net.reqly.Reqly.desktop",
                "[Desktop Entry]\nType=Application\nName=Reqly\nExec=\(program) %F")
            let entries = try entries(fixture)
            #expect(entries.entry(id: "net.reqly.Reqly")?.program == program)
            // Started through a link named reqly to a program of another name.
            let itself = RunningProcess(pid: getpid(), path: running, name: "reqly", arguments: ["reqly"])
            let units = [
                SystemdUnit(
                    cgroupPath: user
                        + "/app-org.gnome.Terminal.slice/vte-spawn-9a7e2a23-1d3f-480b-99d3-4aed76c39d2b.scope"),
                SystemdUnit(cgroupPath: "/user.slice/user-1000.slice/session-20.scope"),
                SystemdUnit(cgroupPath: user + "/app-gnome-net.reqly.Reqly-5000.scope"),
            ]
            // The Reqly that's running is this build, whichever build's entry it matches.
            func id(of copy: RunningProcess) -> String { copy == itself ? Crediting.reqlyID : "net.reqly.Reqly" }
            for unit in units {
                for copy in [process(local), process(build), itself] {
                    #expect(
                        Crediting.source(unit: unit, process: copy, leader: nil, entries: entries)
                            == Source(name: "Reqly", bundleID: id(of: copy), path: copy.path),
                        "\(exec), \(unit.name): \(copy.path ?? "?")")
                }
                let script = process("/usr/bin/python3.12", ["python3", "-u", folder + "/ws.py"])
                #expect(
                    Crediting.source(unit: unit, process: script, leader: script.path, entries: entries)
                        == Source(name: "python3.12", path: "/usr/bin/python3.12"), "\(exec), \(unit.name)")
                #expect(
                    Crediting.source(unit: unit, process: process(client), leader: client, entries: entries)
                        == Source(name: "client", path: client), "\(exec), \(unit.name)")
                #expect(
                    Crediting.source(unit: unit, process: namedScript, leader: namedScript.path, entries: entries)
                        == namedItself, "\(exec), \(unit.name)")
                for (script, itself) in interpreted {
                    #expect(
                        Crediting.source(unit: unit, process: script, leader: script.path, entries: entries) == itself,
                        "\(exec), \(unit.name): \(script.arguments)")
                }
            }

            // VS Code's terminal runs what you start from it in VS Code's unit.
            let code = SystemdUnit(cgroupPath: user + "/app-gnome-code-4000.scope")
            let vscode = Source(
                name: "Visual Studio Code", bundleID: "code", path: fixture.path("/usr/share/code/code"))
            for copy in [process(local), process(build), itself] {
                #expect(
                    Crediting.source(unit: code, process: copy, leader: vscode.path, entries: entries)
                        == Source(name: "Reqly", bundleID: id(of: copy), path: copy.path),
                    "\(exec), \(code.name): \(copy.path ?? "?")")
            }
            let script = process("/usr/bin/python3.12", ["python3", "-u", folder + "/ws.py"])
            #expect(
                Crediting.source(unit: code, process: script, leader: vscode.path, entries: entries)
                    == Source(name: "python3.12", path: "/usr/bin/python3.12"), "\(exec)")
            #expect(
                Crediting.source(unit: code, process: namedScript, leader: vscode.path, entries: entries)
                    == namedItself, "\(exec)")
            for (script, itself) in interpreted {
                #expect(
                    Crediting.source(unit: code, process: script, leader: vscode.path, entries: entries) == itself,
                    "\(exec): \(script.arguments)")
            }
            // A program outside a bin folder that VS Code started is VS Code's, as before, though
            // it's in Reqly's folder.
            #expect(
                Crediting.source(unit: code, process: process(client), leader: vscode.path, entries: entries)
                    == vscode, "\(exec)")
        }
    }

    @Test func creditsSnapsAndFlatpaks() throws {
        let fixture = try Fixture()
        let entries = try entries(fixture)
        let snap = SystemdUnit(cgroupPath: user + "/snap.firefox.firefox-e53afeb0-6c09-4570-bfe0-099d25593b6f.scope")
        let firefox = Source(name: "Firefox Web Browser", bundleID: "firefox_firefox", path: "/snap/bin/firefox")
        #expect(
            Crediting.source(
                unit: snap, process: process("/snap/firefox/6789/usr/lib/firefox/firefox"),
                leader: "/snap/firefox/6789/usr/lib/firefox/firefox", entries: entries) == firefox)
        // A snap's helper with a program in its own bin folder is still the snap.
        #expect(
            Crediting.source(
                unit: snap, process: process("/snap/firefox/6789/usr/bin/helper"),
                leader: "/snap/firefox/6789/usr/lib/firefox/firefox", entries: entries) == firefox)
        // A snap with no desktop entry.
        let other = SystemdUnit(cgroupPath: user + "/snap.tool.serve-e53afeb0-6c09-4570-bfe0-099d25593b6f.scope")
        #expect(
            Crediting.source(unit: other, process: process("/snap/tool/1/bin/serve"), leader: nil, entries: entries)
                == Source(name: "tool serve", bundleID: "tool_serve", path: "/snap/tool/1/bin/serve"))
        let flatpak = SystemdUnit(cgroupPath: user + "/app-flatpak-org.mozilla.Thunderbird-777.scope")
        let thunderbird = process("/app/lib/thunderbird/thunderbird")
        #expect(
            Crediting.source(unit: flatpak, process: thunderbird, leader: thunderbird.path, entries: entries)
                == Source(name: "Thunderbird", bundleID: "org.mozilla.Thunderbird", path: thunderbird.path))
        #expect(
            Crediting.source(
                unit: flatpak, process: process("/app/bin/thunderbird-helper"), leader: thunderbird.path,
                entries: entries)
                == Source(name: "Thunderbird", bundleID: "org.mozilla.Thunderbird", path: thunderbird.path))
        // A Flatpak run from a terminal, found by the process's .flatpak-info.
        #expect(
            Crediting.source(
                unit: SystemdUnit(cgroupPath: "/user.slice/user-1000.slice/session-4.scope"), process: thunderbird,
                leader: nil, entries: entries, flatpakID: "org.mozilla.Thunderbird")?.bundleID
                == "org.mozilla.Thunderbird")
    }

    @Test func namesAppsWithoutEntriesAndServices() throws {
        let fixture = try Fixture()
        let entries = try entries(fixture)
        // An app whose entry Reqly can't find is named from its ID.
        #expect(
            Crediting.source(
                unit: SystemdUnit(cgroupPath: user + "/app-gnome-org.gnome.Maps-900.scope"),
                process: process("/usr/bin/gnome-maps"),
                leader: "/usr/bin/gnome-maps", entries: entries)
                == Source(name: "Maps", bundleID: "org.gnome.Maps", path: "/usr/bin/gnome-maps"))
        #expect(
            Crediting.source(
                unit: SystemdUnit(cgroupPath: user + "/app-gnome-firefox\\x2desr-7699.scope"), process: nil,
                leader: nil,
                entries: entries) == Source(name: "firefox-esr", bundleID: "firefox-esr"))
        // An app D-Bus started, in dbus.service, is known by its process.
        #expect(
            Crediting.source(
                unit: SystemdUnit(
                    cgroupPath: user.replacingOccurrences(of: "app.slice", with: "session.slice/dbus.service")),
                process: process(fixture.path("/usr/bin/gnome-calculator")), leader: "/usr/bin/dbus-daemon",
                entries: entries)?
                .bundleID == "org.gnome.Calculator")
        #expect(
            Crediting.source(
                unit: SystemdUnit(cgroupPath: "/user.slice/user-1000.slice/session-3.scope"), process: nil, leader: nil,
                entries: entries) == nil)
        // Another user's service hides its process; its unit names it.
        let packagekit = SystemdUnit(cgroupPath: "/system.slice/packagekit.service")
        #expect(
            Crediting.source(unit: packagekit, process: nil, leader: nil, entries: entries)
                == Source(name: "packagekit.service"))
        #expect(
            Crediting.source(
                unit: packagekit, process: process("/usr/libexec/packagekitd"), leader: nil, entries: entries)
                == Source(name: "packagekitd", path: "/usr/libexec/packagekitd"))
    }

    @Test func toldToolsFromHelpers() {
        let unit = SystemdUnit(name: "app-gnome-x-1.scope", kind: .app(desktopID: "x"))
        func tool(_ path: String, leader: String? = "/opt/x/x") -> Bool {
            Crediting.countsAsItself(
                RunningProcess(pid: 2, path: path, name: "n", arguments: [path]), in: unit, entry: nil, leader: leader)
        }
        #expect(tool("/usr/bin/git"))
        #expect(tool("/usr/local/bin/node"))
        #expect(tool("/home/p/.local/bin/uv"))
        #expect(tool("/usr/sbin/ip"))
        #expect(!tool("/opt/x/helper"))
        #expect(!tool("/usr/lib/x/x-helper"))
        #expect(!tool("/usr/bin/python3.12", leader: "/usr/bin/python3.12"))
    }

    /// The emulator's processes, as Android Studio's SDK lays them out on Linux.
    @Test func knowsAndroidEmulators() {
        let sdk = "/home/p/Android/Sdk/emulator"
        let qemu = RunningProcess(
            pid: 5, path: sdk + "/qemu/linux-x86_64/qemu-system-x86_64", name: "qemu-system-x86_64",
            arguments: [sdk + "/qemu/linux-x86_64/qemu-system-x86_64", "-netdelay", "none", "-avd", "Pixel_10_Pro"])
        #expect(
            Crediting.device(of: qemu, emulators: { [] })
                == Device(id: "emulator:Pixel_10_Pro", kind: .emulator, name: "Pixel 10 Pro"))
        // The emulator on arm64 Linux, started as @name.
        let arm = RunningProcess(
            pid: 6, path: sdk + "/qemu/linux-aarch64/qemu-system-aarch64", name: "qemu-system-aarch64",
            arguments: ["qemu-system-aarch64", "@Pixel_9"])
        #expect(Crediting.device(of: arm, emulators: { [] })?.id == "emulator:Pixel_9")
        // A hidden emulator, known by its arguments.
        let hidden = RunningProcess(pid: 7, path: nil, name: "qemu-system-x86", arguments: qemu.arguments)
        #expect(Crediting.device(of: hidden, emulators: { [] })?.name == "Pixel 10 Pro")
        // A virtual machine's qemu, as GNOME Boxes runs it, isn't Android's.
        let boxes = RunningProcess(
            pid: 8, path: "/usr/bin/qemu-system-x86_64", name: "qemu-system-x86_64",
            arguments: ["/usr/bin/qemu-system-x86_64", "-name", "guest=fedora", "-machine", "q35"])
        #expect(Crediting.device(of: boxes, emulators: { [] }) == nil)
        // netsimd is an emulator's while just one runs.
        let netsim = RunningProcess(pid: 9, path: sdk + "/netsimd", name: "netsimd", arguments: [sdk + "/netsimd"])
        #expect(Crediting.device(of: netsim, emulators: { [qemu.arguments] })?.id == "emulator:Pixel_10_Pro")
        #expect(
            Crediting.device(of: netsim, emulators: { [qemu.arguments, arm.arguments] })?.id
                == "emulator:Android Emulator")
        let studio = RunningProcess(
            pid: 10, path: "/opt/android-studio/jbr/bin/java", name: "java", arguments: ["java"])
        #expect(Crediting.device(of: studio, emulators: { [] }) == nil)
    }
}
