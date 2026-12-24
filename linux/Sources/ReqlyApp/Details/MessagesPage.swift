import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

// The Messages page, a WebSocket's messages, between Response and Raw, with Ctrl+6, which shows
// only for a WebSocket's request: see ``DetailsPane/has(_:)``.

/// What the Messages page shows of a request: its messages, as many as the request last said,
/// while it's open or once it's done. Two are the same page for the same request, so the pane
/// builds the page once for each request, and the page itself follows the count as it grows.
struct MessagesKey: Hashable {
    let id: ExchangeID
    /// How many messages the request had as the pane last read it.
    let count: Int
    /// Whether the connection is still open, as more may come.
    let isOpen: Bool
    /// When the request started, which each message's offset counts from.
    let started: Date

    init(_ details: ExchangeDetails) {
        id = details.exchange.id
        count = details.exchange.messageCount
        isOpen = !details.exchange.state.isFinished
        started = details.exchange.timing.started
    }

    static func == (one: Self, other: Self) -> Bool { one.id == other.id }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

extension DetailsPane {
    /// What the Messages page shows of `details`: the page is built once for the request, and
    /// each time the pane reads the request again while the page shows, the page hears how many
    /// messages there are now, and reads only the new ones.
    func messagesContent(_ details: ExchangeDetails) -> MessagesKey {
        let key = MessagesKey(details)
        if let page = messagesPage, page.id == key.id {
            page.follow(key)
        }
        return key
    }

    /// Builds the Messages page in `box`, for what ``messagesContent(_:)`` gave.
    func buildMessages(_ key: MessagesKey, _ box: Widget) {
        let page = MessagesPage(pane: self, key: key)
        messagesPage = page
        gtk_box_append(cast(box), page.widget)
    }
}

/// A WebSocket's messages, as the Mac's Messages tab shows them: "Messages" and how many; once
/// there are some, "Filter messages" and All, Sent and Received; the messages in a list, a row
/// each, with which way it went, its kind, its start, its size and when, after the request
/// started; and under the list, the message chosen, with its line, such as "Message 3 · Sent ·
/// Text · 10:41:07.123", and its body, in the body view, with "Message" as its tree's root. While
/// there are none: "No messages yet." or "The connection didn't carry any messages.", or "No
/// messages match." for the filter. Copy Message, in a row's menu or with Ctrl+C, copies its
/// text, or its bytes in hex. The filter starts afresh for each request, as the page does.
@MainActor
final class MessagesPage {
    let id: ExchangeID
    let widget: Widget
    /// "Messages", and the count beside it.
    let title: Widget
    let count: Widget
    /// The filter and the direction, which show once there are messages, side by side, or one
    /// under the other when the details are narrow.
    let tools: Widget
    let filterEntry: Widget
    let directionButtons: [MessageDirection: Widget]
    /// The spinner, a note, or the list.
    let states: Widget
    let note: Widget
    let list: Widget
    let scroller: Widget
    /// The message chosen: its line, how much of it Reqly kept, and its body.
    let detail: Widget
    let detailLine: Widget
    let keptLine: Widget
    /// The messages read so far, in order.
    private(set) var messages: [WebSocketMessage] = []
    private(set) var isLoaded = false
    private(set) var filter = MessageFilter()
    /// The message numbers the list shows, in order.
    private(set) var shown: [Int] = []
    /// Where each read started, for the self-check, which sees that only new messages are read.
    private(set) var reads: [Int] = []
    /// The message chosen, which shows under the list, and its body.
    private(set) var chosen: Int?
    private(set) var body: BodyView?

    private weak var pane: DetailsPane?
    private let model: SessionModel
    private var key: MessagesKey
    private let numbers: OpaquePointer
    private let selection: OpaquePointer
    private let menu: Widget
    private let actions: OpaquePointer
    /// Each row's list item that shows a message now, and its message.
    private var bound: [OpaquePointer: Int] = [:]
    /// Each bound row's description, its place, as it was last set.
    private var described: [OpaquePointer: String] = [:]
    /// How many rows the list says it has, as it last told screen readers.
    private(set) var setSize: Int?
    private(set) var isReading = false
    /// How many messages the request had when the read under way started.
    private var askedAt = 0
    /// While the list's numbers change, which changes its selection, though not what you chose.
    private var isRefilling = false
    /// Counts the messages chosen, so a presentation for one before is dropped.
    private var choosing = 0
    /// The message a row's menu is open on.
    private var menuTarget: Int?
    private var menuPress: (number: Int, x: Double, y: Double)?
    private static let none = UInt32.max

