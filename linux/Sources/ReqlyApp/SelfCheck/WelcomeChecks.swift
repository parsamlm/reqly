import AppSetup
import CGtk
import CoreInterface
import Foundation
import GtkBinding
import LinuxDesktop

extension SelfCheck {
    /// Welcome to Reqly, once at the first launch and from the main menu.
    static let welcomeParts: [Part] = [
        Part(name: "welcome", seconds: 150) { try await $0.checkWelcome() }
    ]

    /// Welcome in this run, which has seen it: it doesn't show by itself, and leaves your settings
    /// alone; Welcome to Reqly in the main menu, from a file's window too, shows it over the live
    /// window, with the line for a Reqly that sets your proxy. Then two copies of Reqly that
    /// haven't seen it: one started with a file shows it only once the live window shows, and one
    /// started without shows it as it opens, and its steps as they're done, as screen readers hear
    /// them. The part runs in the copies too, which see they're copies by their options.
    func checkWelcome() async throws {
        if !app.options.files.isEmpty {
            try await checkWelcomeAfterAFile()
            return
        }
        if app.options.hasSeenWelcome == false {
            if model.folders.sessionsFolder.deletingLastPathComponent().lastPathComponent == Self.blocker {
                try await withoutComplaints("Welcome with no session") { try await checkWelcomeWithoutASession() }
            } else {
                try await withoutComplaints("Welcome's steps") { try await checkWelcomeSteps() }
            }
            return
        }
        try await withoutComplaints("Welcome from the menu") { try await checkWelcomeFromTheMenu() }
        let port = try freePort()
        let first = try await runInCopy(
            ["welcome"], options: ["--has-seen-welcome", "no", "--sets-system-proxy", "no", "--port", String(port)],
            seconds: 90, accessible: true)
        for line in first where !line.hasSuffix("parts passed") {
            note("first launch: \(line.trimmingCharacters(in: .whitespaces))")
        }
        let windows = try Self.checkoutFile("core/Tests/TrafficStoreTests/Sessions/Windows.reqly")
        let file = try await runInCopy(["welcome"], options: ["--has-seen-welcome", "no", windows.path], seconds: 60)
        for line in file where !line.hasSuffix("parts passed") {
            note("launched with a file: \(line.trimmingCharacters(in: .whitespaces))")
        }
        // A file where the sessions' folder would be made, so the session can't open.
        let blocker = scratch.appending(path: Self.blocker)
        try Data().write(to: blocker)
        let broken = try await runInCopy(
            ["welcome"],
            options: ["--has-seen-welcome", "no", "--sessions-folder", blocker.appending(path: "Sessions").path],
            seconds: 60, accessible: true)
        for line in broken where !line.hasSuffix("parts passed") {
            note("with no session: \(line.trimmingCharacters(in: .whitespaces))")
        }
    }

    /// The file in the way of a copy's sessions' folder.
    private static let blocker = "welcome-blocker"

    /// A port nothing listens on now, for a copy to capture on.
    private func freePort() throws -> Int {
        let taken = try Loopback.listen()
        close(taken.socket)
        return taken.port
    }

    // MARK: - From the menu

