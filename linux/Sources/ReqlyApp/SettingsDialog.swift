import CGtk
import GtkBinding

/// Settings: an AdwPreferencesDialog whose pages come from the features that own them, General
/// from capturing (`Capture/GeneralPage.swift`), HTTPS from HTTPS decryption
/// (`HTTPS/HTTPSPage.swift`), Connections (`Connections/ConnectionsPage.swift`) and Protobuf
/// (`Protobuf/ProtobufPage.swift`).
///
/// The window makes it once and presents it again each time, and each page shows things as they
/// are then. libadwaita never frees a page that has been in a dialog, so a new dialog each time
/// would keep every page made before, each still following the model.
@MainActor
final class SettingsDialog {
    let model: AppModel
    let dialog: Widget
    /// Settings › HTTPS.
    private(set) var httpsPage: HTTPSPage?
    /// Settings › Connections and Protobuf.
    private(set) var connectionsPage: ConnectionsPage?
    private(set) var protobufPage: ProtobufPage?
    /// Settings › General's Updates.
    var updatesGroup: UpdatesGroup?
    /// The pages' titles, in order.
    private(set) var pageTitles: [String] = []
    /// Whether it's open, over the window.
    private(set) var isShowing = false
    /// What each page does as Settings opens.
    private var presenting: [@MainActor () -> Void] = []

    init(model: AppModel) {
        self.model = model
        dialog = cast(adw_preferences_dialog_new())
        // Kept for as long as the window is, rather than freed as it closes.
        g_object_ref_sink(raw(dialog))
        adw_dialog_set_title(cast(dialog), "Settings")
        // Wide enough for its four pages' names, Connections the longest, as libadwaita's 640
        // isn't on 1.5. Never wider than the window.
        adw_dialog_set_content_width(cast(dialog), 720)
        add(generalPage())
        let https = HTTPSPage(settings: self, https: model.https)
        httpsPage = https
        add(https.page)
        let connections = ConnectionsPage(settings: self)
        connectionsPage = connections
        add(connections.page)
        let protobuf = ProtobufPage(settings: self)
        protobufPage = protobuf
        add(protobuf.page)
        connect(dialog, "closed") { [weak self] in self?.isShowing = false }
    }

    private func add(_ page: Widget) {
        adw_preferences_dialog_add(cast(dialog), cast(page))
        pageTitles.append(string(adw_preferences_page_get_title(cast(page))) ?? "")
    }

    /// Shows Settings over `window`, each page as things are now.
    func present(over window: Widget) {
        isShowing = true
        for body in presenting {
            body()
        }
        presentKept(dialog, over: window)
    }

    /// Runs `body` each time Settings opens, such as to read what a page shows again.
    func whenPresented(_ body: @escaping @MainActor () -> Void) {
        presenting.append(body)
    }

    /// Shows a short message at the bottom of the dialog, which covers the window's own, and
    /// screen readers hear it: see ``DetailsBlocks/toast(_:from:button:isUrgent:onButton:)``.
    func toast(_ text: String) {
        DetailsBlocks.toast(text, from: dialog)
    }
}