    init(pane: DetailsPane, key: MessagesKey) {
        self.pane = pane
        self.key = key
        id = key.id
        model = pane.model

        title = gtk_label_new("Messages")
        gtk_label_set_xalign(cast(title), 0)
        gtk_widget_add_css_class(title, "heading")
        count = gtk_label_new(nil)
        gtk_widget_add_css_class(count, "dim-label")
        gtk_widget_add_css_class(count, "numeric")
        // Said with the title, as "Messages, 3".
        setAccessibleHidden(count, true)
        let top = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_box_append(cast(top), title)
        gtk_box_append(cast(top), count)

        filterEntry = gtk_search_entry_new()
        gtk_search_entry_set_placeholder_text(cast(filterEntry), "Filter messages")
        setAccessibleLabel(filterEntry, "Filter messages")
        gtk_widget_set_hexpand(filterEntry, 1)
        // A group named as the Mac's picker is, of three buttons, one always on.
        let directions = makeWidget(gtk_box_get_type(), role: GTK_ACCESSIBLE_ROLE_GROUP)
        gtk_orientable_set_orientation(cast(directions), GTK_ORIENTATION_HORIZONTAL)
        gtk_widget_add_css_class(directions, "linked")
        gtk_widget_set_valign(directions, GTK_ALIGN_CENTER)
        setAccessibleLabel(directions, "Direction")
        var buttons: [MessageDirection: Widget] = [:]
        var first: Widget?
        for direction in MessageDirection.allCases {
            let button = gtk_toggle_button_new_with_label(direction.rawValue)!
            if let first {
                gtk_toggle_button_set_group(cast(button), cast(first))
            } else {
                first = button
                gtk_toggle_button_set_active(cast(button), 1)
            }
            gtk_box_append(cast(directions), button)
            buttons[direction] = button
        }
        directionButtons = buttons
        // On a line of their own, under the title, as on Windows, and the direction under the
        // filter where the filter would be narrower than it, so the filter keeps room to show what
        // you type in the narrowest details.
        tools = WrapLine.make(spacing: 6, share: 1)
        gtk_widget_set_valign(filterEntry, GTK_ALIGN_CENTER)
        gtk_box_append(cast(tools), filterEntry)
        gtk_box_append(cast(tools), directions)
        gtk_widget_set_visible(tools, 0)

        numbers = cast(gtk_string_list_new(nil))
        selection = cast(gtk_single_selection_new(cast(numbers)))
        gtk_single_selection_set_autoselect(selection, 0)
        gtk_single_selection_set_can_unselect(selection, 1)
        gtk_single_selection_set_selected(selection, Self.none)
        let factory = gtk_signal_list_item_factory_new()!
        // The selection takes the numbers, and the list the selection and its factory; this keeps
        // the numbers and the selection too.
        g_object_ref(raw(numbers))
        g_object_ref(raw(selection))
        list = gtk_list_view_new(cast(selection), factory)
        gtk_list_view_set_tab_behavior(cast(list), GTK_LIST_TAB_ITEM)
        setAccessibleLabel(list, "Messages")
        scroller = namedScroller("Messages")
        gtk_scrolled_window_set_child(cast(scroller), list)
        gtk_scrolled_window_set_policy(cast(scroller), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        // As tall as its rows, between about four of them and half a tall pane, as on the Mac.
        gtk_scrolled_window_set_propagate_natural_height(cast(scroller), 1)
        gtk_scrolled_window_set_min_content_height(cast(scroller), 96)
        gtk_scrolled_window_set_max_content_height(cast(scroller), 320)
        gtk_widget_add_css_class(scroller, "card")
        gtk_widget_set_overflow(scroller, GTK_OVERFLOW_HIDDEN)

        note = DetailsBlocks.note("")
        states = gtk_stack_new()
        gtk_stack_set_vhomogeneous(cast(states), 0)
        gtk_stack_set_hhomogeneous(cast(states), 0)
        let spinner = HTTPSWidgets.spinner()
        gtk_widget_set_halign(spinner, GTK_ALIGN_START)
        gtk_widget_set_size_request(spinner, 16, 16)
        setAccessibleLabel(spinner, "Reading the messages")
        gtk_stack_add_named(cast(states), spinner, "loading")
        gtk_stack_add_named(cast(states), note, "note")
        gtk_stack_add_named(cast(states), scroller, "list")

        detailLine = DetailsBlocks.note("")
        gtk_label_set_selectable(cast(detailLine), 1)
        keptLine = DetailsBlocks.note("")
        gtk_widget_add_css_class(keptLine, "caption")
        detail = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)
        gtk_widget_set_margin_top(detail, 8)
        gtk_box_append(cast(detail), detailLine)
        gtk_box_append(cast(detail), keptLine)
        gtk_widget_set_visible(detail, 0)

        widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 12)
        g_object_ref_sink(raw(widget))
        for child in [top, tools, states, detail] {
            gtk_box_append(cast(widget), child)
        }

