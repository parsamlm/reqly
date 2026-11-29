import CGtk
import GtkBinding
import Presentation

extension App {
    /// The script editor, for `draft`, a new script or a saved one, as Add Rule on Scripts' page,
    /// Edit… or Enter on a script's row, and Add Rule ▸ Script… on a request open it: a window of
    /// its own over `parent`, the Rules window. The script editor's part of Step 5 fills this in;
    /// until then an alert says the editor comes later.
    func editScript(_ draft: RuleDraft, over parent: Widget) {
        let alert: Widget = cast(
            adw_alert_dialog_new(
                "The Script Editor Comes Later",
                "This build of Reqly can't edit scripts yet. Scripts you've saved keep running while Scripts is on."))
        adw_alert_dialog_add_response(cast(alert), "close", "Close")
        adw_alert_dialog_set_default_response(cast(alert), "close")
        adw_alert_dialog_set_close_response(cast(alert), "close")
        adw_dialog_present(cast(alert), parent)
    }
}
