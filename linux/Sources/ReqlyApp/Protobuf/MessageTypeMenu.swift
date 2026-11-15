import BodyKit
import CGtk
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

/// A protobuf or gRPC body's message type menu, on its line in the Request or Response page, and
/// the hint under a body read by field number, as the Mac's body section has them. The button
/// says the type the body was read as, or "No Schema". Its menu has Automatic, the types in the
/// `.proto` files, in a submenu for each package once there are more than 24, then Add .proto
/// Files…, Add Folder… and Protobuf Settings…. A type chosen holds for bodies like this one, the
/// same part of requests to the same host and path, and every window's bodies read themselves
/// again, as they do when the files change.
@MainActor
final class MessageTypeMenu {
    let button: Widget
    /// The button's words: the type's last part, or "No Schema".
    let buttonLabel: Widget
    /// "Fields show by number…", with Add .proto Files… while the files have no message types.
    let hint: Widget
    let hintLabel: Widget
    let hintButton: Widget
    /// The menu's actions, `body.<name>`, on the body's view.
    let actions: OpaquePointer
    /// Runs when the body should be read again: the files changed, or a type was chosen.
    var onReadAgain: (@MainActor () -> Void)?
    /// How many times it asked for that, which the self-check counts.
    private(set) var readCount = 0
    /// The type the body was read as, and the one chosen for bodies like it, as last shown.
    private(set) var readAs: String?
    private(set) var chosen: String?
    /// The menu's entries, as last made: the types, by package past 24.
    private(set) var menu: OpaquePointer
    private var listed: [String]?

    private let model: SessionModel
    private let id: ExchangeID
    private let part: MessagePart
    private let typeAction: OpaquePointer
    /// Whether the body shown is read as protobuf, so it's read again when the files change, and
    /// whether one has shown: until then, the presentation on its way may be read with the files
    /// as they were.
    private var readsAsProtobuf = false
    private var hasShown = false
    /// The files' version and the choices made, as the body was last read with them.
    private var version: Int?
    private var choices: Int
    private var observer: Int?
    /// Whether the menu's state is being set to the body's, rather than by you.
    private var isShowing = false

    init(model: SessionModel, id: ExchangeID, part: MessagePart) {
        self.model = model
        self.id = id
        self.part = part
        version = model.app.protobuf?.version
        choices = model.app.messageTypeChoices
        menu = g_menu_new()
        button = gtk_menu_button_new()
        // A label of its own, which a long type's name shortens, in narrow details: see show().
        buttonLabel = gtk_label_new(ProtobufWords.button(readAs: nil))
        gtk_label_set_max_width_chars(cast(buttonLabel), 18)
        gtk_menu_button_set_child(cast(button), buttonLabel)
        gtk_menu_button_set_always_show_arrow(cast(button), 1)
        gtk_menu_button_set_menu_model(cast(button), cast(menu))
        gtk_widget_add_css_class(button, "flat")
        gtk_widget_set_valign(button, GTK_ALIGN_CENTER)
        gtk_widget_set_visible(button, 0)

        // The words beside the icon, and Add .proto Files… under them, so the words keep the
        // width in narrow details.
        hint = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6)
        let words = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        let icon = gtk_image_new_from_icon_name("dialog-information-symbolic")!
        gtk_widget_set_valign(icon, GTK_ALIGN_START)
        setAccessibleHidden(icon, true)
        hintLabel = gtk_label_new(nil)
        gtk_label_set_xalign(cast(hintLabel), 0)
        gtk_label_set_wrap(cast(hintLabel), 1)
        gtk_widget_set_hexpand(hintLabel, 1)
        gtk_widget_add_css_class(hintLabel, "dim-label")
        gtk_box_append(cast(words), icon)
        gtk_box_append(cast(words), hintLabel)
        hintButton = gtk_button_new_with_label("Add .proto Files…")
        gtk_widget_set_halign(hintButton, GTK_ALIGN_START)
        // Under the words, past the icon.
        gtk_widget_set_margin_start(hintButton, 22)
        gtk_actionable_set_action_name(cast(hintButton), "body.add-proto-files")
        gtk_box_append(cast(hint), words)
        gtk_box_append(cast(hint), hintButton)
        gtk_widget_set_visible(hint, 0)