        // Copy Message, in a row's menu.
        actions = cast(g_simple_action_group_new())
        let copy = g_simple_action_new("copy", nil)!
        g_action_map_add_action(cast(actions), cast(copy))
        g_object_unref(raw(copy))
        gtk_widget_insert_action_group(list, "messages", cast(actions))
        let entries = g_menu_new()!
        g_menu_append(entries, "Copy Message", "messages.copy")
        menu = gtk_popover_menu_new_from_model(cast(entries))
        g_object_unref(raw(entries))
        gtk_popover_set_has_arrow(cast(menu), 0)
        gtk_widget_set_halign(menu, GTK_ALIGN_START)
        gtk_widget_set_parent(menu, list)
        let popover = menu
        // The list doesn't know of it, so it goes with the list.
        connect(raw(list), "destroy") { gtk_widget_unparent(popover) }

        connect(factory, "setup") { (arguments: Arguments) in
            gtk_list_item_set_child(cast(arguments.object(1)), Self.makeRow())
        }
        connect(factory, "bind") { [weak self] (arguments: Arguments) in
            self?.bind(cast(arguments.object(1)))
        }
        connect(factory, "unbind") { [weak self] (arguments: Arguments) in
            let item: OpaquePointer = cast(arguments.object(1))
            self?.bound[item] = nil
            self?.described[item] = nil
        }
        connect(copy, "activate") { [weak self] in
            guard let self, let number = menuTarget else { return }
            self.copy(number)
        }
        connect(raw(selection), "notify::selected") { [weak self] in self?.selectionChanged() }
        connect(filterEntry, "search-changed") { [weak self] in self?.filterChanged() }
        connect(filterEntry, "stop-search") { [weak self] in
            guard let self else { return }
            gtk_editable_set_text(cast(filterEntry), "")
        }
        for (direction, button) in buttons {
            connect(button, "toggled") { [weak self] in
                guard let self, gtk_toggle_button_get_active(cast(button)) != 0 else { return }
                filter.direction = direction
                refill(saying: true)
            }
        }
        addMenuInput()
        showState()
        read()
    }

    isolated deinit {
        g_object_unref(raw(widget))
        g_object_unref(raw(selection))
        g_object_unref(raw(numbers))
        // The list holds its own reference.
        g_object_unref(raw(actions))
    }

    // MARK: - Reading

    /// The pane read the request again: more messages may have come, or the connection closed.
    func follow(_ key: MessagesKey) {
        self.key = key
        if key.count > messages.count {
            read()
        }
        showState()
    }

    /// Whether the page still shows its request, in a pane that's there.
    private var isShowing: Bool { pane?.shown == id }

