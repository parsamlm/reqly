import BodyKit
import CGtk
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

/// One body of one request, as the Request and Response pages show it: a line saying what it is,
/// such as "JSON · 1.2 KB", with the switch between its modes and Copy Body; the body in the mode
/// chosen, as code, a tree, a form, a picture or hex; and footnotes when it was unpacked or cut
/// short. A page makes one for each body it shows, puts ``widget`` in its box, and hands it the
/// body as the session presents it, again as it grows.
///
/// The mode you choose stays for the next body of the same part, a request's or a response's,
/// that has it, as on the Mac, or for the next WebSocket message, whose body the Messages page
/// shows in one too, from the bytes it has: see ``Message``. Code past ``CodeText/lineLimit`` lines or ``CodeText/byteLimit``
/// bytes shows its start, with Show Whole Body, which opens all of it in a view of its own. Each
/// mode's view is made the first time it shows, and kept until the body changes.
@MainActor
final class BodyView {
    let id: ExchangeID
    let part: MessagePart
    /// The line with the section's title, the modes, then the body, one under the other.
    let widget: Widget
    /// The switch between the body's modes, one button for each, one always on; or a label, when
    /// there's only one mode.
    let modeSwitch: Widget
    /// The body, as the session last presented it.
    private(set) var body: PresentedBody?
    /// The mode it shows the body in.
    private(set) var mode: BodyMode?
    /// Runs when you choose another mode, so the page can choose it for the next body like this
    /// one.
    var onMode: ((BodyMode) -> Void)?
    /// Runs when the body should be presented again, as read with other `.proto` files or as
    /// another message type, though it hasn't grown.
    var onReadAgain: (@MainActor () -> Void)?

    /// What the line says the body is, such as "JSON · 1.2 KB".
    let summary: Widget
    let copyButton: Widget
    /// Why the body shows as it does, such as JSON that isn't valid, over it.
    let note: Widget
    /// The modes' views, one showing.
    let stack: Widget
    /// "Showing the first 5,000 lines of 41,233." and Show Whole Body, under code that's cut.
    let startLine: Widget
    let showWhole: Widget
    /// The footnotes, under the body.
    let footnotes: Widget
    /// A protobuf or gRPC body's message type menu, on its line, and the hint under a body read by
    /// field number.
    let typeMenu: MessageTypeMenu
    /// The views made so far for the body, by mode: a CodeHolder, TreeView, FormView, PreviewView
    /// or HexView.
    private(set) var views: [BodyMode: AnyObject] = [:]
    /// The whole body's view, while it's open.
    private(set) var whole: WholeBody?
    /// The body as it has grown since you opened the whole of it, which shows once you close that.
    private(set) var waiting: PresentedBody?
    /// Whether Show Whole Body is still making the whole body's view, while a body that grows
    /// meanwhile waits as it would with the view open, so the view still opens.
    private var opensWhole = false
    /// Whether Show Whole Body has the keyboard's focus again once the grown body's code is laid
    /// out, as it had before the whole body opened.
    private var focusesShowWhole = false

    /// The mode last chosen for each part's bodies, for the next body that has it, and for
    /// messages'.
    static var chosen: [MessagePart: BodyMode] = [:]
    static var chosenForMessages: BodyMode?

    /// A WebSocket message whose body this shows, which the Messages page read, with its words.
    struct Message {
        /// Its place among the connection's messages, from 0.
        var number: Int
        var data: Data
        /// What the body's line says while it's empty, such as "This message is empty."
        var empty: String
    }

    /// The message whose body this shows, or `nil` for a request's or a response's.
    let message: Message?

    private let model: SessionModel
    private let noteLabel: Widget
    private let startLabel: Widget
    /// The mode switch's buttons, by mode, and the modes it has, in its order.
    private var buttons: [BodyMode: Widget] = [:]
    private var switchModes: [BodyMode] = []
    /// Whether the switch is being set to the mode shown, rather than by you.
    private var isShowingMode = false
    /// Counts the bodies shown, so work for one that's gone is dropped.
    private var shown = 0
    /// When the body is read again with other `.proto` files, whose fields may have other names,
    /// or as another type: a presentation asked for since shows whole, though it's the same size.
    private(set) var reads = BodyReads()
    /// The count the body waiting to show was asked for at.
    private var waitingReads = 0

