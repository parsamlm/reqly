import CGtk
import GtkBinding

// Welcome to Reqly: what its entry in the main menu asks, and its one showing by itself, the
// first time the live window shows.

extension MainWindow {
    /// Welcome to Reqly, over the live window.
    func showWelcome() {
        guard model.isLive else { return }
        WelcomeDialog.present(over: self)
    }

    /// Welcome, once, the first time the live window shows, unless you've seen it, as your
    /// settings or the run's `--has-seen-welcome` say: once it shows, your settings say you have.
    /// A file's window never shows it, and nor does a Reqly started with files until its live
    /// window shows.
    func showWelcomeTheFirstTime() {
        let app = appModel
        guard model.isLive, !Self.welcomeHasShown, !(app.options.hasSeenWelcome ?? app.settings.hasSeenWelcome)
        else { return }
        Self.welcomeHasShown = true
        do {
            try app.changeSettings { $0.hasSeenWelcome = true }
        } catch {
            AppLog.write("couldn't save that Welcome to Reqly has shown: \(error.localizedDescription)")
        }
        // Over the window once it's on the screen. The offer to report a crash waits for it.
        Self.welcomeIsDue = true
        whenMapped { [weak self] in
            Self.welcomeIsDue = false
            self?.showWelcome()
        }
    }

    /// Whether Welcome has shown by itself in this run.
    private static var welcomeHasShown = false
    /// Whether Welcome is about to show by itself, once the window is on the screen.
    static var welcomeIsDue = false

    /// Runs `body` once the window shows on the screen, at once if it does, after the frame
    /// that shows it.
    func whenMapped(_ body: @escaping @MainActor () -> Void) {
        let window = window
        let run: @MainActor () -> Void = {
            idle {
                body()
                return false
            }
        }
        if gtk_widget_get_mapped(window) != 0 {
            run()
            return
        }
        let handler = MapHandler()
        handler.id = connect(window, "map") {
            g_signal_handler_disconnect(raw(window), handler.id)
            run()
        }
    }

    /// Settings, on its HTTPS page, where the hosts to decrypt are, over the live window, with
    /// any editor Settings showed gone.
    func showHTTPSSettings() {
        showSettings()
        if let settings {
            adw_preferences_dialog_pop_subpage(cast(settings.dialog))
            adw_preferences_dialog_set_visible_page_name(cast(settings.dialog), "https")
        }
    }
}

/// The "map" handler ``MainWindow/whenMapped(_:)`` disconnects as it runs.
private final class MapHandler {
    var id: UInt = 0
}