    private func checkWelcomeFromTheMenu() async throws {
        try require(WelcomeDialog.current == nil, "Welcome showed by itself, though this run has seen it")
        try require(!model.settings.hasSeenWelcome, "--has-seen-welcome changed your settings")
        // From a file's window, it shows over the live window.
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window") { app.fileWindows.first?.list.total ?? 0 > 0 }
        let file = try present(app.fileWindows.first, "there's no file window")
        defer {
            app.closeWindow(file)
        }
        gtk_window_present(cast(file.window))
        try await until("the file's window in front", seconds: 5) { app.windowInFront === file }
        activate("welcome")
        try await until("Welcome", seconds: 5) { WelcomeDialog.current != nil }
        let welcome = try present(WelcomeDialog.current, "Welcome didn't show")
        try await until("Welcome over the live window", seconds: 5) {
            gtk_widget_get_root(welcome.dialog).map { cast($0) as Widget } == self.window.window
        }
        await settle(window.window)
        let capture = welcome.steps.first
        try require(
            capture?.detail
                == "While capturing, Reqly is your computer's proxy. Your proxy settings come back when you stop.",
            "its first step says “\(capture?.detail ?? "")”")
        note("Welcome to Reqly from a file's window shows over the live window: “\(capture?.detail ?? "")”")
        welcome.close()
        try await until("Welcome to close", seconds: 5) { WelcomeDialog.current == nil }
        await settle(window.window)

        // Where neither GNOME's nor KDE's settings are, capturing sets no proxy, as the status line
        // and Settings say: step 1 says to point apps at Reqly, as for a copy that doesn't set it.
        let standIn = try standInFile()
        // As it was, or none, as before any part wrote it.
        let yours = try? Data(contentsOf: standIn)
        defer {
            if let yours {
                try? yours.write(to: standIn)
            } else {
                try? FileManager.default.removeItem(at: standIn)
            }
        }
        try JSONEncoder().encode(DesktopProxySettings(gnome: nil, kde: nil)).write(to: standIn)
        activate("welcome")
        try await until("Welcome again", seconds: 5) { WelcomeDialog.current != nil }
        let again = try present(WelcomeDialog.current, "Welcome didn't show")
        await settle(window.window)
        let none = again.steps.first?.detail ?? ""
        try require(
            none == "This copy of Reqly captures the apps you point at 127.0.0.1, port \(model.port).",
            "with no desktop's settings to set, its first step says “\(none)”")
        note("with neither GNOME's nor KDE's settings: “\(none)”")
        again.close()
        try await until("Welcome to close", seconds: 5) { WelcomeDialog.current == nil }
        await settle(window.window)
    }

    // MARK: - In a copy whose session can't open

    /// In a copy that hasn't seen Welcome, whose session can't open: step 1 says why, with no
    /// button or spinner, step 2 offers nothing, and Skip for Now has the keyboard's focus.
    private func checkWelcomeWithoutASession() async throws {
        try await until("Welcome, as Reqly first opens", seconds: 10) { WelcomeDialog.current != nil }
        let welcome = try present(WelcomeDialog.current, "Welcome didn't show")
        try await until("the session to fail", seconds: 10) { !model.isOpening && model.problem != nil }
        await settle(window.window)
        let problem = model.problem ?? ""
        let steps = welcome.steps
        try require(
            model.session == nil && problem.contains(Self.blocker) && steps.count == 3
                && steps[0].problem == problem && steps.allSatisfy({ $0.action == .none }) && welcome.buttons.isEmpty,
            "with no session, the steps are \(steps.map { "\($0.action), \($0.problem ?? "no problem")" })")
        try await until("“Skip for Now” to have the keyboard's focus", seconds: 5) {
            gtk_root_get_focus(cast(self.window.window)) == welcome.finishButton
        }
        let tree = try await AccessibilityTree.read(depth: 60, children: 40)
        try require(
            tree.nodes.contains { $0.name == steps[0].spoken },
            "AT-SPI doesn't read the row “\(steps[0].spoken)”")
        let spinners = tree.nodes.filter { ["Starting", "Stopping", "Checking"].contains($0.name) }
        try require(spinners.isEmpty, "a spinner shows, though nothing's under way: \(spinners.map(\.line))")
        try require(
            welcome.rows.allSatisfy { gtk_widget_get_focusable($0) != 0 },
            "a step's row, with no button, takes no focus")
        note("step 1 says “\(problem)”, with no button or spinner, step 2 nothing; “Skip for Now” focused")
        note(
            "pictures: \(try await picturesInBothStyles(of: window.window, settling: window.window, "welcome-no-session"))"
        )
        welcome.close()
        try await until("Welcome to close", seconds: 5) { WelcomeDialog.current == nil }
    }

    // MARK: - In a copy that hasn't seen it