    /// Reads the messages after those it has, one read at a time, then another while the request
    /// says it has more.
    private func read() {
        guard !isReading, let session = model.session else { return }
        isReading = true
        askedAt = key.count
        let from = messages.count
        reads.append(from)
        Task { [weak self, id] in
            let more = await session.messages(id, from: from)
            await Self.readGate?.pass()
            guard let self else { return }
            isReading = false
            guard isShowing, from == messages.count else { return }
            messages += more
            isLoaded = true
            let added = filter.shown(messages, from: from)
            if !added.isEmpty {
                shown += added
                withCStrings(added.map(String.init)) { strings in
                    gtk_string_list_splice(cast(numbers), UInt32(shown.count - added.count), 0, strings)
                }
                // The rows there before stay where they were, among more.
                describeRows()
            }
            showState()
            if MessageReads.readsAgain(count: key.count, have: messages.count, got: more.count, askedAt: askedAt) {
                read()
            }
        }
    }

    /// Where the self-check holds each read, once the session has answered it, until it lets it
    /// go, so a message comes while the page reads.
    static var readGate: ReadGate?

    /// Holds reads until it's opened.
    @MainActor
    final class ReadGate {
        private(set) var isWaiting = false
        var isOpen = false

        func pass() async {
            isWaiting = true
            while !isOpen {
                try? await Task.sleep(for: .milliseconds(20))
            }
            isWaiting = false
        }
    }

    /// The title's count, the tools once there are messages, and the spinner, the note or the
    /// list.
    private func showState() {
        gtk_label_set_text(cast(count), isLoaded ? Format.count(messages.count) : "")
        // Orca counts a list's items from the rows GTK has made, "List with 12 items" of 17
        // messages, unless the list says how many it has, which GTK hands screen readers from
        // 4.22; 4.14 and 4.18 keep it to themselves.
        if setSize != shown.count {
            setSize = shown.count
            setAccessibleRelation(list, GTK_ACCESSIBLE_RELATION_SET_SIZE, Int32(clamping: shown.count))
        }
        setAccessibleLabel(title, isLoaded ? MessagesWords.title(count: messages.count) : "Messages")
        gtk_widget_set_visible(tools, cBool(!messages.isEmpty))
        let state = currentState
        gtk_label_set_text(cast(note), state.words ?? "")
        let name =
            switch state {
            case .loading: "loading"
            case .shown: "list"
            case .noneYet, .noneCarried, .noneMatch: "note"
            }
        gtk_stack_set_visible_child_name(cast(states), name)
    }

    var currentState: MessagesWords.State {
        MessagesWords.State(isLoaded: isLoaded, count: messages.count, shownCount: shown.count, isOpen: key.isOpen)
    }

    // MARK: - The filter

    private func filterChanged() {
        filter.text = string(gtk_editable_get_text(cast(filterEntry))) ?? ""
        refill(saying: true)
    }

    /// Chooses which way the messages shown went, as a click on its button does.
    func show(direction: MessageDirection) {
        if let button = directionButtons[direction] {
            gtk_toggle_button_set_active(cast(button), 1)
        }
    }

    /// Filters the messages as the field does, as the self-check does.
    func setFilter(_ text: String) {
        gtk_editable_set_text(cast(filterEntry), text)
    }

    /// The list again, with the messages the filter shows, the one chosen still chosen when it
    /// shows; when the filter leaves none, screen readers hear so if `saying`.
    private func refill(saying: Bool) {
        let before = currentState
        shown = filter.shown(messages)
        isRefilling = true
        withCStrings(shown.map(String.init)) { strings in
            gtk_string_list_splice(cast(numbers), 0, g_list_model_get_n_items(cast(numbers)), strings)
        }
        let place = chosen.flatMap { shown.firstIndex(of: $0) }
        gtk_single_selection_set_selected(selection, place.map { UInt32($0) } ?? Self.none)
        isRefilling = false
        showState()
        if saying, currentState == .noneMatch, before != .noneMatch, let words = currentState.words {
            announce(filterEntry, words)
        }
    }

    // MARK: - Rows

