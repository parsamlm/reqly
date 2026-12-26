import CGtk
import CoreInterface
import GtkBinding
import Presentation
import ReqlyModel

extension MainWindow {
    /// Show, in a toast, the notification or the live window's banner, as a breakpoint holds a
    /// request or a response: its row selected, once it shows, with the details, and their paused
    /// editor, over the list when they don't fit beside it. You asked to see it, so the editor has
    /// the keyboard's focus, beside the list too, rather than whatever had it as the window came
    /// forward or the banner went, often the sidebar's Main Menu; unless you press a key or click
    /// in the window first. `dialog`, over the window, whose toast's Show this is, closes as the
    /// row is selected, while it's still the one that shows, as it would hide the request and keep
    /// the keyboard from its editor, unless closing it would drop something of yours: see
    /// ``dropsNothing(closing:)``. Selected first, the window shows the request as the dialog
    /// closes, so nothing says it again then. A dialog Show wasn't in stays, as does one under it:
    /// the editor has the focus once they've closed.
    func showPaused(_ id: ExchangeID, closing dialog: WeakWidget? = nil) {
        let before = inputs
        selectHeld(id) { [weak self] selected in
            guard let self, selected else { return }
            openDetails()
            dialog?.with { dialog in
                if inputs == before, visibleDialog(over: window) == dialog, dropsNothing(closing: dialog) {
                    adw_dialog_close(cast(dialog))
                }
            }
            focusPausedEditor(id, tries: 25, since: before)
        }
    }

    /// Whether closing `dialog`, over the window, drops nothing you've done there: About, Keyboard
    /// Shortcuts and Welcome, which only show things, and Settings, which keeps each change as you
    /// make it, while no editor shows over its page, as Add Reverse Proxy's does, which would drop
    /// what you typed, while HTTPS isn't busy with a change Settings shows the progress and the
    /// outcome of, and while Settings › HTTPS doesn't show what a removal of the certificate left,
    /// with the button that copies the commands that finish it, which goes as Settings opens
    /// again. Not Set Up HTTPS, whose closing drops the places you chose, stops its setup or takes
    /// its results away, nor any other dialog.
    private func dropsNothing(closing dialog: Widget) -> Bool {
        if dialog == about || dialog == ShortcutsDialog.showing || dialog == WelcomeDialog.current?.dialog {
            return true
        }
        if let settings, dialog == settings.dialog {
            return settings.connectionsPage?.editor == nil && !model.https.isWorking
                && !(settings.httpsPage?.showsWhatsLeft ?? false)
        }
        return false
    }

    /// Gives `id`'s paused editor the keyboard's focus once it shows, looking every 20 ms, `tries`
    /// times more, while you've pressed no key and clicked nowhere in the window since `before`.
    /// While a dialog shows over the window, as one Show was in that stays, one under it, or one
    /// over the window as a notification's click brought it forward, the editor would be out of
    /// reach: it looks once every dialog has closed, counting only what you press and click from
    /// then on.
    private func focusPausedEditor(_ id: ExchangeID, tries: Int, since before: Int) {
        guard !isClosed, inputs == before else { return }
        guard visibleDialog(over: window) == nil else {
            focusPausedEditorOnceDialogsClose(id)
            return
        }
        guard !details.focusPausedEditor(id), tries > 0 else { return }
        timeout(20) { [weak self] in
            self?.focusPausedEditor(id, tries: tries - 1, since: before)
            return false
        }
    }

    /// focusPausedEditor(_:tries:since:) once the window's dialogs have all closed, and
    /// libadwaita has given the focus back to what had it before they showed.
    private func focusPausedEditorOnceDialogsClose(_ id: ExchangeID) {
        let window = window
        let handler = HandlerID()
        handler.id = connect(raw(window), "notify::visible-dialog") { [weak self] in
            guard let self, visibleDialog(over: window) == nil else { return }
            g_signal_handler_disconnect(raw(window), handler.id)
            let since = inputs
            idle { [weak self] in
                self?.focusPausedEditor(id, tries: 25, since: since)
                return false
            }
        }
    }

    /// Selects `id`, held: at once when its row shows, or once it comes; and at once with no row, as
    /// the Mac does, when the session has it but the search, a filter or the sidebar's scope hides
    /// it, as no row comes for it then, while its app waits.
    private func selectHeld(_ id: ExchangeID, then: @escaping @MainActor (Bool) -> Void) {
        list.selectOnceShown(id, then: then)
        guard list.awaitedID == id, let session = model.session else { return }
        Task { [weak self] in
            var isHidden = false
            // The session has it as it pauses, or a moment later.
            for _ in 0..<20 {
                if !(await session.rows([id])).isEmpty {
                    isHidden = !(await session.rowIDs().ids.contains(id))
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, !isClosed, isHidden, list.awaitedID == id else { return }
            // Selected with no row now, rather than once the wait for a row is up.
            list.selectOnceShown(id, within: 0, then: then)
        }
    }

    /// The live window follows what breakpoints hold. As a request or a response pauses, its row is
    /// selected, unless the details show another that's held, which you may be editing; the
    /// details aren't pushed over the list by themselves, as several may pause in a row while you
    /// work in it (decision 14). While something's held that the details' paused editor doesn't
    /// show, as in a narrow window, whose details are under the list, or while you edit another,
    /// the banner under the list's header bar says so, with Show, which shows it.
    func followPausedRequests() {
        guard model.isLive else { return }
        model.listen { [weak self] event in
            guard let self, !isClosed, case .paused(let id, _) = event else { return }
            paused(id)
        }
        model.observe { [weak self] in self?.showPausedBanner() }
        for signal in ["map", "unmap"] {
            connect(details.pausedSlot, signal) { [weak self] in self?.showPausedBanner() }
        }
        showPausedBanner()
    }

    /// A request or a response paused: its row is selected, unless the details show another held
    /// one. While its row is about to be selected, the window counts it as shown, so nothing else
    /// says it: if it isn't selected after all, as another that paused since takes its place, or
    /// you choose another, Reqly gets your attention for it then, as it would have as it paused.
    private func paused(_ id: ExchangeID) {
        let held = appModel.paused
        if let shown = details.shown, shown != id, held.contains(where: { $0.id == shown }) {
            showPausedBanner()
            return
        }
        selectHeld(id) { [weak self] selected in
            guard let self else { return }
            showPausedBanner()
            guard !selected else { return }
            // Once what took its place waits for its own row, or shows: the same request again,
            // as when its row is hidden, is still about to be selected.
            idle { [weak self] in
                if let self, !isClosed {
                    app.getAttentionIfUnsaid(id)
                }
                return false
            }
        }
    }

    /// The banner, while something's held that the details' paused editor doesn't show: the one
    /// selected, or the latest, with how many are held. Not while its row is about to be selected,
    /// which shows it.
    func showPausedBanner() {
        guard !isClosed else { return }
        let held = appModel.paused
        let editorShows = details.showsPausedEditor && gtk_widget_get_mapped(details.pausedSlot) != 0
        let edited = editorShows ? details.pausedEditor?.id : nil
        let others = held.filter { $0.id != edited }
        guard let latest = others.last else {
            pausedBanner.hide()
            return
        }
        if list.isAwaitingARow, !pausedBanner.isShowing {
            return
        }
        let target = others.first { $0.id == details.shown } ?? latest
        let id = target.id
        pausedBanner.show(PausedWords.banner(target.edit.part, held: held.count), button: "Show") { [weak self] in
            self?.showPaused(id)
        }
    }
}

/// A signal handler's ID, which its own closure disconnects it by.
private final class HandlerID {
    var id: UInt = 0
}
