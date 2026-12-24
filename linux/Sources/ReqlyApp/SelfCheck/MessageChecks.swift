import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

extension SelfCheck {
    /// The Messages page, for a WebSocket's messages, saved and live.
    static let messagesParts: [Part] = [
        Part(name: "messages", seconds: 120) { try await $0.checkMessages() }
    ]

    /// Mac 1.0.reqly's WebSocket on the Messages page: its rows, as screen readers hear them; the
    /// filter and the direction; a message chosen, its body as a tree whose rows say how deep they
    /// are (Step 4's B4); Copy Message in the row's menu and with Ctrl+C. Then the test server's
    /// WebSockets through Reqly, live: none yet, then each message read as it comes, only the new
    /// ones; one that closed with none; and a binary message's hex in the narrowest details, whose
    /// lines fit (Step 4's L-1). In light and dark, with pictures, and GTK says nothing meanwhile.
    func checkMessages() async throws {
        try await withoutComplaints("Mac 1.0.reqly's messages") { try await checkSavedMessages() }
        try await withoutComplaints("live messages") { try await checkLiveMessages() }
    }

    // MARK: - Saved

    private func checkSavedMessages() async throws {
        app.open([try Self.macSession()])
        try await until("Mac 1.0.reqly's window") { app.fileWindows.first?.list.total ?? 0 > 0 }
        let file = try present(app.fileWindows.first, "there's no file window")
        defer {
            app.closeWindow(file)
        }
        let session = try present(file.model.session, "the file's session isn't open")
        let summaries = await session.rows(await session.rowIDs().ids)
        let socket = try present(summaries.first { $0.isWebSocket }, "Mac 1.0.reqly has no WebSocket")
        let details = file.details
        file.list.select(id: socket.id)
        try await until("the WebSocket's details") { details.summary?.id == socket.id }
        try FakeInput.press("Control_L", "6", in: file.window)
        try await until("its messages, on the Messages page") {
            details.messagesPage?.id == socket.id && details.messagesPage?.isLoaded == true
                && details.messagesPage.map { gtk_widget_get_mapped($0.list) != 0 } == true
        }
        let page = try present(details.messagesPage, "there's no Messages page")
        await settle(file.window)
        let expected = [
            #"Sent text, {"subscribe":"Lisbon"}"#, #"Received text, {"sky":"clear"}"#,
            "Received close, 1000 Normal · bye",
        ]
        try require(page.shownRows == expected, "the rows say \(page.shownRows)")
        let places = ["1 of 3", "2 of 3", "3 of 3"]
        try require(page.shownPlaces == places, "the rows' places are \(page.shownPlaces)")
        let count = string(gtk_label_get_text(cast(page.count))) ?? ""
        try require(
            count == "3" && gtk_widget_get_visible(page.tools) != 0 && page.reads == [0],
            "the count says “\(count)”, the tools show: \(gtk_widget_get_visible(page.tools) != 0), reads "
                + "\(page.reads)")
        note("Mac 1.0.reqly's \(socket.path): 3 messages in one read, rows “\(expected.joined(separator: "”, “"))”")

        // As screen readers hear the page.
        let tree = try await AccessibilityTree.read(depth: 50, children: 40)
        let own = tree.subtree { $0.role == "frame" && $0.name == "Mac 1.0.reqly" }
        let heard = ["Messages, 3", "Filter messages", "Direction", "All", "Sent", "Received"] + expected
        let missing = heard.filter { name in !own.contains { $0.name == name } }
        try require(missing.isEmpty, "AT-SPI doesn't read \(missing) on the Messages page")
        let list = own.first { $0.name == "Messages" && $0.role == "list" }
        try require(list?.children == 3, "AT-SPI reads the list as \(list?.line ?? "nothing")")
        // Each row says its place, as GTK hands screen readers only the rows it has made: OK-8.
        // GTK 4.14 gives screen readers the list more than once, at the same place in the tree.
        var rowsRead = Set<String>()
        let described = own.filter { $0.role == "list item" && expected.contains($0.name) }
            .filter { rowsRead.insert($0.name).inserted }.map(\.description)
        try require(described == places, "AT-SPI reads the rows' places as \(described)")
        // The list says how many rows it has, rather than Orca counting those GTK has made, from
        // GTK 4.22, which hands screen readers the count: OK-8.
        let size = list?.attributes["setsize"]
        try require(
            page.setSize == 3 && (LibraryVersion.gtk < LibraryVersion(major: 4, minor: 22) || size == "3"),
            "the list says it has \(page.setSize.map(String.init) ?? "no") rows, AT-SPI \(size ?? "none")")
        note(
            "AT-SPI: “Messages, 3”, the filter, the Direction group and its buttons, the list's 3 rows by their words, "
                + "each with its place, “1 of 3”, the list's set size \(size ?? "none")")

        // The direction and the filter.
        page.show(direction: .sent)
        try require(page.shown == [0], "Sent shows messages \(page.shown)")
        page.show(direction: .received)
        try require(page.shown == [1, 2], "Received shows messages \(page.shown)")
        try await until("the received rows to say their places among the 2", seconds: 5) {
            page.shownPlaces == ["1 of 2", "2 of 2"]
        }
        try require(page.setSize == 2, "with Received chosen, the list says it has \(page.setSize ?? 0) rows")
        page.show(direction: .all)
        // The field says it changed a moment after the typing stops, as GTK's search fields do.
        page.setFilter("SKY")
        try await until("“SKY” to show the second message", seconds: 5) { page.shown == [1] }
        let said = try await AccessibilityTree.events(["object:announcement"], seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            page.setFilter("snow")
            try? await Task.sleep(for: .milliseconds(1000))
        }
        let none = string(gtk_label_get_text(cast(page.note))) ?? ""
        try require(
            page.currentState == .noneMatch && none == "No messages match." && gtk_widget_get_mapped(page.note) != 0,
            "“snow” shows \(page.shown), saying “\(none)”")
        try require(
            said.contains { $0.detail == "No messages match." },
            "screen readers didn't hear “No messages match.”: \(said.map { $0.detail ?? "" })")
        page.setFilter("")
        try await until("every message, with no filter", seconds: 5) { page.shown == [0, 1, 2] }
        note("filter: Sent shows 1, Received 2, “SKY” 1, “snow” none, and “No messages match.” is heard")

        // A message chosen: its line, and its body as a tree, whose rows say how deep they are.
        page.choose(0)
        try await until("the first message's body") { page.body?.body != nil }
        let body = try present(page.body, "the chosen message has no body")
        let line = string(gtk_label_get_text(cast(page.detailLine))) ?? ""
        try require(line.hasPrefix("Message 1 · Sent · Text · "), "the chosen message's line is “\(line)”")
        try require(gtk_widget_get_visible(page.keptLine) == 0, "the whole message says Reqly kept part of it")
        body.show(mode: .tree)
        let treeView = try present(body.views[.tree] as? TreeView, "the message shows no tree")
        try require(
            treeView.firstRows(2) == ["Message, 1 key, object", #"  subscribe, "Lisbon", string"#],
            "the message's tree says \(treeView.firstRows(2))")
        try await checkTreeLevel(treeView, in: file.window)
        let pictures = try await picturesInBothStyles(of: file.window, settling: file.window, "messages-saved")
        note("chosen: “\(line)”, its tree with “Message” at its root; pictures: \(pictures)")
        page.choose(2)
        try await until("the close message's body") { page.body?.body != nil && page.chosen == 2 }
        let closeLine = string(gtk_label_get_text(cast(page.detailLine))) ?? ""
        try require(closeLine.hasPrefix("Message 3 · Received · Close · "), "the close's line is “\(closeLine)”")

        // Copy Message, from the row's menu and with Ctrl+C.
        try await focusRow(1, of: page)
        try FakeInput.press("Menu", in: file.window)
        try await until("the row's menu", seconds: 5) { page.isMenuOpen }
        _ = gtk_widget_activate_action_variant(page.list, "messages.copy", nil)
        try await until("Copy Message to copy its text", seconds: 5) { Self.copiedText() == #"{"sky":"clear"}"# }
        page.closeMenu()
        try await until("the menu to close", seconds: 5) { !page.isMenuOpen }
        try await focusRow(0, of: page)
        try FakeInput.press("Control_L", "c", in: file.window)
        try await until("Ctrl+C to copy the first message", seconds: 5) {
            Self.copiedText() == #"{"subscribe":"Lisbon"}"#
        }
        try require(DetailsBlocks.lastToastWords == "Copied", "copying said “\(DetailsBlocks.lastToastWords ?? "")”")
        note("Copy Message in the Menu key's menu copies the second message's text, Ctrl+C the first's; “Copied”")
        details.show(page: .overview)
        await settle(file.window)
    }

    /// The tree's row with the keyboard's focus is a tree item that says its words and how deep
    /// it is, as screen readers hear it: Step 4's B4. GTK says how deep from 4.15.1, and its
    /// description before, but not both, which Orca said twice: F-C6.
    private func checkTreeLevel(_ tree: TreeView, in window: Widget) async throws {
        tree.choose(at: 1)
        gtk_widget_grab_focus(tree.list)
        gtk_list_view_scroll_to(cast(tree.list), 1, GTK_LIST_SCROLL_FOCUS, nil)
        try await until("the subscribe row to have the focus", seconds: 5) { tree.focusedNode == tree.node(at: 1) }
        await settle(window)
        let read = try await AccessibilityTree.read(depth: 60, children: 40)
        let focused = read.nodes.first { $0.has("focused") }
        let level = focused?.attributes["level"]
        let says =
            TreeView.describesLevel ? focused?.description == "Level 2" : level == "2" && focused?.description == ""
        try require(
            focused?.role == "tree item" && focused?.name == #"subscribe, "Lisbon", string"# && says,
            "the row with the focus reads as \(focused?.line ?? "nothing"), its level \(level ?? "none")")
        note(
            "B4: the focused tree row is a \(focused?.role ?? "") “\(focused?.name ?? "")”, “\(focused?.description ?? "")”, "
                + "its level \(level ?? "none")")
    }

    /// Gives the keyboard's focus to the row of message `number`.
    private func focusRow(_ number: Int, of page: MessagesPage) async throws {
        guard let place = page.shown.firstIndex(of: number) else { throw Failure("message \(number) doesn't show") }
        gtk_widget_grab_focus(page.list)
        gtk_list_view_scroll_to(cast(page.list), UInt32(place), GTK_LIST_SCROLL_FOCUS, nil)
        try await until("message \(number)'s row to have the focus", seconds: 5) { page.focusedMessage == number }
    }

    /// The text Reqly last put on the clipboard.
    private static func copiedText() -> String? {
        guard let display = gdk_display_get_default(),
            let content = gdk_clipboard_get_content(gdk_display_get_clipboard(display))
        else { return nil }
        var value = GValue()
        g_value_init(&value, g_type_from_name("gchararray"))
        defer { g_value_unset(&value) }
        guard gdk_content_provider_get_value(content, &value, nil) != 0 else { return nil }
        return string(g_value_get_string(&value))
    }

    // MARK: - Live

    private func checkLiveMessages() async throws {
        let session = try await emptyTheList()
        let traffic = try await startTraffic()
        defer { traffic.server.stop() }
        let details = window.details

        // A WebSocket that's open, with no messages yet, then each one read as it comes.
        let quiet = try await OpenWebSocket.open(traffic.server.url(.webSocket, "quiet"), through: traffic.port)
        defer { quiet.drop() }
        let first = try await newWebSocket(in: session, after: [])
        window.list.select(id: first)
        try await until("the open WebSocket's details") { details.summary?.id == first }
        details.show(page: .messages)
        try await until("the Messages page to say there are none yet") {
            details.messagesPage?.id == first && details.messagesPage?.currentState == .noneYet
        }
        let page = try present(details.messagesPage, "there's no Messages page")
        let none = string(gtk_label_get_text(cast(page.note))) ?? ""
        try require(none == "No messages yet." && gtk_widget_get_visible(page.tools) == 0, "it says “\(none)”")
        let echo = try await quiet.send("Rain tomorrow?")
        try require(echo == "Echo: Rain tomorrow?", "the server echoed “\(echo)”")
        try await until("the two messages", seconds: 10) { page.messages.count == 2 }
        _ = try await quiet.send("Wind?")
        try await until("the four messages", seconds: 10) { page.messages.count == 4 }
        await settle()
        let rows = page.shownRows
        try require(
            rows == [
                "Sent text, Rain tomorrow?", "Received text, Echo: Rain tomorrow?", "Sent text, Wind?",
                "Received text, Echo: Wind?",
            ], "the live rows say \(rows)")
        // Each read starts where the one before ended: once there are some, only new ones are read.
        let reads = page.reads
        let onlyNew = zip(reads, reads.dropFirst()).allSatisfy { $0 < $1 || ($0 == 0 && $1 == 0) }
        try require(onlyNew && reads.last ?? 0 >= 2, "the page read from \(reads)")
        note("live: “No messages yet.”, then each message as it came, read from \(reads)")
        try await checkLivePlaces(page, quiet)
        try await checkToolsOverABigMessage(page, quiet)
        let late = try await checkMessageDuringARead(in: session, traffic: traffic, after: [first])

        // One that closed with none.
        let silent = try await OpenWebSocket.open(traffic.server.url(.webSocket, "quiet"), through: traffic.port)
        let second = try await newWebSocket(in: session, after: [first, late])
        silent.drop()
        try await waitUntilFinished(second, in: session)
        window.list.select(id: second)
        try await until("the closed WebSocket's Messages page") {
            details.messagesPage?.id == second && details.messagesPage?.currentState == .noneCarried
        }
        let carried = details.messagesPage.flatMap { string(gtk_label_get_text(cast($0.note))) } ?? ""
        try require(carried == "The connection didn't carry any messages.", "it says “\(carried)”")
        note("a WebSocket that closed with none: “\(carried)”")

        // A binary message's hex, in the narrowest details: its lines fit.
        let greeting = try await OpenWebSocket.open(traffic.server.url(.webSocket), through: traffic.port)
        defer { greeting.drop() }
        _ = try await greeting.receive(2)
        let third = try await newWebSocket(in: session, after: [first, late, second])
        window.list.select(id: third)
        try await until("the greeting's two messages") {
            details.messagesPage?.id == third && details.messagesPage?.messages.count == 2
        }
        let greeted = try present(details.messagesPage, "there's no Messages page")
        greeted.choose(1)
        try await until("the binary message's hex") { greeted.body?.views[.hex] is HexView }
        let hex = try present(greeted.body?.views[.hex] as? HexView, "the binary message shows no hex")
        let width = gtk_widget_get_width(window.window)
        // A frame between each change, as libadwaita 1.5 warns of a gizmo it draws with no size
        // when the window narrows and the details push over the list in one.
        try await resizeWindow(window.window, to: 360)
        await settle()
        adw_navigation_split_view_set_show_content(window.inner, 1)
        await settle()
        try await until("the details over the list, its hex fitting", seconds: 10) {
            gtk_widget_get_mapped(hex.list) != 0 && hex.linesFit && !hex.isReading
        }
        await settle()
        let lines = hex.shownLines
        try require(lines.first?.hasPrefix("000000  00 01 FE FF") == true, "the binary message's hex is \(lines)")
        let narrow = try await picturesInBothStyles(of: window.window, settling: window.window, "messages-live-360")
        note(
            "L-1: at 360 px, the binary message's hex has \(hex.perLine) bytes a line, \(hex.lineWidth(hex.perLine)) "
                + "px, which fit; pictures: \(narrow)")
        try await checkNarrowRows(greeted)
        adw_navigation_split_view_set_show_content(window.inner, 0)
        await settle()
        try await resizeWindow(window.window, to: width)
        await settle()
        details.show(page: .overview)
        greeting.drop()
        quiet.drop()
        try await stopTraffic()
        _ = try await emptyTheList()
    }

    /// The rows at 360 pixels with the text 1.25 times its size: the kind goes, the offset shows
    /// whole, and the start keeps at least its narrowest; at the text's own size, wider, the kind
    /// is back once there's room for it.
    private func checkNarrowRows(_ page: MessagesPage) async throws {
        try await resizeWindow(window.window, to: 360, text: 1.25)
        await settle(window.window)
        try await until("the rows laid out at text 1.25", seconds: 5) { !page.shownRowWidgets.isEmpty }
        await settle(window.window)
        var said: [String] = []
        for row in page.shownRowWidgets {
            var parts: [Widget] = []
            var child = gtk_widget_get_first_child(row)
            while let widget = child {
                parts.append(widget)
                child = gtk_widget_get_next_sibling(widget)
            }
            guard parts.count == 5 else { throw Failure("a row has \(parts.count) parts") }
            var least: Int32 = 0
            var whole: Int32 = 0
            gtk_widget_measure(parts[4], GTK_ORIENTATION_HORIZONTAL, -1, nil, &whole, nil, nil)
            gtk_widget_measure(parts[2], GTK_ORIENTATION_HORIZONTAL, -1, &least, nil, nil, nil)
            let offset = gtk_widget_get_width(parts[4])
            let start = gtk_widget_get_width(parts[2])
            try require(
                !MessageRowLayout.showsKind(row) && offset >= whole && start >= least,
                "at 360 px and text 1.25, a row shows its kind: \(MessageRowLayout.showsKind(row)), its offset "
                    + "\(offset) of \(whole) px, its start \(start) (narrowest \(least))")
            said.append("start \(start) px, offset \(offset) px")
        }
        let pictures = try await picturesInBothStyles(
            of: window.window, settling: window.window, "messages-live-360-text-1.25")
        note("360 px, text 1.25: no kind, offsets whole (\(said.joined(separator: "; "))); pictures: \(pictures)")
        try await resizeWindow(window.window, to: 360)
        await settle(window.window)
    }

    /// The live rows' places, as messages come: the rows there before say theirs among more, but
    /// the row with the keyboard's focus, which keeps its own until the focus leaves it, as Orca
    /// would say the row again at each change.
    private func checkLivePlaces(_ page: MessagesPage, _ socket: OpenWebSocket) async throws {
        try await until("the 4 rows to say their places among 4", seconds: 5) {
            page.shownPlaces == ["1 of 4", "2 of 4", "3 of 4", "4 of 4"]
        }
        let before = focusWidget
        // Folded under the list, as they are at this width, the details show over it, as a click
        // on the request's row shows them, for the focus to stay in them.
        let wasFolded =
            adw_navigation_split_view_get_collapsed(window.inner) != 0
            && adw_navigation_split_view_get_show_content(window.inner) == 0
        if wasFolded {
            adw_navigation_split_view_set_show_content(window.inner, 1)
            await settle()
        }
        try await focusRow(0, of: page)
        _ = try await socket.send("Calm?")
        try await until("the six messages", seconds: 10) { page.messages.count == 6 }
        let others = (2...6).map { "\($0) of 6" }
        try await until("the other rows to say their places among 6", seconds: 5) {
            Array(page.shownPlaces.dropFirst()) == others
        }
        try require(
            page.shownPlaces.first == "1 of 4", "the focused row's place became \(page.shownPlaces.first ?? "")")
        try require(page.setSize == 6, "with six messages, the list says it has \(page.setSize ?? 0) rows")
        gtk_widget_grab_focus(page.filterEntry)
        try await until("the row the focus left to say its place among 6", seconds: 5) {
            page.shownPlaces == ["1 of 6"] + others
        }
        // The details folded again, and the focus back where it was, for the parts after.
        if wasFolded {
            adw_navigation_split_view_set_show_content(window.inner, 0)
            await settle()
        }
        gtk_root_set_focus(cast(window.window), before)
        note("live places: “4 of 4”, then “6 of 6” as messages came, the focused row's “1 of 4” until the focus left")
    }

    /// A 64 KiB binary message chosen in the live window at 1280 pixels, where the details are
    /// narrow enough for the direction to go under the filter and the hex makes the page taller
    /// than the details, whose scroller then gives the page its smallest height: the filter and
    /// the direction keep the height of their two lines, the list under them, and GTK says
    /// nothing of it.
    private func checkToolsOverABigMessage(_ page: MessagesPage, _ socket: OpenWebSocket) async throws {
        let width = gtk_widget_get_width(window.window)
        try await resizeWindow(window.window, to: 1280)
        await settle(window.window)
        // Enough messages for the list to be as tall as it grows.
        let before = page.messages.count + 16
        for number in 1...8 {
            _ = try await socket.send("Gust \(number)")
        }
        try await until("the gusts and their echoes", seconds: 10) { page.messages.count == before }
        try await socket.send(binary: (0..<(64 << 10)).map { UInt8($0 & 0xFF) })
        try await until("the big message and its echo", seconds: 10) { page.messages.count == before + 2 }
        page.choose(before)
        try await until("the big message's hex", seconds: 10) {
            (page.body?.views[.hex] as? HexView).map { !$0.isReading && gtk_widget_get_mapped($0.list) != 0 } == true
        }
        await settle(window.window)
        var tools = graphene_rect_t()
        var states = graphene_rect_t()
        guard gtk_widget_compute_bounds(page.tools, page.widget, &tools) != 0,
            gtk_widget_compute_bounds(page.states, page.widget, &states) != 0
        else { throw Failure("the page's tools or list have no place") }
        var least: Int32 = 0
        gtk_widget_measure(page.tools, GTK_ORIENTATION_VERTICAL, Int32(tools.size.width), &least, nil, nil, nil)
        let pageHeight = gtk_widget_get_height(page.widget)
        let shown = gtk_widget_get_ancestor(page.widget, gtk_scrolled_window_get_type()).map(gtk_widget_get_height) ?? 0
        // The page given less than it would take, as the scroller gives a page taller than it.
        var wanted: Int32 = 0
        gtk_widget_measure(
            page.widget, GTK_ORIENTATION_VERTICAL, gtk_widget_get_width(page.widget), nil, &wanted, nil, nil)
        try require(wanted > pageHeight, "the page has the \(wanted) px it would take, in a scroller of \(shown)")
        try require(
            !WrapLine.isOneLine(page.tools) && Int32(tools.size.height) >= least
                && states.origin.y >= tools.origin.y + tools.size.height,
            "at 1280 px, the tools are \(Int(tools.size.width)) × \(Int(tools.size.height)) px at \(Int(tools.origin.y)), "
                + "needing \(least), the list at \(Int(states.origin.y))")
        let pictures = try await picturesInBothStyles(
            of: window.window, settling: window.window, "messages-live-1280-hex")
        note(
            "1280 px, a 64 KiB binary message chosen: the filter and the direction on two lines, "
                + "\(Int(tools.size.width)) × \(Int(tools.size.height)) px (needing \(least)), the list under them; "
                + "the page \(pageHeight) px tall of the \(wanted) it would take, in a scroller of \(shown); "
                + "pictures: \(pictures)")
        page.choose(0)
        try await resizeWindow(window.window, to: width)
        await settle(window.window)
    }

    /// A message that comes while the page's first read is under way, the read finding none:
    /// once it ends, the page reads again and shows the message and its echo, rather than "No
    /// messages yet." with the request saying there are 2. Gives the WebSocket's request.
    private func checkMessageDuringARead(
        in session: SessionHost, traffic: Traffic, after known: [ExchangeID]
    ) async throws -> ExchangeID {
        let details = window.details
        let socket = try await OpenWebSocket.open(traffic.server.url(.webSocket, "quiet"), through: traffic.port)
        defer { socket.drop() }
        let id = try await newWebSocket(in: session, after: known)
        let gate = MessagesPage.ReadGate()
        MessagesPage.readGate = gate
        defer {
            gate.isOpen = true
            MessagesPage.readGate = nil
        }
        window.list.select(id: id)
        try await until("the page's first read, held once the session answered") {
            details.messagesPage?.id == id && details.messagesPage?.isReading == true && gate.isWaiting
        }
        let page = try present(details.messagesPage, "there's no Messages page")
        _ = try await socket.send("Anyone there?")
        try await until("the request to say it has 2 messages", seconds: 10) {
            details.details?.exchange.messageCount == 2
        }
        try require(page.messages.isEmpty && page.isReading, "the held read already gave \(page.messages.count)")
        gate.isOpen = true
        MessagesPage.readGate = nil
        try await until("the page to read the 2 messages that came during its read", seconds: 10) {
            page.messages.count == 2 && !page.isReading
        }
        try require(page.reads == [0, 0] && page.currentState == .shown, "the page read from \(page.reads)")
        note("a message during a read that found none: read again, from \(page.reads), and both show")
        return id
    }

    /// The WebSocket that's newest in `session`, once one other than `known` shows.
    private func newWebSocket(in session: SessionHost, after known: [ExchangeID]) async throws -> ExchangeID {
        for _ in 0..<100 {
            let summaries = await session.rows(await session.rowIDs().ids)
            if let found = summaries.last(where: { $0.isWebSocket && !known.contains($0.id) }) {
                return found.id
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure("no new WebSocket came within 5 s")
    }

    /// Waits until `id`'s request has finished.
    private func waitUntilFinished(_ id: ExchangeID, in session: SessionHost) async throws {
        for _ in 0..<100 {
            if await session.rows([id]).first?.state.isFinished == true {
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure("the WebSocket didn't end within 5 s")
    }
}

/// A WebSocket through Reqly's proxy that stays open between a part's steps, as an app's does:
/// the upgrade, then each message sent and the answer read, on threads of their own, until it's
/// dropped, which closes the connection with no close message.
final class OpenWebSocket: @unchecked Sendable {
    private let wire: HTTPWire
    private let lock = NSLock()
    private var isOpen = true

    private init(wire: HTTPWire) {
        self.wire = wire
    }

    /// Opens the WebSocket at `url` through the proxy on `port`.
    static func open(_ url: String, through port: Int) async throws -> OpenWebSocket {
        try await onOwnThread { () -> Result<OpenWebSocket, any Error> in
            Result {
                let socket = try Loopback.connect(to: port)
                let wire = HTTPWire(socket)
                let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
                let authority = url.split(separator: "/", omittingEmptySubsequences: true).dropFirst().first ?? ""
                let head =
                    "GET \(url) HTTP/1.1\r\nHost: \(authority)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n"
                guard wire.write(Array(head.utf8)), let (start, _) = wire.head(),
                    start.split(separator: " ").dropFirst().first == "101"
                else {
                    close(socket)
                    throw Loopback.Failed(step: "the upgrade of \(url)")
                }
                return OpenWebSocket(wire: wire)
            }
        }.get()
    }

    /// The next `count` messages the server sends.
    func receive(_ count: Int) async throws -> [WebSocketFrame.Frame] {
        try await onOwnThread { () -> Result<[WebSocketFrame.Frame], any Error> in
            Result {
                try (0..<count).map { _ in
                    guard let frame = WebSocketFrame.read(from: self.wire) else {
                        throw Loopback.Failed(step: "a message from the WebSocket")
                    }
                    return frame
                }
            }
        }.get()
    }

    /// Sends `text`, masked as a client's is, and gives the text the server answers with.
    func send(_ text: String) async throws -> String {
        let sent = await onOwnThread { self.wire.write(WebSocketFrame.encode(.text, Array(text.utf8), masked: true)) }
        guard sent else { throw Loopback.Failed(step: "sending “\(text)”") }
        let answer = try await receive(1)
        return String(decoding: answer.first?.payload ?? [], as: UTF8.self)
    }

    /// Sends `bytes` as a binary message, masked as a client's is, and reads the server's echo.
    func send(binary bytes: [UInt8]) async throws {
        let sent = await onOwnThread { self.wire.write(WebSocketFrame.encode(.binary, bytes, masked: true)) }
        guard sent else { throw Loopback.Failed(step: "sending \(bytes.count) bytes") }
        _ = try await receive(1)
    }

    /// Closes the connection, with no close message, once.
    func drop() {
        lock.lock()
        defer { lock.unlock() }
        guard isOpen else { return }
        isOpen = false
        shutdown(wire.socket, Int32(SHUT_RDWR))
        close(wire.socket)
    }
}