    /// A row: which way the message went, its kind, its start, its size, and how long after the
    /// request started.
    private static func makeRow() -> Widget {
        let row = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 10)!
        gtk_widget_set_margin_start(row, 10)
        gtk_widget_set_margin_end(row, 10)
        gtk_widget_set_margin_top(row, 3)
        gtk_widget_set_margin_bottom(row, 3)
        // Screen readers hear which way it went in the row's words.
        let arrow = makeWidget(gtk_image_get_type(), role: GTK_ACCESSIBLE_ROLE_NONE)
        let kind = gtk_inscription_new(nil)!
        gtk_widget_add_css_class(kind, "dim-label")
        gtk_inscription_set_min_chars(cast(kind), 4)
        gtk_inscription_set_nat_chars(cast(kind), 6)
        let preview = gtk_inscription_new(nil)!
        gtk_widget_add_css_class(preview, "monospace")
        gtk_widget_set_hexpand(preview, 1)
        gtk_inscription_set_nat_chars(cast(preview), 30)
        let size = gtk_inscription_new(nil)!
        gtk_inscription_set_min_chars(cast(size), 4)
        gtk_inscription_set_nat_chars(cast(size), 7)
        let offset = gtk_inscription_new(nil)!
        gtk_inscription_set_min_chars(cast(offset), 5)
        gtk_inscription_set_nat_chars(cast(offset), 9)
        for inscription in [size, offset] {
            gtk_widget_add_css_class(inscription, "dim-label")
            gtk_widget_add_css_class(inscription, "numeric")
            gtk_inscription_set_xalign(cast(inscription), 1)
        }
        gtk_box_append(cast(row), arrow)
        for inscription in [kind, preview, size, offset] {
            gtk_inscription_set_text_overflow(cast(inscription), GTK_INSCRIPTION_OVERFLOW_ELLIPSIZE_END)
            gtk_box_append(cast(row), inscription)
        }
        MessageRowLayout.install(on: row)
        return row
    }

    private func bind(_ item: OpaquePointer) {
        guard let entry = gtk_list_item_get_item(item), let row = gtk_list_item_get_child(item),
            let arrow = gtk_widget_get_first_child(row), let kind = gtk_widget_get_next_sibling(arrow),
            let preview = gtk_widget_get_next_sibling(kind), let size = gtk_widget_get_next_sibling(preview),
            let offset = gtk_widget_get_next_sibling(size)
        else { return }
        let number = Int(strtol(gtk_string_object_get_string(cast(entry)), nil, 10))
        guard messages.indices.contains(number) else { return }
        bound[item] = number
        let message = messages[number]
        let isSent = message.direction == .sent
        gtk_image_set_from_icon_name(cast(arrow), isSent ? "go-up-symbolic" : "go-down-symbolic")
        gtk_widget_remove_css_class(arrow, isSent ? "dim-label" : "accent")
        gtk_widget_add_css_class(arrow, isSent ? "accent" : "dim-label")
        gtk_widget_set_tooltip_text(arrow, MessagesWords.arrow(message.direction))
        gtk_inscription_set_text(cast(kind), MessagesWords.kind(message.kind))
        gtk_inscription_set_text(cast(preview), message.preview)
        gtk_inscription_set_text(cast(size), Format.size(Int64(message.size)))
        gtk_inscription_set_text(cast(offset), MessagesWords.offset(message, started: key.started))
        gtk_widget_set_tooltip_text(offset, MessagesWords.time(message.time))
        gtk_list_item_set_accessible_label(item, MessagesWords.row(message))
        described[item] = nil
        describe(item)
    }

    /// A row's description, its place among the rows the list shows, "3 of 17", when it's
    /// changed, as a request's row says "Request 3 of 10,000": GTK hands screen readers only the
    /// rows it has made, so Orca said "List with 12 items" of 17 messages, and no row's place.
    private func describe(_ item: OpaquePointer) {
        let place = Int(gtk_list_item_get_position(item))
        guard place < shown.count else { return }
        let words = MessagesWords.place(place, of: shown.count)
        guard described[item] != words else { return }
        described[item] = words
        gtk_list_item_set_accessible_description(item, words)
    }

    /// The bound rows' descriptions, as more messages show. The row with the keyboard's focus
    /// keeps its own until the focus leaves it, as Orca would say the row again at each change.
    private func describeRows() {
        let focused = focusedItem
        for item in bound.keys where item != focused || described[item] == nil {
            describe(item)
        }
    }

    /// The keyboard's focus moved, as the window hears: a row it left says its place now.
    func focusMoved() {
        describeRows()
    }

    /// Each row that shows now, as its description says where it is, in order.
    var shownPlaces: [String] {
        bound.sorted { $0.value < $1.value }.map { described[$0.key] ?? "" }
    }

    /// The rows' widgets that show now, in order.
    var shownRowWidgets: [Widget] {
        bound.sorted { $0.value < $1.value }.compactMap { gtk_list_item_get_child($0.key) }
    }

    /// The rows that show now, as screen readers hear them, in order.
    var shownRows: [String] {
        bound.sorted { $0.value < $1.value }.map { MessagesWords.row(messages[$0.value]) }
    }

    // MARK: - The message chosen

    /// Chooses the message `number` in the list, as a click on its row does, while it shows.
    func choose(_ number: Int) {
        if let place = shown.firstIndex(of: number) {
            gtk_single_selection_set_selected(selection, UInt32(place))
        }
    }

    private func selectionChanged() {
        guard !isRefilling else { return }
        let place = gtk_single_selection_get_selected(selection)
        guard place != Self.none, Int(place) < shown.count else {
            showChosen(nil)
            return
        }
        showChosen(shown[Int(place)])
    }

    /// Shows `number`'s line and body under the list, or nothing for `nil`.
    private func showChosen(_ number: Int?) {
        guard number != chosen else { return }
        chosen = number
        choosing += 1
        if let old = body {
            // The keyboard's focus in the body that goes, as in its tree, goes to the list first:
            // GTK would keep a widget that's gone as the focus.
            if let focus = gtk_widget_get_root(widget).flatMap({ gtk_root_get_focus($0) }),
                focus == old.widget || gtk_widget_is_ancestor(focus, old.widget) != 0
            {
                gtk_widget_grab_focus(list)
            }
            gtk_box_remove(cast(detail), old.widget)
            body = nil
        }
        guard let number, messages.indices.contains(number), let session = model.session else {
            gtk_widget_set_visible(detail, 0)
            return
        }
        let message = messages[number]
        gtk_label_set_text(cast(detailLine), MessagesWords.detail(number: number, message))
        let kept = MessagesWords.kept(message)
        gtk_label_set_text(cast(keptLine), kept ?? "")
        gtk_widget_set_visible(keptLine, cBool(kept != nil))
        let view = BodyView(
            model: model, id: id, part: .response,
            message: BodyView.Message(number: number, data: message.data, empty: MessagesWords.empty(message)))
        body = view
        gtk_box_append(cast(detail), view.widget)
        gtk_widget_set_visible(detail, 1)
        let choosing = choosing
        Task { [weak self, id] in
            let presented = try? await session.presentMessage(id, number: number)
            guard let self, self.choosing == choosing, let presented else { return }
            view.show(PresentedBody(body: presented, hasMessageTypes: false))
        }
    }

    // MARK: - Copy Message

    /// Copies `number` as the Mac's Copy Message does, and says so.
    func copy(_ number: Int) {
        guard messages.indices.contains(number) else { return }
        gdk_clipboard_set_text(gtk_widget_get_clipboard(widget), MessagesWords.copyText(messages[number]))
        DetailsBlocks.toast("Copied", from: widget)
    }

    /// The row menu: a click with the right button, let go on the row it was pressed on;
    /// Shift+F10 or the Menu key on the row with the keyboard's focus; and Ctrl+C there, which
    /// copies at once.
    private func addMenuInput() {
        // Opened as the button's let go, as the request list's menu is, which GTK 4.14 needs.
        let press = gtk_gesture_click_new()!
        gtk_gesture_single_set_button(cast(press), UInt32(GDK_BUTTON_SECONDARY))
        connect(press, "pressed") { [weak self] (arguments: Arguments) in
            let x = arguments.double(2)
            let y = arguments.double(3)
            guard let self else { return }
            menuPress = number(at: x, y).map { ($0, x, y) }
            if menuPress != nil {
                gtk_gesture_set_state(cast(press), GTK_EVENT_SEQUENCE_CLAIMED)
            }
        }
        connect(press, "released") { [weak self] in
            guard let self, let (number, x, y) = menuPress else { return }
            menuPress = nil
            openMenu(on: number, at: GdkRectangle(x: Int32(x), y: Int32(y), width: 1, height: 1))
        }
        gtk_widget_add_controller(list, cast(press))
        let keys = gtk_event_controller_key_new()!
        connect(keys, "key-pressed") { [weak self] (arguments: Arguments) in
            let key = arguments.uint(1)
            let shortcut = GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue | GDK_ALT_MASK.rawValue
            let modifiers = arguments.flags(3) & shortcut
            guard let self else { return }
            if (key == UInt32(GDK_KEY_Menu) && modifiers == 0)
                || (key == UInt32(GDK_KEY_F10) && modifiers == GDK_SHIFT_MASK.rawValue)
            {
                arguments.returns(openMenuOnFocus())
            } else if MessagesKeys.copies(key, state: arguments.flags(3)), let number = focusedMessage ?? chosen {
                copy(number)
                arguments.returns(true)
            }
        }
        gtk_widget_add_controller(list, keys)
    }

    /// The message whose row has the keyboard's focus, or `nil` while none has it.
    var focusedMessage: Int? {
        focusedItem.flatMap { bound[$0] }
    }

    /// The list item whose row has the keyboard's focus, or `nil` while none has it.
    private var focusedItem: OpaquePointer? {
        guard let focus = gtk_widget_get_root(list).flatMap({ gtk_root_get_focus($0) }) else { return nil }
        return bound.keys.first { item in
            guard let row = gtk_list_item_get_child(item).flatMap({ gtk_widget_get_parent($0) }) else { return false }
            return focus == row || gtk_widget_is_ancestor(focus, row) != 0
        }
    }

    /// The message whose row is at `x`, `y` in the list.
    private func number(at x: Double, _ y: Double) -> Int? {
        bound.first { item, _ in
            guard let row = gtk_list_item_get_child(item).flatMap({ gtk_widget_get_parent($0) }) else { return false }
            var bounds = graphene_rect_t()
            guard gtk_widget_compute_bounds(row, list, &bounds) != 0 else { return false }
            var point = graphene_point_t(x: Float(x), y: Float(y))
            return graphene_rect_contains_point(&bounds, &point)
        }?.value
    }

    /// Opens the menu of the row with the keyboard's focus, and says whether there was one.
    @discardableResult
    func openMenuOnFocus() -> Bool {
        guard let number = focusedMessage,
            let item = bound.first(where: { $0.value == number })?.key,
            let row = gtk_list_item_get_child(item).flatMap({ gtk_widget_get_parent($0) })
        else { return false }
        var bounds = graphene_rect_t()
        guard gtk_widget_compute_bounds(row, list, &bounds) != 0 else { return false }
        openMenu(
            on: number,
            at: GdkRectangle(
                x: Int32(bounds.origin.x), y: Int32(bounds.origin.y), width: Int32(min(bounds.size.width, 120)),
                height: Int32(bounds.size.height)))
        return true
    }

    private func openMenu(on number: Int, at rect: GdkRectangle) {
        menuTarget = number
        var rect = rect
        gtk_popover_set_pointing_to(cast(menu), &rect)
        gtk_popover_popup(cast(menu))
    }

    /// Whether the row menu is open.
    var isMenuOpen: Bool { gtk_widget_get_visible(menu) != 0 }

    func closeMenu() {
        gtk_popover_popdown(cast(menu))
    }
}