    init(model: SessionModel, id: ExchangeID, part: MessagePart, message: Message? = nil) {
        self.model = model
        self.id = id
        self.part = part
        self.message = message
        BodyStyles.install()
        widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)
        g_object_ref_sink(raw(widget))
        gtk_widget_add_css_class(widget, "body-view")

        summary = gtk_label_new(nil)
        gtk_label_set_xalign(cast(summary), 0)
        gtk_label_set_ellipsize(cast(summary), PANGO_ELLIPSIZE_END)
        gtk_widget_set_hexpand(summary, 1)
        gtk_widget_add_css_class(summary, "dim-label")
        modeSwitch = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)
        gtk_widget_add_css_class(modeSwitch, "linked")
        gtk_widget_set_valign(modeSwitch, GTK_ALIGN_CENTER)
        copyButton = gtk_button_new_from_icon_name("edit-copy-symbolic")
        gtk_widget_add_css_class(copyButton, "flat")
        gtk_widget_set_valign(copyButton, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(copyButton, "Copy Body")
        setAccessibleLabel(copyButton, "Copy Body")
        // The section's title with the summary beside it, as on the Mac, and the modes on a line
        // of their own, so the summary shows in narrow details too.
        let title = gtk_label_new("Body")!
        gtk_label_set_xalign(cast(title), 0)
        gtk_widget_add_css_class(title, "heading")
        let line = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_widget_add_css_class(line, "body-line")
        typeMenu = MessageTypeMenu(model: model, id: id, part: part)
        gtk_widget_insert_action_group(widget, "body", typeMenu.actions)
        for child in [title, summary, typeMenu.button, copyButton] {
            gtk_box_append(cast(line), child)
        }
        gtk_widget_set_halign(modeSwitch, GTK_ALIGN_START)

        noteLabel = gtk_label_new(nil)
        note = Self.noteLine(noteLabel, icon: "dialog-information-symbolic")
        stack = gtk_stack_new()
        gtk_stack_set_vhomogeneous(cast(stack), 0)
        gtk_stack_set_hhomogeneous(cast(stack), 0)
        startLabel = gtk_label_new(nil)
        showWhole = gtk_button_new_with_label("Show Whole Body")
        startLine = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12)
        gtk_label_set_xalign(cast(startLabel), 0)
        gtk_label_set_wrap(cast(startLabel), 1)
        gtk_widget_set_hexpand(startLabel, 1)
        gtk_widget_add_css_class(startLabel, "dim-label")
        gtk_widget_set_valign(showWhole, GTK_ALIGN_CENTER)
        gtk_box_append(cast(startLine), startLabel)
        gtk_box_append(cast(startLine), showWhole)
        gtk_widget_set_visible(startLine, 0)
        footnotes = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)

        for child in [line, modeSwitch, note, typeMenu.hint, stack, startLine, footnotes] {
            gtk_box_append(cast(widget), child)
        }
        typeMenu.onReadAgain = { [weak self] in
            self?.reads.askAgain()
            self?.onReadAgain?()
        }
        connect(copyButton, "clicked") { [weak self] in self?.copyBody() }
        connect(showWhole, "clicked") { [weak self] in self?.showWholeBody() }
    }

    isolated deinit {
        whole?.close()
        g_object_unref(raw(widget))
    }

    /// A note with its icon, which screen readers skip, as the label says it all.
    private static func noteLine(_ label: Widget, icon: String) -> Widget {
        let line = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        let image = gtk_image_new_from_icon_name(icon)!
        gtk_widget_set_valign(image, GTK_ALIGN_START)
        setAccessibleHidden(image, true)
        gtk_label_set_xalign(cast(label), 0)
        gtk_label_set_wrap(cast(label), 1)
        gtk_widget_set_hexpand(label, 1)
        gtk_box_append(cast(line), image)
        gtk_box_append(cast(line), label)
        gtk_widget_add_css_class(line, "dim-label")
        gtk_widget_set_visible(line, 0)
        return line
    }

    // MARK: - Showing

    /// Shows `body`, in the mode last chosen for bodies of its part while it has that mode, in the
    /// mode it showed in while it has that, and in its first mode otherwise. The same body again,
    /// as it was, changes nothing; one that has grown while you read the whole of it, or while
    /// that view is made, waits until you close it. Code that still shows gets the new text in the
    /// same view, so the keyboard's focus and the caret in it stay, and the mode switch stays while
    /// the modes do; a focus the new body took goes back to the same mode's view or button, or the
    /// mode that shows. `asked` is ``reads``' count as it was asked for, which shows it whole once
    /// the body was asked to be read again before.
    func show(_ body: PresentedBody, asked: Int? = nil) {
        let asked = asked ?? reads.asked
        // Its menu and hint follow the files and the type chosen, which change no bytes.
        typeMenu.show(body)
        if !reads.isNewer(asked), let old = self.body, Self.isSame(old.body, body.body) {
            self.body = body
            return
        }
        guard whole == nil, !opensWhole else {
            waiting = body
            waitingReads = asked
            return
        }
        waiting = nil
        reads.show(asked)
        let place = focusPlace()
        let old = self.body?.body
        self.body = body
        shown += 1
        let presented = body.body
        let isEmpty = presented.wireSize == 0
        let modes = isEmpty ? [] : presented.modes
        let next =
            (message == nil ? Self.chosen[part] : Self.chosenForMessages).flatMap { modes.contains($0) ? $0 : nil }
            ?? mode.flatMap { modes.contains($0) ? $0 : nil } ?? modes.first
        // Code the body still shows in gets the new text in place, once it's laid out: until then
        // the text before stays, with Show Whole Body, and the keyboard's focus in it. Hex still
        // read the same way gets the new bytes in the same rows.
        var kept: Widget?
        if let current = mode, current == next, let holder = views[current] as? CodeHolder, holder.code != nil,
            let code = Self.code(current, of: presented)
        {
            kept = holder.widget
            layOut(code, in: holder, for: current)
        } else if let current = mode, current == next, let hex = views[current] as? HexView, let old,
            old.unpackedFrom == presented.unpackedFrom
        {
            kept = hex.widget
            hex.show(presented.content)
        }
        clearViews(keeping: kept)
        let empty = message?.empty ?? BodyWords.empty(part)
        gtk_label_set_text(cast(summary), isEmpty ? empty : BodyWords.summary(presented))
        gtk_widget_set_visible(copyButton, cBool(!isEmpty))
        gtk_label_set_text(cast(noteLabel), presented.note ?? "")
        gtk_widget_set_visible(note, cBool(presented.note != nil && !isEmpty))
        while let child = gtk_widget_get_first_child(footnotes) {
            gtk_box_remove(cast(footnotes), child)
        }
        for footnote in isEmpty ? [] : BodyWords.footnotes(presented) {
            let label = gtk_label_new(footnote)!
            gtk_label_set_xalign(cast(label), 0)
            gtk_label_set_wrap(cast(label), 1)
            gtk_widget_add_css_class(label, "dim-label")
            gtk_widget_add_css_class(label, "caption")
            gtk_box_append(cast(footnotes), label)
        }
        makeSwitch(modes, in: presented)
        if isEmpty {
            mode = nil
            gtk_widget_set_visible(stack, 0)
        } else {
            gtk_widget_set_visible(stack, 1)
            show(mode: next ?? .hex)
        }
        if let place {
            giveBack(place)
        }
    }

    /// Code's text in `mode`, as the body has it.
    private static func code(_ mode: BodyMode, of presented: BodyPresentation) -> BodyPresentation.Code? {
        switch mode {
        case .formatted: presented.formatted ?? presented.raw
        case .raw: presented.raw
        default: nil
        }
    }

    /// Shows the body in `mode`, when it has it.
    func show(mode: BodyMode) {
        guard let presented = body?.body, presented.modes.contains(mode) else { return }
        self.mode = mode
        // The others in its group go off as it goes on.
        isShowingMode = true
        buttons[mode].map { gtk_toggle_button_set_active(cast($0), 1) }
        isShowingMode = false
        let view = views[mode] ?? makeView(mode, of: presented)
        views[mode] = view
        gtk_stack_set_visible_child_name(cast(stack), Self.name(mode))
        showStart()
    }

    /// Whether two presentations of a body show the same: the same bytes' worth, read the same.
    private static func isSame(_ one: BodyPresentation, _ other: BodyPresentation) -> Bool {
        one.wireSize == other.wireSize && one.content.count == other.content.count && one.modes == other.modes
            && one.protobufType == other.protobufType && one.note == other.note
    }

    private static func name(_ mode: BodyMode) -> String { "\(mode)" }

    /// The buttons for `modes`, or a label for one. The buttons stay while the modes do, so one
    /// with the keyboard's focus keeps it.
    private func makeSwitch(_ modes: [BodyMode], in presented: BodyPresentation) {
        if modes.count > 1, modes == switchModes {
            for mode in modes {
                buttons[mode].map { gtk_button_set_label(cast($0), BodyWords.title(of: mode, in: presented)) }
            }
            return
        }
        switchModes = modes
        while let child = gtk_widget_get_first_child(modeSwitch) {
            gtk_box_remove(cast(modeSwitch), child)
        }
        buttons = [:]
        gtk_widget_set_visible(modeSwitch, cBool(!modes.isEmpty))
        guard modes.count > 1 else {
            if let only = modes.first {
                let label = gtk_label_new(BodyWords.title(of: only, in: presented))!
                gtk_widget_add_css_class(label, "dim-label")
                gtk_box_append(cast(modeSwitch), label)
            }
            return
        }
        var first: Widget?
        for mode in modes {
            let button = gtk_toggle_button_new_with_label(BodyWords.title(of: mode, in: presented))!
            if let first {
                gtk_toggle_button_set_group(cast(button), cast(first))
            } else {
                first = button
            }
            connect(button, "toggled") { [weak self] in
                guard let self, !isShowingMode, gtk_toggle_button_get_active(cast(button)) != 0 else { return }
                if message == nil {
                    Self.chosen[part] = mode
                } else {
                    Self.chosenForMessages = mode
                }
                show(mode: mode)
                onMode?(mode)
            }
            gtk_box_append(cast(modeSwitch), button)
            buttons[mode] = button
        }
    }

    /// Drops the views made for the body before, but the code or hex whose widget is `kept`, which
    /// gets the new body in place.
    private func clearViews(keeping kept: Widget? = nil) {
        var child = gtk_widget_get_first_child(stack)
        while let widget = child {
            child = gtk_widget_get_next_sibling(widget)
            if widget != kept {
                gtk_stack_remove(cast(stack), widget)
            }
        }
        views = views.filter { view in
            switch view.value {
            case let code as CodeHolder: code.widget == kept
            case let hex as HexView: hex.widget == kept
            default: false
            }
        }
        if kept == nil {
            gtk_widget_set_visible(startLine, 0)
        }
    }

    /// The view for `mode`, in the stack. Code is laid out away from the window first, so its view
    /// comes a moment later.
    private func makeView(_ mode: BodyMode, of presented: BodyPresentation) -> AnyObject {
        let made: AnyObject
        let child: Widget
        switch mode {
        case .formatted, .raw:
            let holder = CodeHolder()
            made = holder
            child = holder.widget
            if let code = Self.code(mode, of: presented) {
                layOut(code, in: holder, for: mode)
            }
        case .tree:
            let outline = presented.tree ?? JSONTree(.null, rootLabel: "")
            let tree = TreeView(outline) { [weak self] node in
                guard let self else { return nil }
                // A message's tree is all here.
                if message != nil {
                    guard (0..<outline.count).contains(node) else { return nil }
                    return (outline.path(to: node), outline.copyText(of: node))
                }
                guard let session = model.session else { return nil }
                return try? await session.bodyNode(id, part: part == .request ? .request : .response, node: node)
            }
            tree.onCopy = { [weak self] _ in self?.say("Copied") }
            made = tree
            child = tree.widget
        case .form:
            let form = FormView(fields: presented.fields, parts: presented.parts)
            made = form
            child = form.widget
        case .preview:
            let format: ImageFormat
            if case .image(let found) = presented.kind {
                format = found
            } else {
                format = .png
            }
            let preview = PreviewView(presented.content, format: format) { [weak self] in
                guard let self, let session = model.session else { return nil }
                return await session.rows([id]).first?.url
            }
            preview.onSay = { [weak self] words in self?.say(words) }
            made = preview
            child = preview.widget
        case .hex:
            // The session unpacks a body only for one that came packed; otherwise its bytes are the
            // same either way, and reading them as they came is quicker.
            let unpacked = presented.unpackedFrom != nil
            let hex = HexView(size: presented.content.count) { [weak self] offset, limit in
                guard let self else { return nil }
                // A message's bytes are all here.
                if let data = message?.data {
                    let start = data.startIndex + min(max(0, offset), data.count)
                    return Data(data[start..<min(start + max(0, limit), data.endIndex)])
                }
                guard let session = model.session else { return nil }
                return await session.body(
                    id, part: part == .request ? .request : .response, offset: offset, limit: limit, unpacked: unpacked)
            }
            hex.onCopy = { [weak self] _ in self?.say("Copied") }
            made = hex
            child = hex.widget
        }
        gtk_stack_add_named(cast(stack), child, Self.name(mode))
        return made
    }

    /// The code view that shows now, once it's laid out.
    var codeView: CodeView? {
        mode.flatMap { views[$0] as? CodeHolder }?.code
    }

    /// Lays `code` out away from the window, then shows it in `holder`, while that's the mode's view:
    /// in a new view, or in place of the text in the one it has. One at a time: code that comes
    /// meanwhile, as a body grows faster than it's laid out, is laid out next, the latest only.
    private func layOut(_ code: BodyPresentation.Code, in holder: CodeHolder, for mode: BodyMode) {
        guard !holder.isLayingOut else {
            holder.next = code
            return
        }
        holder.isLayingOut = true
        Task { [weak self, weak holder] in
            let text = await Task.detached(priority: .userInitiated) { CodeText(code) }.value
            guard let self, let holder else { return }
            holder.isLayingOut = false
            guard views[mode] === holder else { return }
            if let view = holder.code {
                view.replace(with: text)
            } else {
                holder.show(CodeView(text))
            }
            if self.mode == mode {
                showStart()
            }
            if let next = holder.next {
                holder.next = nil
                layOut(next, in: holder, for: mode)
            }
        }
    }

    // MARK: - Keeping the focus

    /// Where the keyboard's focus is in the view: on a mode's button, on Show Whole Body, or in the
    /// view of the mode that shows: in a tree's filter, with its words, or on a line, as a hex
    /// line's first byte or a tree row's node.
    private enum FocusPlace {
        case button(BodyMode)
        case showWhole
        case view(BodyMode, filter: String?, line: Int?)
    }

    private func focusPlace() -> FocusPlace? {
        guard let focus = gtk_widget_get_root(widget).flatMap({ gtk_root_get_focus($0) }) else { return nil }
        func isIn(_ root: Widget) -> Bool { focus == root || gtk_widget_is_ancestor(focus, root) != 0 }
        if let button = buttons.first(where: { isIn($0.value) }) {
            return .button(button.key)
        }
        if isIn(showWhole) {
            return .showWhole
        }
        guard let mode, let shows = gtk_stack_get_visible_child(cast(stack)), isIn(shows) else { return nil }
        let filter = (views[mode] as? TreeView).flatMap {
            isIn($0.filter) ? string(gtk_editable_get_text(cast($0.filter))) ?? "" : nil
        }
        return .view(mode, filter: filter, line: line(in: views[mode]))
    }

    /// The line with the keyboard's focus in `view`: a hex line's first byte, or a tree row's node.
    private func line(in view: AnyObject?) -> Int? {
        switch view {
        case let hex as HexView: hex.focusedLine.map { $0 * hex.perLine }
        case let tree as TreeView: tree.focusedNode
        default: nil
        }
    }

    /// Whether the keyboard's focus is still at `place`, as in a view the new body kept.
    private func isAt(_ place: FocusPlace) -> Bool {
        guard let focus = gtk_widget_get_root(widget).flatMap({ gtk_root_get_focus($0) }) else { return false }
        func isIn(_ root: Widget?) -> Bool {
            root.map { focus == $0 || gtk_widget_is_ancestor(focus, $0) != 0 } ?? false
        }
        switch place {
        case .button(let mode): return isIn(buttons[mode])
        case .showWhole: return isIn(showWhole)
        case .view(let mode, let filter, let line):
            guard mode == self.mode, isIn(gtk_stack_get_visible_child(cast(stack))) else { return false }
            if let tree = views[mode] as? TreeView, filter != nil {
                return isIn(tree.filter)
            }
            return line == nil || self.line(in: views[mode]) == line
        }
    }

    /// Gives the keyboard's focus back, when a new body took it from `place`: to the same mode's
    /// button; to Show Whole Body once its code is laid out, and Copy Body till then; to the same
    /// mode's view, with the tree's filter's words, once it's laid out, on the same line when it
    /// has it; or else to the button of the mode that shows. A widget GTK chose in the body's view
    /// as the one with the focus went doesn't keep it.
    private func giveBack(_ place: FocusPlace) {
        if isAt(place) {
            return
        }
        let shownButton = mode.flatMap { buttons[$0] }
        switch place {
        case .button(let mode):
            grab(buttons[mode] ?? shownButton)
        case .showWhole:
            if grab(copyButton) {
                focusesShowWhole = true
            }
        case .view(let mode, let filter, let line):
            guard mode == self.mode, let made = views[mode] else {
                grab(shownButton)
                return
            }
            if let tree = made as? TreeView, let filter {
                tree.setFilter(filter)
            }
            // Once its rows are made, which they are as it's laid out.
            let shown = shown
            var tries = 0
            timeout(30) { [weak self] in
                guard let self, self.shown == shown, self.mode == mode else { return false }
                let target: Widget?
                var row: Int?
                switch made {
                case let tree as TreeView:
                    target = filter == nil ? tree.list : tree.filter
                    row = filter == nil ? line.flatMap { tree.position(of: $0) } : nil
                case let hex as HexView:
                    target = hex.list
                    row = line.map { min($0 / hex.perLine, HexLines.count(size: hex.size, perLine: hex.perLine) - 1) }
                default:
                    target = gtk_stack_get_visible_child(cast(stack)).flatMap { DetailsPane.focusables(in: $0).first }
                }
                tries += 1
                if let target, gtk_widget_get_mapped(target) != 0 {
                    // The line first, so the list gives the focus straight to it.
                    if let row, row >= 0 {
                        gtk_list_view_scroll_to(cast(target), UInt32(row), GTK_LIST_SCROLL_FOCUS, nil)
                    }
                    if gtk_widget_grab_focus(target) != 0 {
                        return false
                    }
                }
                if tries >= 10 {
                    grab(shownButton ?? copyButton)
                    return false
                }
                return true
            }
        }
    }

    /// Gives `target` the keyboard's focus, when it shows. Whether it took it.
    @discardableResult
    private func grab(_ target: Widget?) -> Bool {
        guard let target, gtk_widget_get_mapped(target) != 0 else { return false }
        return gtk_widget_grab_focus(target) != 0
    }

    /// Shows how much of the code shows, and Show Whole Body, when it's cut.
    private func showStart() {
        guard let text = codeView?.text, text.isCut else {
            gtk_widget_set_visible(startLine, 0)
            return
        }
        gtk_label_set_text(cast(startLabel), BodyWords.start(of: text))
        gtk_widget_set_visible(startLine, 1)
        if focusesShowWhole {
            focusesShowWhole = false
            let focus = gtk_widget_get_root(widget).flatMap { gtk_root_get_focus($0) }
            if focus == copyButton {
                gtk_widget_grab_focus(showWhole)
            }
        }
    }

    // MARK: - Show Whole Body

    /// Opens the whole of the code that shows in a view of its own. A body that grows while the
    /// view is made waits, so the view opens with the body you chose it for.
    func showWholeBody() {
        guard let presented = body?.body, let mode, whole == nil, !opensWhole,
            let code = mode == .formatted ? presented.formatted ?? presented.raw : presented.raw
        else { return }
        let title =
            message.map { "Message \(Format.count($0.number + 1))" }
            ?? (part == .request ? "Request Body" : "Response Body")
        let summary = BodyWords.summary(presented)
        let shown = shown
        opensWhole = true
        Task { [weak self] in
            let text = await Task.detached(priority: .userInitiated) {
                CodeText(code, lineLimit: .max, byteLimit: .max, pieces: CodeText.longestLine)
            }.value
            guard let self else { return }
            opensWhole = false
            guard self.shown == shown, whole == nil else {
                if let waiting {
                    show(waiting, asked: waitingReads)
                }
                return
            }
            let whole = WholeBody(text, title: title, summary: summary) { [weak self] in self?.copyBody() }
            whole.onClosed = { [weak self] in
                guard let self else { return }
                self.whole = nil
                if let waiting {
                    // The body that grew meanwhile shows now. Show Whole Body stays while its code
                    // does, or else goes until its code is laid out, and Copy Body has the focus till
                    // then.
                    show(waiting, asked: waitingReads)
                    if gtk_widget_get_mapped(showWhole) != 0 {
                        gtk_widget_grab_focus(showWhole)
                    } else if gtk_widget_get_visible(copyButton) != 0 {
                        gtk_widget_grab_focus(copyButton)
                        focusesShowWhole = true
                    }
                } else if gtk_widget_get_mapped(showWhole) != 0 {
                    gtk_widget_grab_focus(showWhole)
                }
            }
            self.whole = whole
            whole.present(over: widget)
        }
    }

    // MARK: - Copying

    /// Copies the body as the Mac's Copy Body does, by its mode: its text, or the image, or else
    /// the hex of the lines chosen, or of its first megabyte.
    func copyBody() {
        guard let presented = body?.body, let mode else { return }
        let clipboard = gtk_widget_get_clipboard(widget)
        if let text = presented.copyableText(in: mode) {
            gdk_clipboard_set_text(clipboard, text)
            say("Copied")
            return
        }
        if case .image = presented.kind, let texture = picture(of: presented) {
            gdk_clipboard_set_texture(clipboard, cast(texture))
            g_object_unref(raw(texture))
            say("Copied")
            return
        }
        if let hex = views[.hex] as? HexView {
            Task { [weak self] in
                guard let text = await hex.hexToCopy(), let self else { return }
                gdk_clipboard_set_text(gtk_widget_get_clipboard(widget), text)
                say("Copied")
            }
            return
        }
        gdk_clipboard_set_text(clipboard, HexLines.hex(presented.content.prefix(1 << 20)))
        say("Copied")
    }

    /// The image, as the preview read it, or read now: a reference to release.
    private func picture(of presented: BodyPresentation) -> OpaquePointer? {
        if let texture = (views[.preview] as? PreviewView)?.texture {
            g_object_ref(raw(texture))
            return texture
        }
        let bytes = presented.content.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
        defer { g_bytes_unref(bytes) }
        return gdk_texture_new_from_bytes(bytes, nil).map { cast($0) }
    }

    /// Says `words` at the bottom of the window, as a toast, such as "Copied".
    private func say(_ words: String) {
        DetailsBlocks.toast(words, from: widget)
    }
}

/// Where a mode's code view goes, once its text is laid out.
@MainActor
final class CodeHolder {
    let widget: Widget
    private(set) var code: CodeView?
    /// Whether code is being laid out for it, and the code that's laid out after that.
    var isLayingOut = false
    var next: BodyPresentation.Code?

    init() {
        widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        g_object_ref_sink(raw(widget))
    }

    isolated deinit {
        g_object_unref(raw(widget))
    }

    func show(_ code: CodeView) {
        self.code = code
        gtk_box_append(cast(widget), code.widget)
    }
}