    /// In a copy started without files, which hasn't seen Welcome and doesn't set your proxy: it
    /// shows as the live window first does, and your settings then say you've seen it. Its steps
    /// as each is done: capturing that fails, then starts; Set Up HTTPS…, over it; HTTPS set up;
    /// Choose Hosts…, which opens Settings on HTTPS; a host chosen; then Get Started. Each time,
    /// what screen readers hear of the rows, and the next step's button with the keyboard's focus.
    private func checkWelcomeSteps() async throws {
        try await until("Welcome, as Reqly first opens", seconds: 10) { WelcomeDialog.current != nil }
        let welcome = try present(WelcomeDialog.current, "Welcome didn't show")
        try require(
            model.settings.hasSeenWelcome
                && AppSettings.load(from: model.folders.settingsFile).hasSeenWelcome,
            "your settings don't say you've seen Welcome")
        try await until("the session to open and HTTPS to be read", seconds: 10) {
            welcome.steps.count == 3 && welcome.steps[0].action == .button("Start Capturing")
                && welcome.steps[1].action == .button("Set Up HTTPS…")
        }
        await settle(window.window)
        let port = model.port
        try require(
            welcome.steps[0].detail == "This copy of Reqly captures the apps you point at 127.0.0.1, port \(port).",
            "the first step says “\(welcome.steps[0].detail)”")
        try await expectSteps(
            welcome, [.next, .later, .later], focus: "Start Capturing",
            spoken: "Step 1, next: Capture your computer's traffic. This copy of Reqly captures the apps you point at "
                + "127.0.0.1, port \(port).")
        try require(
            welcome.steps[2].action == .none, "the hosts' step offers \(welcome.steps[2].action) before HTTPS")
        note("it shows as Reqly first opens, and your settings now say so: step 1 next, “Start Capturing” focused")
        // One stop for each step: Tab goes from a step's button to the next step's, as the rows of
        // steps with buttons take no focus, then to the hosts' row, as its step has none: OK-9.
        let start = try present(welcome.buttons[.capture], "step 1 has no button")
        let https = try present(welcome.buttons[.https], "step 2 has no button")
        try FakeInput.press("Tab", in: window.window)
        try await until("Tab to go to Set Up HTTPS…", seconds: 3) { self.focusWidget == https }
        try FakeInput.press("Tab", in: window.window)
        try await until("Tab to go to the hosts' row", seconds: 3) { self.focusWidget == welcome.rows[2] }
        gtk_widget_grab_focus(start)
        try await until("Start Capturing to have the focus again", seconds: 3) { self.focusWidget == start }
        // Down and Up go from stop to stop too.
        try FakeInput.press("Down", in: window.window)
        try await until("Down to go to Set Up HTTPS…", seconds: 3) { self.focusWidget == https }
        try FakeInput.press("Up", in: window.window)
        try await until("Up to go back to Start Capturing", seconds: 3) { self.focusWidget == start }
        // Past the first or last step the focus stays, as GtkListBox has it, and End and Home go
        // to the last and first steps, the hosts' row while its step has no button.
        try FakeInput.press("Up", in: window.window)
        await settle(window.window)
        try require(focusWidget == start, "Up on the first step took the focus to \(focusType)")
        try FakeInput.press("End", in: window.window)
        try await until("End to go to the hosts' row", seconds: 3) { self.focusWidget == welcome.rows[2] }
        try FakeInput.press("Down", in: window.window)
        await settle(window.window)
        try require(focusWidget == welcome.rows[2], "Down on the last step took the focus to \(focusType)")
        try FakeInput.press("Home", in: window.window)
        try await until("Home to go back to Start Capturing", seconds: 3) { self.focusWidget == start }
        note(
            "Tab and Down: Start Capturing, then Set Up HTTPS…, then the hosts' row, a stop for each step; "
                + "End and Home to the last and first, Up and Down staying there")
        note("pictures: \(try await picturesInBothStyles(of: window.window, settling: window.window, "welcome-first"))")
        try await checkNarrowSteps(welcome)

        // Capturing that fails, then starts.
        let taken = try Loopback.listen(port: port)
        welcome.press(.capture)
        try await until("capturing to fail", seconds: 10) { welcome.steps[0].action == .button("Try Again") }
        close(taken.socket)
        try await expectSteps(welcome, [.next, .later, .later], focus: "Try Again")
        let problem = welcome.steps[0].problem ?? ""
        try require(problem.contains("port \(port)"), "the failure says “\(problem)”")
        note("a port in use: “\(problem)”, with Try Again, which has the focus")
        welcome.press(.capture)
        try await until("capturing to start", seconds: 10) { welcome.steps[0].action == .tag("Capturing") }
        try await expectSteps(
            welcome, [.done, .next, .later], focus: "Set Up HTTPS…",
            spoken: "Step 1, done: Capture your computer's traffic. This copy of Reqly captures the apps you point at "
                + "127.0.0.1, port \(port).")

        // Set Up HTTPS…, over Welcome.
        welcome.press(.https)
        try await until("Set Up HTTPS over Welcome", seconds: 10) {
            self.window.setUp.map { visibleDialog(over: self.window.window) == $0.dialog } == true
        }
        let setUp = try present(window.setUp, "Set Up HTTPS didn't open")
        // libadwaita 1.5 ignores what's done to a dialog that's still opening.
        await settle(window.window)
        gtk_widget_activate(setUp.continueButton)
        try await until("HTTPS to be set up", seconds: 10) { setUp.isDone }
        await settle(window.window)
        gtk_widget_activate(setUp.continueButton)
        try await until("Set Up HTTPS to close", seconds: 5) { !setUp.isShowing }
        await settle(window.window)
        let shown = visibleDialog(over: window.window)
        try require(
            shown == welcome.dialog && WelcomeDialog.current === welcome,
            "once Set Up HTTPS closed, \(shown.map { typeName(raw($0)) } ?? "no dialog") shows")
        try await until("HTTPS set up", seconds: 10) { welcome.steps[1].action == .tag("Installed") }
        try await expectSteps(welcome, [.done, .done, .next], focus: "Choose Hosts…")
        note("Set Up HTTPS… opens over Welcome, and sets HTTPS up there; then step 3 is next")

        // Choose Hosts… opens Settings on HTTPS.
        welcome.press(.hosts)
        try await until("Settings on HTTPS", seconds: 10) {
            guard let settings = self.window.settings, visibleDialog(over: self.window.window) == settings.dialog
            else { return false }
            return string(adw_preferences_dialog_get_visible_page_name(cast(settings.dialog))) == "https"
        }
        let settings = try present(window.settings, "Settings didn't open")
        await settle(window.window)
        _ = adw_dialog_close(cast(settings.dialog))
        try await until("Welcome to show again", seconds: 5) {
            visibleDialog(over: self.window.window) == welcome.dialog
        }
        let problem2 = await model.https.addHost("api.weatherly.dev")
        try require(problem2 == nil, "adding a host said \(problem2 ?? "")")
        try await until("the hosts' step done", seconds: 10) { welcome.steps[2].action == .link("1 host") }
        try await expectSteps(welcome, [.done, .done, .done], focus: "Get Started")
        let finish = string(gtk_button_get_label(cast(welcome.finishButton))) ?? ""
        try require(
            finish == "Get Started" && gtk_widget_has_css_class(welcome.finishButton, "suggested-action") != 0,
            "the last button says “\(finish)”")
        note("Choose Hosts… opens Settings on HTTPS; with a host chosen, “1 host” and Get Started, focused")
        note("pictures: \(try await picturesInBothStyles(of: window.window, settling: window.window, "welcome-done"))")

        // A bottom sheet on a narrow window, with the text at its size and at 1.25 times it.
        let width = gtk_widget_get_width(window.window)
        try require(welcome.lines.allSatisfy(WrapLine.isOneLine), "at full width, a step's button is under its words")
        for (text, name) in [(1.0, "welcome-360"), (1.25, "welcome-360-text-1.25")] {
            try await resizeWindow(window.window, to: 360, text: text)
            await settle(window.window)
            let beside = welcome.lines.map { WrapLine.isOneLine($0) ? "beside" : "under" }
            let pictures = try await picturesInBothStyles(of: window.window, settling: window.window, name)
            note(
                "360 px, text \(text): each step's word or link \(beside.joined(separator: ", ")) its words; \(pictures)"
            )
        }
        try await resizeWindow(window.window, to: width)
        await settle(window.window)

        emit(raw(welcome.finishButton), "clicked")
        try await until("Get Started to close Welcome", seconds: 5) { WelcomeDialog.current == nil }
        // Shown again, the live window shows no Welcome by itself.
        gtk_window_present(cast(window.window))
        window.present()
        await settle(window.window)
        try require(WelcomeDialog.current == nil, "Welcome showed again as the live window did")
        note("Get Started closes it; the live window showing again shows it no more")
        await model.setCapturing(false)
    }