        actions = cast(g_simple_action_group_new())
        let stringType = g_variant_type_new("s")
        typeAction = g_simple_action_new_stateful("message-type", stringType, g_variant_new_string(""))
        g_variant_type_free(stringType)
        connect(typeAction, "change-state") { [weak self] (arguments: Arguments) in
            guard let self, let value = arguments.variant(1) else { return }
            let type = string(g_variant_get_string(value, nil)) ?? ""
            choose(type.isEmpty ? nil : type)
        }
        g_action_map_add_action(cast(actions), cast(typeAction))
        add("add-proto-files") { app, window in await ProtobufCommands.addFiles(over: window, app: app) }
        add("add-proto-folder") { app, window in await ProtobufCommands.addFolder(over: window, app: app) }
        observer = model.observe { [weak self] in self?.appChanged() }
    }

    isolated deinit {
        if let observer {
            model.stopObserving(observer)
        }
        g_object_unref(raw(typeAction))
        g_object_unref(raw(actions))
        g_object_unref(raw(menu))
    }

    private func add(_ name: String, _ body: @escaping @MainActor (AppModel, Widget) async -> Void) {
        let action = g_simple_action_new(name, nil)!
        connect(action, "activate") { [weak self] in
            guard let self, let window = ProtobufCommands.window(of: button) else { return }
            let app = model.app
            Task { await body(app, window) }
        }
        g_action_map_add_action(cast(actions), cast(action))
        g_object_unref(raw(action))
    }

    // MARK: - Showing

    /// Shows the menu and the hint for `body`: the button and its menu while it's read as
    /// protobuf, and the hint while that's by field number.
    func show(_ body: PresentedBody) {
        let presented = body.body
        hasShown = true
        readsAsProtobuf = presented.readsAsProtobuf && presented.wireSize > 0
        readAs = presented.protobufType
        chosen = body.chosenType
        gtk_widget_set_visible(button, cBool(readsAsProtobuf))
        let label = ProtobufWords.button(readAs: readAs)
        gtk_label_set_text(cast(buttonLabel), label)
        // A short name, such as "No Schema" or "Forecast", shows whole, as the body's summary
        // shortens first; a long one shortens to no less than 12 characters.
        let isShort = label.count <= 12
        gtk_label_set_ellipsize(cast(buttonLabel), isShort ? PANGO_ELLIPSIZE_NONE : PANGO_ELLIPSIZE_END)
        gtk_label_set_width_chars(cast(buttonLabel), isShort ? -1 : 12)
        let tooltip = ProtobufWords.tooltip(readAs: readAs)
        gtk_widget_set_tooltip_text(button, tooltip)
        setAccessibleLabel(button, "Message Type: \(label)")
        setAccessibleDescription(button, tooltip)
        isShowing = true
        g_simple_action_set_state(typeAction, g_variant_new_string(chosen ?? ""))
        isShowing = false
        makeMenu(types: model.app.protobuf?.types ?? [])
        let showsHint = readsAsProtobuf && readAs == nil
        gtk_label_set_text(cast(hintLabel), ProtobufWords.hint(hasMessageTypes: body.hasMessageTypes))
        gtk_widget_set_visible(hintButton, cBool(!body.hasMessageTypes))
        gtk_widget_set_visible(hint, cBool(showsHint))
    }

    /// The menu, made again only when the types have changed: Automatic, the types, then the
    /// commands.
    private func makeMenu(types: [String]) {
        guard types != listed else { return }
        listed = types
        g_menu_remove_all(menu)
        let automatic = g_menu_new()!
        append(automatic, "Automatic", type: "")
        g_menu_append_section(menu, nil, cast(automatic))
        g_object_unref(raw(automatic))
        let groups = ProtobufWords.groups(types)
        if !groups.isEmpty {
            let section = g_menu_new()!
            for group in groups {
                guard let package = group.package else {
                    for type in group.types {
                        append(section, type, type: type)
                    }
                    continue
                }
                let submenu = g_menu_new()!
                for type in group.types {
                    append(submenu, type, type: type)
                }
                g_menu_append_submenu(section, Self.plain(package), cast(submenu))
                g_object_unref(raw(submenu))
            }
            g_menu_append_section(menu, nil, cast(section))
            g_object_unref(raw(section))
        }
        let commands = g_menu_new()!
        g_menu_append(commands, "Add .proto Files…", "body.add-proto-files")
        g_menu_append(commands, "Add Folder…", "body.add-proto-folder")
        g_menu_append(commands, "Protobuf Settings…", "app.protobuf-settings")
        g_menu_append_section(menu, nil, cast(commands))
        g_object_unref(raw(commands))
    }

    /// A label shown as it is: a menu takes an underscore for the letter that chooses an entry,
    /// which a type's name may have.
    private static func plain(_ label: String) -> String {
        label.replacingOccurrences(of: "_", with: "__")
    }

    private func append(_ menu: OpaquePointer, _ label: String, type: String) {
        let item = g_menu_item_new(Self.plain(label), nil)!
        g_menu_item_set_action_and_target_value(item, "body.message-type", g_variant_new_string(type))
        g_menu_append_item(menu, item)
        g_object_unref(raw(item))
    }

    // MARK: - Changes

    /// You chose a type, or Automatic: bodies like this one are read as it from now on.
    func choose(_ type: String?) {
        guard !isShowing, let session = model.session else { return }
        g_simple_action_set_state(typeAction, g_variant_new_string(type ?? ""))
        let (id, part, app) = (id, part, model.app)
        Task { await app.chooseMessageType(type, for: id, part: part, in: session) }
    }

    /// The app changed: once the `.proto` files have been read again, or a type was chosen for
    /// bodies, a protobuf body is read again, with the new files or the choice, as is a body that
    /// hasn't shown yet, which may be read as protobuf.
    private func appChanged() {
        let app = model.app
        let newVersion = app.protobuf?.version
        let newChoices = app.messageTypeChoices
        guard newVersion != version || newChoices != choices else { return }
        version = newVersion
        choices = newChoices
        // The menu's types follow the files whether or not the body is read again.
        if let types = app.protobuf?.types, gtk_widget_get_visible(button) != 0 {
            makeMenu(types: types)
        }
        if readsAsProtobuf || !hasShown {
            readCount += 1
            onReadAgain?()
        }
    }
}
