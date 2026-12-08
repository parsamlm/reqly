import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

/// The app's Protobuf model: the `.proto` files every session reads protobuf and gRPC bodies with,
/// shared as the core's library is, kept in ``AppModel/protobuf``. Each change goes through here,
/// from Settings › Protobuf or a body's message type menu, and every window hears it through the
/// app model's observers, so each body read by field number, or as a type, is read again.
extension AppModel {
    /// The library the sessions share, the live session's, as every session is given the same.
    private var protobufLibrary: ProtobufLibrary { session?.protobuf ?? .shared }

    /// Whether the files are being read, as after adding some or Reload.
    var isReadingProtobuf: Bool { ProtobufActivity.readings > 0 }

    /// Counts the message types chosen for bodies, so every body reads itself again: one in
    /// another window may be like the one chosen for.
    var messageTypeChoices: Int { ProtobufActivity.choices }

    /// Adds `.proto` files and folders that aren't on the list yet, and reads them.
    func addProtobufSources(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let library = protobufLibrary
        await readingProtobuf { await library.add(urls) }
    }

    /// Takes a file or folder off the list, by its path, and reads the rest again.
    func removeProtobufSource(_ path: String) async {
        let library = protobufLibrary
        await readingProtobuf { await library.remove(path) }
    }

    /// Reads the files again, after you change them.
    func reloadProtobuf() async {
        let library = protobufLibrary
        await readingProtobuf { await library.reload() }
    }

    /// Reads bodies like `id`'s `part` as `type` from now on, or as Reqly works out with none, in
    /// `session`, the window's, then tells every window.
    func chooseMessageType(_ type: String?, for id: ExchangeID, part: MessagePart, in session: SessionHost) async {
        do {
            try await session.chooseMessageType(type, for: id, part: part == .request ? .request : .response)
        } catch {
            AppLog.write("couldn't choose the message type \(type ?? "Automatic"): \(error.message)")
            return
        }
        ProtobufActivity.choices += 1
        changed()
    }

    private func readingProtobuf(_ read: () async -> ProtobufState) async {
        ProtobufActivity.readings += 1
        changed()
        let state = await read()
        ProtobufActivity.readings -= 1
        protobuf = state
    }
}

/// What the app's Protobuf model does now, for the one app model a run has.
@MainActor
private enum ProtobufActivity {
    static var readings = 0
    static var choices = 0
}

/// Adding `.proto` files and folders, from Settings › Protobuf or a body's message type menu:
/// GtkFileDialog opens several files, or chooses a folder, but never both, so each has its own
/// command, as on Windows.
@MainActor
enum ProtobufCommands {
    static let filter = FileDialogs.Filter(name: ".proto Files", suffixes: ["proto"])

    /// Asks for `.proto` files over `window`, and adds the ones you choose.
    static func addFiles(over window: Widget, app: AppModel) async {
        let files = await FileDialogs.openSeveral(title: "Add .proto Files", over: window, filters: [filter])
        await app.addProtobufSources(files)
    }

    /// Asks for a folder of `.proto` files over `window`, and adds it.
    static func addFolder(over window: Widget, app: AppModel) async {
        guard let folder = await FileDialogs.chooseFolder(title: "Add a Folder of .proto Files", over: window) else {
            return
        }
        await app.addProtobufSources([folder])
    }

    /// The window `widget` is in, for a file dialog.
    static func window(of widget: Widget) -> Widget? {
        gtk_widget_get_root(widget).map { cast($0) }
    }
}

extension MainWindow {
    /// Protobuf Settings…: Settings, on its Protobuf page, over the live window, with any editor
    /// Settings showed, such as New Reverse Proxy, gone, as from another window's message type
    /// menu while Settings is open.
    func showProtobufSettings() {
        showSettings()
        if let settings {
            adw_preferences_dialog_pop_subpage(cast(settings.dialog))
            adw_preferences_dialog_set_visible_page_name(cast(settings.dialog), ProtobufPage.name)
        }
    }
}