    /// At 360 pixels, with the text at its size and 1.25 times it, Start Capturing and Set Up
    /// HTTPS… go under their steps' words, which keep the row's width, rather than squeezing them
    /// to a word a line beside them.
    private func checkNarrowSteps(_ welcome: WelcomeDialog) async throws {
        let width = gtk_widget_get_width(window.window)
        try require(welcome.lines.allSatisfy(WrapLine.isOneLine), "at full width, a step's button is under its words")
        for (text, name) in [(1.0, "welcome-360-first"), (1.25, "welcome-360-first-text-1.25")] {
            try await resizeWindow(window.window, to: 360, text: text)
            await settle(window.window)
            try require(
                !WrapLine.isOneLine(welcome.lines[0]) && !WrapLine.isOneLine(welcome.lines[1]),
                "at 360 px, text \(text), a step's button is beside its words")
            let pictures = try await picturesInBothStyles(of: window.window, settling: window.window, name)
            note("360 px, text \(text): Start Capturing and Set Up HTTPS… under their words; \(pictures)")
        }
        try await resizeWindow(window.window, to: width)
        await settle(window.window)
    }

    /// Where each step stands, the button with the keyboard's focus, and what screen readers hear
    /// of each row: its words, which its button also has, as its description, where it has one,
    /// whose row then takes no focus, so they're heard once.
    private func expectSteps(
        _ welcome: WelcomeDialog, _ progress: [WelcomeProgress], focus label: String, spoken: String? = nil
    ) async throws {
        try require(
            welcome.steps.map(\.progress) == progress,
            "the steps are \(welcome.steps.map(\.progress)), not \(progress)")
        try await until("“\(label)” to have the keyboard's focus", seconds: 5) {
            guard let focus = gtk_root_get_focus(cast(self.window.window)), gtk_widget_get_mapped(focus) != 0,
                g_type_check_instance_is_a(cast(focus), gtk_button_get_type()) != 0
            else { return false }
            return string(gtk_button_get_label(cast(focus))) == label
        }
        await settle(window.window)
        let tree = try await AccessibilityTree.read(depth: 60, children: 40)
        for (index, step) in welcome.steps.enumerated() {
            let row = tree.nodes.first { $0.name == step.spoken && $0.role == "list item" }
            try require(row != nil, "AT-SPI doesn't read the row “\(step.spoken)”")
            let hasButton = welcome.buttons[step.kind] != nil
            try require(
                (gtk_widget_get_focusable(welcome.rows[index]) != 0) != hasButton && row?.has("focusable") != hasButton,
                hasButton
                    ? "step \(index + 1)'s row takes the focus, as its button does: \(row?.line ?? "")"
                    : "step \(index + 1)'s row, with no button, takes no focus: \(row?.line ?? "")")
        }
        let focused = tree.nodes.first { $0.has("focused") }
        try require(focused?.name == label, "AT-SPI reads the focus as \(focused?.line ?? "nothing")")
        if let next = welcome.steps.first(where: { $0.progress == .next }) {
            try require(
                focused?.description == next.spoken,
                "the focused button's description is “\(focused?.description ?? "")”")
        }
        if let spoken {
            try require(welcome.steps.contains { $0.spoken == spoken }, "no row reads “\(spoken)”")
        }
    }