/// The keys the Messages page's list answers to, apart from its window.
enum MessagesKeys {
    /// Whether `key`, with the modifiers in `state`, is Ctrl+C, which copies the message: with
    /// Caps Lock on, it comes as Ctrl and a capital C, which copies too; Shift or Alt with it
    /// doesn't.
    static func copies(_ key: UInt32, state: UInt32) -> Bool {
        let shortcut = GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue | GDK_ALT_MASK.rawValue
        return gdk_keyval_to_lower(key) == UInt32(GDK_KEY_c) && state & shortcut == GDK_CONTROL_MASK.rawValue
    }
}

/// How a message's row lays out its arrow, kind, start, size and offset: each but the start as
/// wide as it would be, the start in the room they leave. Where the start would get less than
/// four times its narrowest, such as at 360 pixels with larger text, the kind goes, as the row's
/// words still say it to screen readers, and the line under the list does; then the size, and
/// last the offset, give up their room, so the offset says its unit whole wherever it can.
enum MessageRowLayout {
    private static let spacing: Int32 = 10

    @MainActor
    static func install(on row: Widget) {
        let layout = gtk_custom_layout_new(
            { _ in GTK_SIZE_REQUEST_CONSTANT_SIZE },
            { row, orientation, _, minimum, natural, _, _ in
                guard let row else { return }
                let (least, most) = MessageRowLayout.measure(row, orientation)
                minimum?.pointee = least
                natural?.pointee = most
            },
            { row, width, height, _ in
                guard let row else { return }
                MessageRowLayout.allocate(row, width, height)
            })
        gtk_widget_set_layout_manager(row, layout)
    }

