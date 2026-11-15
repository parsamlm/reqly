import CoreInterface
import Presentation
import ReqlyModel

/// The edits of the requests and responses breakpoints hold, one for each, as the Mac keeps one
/// for each exchange: every paused editor of a request, the live window's and a composer's, edits
/// the same one, and hears when another changed it. An edit stays while you look at other
/// requests, and goes once the request goes on, as the app's model stops holding it. The app's
/// model keeps it: see ``AppModel/pausedEdits``.
@MainActor
final class PausedEdits {
    /// A held request's or response's edit, with where each header came from, to mark the ones
    /// you change, and what went wrong the last time it was to continue.
    struct Draft {
        var edit: PausedEdit
        /// Each header's place among the headers as they came, or `nil` for one you added.
        var origins: [Int?]
        var problem: String?

        init(_ edit: PausedEdit) {
            self.edit = edit
            origins = Array(edit.headers.indices)
        }

        /// Whether you changed the header at `index`.
        func isChanged(_ index: Int) -> Bool {
            guard edit.headers.indices.contains(index) else { return false }
            return PausedWords.isChanged(
                edit.headers[index], origin: origins.indices.contains(index) ? origins[index] : nil,
                in: edit.originalHeaders)
        }
    }

    private var drafts: [ExchangeID: Draft] = [:]
    private var observers: [Int: @MainActor (ExchangeID, AnyObject?) -> Void] = [:]
    private var lastObserver = 0

    /// The edit of `id`, while `model` holds it: the one an editor changed, or the core's.
    func draft(_ id: ExchangeID, in model: AppModel) -> Draft? {
        forgetWhatsGone(in: model)
        guard let held = model.paused.first(where: { $0.id == id }) else { return nil }
        // The same exchange's response may be held once its request went on.
        if let draft = drafts[id], draft.edit.original == held.edit.original {
            return draft
        }
        let draft = Draft(held.edit)
        drafts[id] = draft
        return draft
    }

    /// Keeps `draft` as `id`'s edit, while `model` holds it, and tells the other editors, but not
    /// `editor`, which made the change.
    func change(_ id: ExchangeID, to draft: Draft, by editor: AnyObject?, in model: AppModel) {
        guard model.paused.contains(where: { $0.id == id }) else { return }
        drafts[id] = draft
        for (_, observer) in observers.sorted(by: { $0.key < $1.key }) {
            observer(id, editor)
        }
    }

    /// Runs `body` with the ID and the editor that changed it, after each change, until
    /// ``stopObserving(_:)`` with what it returns.
    func observe(_ body: @escaping @MainActor (ExchangeID, AnyObject?) -> Void) -> Int {
        lastObserver += 1
        observers[lastObserver] = body
        return lastObserver
    }

    func stopObserving(_ observer: Int) {
        observers[observer] = nil
    }

    private func forgetWhatsGone(in model: AppModel) {
        let held = Set(model.paused.map(\.id))
        drafts = drafts.filter { held.contains($0.key) }
    }
}
