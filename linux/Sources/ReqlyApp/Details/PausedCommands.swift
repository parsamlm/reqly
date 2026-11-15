import CGtk
import CoreInterface
import GtkBinding
import Presentation
import ReqlyModel

extension MainWindow {
    /// Show, in a toast, the notification or the live window's banner, as a breakpoint holds a
    /// request or a response: its row selected, once it shows, with the details, and their paused
    /// editor, over the list when they don't fit beside it.
    func showPaused(_ id: ExchangeID) {
        list.selectOnceShown(id) { [weak self] selected in
            if selected {
                self?.openDetails()
            }
        }
    }

    /// The live window follows what breakpoints hold. As a request or a response pauses, its row is
    /// selected, unless the details show another that's held, which you may be editing; the
    /// details aren't pushed over the list by themselves, as several may pause in a row while you
    /// work in it (decision 14). While something's held that the details don't show, as in a
    /// narrow window, whose details are under the list, the banner under the list's header bar says
    /// so, with Show, which shows it.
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
    /// one.
    private func paused(_ id: ExchangeID) {
        let held = appModel.paused
        if let shown = details.shown, shown != id, held.contains(where: { $0.id == shown }) {
            showPausedBanner()
            return
        }
        list.selectOnceShown(id) { [weak self] _ in self?.showPausedBanner() }
    }

    /// The banner, while something's held that the details' paused editor doesn't show: the one
    /// selected, or the latest. Not while its row is about to be selected, which shows it.
    func showPausedBanner() {
        guard !isClosed else { return }
        let held = appModel.paused
        let editorShows = details.showsPausedEditor && gtk_widget_get_mapped(details.pausedSlot) != 0
        guard let latest = held.last, !editorShows else {
            pausedBanner.hide()
            return
        }
        if list.isAwaitingARow, !pausedBanner.isShowing {
            return
        }
        let target = held.first { $0.id == details.shown } ?? latest
        let id = target.id
        pausedBanner.show(PausedWords.banner(target.edit.part, held: held.count), button: "Show") { [weak self] in
            self?.showPaused(id)
        }
    }
}