    /// Whether the row shows its kind at its width now.
    @MainActor
    static func showsKind(_ row: Widget) -> Bool {
        guard let kind = gtk_widget_get_first_child(row).flatMap(gtk_widget_get_next_sibling) else { return false }
        return gtk_widget_get_child_visible(kind) != 0
    }

    private static func children(_ row: Widget) -> [Widget] {
        var children: [Widget] = []
        var child = gtk_widget_get_first_child(row)
        while let widget = child {
            children.append(widget)
            child = gtk_widget_get_next_sibling(widget)
        }
        return children
    }

    private static func size(_ widget: Widget, _ orientation: GtkOrientation) -> (minimum: Int32, natural: Int32) {
        var minimum: Int32 = 0
        var natural: Int32 = 0
        gtk_widget_measure(widget, orientation, -1, &minimum, &natural, nil, nil)
        return (minimum, natural)
    }

    private static func measure(_ row: Widget, _ orientation: GtkOrientation) -> (Int32, Int32) {
        let parts = children(row)
        guard parts.count == 5 else { return (0, 0) }
        let sizes = parts.map { size($0, orientation) }
        if orientation == GTK_ORIENTATION_VERTICAL {
            return (sizes.map(\.minimum).max() ?? 0, sizes.map(\.natural).max() ?? 0)
        }
        // At its narrowest: no kind, the arrow, the start, the size and the offset each at their
        // narrowest.
        let least = sizes[0].minimum + sizes[2].minimum + sizes[3].minimum + sizes[4].minimum + 3 * spacing
        let most = sizes.map(\.natural).reduce(0, +) + 4 * spacing
        return (least, max(least, most))
    }