    // MARK: - In a copy started with a file

    /// In a copy started with a file, which hasn't seen Welcome: no Welcome while only the file's
    /// window shows, and your settings still say you haven't; once the live window shows, it
    /// does.
    private func checkWelcomeAfterAFile() async throws {
        try await until("the file's window") { app.fileWindows.first?.list.total ?? 0 > 0 }
        _ = try await session()
        await settle(try present(app.fileWindows.first?.window, "there's no file window"))
        try require(app.liveWindow == nil && WelcomeDialog.current == nil, "Welcome showed for the file's window")
        try require(!model.settings.hasSeenWelcome, "your settings say you've seen Welcome, though it didn't show")
        note("only the file's window: no Welcome, and your settings unchanged")
        let live = try present(app.presentLive(), "the live window didn't show")
        try await until("Welcome as the live window first shows", seconds: 10) { WelcomeDialog.current != nil }
        let welcome = try present(WelcomeDialog.current, "Welcome didn't show")
        try await until("Welcome over the live window", seconds: 5) {
            gtk_widget_get_root(welcome.dialog).map { cast($0) as Widget } == live.window
        }
        try require(model.settings.hasSeenWelcome, "your settings don't say you've seen Welcome")
        // libadwaita 1.5 ignores what's done to a dialog that's still opening.
        await settle(live.window)
        welcome.close()
        try await until("Welcome to close", seconds: 5) { WelcomeDialog.current == nil }
        note("Show Live Traffic: Welcome, over the live window, and your settings say so")
    }
}
