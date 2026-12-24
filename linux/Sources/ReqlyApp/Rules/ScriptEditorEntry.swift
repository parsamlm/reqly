import CGtk
import GtkBinding
import Presentation

extension App {
    /// The script editor, for `draft`, a new script or a saved one, as Add Rule on Scripts' page,
    /// Edit… or Enter on a script's row, and Add Rule ▸ Script… on a request open it: a window of
    /// its own that belongs to `parent`, the Rules window, and goes with it, never blocking it. One
    /// per rule: a saved script's editor that's open already comes to the front.
    func editScript(_ draft: RuleDraft, over parent: Widget) {
        if !draft.isNew, let open = scriptEditors.first(where: { $0.draft.id == draft.id && !$0.isGone }) {
            open.present()
            return
        }
        let editor = ScriptEditor(app: self, draft: draft)
        addSecondary(editor, belongingTo: parent)
        editor.present()
    }

    /// The script editors that are open.
    var scriptEditors: [ScriptEditor] {
        secondaries.compactMap { $0 as? ScriptEditor }
    }
}