    private static func allocate(_ row: Widget, _ width: Int32, _ height: Int32) {
        let parts = children(row)
        guard parts.count == 5 else { return }
        let sizes = parts.map { size($0, GTK_ORIENTATION_HORIZONTAL) }
        for part in parts {
            _ = size(part, GTK_ORIENTATION_VERTICAL)
        }
        let (arrow, kind, start, size, offset) = (sizes[0], sizes[1], sizes[2], sizes[3], sizes[4])
        let fixed = arrow.natural + size.natural + offset.natural
        let showsKind = width - fixed - kind.natural - 4 * spacing >= start.minimum * 4
        var widths = [arrow.natural, showsKind ? kind.natural : 0, 0, size.natural, offset.natural]
        var room = width - fixed - widths[1] - (showsKind ? 4 : 3) * spacing
        // Short of the start's narrowest: the size, then the offset, give theirs up.
        for (index, least) in [(3, size.minimum), (4, offset.minimum)] where room < start.minimum {
            let given = min(start.minimum - room, widths[index] - least)
            widths[index] -= given
            room += given
        }
        widths[2] = max(0, room)
        gtk_widget_set_child_visible(parts[1], showsKind ? 1 : 0)
        var x: Int32 = 0
        for (part, partWidth) in zip(parts, widths) {
            gtk_widget_size_allocate(part, [GtkAllocation(x: x, y: 0, width: partWidth, height: height)], -1)
            if partWidth > 0 || part != parts[1] {
                x += partWidth + spacing
            }
        }
    }
}
