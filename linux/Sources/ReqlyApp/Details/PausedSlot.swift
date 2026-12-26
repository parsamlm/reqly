import CGtk
import GtkBinding
import ReqlyModel

/// The paused editor, as the details pane holds it in its slot while a breakpoint holds the
/// request it shows, in the live session: the request's or the response's line, what you can
/// edit, Cancel Request and Continue. Each pane that shows the request has an editor of its own,
/// the live window's and the composer's that sent it, and each edits the one edit the app keeps
/// of it.
@MainActor
protocol PausedEditing: AnyObject {
    /// What takes the place of the pane's heading, tabs and pages.
    var widget: Widget { get }
    /// The request or the response it edits.
    var id: ExchangeID { get }
    /// Hears that one of the pane's waits to give the focus back, as its tabs moved or a breakpoint
    /// of its window's changed, is over, whether the focus came back or not.
    func focusWaitEnded()
}

extension DetailsPane {
    /// The paused editor of `id`, a request or a response a breakpoint holds in the live session,
    /// for the pane's slot, made as the pane shows it held, and let go once it goes on: see
    /// ``PausedEditor``. `focusComesBack` says whether a focus that leaves a widget comes back to
    /// it, as the pane's tabs move, or a breakpoint of its window's changes.
    func makePausedEditor(
        for id: ExchangeID, focusComesBack: @escaping (Widget) -> Bool
    ) -> (any PausedEditing)? {
        PausedEditor(id: id, model: model, focusComesBack: focusComesBack)
    }
}
