import CGtk
import CoreInterface
import GtkBinding
import Presentation
import ReqlyModel

/// The details pane: a request, the one selected in a window's list, or the one a composer sent,
/// in its session, on five pages, Overview, Request, Response, Raw and Timing, and a sixth,
/// Messages, for a WebSocket's, with their tabs in the pane's header bar, beside the details' menu,
/// and "No Request Selected" while there's none. When the pane is narrow, the tabs move under the
/// pages, as libadwaita's view switchers do. The window shows ``widget`` beside the list, or over
/// it when the window is narrow. While a breakpoint holds the request in the live session, the
/// paused editor takes the place of its heading, its tabs and its pages: see ``PausedEditing``.
///
/// Each page is one scroller, holding a clamp and a box, ``pages``, which the page's own file
/// fills, through ``contents``, and where a body goes as a ``BodyView``. ``heading`` sits under the
/// header bar, above the pages, with the request's method and path, its Pin, Color and Comment
/// buttons, its host and its status. The details' menu, ``menu``, has the same, and Decrypt. The
/// chosen page stays for the next request.
///
/// The pane reads the request's details as you choose it, and again whenever its row changes, as
/// a live request's does, or each half second it's live and nothing else read it, as for one no
/// row shows, but not when only its pin, color or comment does: those come from the session's
/// list, whose copy is the latest. A page is built as it shows, and again only when
/// what it shows changes, keeping where it was scrolled to, and the focus; as a live request
/// changes, the page with the focus in it waits until the focus leaves it, or the request ends.
@MainActor
final class DetailsPane {
    /// The pages, in their tabs' order. Messages is a WebSocket's only.
    enum Page: String, CaseIterable {
        case overview, request, response, messages, raw, timing

        /// The pages every request has, in their keys' order.
        static let always: [Page] = [.overview, .request, .response, .raw, .timing]

        /// Its key, with Ctrl: 1 to 5 for the pages every request has, in their tabs' order, and 6
        /// for Messages, as on the Mac, whether or not the request has messages.
        var key: Int { (Self.always + [.messages]).firstIndex(of: self)! + 1 }

        var title: String {
            switch self {
            case .overview: "Overview"
            case .request: "Request"
            case .response: "Response"
            case .messages: "Messages"
            case .raw: "Raw"
            case .timing: "Timing"
            }
        }

        /// Its tab's icon, beside its title: what went up, what came down, the text, the clock.
        var icon: String {
            switch self {
            case .overview: "dialog-information-symbolic"
            case .request: "go-up-symbolic"
            case .response: "go-down-symbolic"
            case .messages: "network-transmit-receive-symbolic"
            case .raw: "text-x-generic-symbolic"
            case .timing: "preferences-system-time-symbolic"
            }
        }
    }

    /// The pane, in a breakpoint bin, which moves the tabs under the pages when it's narrow.
    let widget: Widget
    let headerBar: Widget
    /// The tabs: libadwaita 1.7's inline view switcher, or the view switcher before it.
    let switcher: Widget
    /// The tabs under the pages, while the pane is narrow.
    let switcherBar: Widget
    let menuButton: Widget
    /// The details' menu, a GMenu: Pin, Color and Comment, and Decrypt or Stop Decrypting the
    /// request's host.
    let menu: OpaquePointer
    /// Under the header bar, above the pages: the request's method and path, its marks, its host
    /// and its status. Hidden while there's no request.
    let heading: Widget
    let headingView: DetailsHeadingView
    /// The pages' AdwViewStack.
    let stack: OpaquePointer
    /// Each page's box, in its clamp, in its scroller.
    let pages: [Page: Widget]
    /// What each page's box holds, under Overview's comment, built again as what it shows
    /// changes.
    let contents: [Page: Widget]
    /// Each page's scroller, named by its title for screen readers.
    let scrollers: [Page: Widget]
    /// Each page's AdwViewStackPage, by which Messages shows for a WebSocket's request only.
    private let stackPages: [Page: OpaquePointer]
    /// The paused editor's slot, which takes the pages' place while a breakpoint holds the request
    /// shown, and the editor in it.
    let pausedSlot: Widget
    private(set) var pausedEditor: (any PausedEditing)?
    /// The request whose paused editor had the keyboard's focus as it went on, until the next
    /// editor comes: its response's, when a breakpoint holds that too, takes the focus back.
    private var editorLeftWithFocus: ExchangeID?
    /// The request the pages show, or `nil` for none.
    private(set) var shown: ExchangeID?
    /// Its row, as the session's list last gave it, with the latest pin, color and comment.
    private(set) var summary: ExchangeSummary?
    /// Its details, once read.
    private(set) var details: ExchangeDetails?
    /// The pane's breakpoint: up to 550 sp wide, the tabs go under the pages.
    let narrow: OpaquePointer
    /// Overview's comment: its section, and the field you write in, which stay as the page is
    /// built again, so what you're writing does too.
    let commentSection: Widget
    let commentField: Widget
    /// The Request and Response pages' bodies, kept while the request shows.
    private(set) var bodies: [MessagePart: BodyView] = [:]
    /// The Messages page, as built for the request shown: see MessagesPage.swift.
    var messagesPage: MessagesPage?
    /// How many times the pane has read a request's details, which the self-check counts.
    private(set) var reads = 0
    let model: SessionModel
    /// The request's secrets you chose to show, which stay shown while it shows: each header, by
    /// its part and place; the cookies' values, by part; and the Raw page's.
    var shownHeaders: Set<String> = []
    var showsCookieValues: Set<MessagePart> = []
    var rawShowsSecrets = false
    /// "No Request Selected", or the pages.
    private let content: Widget
    private let none: Widget
    /// The details' actions, `details.<name>`, for the heading's buttons and the menu.
    let actions: OpaquePointer
    private let colorAction: OpaquePointer
    /// The Color button's menu, and the details' menu's Color submenu: None and the seven colors.
    private let colors: OpaquePointer
    /// The details' menu's sections: Pin, Color and Comment; and Decrypt, while the session
    /// decrypts. Their entries change in place, as GTK adds a submenu twice when it's put in
    /// again.
    private let marksMenu: OpaquePointer
    private let httpsMenu: OpaquePointer
    /// The Request menu's commands' actions, `details.<name>`, on while they work on the request.
    private var commands: [RequestCommand: OpaquePointer] = [:]
    /// One of the Request menu's commands, chosen in the details' menu, on the request shown.
    var onCommand: ((RequestCommand, ExchangeSummary) -> Void)?
    /// The page you chose, which shows for each request that has it.
    private var chosen = Page.overview
    private var isChoosing = false
    /// What each page showed when it was built, so a page that would show the same stays.
    private var built: [Page: AnyHashable] = [:]
    /// When each part's body is presented again, as it grows: one presentation at a time.
    private var asks: [MessagePart: BodyAsks] = [:]
    /// How long each presentation waits before it's asked for, none but in the self-check, which
    /// has a body grow faster than it's presented.
    var presentationDelay = Duration.zero
    /// The request Add Comment asked to write a comment on, while you write it.
    private var writing: ExchangeID?
    /// Whether the comment field takes the focus once the request's row is read, as Add Comment
    /// asked before it was.
    private var focusesComment = false
    /// The request the comment field's words are about, and whether it has the focus.
    private var commentOf: ExchangeID?
    private var isInComment = false
    /// Whether the focus left the comment field only as the tabs moved, or a breakpoint of the
    /// window's changed, to have it back once the pane shows what it holds again, so you're still
    /// writing.
    private var commentLeftAsTabsMoved = false
    /// The menu's entries as they read now, so each changes only when its words do.
    private var menuEntries = ["Pin Request", "Add Comment…", ""]
    /// Each request shown counts up, so a read for one that's gone is dropped. One read at a time,
    /// and another after it when the row changed meanwhile.
    private var generation = 0
    private var isReading = false
    private var readsAgain = false
    /// When the pane last read the request, and the timer that reads a live request again while
    /// nothing else has for a while.
    private var lastRead = 0
    private var liveTimer: UInt32?
    /// The page a live request changed on while the keyboard's focus was in it, which is built
    /// again once the focus leaves it.
    private var waiting: Page?
    /// How many times the tabs moved between the header bar and the bottom of the pages, so a wait
    /// for them to show ends once they move again.
    private var tabMoves = 0
    /// Give the focus back to the widget in the pane that had it, rather than a tab, as the tabs
    /// move, and to the one that had it, a tab too, as the window's own breakpoints change: see
    /// tabsMoved(), keepFocus(in:) and keepFocus(with:).
    private var keptFocus: [BreakpointFocus] = []
    /// What the pane hears from its session and HTTPS, until it goes, as a composer's does before
    /// the live session.
    private var listener: Int?
    private var observer: Int?
    private var httpsObserver: Int?
    /// Whether its window has closed, or its widgets have gone, as a composer's go with its window:
    /// what waited on the main loop for them does nothing.
    private var isGone = false

    init(model: SessionModel) {
        self.model = model
        DetailsStyles.install()
        stack = cast(adw_view_stack_new())
        var pages: [Page: Widget] = [:]
        var contents: [Page: Widget] = [:]
        var scrollers: [Page: Widget] = [:]
        var stackPages: [Page: OpaquePointer] = [:]
        for page in Page.allCases {
            let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 18)!
            gtk_widget_set_margin_top(box, 18)
            gtk_widget_set_margin_bottom(box, 18)
            gtk_widget_set_margin_start(box, 12)
            gtk_widget_set_margin_end(box, 12)
            let filled = gtk_box_new(GTK_ORIENTATION_VERTICAL, 18)!
            gtk_box_append(cast(box), filled)
            let clamp = adw_clamp_new()!
            adw_clamp_set_maximum_size(cast(clamp), 900)
            adw_clamp_set_child(cast(clamp), box)
            let scroller = DetailsBlocks.scroller(named: page.title)
            gtk_scrolled_window_set_child(cast(scroller), clamp)
            gtk_widget_set_vexpand(scroller, 1)
            stackPages[page] = adw_view_stack_add_titled_with_icon(
                stack, scroller, page.rawValue, page.title, page.icon)
            pages[page] = box
            contents[page] = filled
            scrollers[page] = scroller
        }
        self.pages = pages
        self.contents = contents
        self.scrollers = scrollers
        self.stackPages = stackPages
        // Messages shows once the request is a WebSocket's.
        adw_view_stack_page_set_visible(stackPages[.messages], 0)

        // libadwaita 1.7's inline switcher is a row of tabs, made for a header bar; the view
        // switcher before it is made for a window's own.
        typealias New = @convention(c) () -> Widget?
        typealias SetStack = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
        if LibraryVersion.adwaita(atLeast: 7), let new = Newer.lookup("adw_inline_view_switcher_new", as: New.self),
            let setStack = Newer.lookup("adw_inline_view_switcher_set_stack", as: SetStack.self), let made = new()
        {
            switcher = made
            setStack(raw(made), raw(stack))
        } else {
            switcher = adw_view_switcher_new()
            adw_view_switcher_set_stack(cast(switcher), stack)
            adw_view_switcher_set_policy(cast(switcher), ADW_VIEW_SWITCHER_POLICY_WIDE)
        }
        colors = g_menu_new()
        menu = g_menu_new()
        marksMenu = g_menu_new()
        httpsMenu = g_menu_new()
        menuButton = gtk_menu_button_new()
        gtk_menu_button_set_icon_name(cast(menuButton), "view-more-symbolic")
        gtk_widget_set_tooltip_text(menuButton, "More")
        setAccessibleLabel(menuButton, "More")
        gtk_menu_button_set_menu_model(cast(menuButton), cast(menu))
        // Add Rule brings the Rules window forward.
        ActivationToken.followKeys(inMenuOf: menuButton)
        // The tabs, or the pane's title while they're under the pages: both stay in the header
        // bar, and the breakpoint shows one. GTK 4.14 warns as a widget that screen readers have
        // read is put in place again, which the tabs would be each time the pane widens.
        let title = adw_window_title_new("Details", nil)!
        gtk_widget_set_visible(title, 0)
        let titles = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_box_append(cast(titles), title)
        gtk_box_append(cast(titles), switcher)
        headerBar = adw_header_bar_new()
        adw_header_bar_set_title_widget(cast(headerBar), titles)
        adw_header_bar_pack_end(cast(headerBar), menuButton)

        heading = gtk_box_new(GTK_ORIENTATION_VERTICAL, 4)
        gtk_widget_set_visible(heading, 0)
        headingView = DetailsHeadingView(heading, colors: colors)

        none = namedStatusPage("Details")
        adw_status_page_set_title(cast(none), "No Request Selected")
        adw_status_page_set_description(cast(none), "Select a request to see its details.")
        gtk_widget_add_css_class(none, "compact")
        pausedSlot = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        gtk_widget_set_vexpand(pausedSlot, 1)
        content = gtk_stack_new()
        gtk_stack_add_named(cast(content), none, "none")
        gtk_stack_add_named(cast(content), cast(stack), "pages")
        gtk_stack_add_named(cast(content), pausedSlot, "paused")

        switcherBar = adw_view_switcher_bar_new()
        adw_view_switcher_bar_set_stack(cast(switcherBar), stack)

        let toolbar = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(toolbar), headerBar)
        // In a clamp as the pages are, so the heading lines up with the cards under it.
        let headingClamp = adw_clamp_new()!
        adw_clamp_set_maximum_size(cast(headingClamp), 900)
        adw_clamp_set_child(cast(headingClamp), heading)
        adw_toolbar_view_add_top_bar(cast(toolbar), headingClamp)
        adw_toolbar_view_set_content(cast(toolbar), content)
        adw_toolbar_view_add_bottom_bar(cast(toolbar), switcherBar)
        widget = adw_breakpoint_bin_new()
        // The narrowest the details go, as on the Mac, and GNOME's shortest window.
        gtk_widget_set_size_request(widget, 320, 294)
        adw_breakpoint_bin_set_child(cast(widget), toolbar)

        // Five tabs, the details' menu and the window's buttons fit from about 515 pixels.
        let narrow = adw_breakpoint_new(adw_breakpoint_condition_parse("max-width: 550sp"))!
        let setters: [(Widget, String, Bool)] = [
            (switcherBar, "reveal", true), (switcher, "visible", false), (title, "visible", true),
        ]
        for (object, property, value) in setters {
            Value.bool(value).with { adw_breakpoint_add_setter(narrow, cast(object), property, $0) }
        }
        adw_breakpoint_bin_add_breakpoint(cast(widget), narrow)
        self.narrow = narrow

        // Overview's comment, over what the page holds, shown once there's a comment or while you
        // write one.
        commentField = gtk_entry_new()
        gtk_entry_set_placeholder_text(cast(commentField), "Add a comment")
        setAccessibleLabel(commentField, "Comment")
        commentSection = DetailsBlocks.section("Comment", content: [commentField])
        g_object_ref_sink(raw(commentSection))
        gtk_widget_set_visible(commentSection, 0)
        gtk_box_prepend(cast(pages[.overview]), commentSection)

        actions = cast(g_simple_action_group_new())
        let stringType = g_variant_type_new("s")
        colorAction = g_simple_action_new_stateful("color", stringType, g_variant_new_string("none"))
        g_variant_type_free(stringType)
        gtk_widget_insert_action_group(widget, "details", cast(actions))
        addActions()
        makeMenus()

        connect(stack, "notify::visible-child-name") { [weak self] in self?.pageChanged() }
        connect(commentField, "activate") { [weak self] in self?.commentEntered() }
        let focus = gtk_event_controller_focus_new()!
        connect(focus, "enter") { [weak self] in self?.isInComment = true }
        connect(focus, "leave") { [weak self] in self?.commentLeft() }
        gtk_widget_add_controller(commentField, focus)
        for tabs in [switcher, switcherBar] {
            focusTabOnClick(tabs)
        }
        // The tabs move as the breakpoint's setters show and hide them.
        connect(switcher, "notify::visible") { [weak self] in self?.tabsMoved() }
        connect(switcherBar, "notify::reveal") { [weak self] in self?.tabsMoved() }
        // A focus on a tab goes to the tab that shows, as the tabs move: see tabsMoved().
        keepFocus(through: widget) { [weak self] focus in
            guard let self else { return false }
            return !Self.isInside(focus, switcher) && !Self.isInside(focus, switcherBar)
        }
        listener = model.listen { [weak self] event in
            guard let self, let shown, case .rows(_, _, _, let steps) = event else { return }
            // A live request changes as it goes, and one a filter hides sends no change.
            if steps.contains(where: { Self.step($0, mentions: shown) }) || summary?.state.isFinished == false {
                read()
            }
        }
        // The app's changes, such as a request a breakpoint holds or lets go.
        observer = model.observe { [weak self] in self?.showPaused() }
        httpsObserver = model.https.observe { [weak self] in self?.httpsChanged() }
        // Its window gone, it hears nothing more, nor reads the request again, though the session
        // lives on, as the live one does after a composer, or a file's while it closes.
        connect(widget, "destroy") { [weak self] in self?.windowClosed() }
        show(nil)
    }

    isolated deinit {
        stopHearing()
        // The menus, buttons, page and widget hold what they show, so the pane's own go.
        for object in [menu, colors, marksMenu, httpsMenu, colorAction, actions] {
            g_object_unref(raw(object))
        }
        g_object_unref(raw(commentSection))
    }

    /// Its window has closed: it hears its session and HTTPS no more, nor reads the request again,
    /// as its widgets go with the window.
    func windowClosed() {
        isGone = true
        stopHearing()
        if let liveTimer {
            g_source_remove(liveTimer)
            self.liveTimer = nil
        }
    }

    /// Stops hearing the session's events and changes, and HTTPS's.
    private func stopHearing() {
        if let listener {
            model.stopListening(listener)
        }
        if let observer {
            model.stopObserving(observer)
        }
        if let httpsObserver {
            model.https.stopObserving(httpsObserver)
        }
        (listener, observer, httpsObserver) = (nil, nil, nil)
    }

    /// The page that shows, or shows once there's a request: the one you chose.
    var page: Page { chosen }

    /// Chooses `page`, which shows for each request that has it.
    func show(page: Page) {
        chosen = page
        showChosenPage()
    }

    /// Whether the request shown has `page`: Messages is a WebSocket's only.
    func has(_ page: Page) -> Bool {
        page != .messages || summary?.isWebSocket == true
    }

    /// Messages' tab shows while the request is a WebSocket's, and the page you chose shows when
    /// the request has it, or else Overview, as on the Mac, while it stays chosen for the next.
    private func showChosenPage() {
        isChoosing = true
        defer { isChoosing = false }
        adw_view_stack_page_set_visible(stackPages[.messages], cBool(has(.messages)))
        adw_view_stack_set_visible_child_name(stack, (has(chosen) ? chosen : .overview).rawValue)
    }

    /// Whether `page` shows what it holds for the request shown, once its details are read.
    func isBuilt(_ page: Page) -> Bool {
        built[page] != nil && shown != nil && details?.exchange.id == shown
    }

    /// Shows `id`'s request, or "No Request Selected" for `nil`. A comment you were writing is
    /// saved first, on the request it was about.
    func show(_ id: ExchangeID?) {
        if id == shown, id != nil {
            return
        }
        saveComment()
        shown = id
        generation += 1
        if let liveTimer {
            g_source_remove(liveTimer)
            self.liveTimer = nil
        }
        summary = nil
        details = nil
        built = [:]
        waiting = nil
        asks = [:]
        shownHeaders = []
        showsCookieValues = []
        rawShowsSecrets = false
        writing = nil
        focusesComment = false
        commentOf = nil
        editorLeftWithFocus = nil
        // The bodies' views go while their widgets are still there, which go with the pages'.
        let leaving = bodies.values.map(\.widget)
        for widget in leaving {
            g_object_ref(raw(widget))
        }
        bodies = [:]
        messagesPage = nil
        gtk_widget_set_visible(commentSection, 0)
        gtk_widget_set_visible(heading, 0)
        gtk_widget_set_sensitive(menuButton, cBool(id != nil))
        showChosenPage()
        // The paused editor takes the pages' place before they empty, so a focus in them goes to
        // it, rather than going with what they held.
        showPaused()
        for box in contents.values {
            DetailsBlocks.empty(box)
        }
        for widget in leaving {
            g_object_unref(raw(widget))
        }
        updateActions()
        if id != nil {
            read()
        }
    }

    // MARK: - The paused editor

    /// Whether the paused editor shows in the pages' place.
    var showsPausedEditor: Bool { pausedEditor != nil }

    /// While a breakpoint holds the request shown, in the live session, its paused editor takes the
    /// place of the heading, the tabs and the pages, as on the Mac, and goes once the request goes
    /// on, or once the pane shows another, held or not. Otherwise the pages show, or "No Request
    /// Selected".
    ///
    /// The keyboard's focus stays where you are unless it was in what goes. A focus in the pages,
    /// the heading, the tabs or the editor before goes to the new editor, and the focus an editor
    /// had as its request went on goes to the page's tab, then to its response's editor if a
    /// breakpoint holds that too, unless you've moved it out of the pane meanwhile. It moves before
    /// what had it hides, as GTK gives a focus that hides with its widget to the window's first
    /// widget a frame later, such as the sidebar's Main Menu.
    private func showPaused() {
        let isHeld = shown.map { id in model.isLive && model.app.paused.contains { $0.id == id } } ?? false
        let focus = gtk_widget_get_root(widget).flatMap { gtk_root_get_focus($0) }
        // Held while the editor it may be in goes, which would free it, as it's asked about after.
        if let focus {
            g_object_ref(raw(focus))
        }
        defer {
            if let focus {
                g_object_unref(raw(focus))
            }
        }
        let goes = [content, heading, switcher, switcherBar]
        let wasInWhatGoes = focus.map { focus in goes.contains { Self.isInside(focus, $0) } } ?? false
        var hadEditorsFocus = false
        // The editor that goes is taken away last, once the focus has left it: GTK forgets a focus
        // taken away with its widget only in the widget's parent, so the pages' stack would keep
        // the editor's slot as where its focus is, and Tab would pass the pages by.
        var leaving: (any PausedEditing)?
        if let editor = pausedEditor, !isHeld || editor.id != shown {
            hadEditorsFocus = focus.map { gtk_widget_is_ancestor($0, editor.widget) != 0 } ?? false
            pausedEditor = nil
            leaving = editor
        }
        var made = false
        let comesBack: (Widget) -> Bool = { [weak self] in self?.focusComesBack(to: $0) == true }
        if isHeld, pausedEditor == nil, let id = shown,
            let editor = makePausedEditor(for: id, focusComesBack: comesBack)
        {
            pausedEditor = editor
            gtk_box_append(cast(pausedSlot), editor.widget)
            made = true
        }
        let pagesView: Widget = cast(stack)
        let showing: Widget = pausedEditor != nil ? pausedSlot : shown == nil ? none : pagesView
        let showsPages = shown != nil && pausedEditor == nil
        if showsPages {
            showPagesBars(true)
        }
        let hasTabsFocus = hadEditorsFocus && !made && focusTab()
        // GtkStack gives a focus still in the editor to the widget the pages last had it on, or to
        // their first, if no tab shows yet to take it.
        gtk_stack_set_visible_child(cast(content), showing)
        if made, let editor = pausedEditor {
            // A focus still in the pane follows it, and so does none, or one on a widget that has
            // left the window.
            let isStillHere = focus.map { Self.isInside($0, widget) || gtk_widget_get_root($0) == nil } ?? true
            if wasInWhatGoes || (editorLeftWithFocus == editor.id && isStillHere) {
                focusPausedEditor(editor.id)
            }
            editorLeftWithFocus = nil
        } else if hadEditorsFocus {
            // Or More, so it stays in the pane rather than going to the window's first widget a
            // frame later.
            let now = gtk_widget_get_root(widget).flatMap { gtk_root_get_focus($0) }
            if !hasTabsFocus, let leaving, now.map({ gtk_widget_is_ancestor($0, leaving.widget) != 0 }) ?? true {
                gtk_widget_grab_focus(menuButton)
            }
            editorLeftWithFocus = shown
        }
        if let leaving {
            gtk_box_remove(cast(pausedSlot), leaving.widget)
        }
        if !showsPages {
            showPagesBars(false)
        }
    }

    /// Whether `widget` is `ancestor` or inside it.
    private static func isInside(_ widget: Widget, _ ancestor: Widget) -> Bool {
        widget == ancestor || gtk_widget_is_ancestor(widget, ancestor) != 0
    }

    /// Shows the tabs, in the header bar or under the pages, and the heading, while the pages
    /// show, or hides them, while the paused editor or "No Request Selected" takes their place.
    private func showPagesBars(_ shows: Bool) {
        adw_header_bar_set_show_title(cast(headerBar), cBool(shows))
        gtk_widget_set_visible(switcherBar, cBool(shows))
        gtk_widget_set_visible(heading, cBool(shows && details != nil && summary != nil))
    }

    /// Gives the keyboard's focus to the paused editor of `id`, once it shows, as when you asked to
    /// see the request held, unless the focus is in it already, and says whether it's there.
    @discardableResult
    func focusPausedEditor(_ id: ExchangeID) -> Bool {
        guard let editor = pausedEditor, editor.id == id, shown == id, gtk_widget_get_mapped(editor.widget) != 0 else {
            return false
        }
        if let focus = gtk_widget_get_root(widget).flatMap({ gtk_root_get_focus($0) }),
            focus == editor.widget || gtk_widget_is_ancestor(focus, editor.widget) != 0
        {
            return true
        }
        // GtkStack moves a focus that was in the pages into the editor by itself, and a second
        // move would go on to the editor's next widget.
        return gtk_widget_child_focus(editor.widget, GTK_DIR_TAB_FORWARD) != 0
    }

    // MARK: - Reading the request

    /// Reads the request's row, and its details when anything but its pin, color or comment has
    /// changed since, then shows them.
    private func read() {
        guard let id = shown, let session = model.session, !isGone else { return }
        guard !isReading else {
            readsAgain = true
            return
        }
        isReading = true
        readsAgain = false
        lastRead = monotonicMicroseconds()
        let generation = generation
        let before = details == nil ? nil : summary
        Task { [weak self] in
            let summary = await session.rows([id]).first
            var read: ExchangeDetails?
            if let summary, summary.differsInDetails(from: before) {
                self?.reads += 1
                read = try? await session.details(id)
            }
            guard let self else { return }
            isReading = false
            if generation == self.generation, let summary, !isGone {
                apply(summary, read)
            }
            if readsAgain || generation != self.generation {
                self.read()
            }
        }
    }

    /// Shows the request's latest row, and its details, when they were read again.
    private func apply(_ summary: ExchangeSummary, _ read: ExchangeDetails?) {
        self.summary = summary
        if let read {
            details = read
        }
        followLive()
        guard let details else { return }
        headingView.show(
            DetailsHeading(summary, reason: details.exchange.response?.reason, grpc: details.grpc),
            annotation: summary.annotation)
        gtk_widget_set_visible(heading, cBool(pausedEditor == nil))
        showChosenPage()
        showComment()
        if focusesComment {
            focusesComment = false
            focusComment()
        }
        updateActions()
        refresh(visiblePage, waitsForFocus: true)
    }

    /// While the request is live, it's read again each half second nothing else has read it, as
    /// rows events say nothing of one no row shows, such as one the sidebar's scope or a search
    /// hides.
    private func followLive() {
        let isLive = summary?.state.isFinished == false
        if !isLive, let liveTimer {
            g_source_remove(liveTimer)
            self.liveTimer = nil
        }
        guard isLive, liveTimer == nil else { return }
        liveTimer = timeout(500) { [weak self] in
            guard let self else { return false }
            if monotonicMicroseconds() - lastRead >= 450_000 {
                read()
            }
            return true
        }
    }

    /// Whether a rows event's step is about `id`'s row.
    private static func step(_ step: RowStep, mentions id: ExchangeID) -> Bool {
        switch step {
        case .changed(let ids), .reset(let ids): ids.contains(id)
        case .inserted(let rows): rows.contains { $0.id == id }
        case .removed: false
        }
    }

    // MARK: - The pages

    /// The page that shows.
    private var visiblePage: Page {
        Page(rawValue: string(adw_view_stack_get_visible_child_name(stack)) ?? "") ?? .overview
    }

    /// You chose a tab, or a shortcut did.
    private func pageChanged() {
        if !isChoosing {
            chosen = visiblePage
        }
        refresh(visiblePage)
    }

    /// Builds `page` again if what it would show has changed since it was built. When it
    /// `waitsForFocus`, as for a live request that changed as it goes, the page with the keyboard's
    /// focus in it waits until the focus leaves it, or the request ends: built again, the widget
    /// that had the focus would go, and screen readers would say the one in its place each time.
    func refresh(_ page: Page, waitsForFocus: Bool = false) {
        guard let details, summary != nil, details.exchange.id == shown else { return }
        switch page {
        case .overview: rebuild(page, showing: overviewContent(details), buildOverview, waitsForFocus)
        case .request: rebuild(page, showing: messageContent(details, .request), buildMessage, waitsForFocus)
        case .response: rebuild(page, showing: messageContent(details, .response), buildMessage, waitsForFocus)
        case .messages: rebuild(page, showing: messagesContent(details), buildMessages, waitsForFocus)
        case .raw: rebuild(page, showing: rawContent(details), buildRaw, waitsForFocus)
        case .timing: rebuild(page, showing: timingContent(details), buildTiming, waitsForFocus)
        }
    }

    /// The keyboard's focus moved, as the window hears: a page that waited for it to leave is built
    /// now, and a message's row it left says its place. GTK and libadwaita move the focus out of the
    /// pane for a frame as the tabs move, or a breakpoint of the window's changes, and a page whose
    /// widget has it again then still waits.
    func focusMoved() {
        messagesPage?.focusMoved()
        guard let page = waiting else { return }
        guard page == visiblePage, let box = contents[page] else {
            // Another page shows, which is built as it shows.
            waiting = nil
            return
        }
        let focus = gtk_widget_get_root(widget).flatMap { gtk_root_get_focus($0) }
        guard focus.map({ gtk_widget_is_ancestor($0, box) == 0 }) ?? true, !focusComesBack(to: box)
        else { return }
        waiting = nil
        refresh(page)
    }

    /// Builds `page` with `build` from `what`, unless it showed `what` already, or unless it
    /// `waitsForFocus` while the live request it shows has the keyboard's focus in it, or will have
    /// it again once the pane shows what it holds as the tabs move, or as a breakpoint of the
    /// window's changes. Built again for the same request, the page stays where it was scrolled
    /// to, and the widget in the place of the one that had the focus has it. A body's view stays as
    /// it was, as `build` puts it back.
    private func rebuild<What: Hashable>(
        _ page: Page, showing what: What, _ build: (What, Widget) -> Void, _ waitsForFocus: Bool
    ) {
        let key = AnyHashable(what)
        guard built[page] != key, let box = contents[page], let scroller = scrollers[page] else { return }
        let isSameRequest = built[page] != nil
        let focus = gtk_widget_get_root(widget).flatMap { gtk_root_get_focus($0) }
        if waitsForFocus, isSameRequest, summary?.state.isFinished == false,
            focus.map({ gtk_widget_is_ancestor($0, box) != 0 }) == true || focusComesBack(to: box)
        {
            waiting = page
            return
        }
        if waiting == page {
            waiting = nil
        }
        built[page] = key
        let adjustment = gtk_scrolled_window_get_vadjustment(cast(scroller))
        let scrolled = isSameRequest ? gtk_adjustment_get_value(adjustment) : 0
        let place = focus.flatMap { Self.focusables(in: box).firstIndex(of: $0) }
        // Held while the page is emptied, for `build` to put back.
        let kept = bodies.filter { gtk_widget_is_ancestor($0.value.widget, box) != 0 }
        for view in kept.values {
            g_object_ref(raw(view.widget))
            gtk_box_remove(cast(gtk_widget_get_parent(view.widget)), view.widget)
        }
        DetailsBlocks.empty(box)
        build(what, box)
        for (part, view) in kept {
            if gtk_widget_get_parent(view.widget) == nil {
                bodies[part] = nil
            }
            g_object_unref(raw(view.widget))
        }
        // Once the page is laid out again, while it's there: held till then, as the pane's window
        // may go first.
        g_object_ref(raw(adjustment))
        g_object_ref(raw(box))
        idle { [weak self] in
            defer {
                g_object_unref(raw(adjustment))
                g_object_unref(raw(box))
            }
            guard self?.isGone == false else { return false }
            gtk_adjustment_set_value(adjustment, scrolled)
            if let place {
                let focusables = Self.focusables(in: box)
                if !focusables.isEmpty {
                    gtk_widget_grab_focus(focusables[min(place, focusables.count - 1)])
                }
            }
            return false
        }
    }

    /// The widgets in `root` that take the keyboard's focus, in the order Tab reaches them.
    static func focusables(in root: Widget) -> [Widget] {
        var found: [Widget] = []
        var child = gtk_widget_get_first_child(root)
        while let widget = child {
            if gtk_widget_get_visible(widget) != 0 {
                if gtk_widget_get_focusable(widget) != 0 {
                    found.append(widget)
                }
                found += focusables(in: widget)
            }
            child = gtk_widget_get_next_sibling(widget)
        }
        return found
    }

    /// The view of `part`'s body, made the first time, which the session presents the body to
    /// again whenever the body has grown since. It shows in the mode you chose last for the part's
    /// bodies, while the body has it, as the view keeps that.
    func bodyView(_ part: MessagePart, size: Int) -> BodyView? {
        guard let id = shown, model.session != nil else { return nil }
        let view = bodies[part] ?? BodyView(model: model, id: id, part: part)
        if bodies[part] == nil {
            bodies[part] = view
            asks[part, default: BodyAsks()].forget()
            // As read with other `.proto` files, or as another message type.
            view.onReadAgain = { [weak self] in
                if self?.asks[part, default: BodyAsks()].again() == true {
                    self?.present(part)
                }
            }
        }
        if asks[part, default: BodyAsks()].want(size) {
            present(part)
        }
        return view
    }

    /// Asks the session to present `part`'s body, shows it in the part's view as it lands, and
    /// asks again when the body grew meanwhile.
    private func present(_ part: MessagePart) {
        guard let id = shown, let session = model.session else { return }
        let generation = generation
        let delay = presentationDelay
        // Whether it's read with the `.proto` files as they are now, or before they changed.
        let reads = bodies[part]?.reads.asked
        Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            let presented = try? await session.presentBody(id, part: part == .request ? .request : .response)
            guard let self, generation == self.generation else { return }
            if let presented {
                bodies[part]?.show(presented, asked: reads)
            }
            if asks[part, default: BodyAsks()].landed() {
                present(part)
            }
        }
    }

    // MARK: - The comment

    /// Add Comment, from the heading, the details' menu or the list's: Overview, with the comment
    /// field shown, which has the focus once it shows. For a request whose row isn't read yet, as
    /// from the menu of a row that wasn't shown, the field waits for the row and its comment:
    /// empty, it would save that over the comment as you leave it.
    func editComment() {
        guard shown != nil else { return }
        writing = shown
        show(page: .overview)
        guard summary != nil else {
            focusesComment = true
            return
        }
        showComment()
        focusComment()
    }

    /// Gives the comment field the keyboard's focus, now or once it shows, while you write the
    /// comment.
    private func focusComment() {
        guard let id = writing else { return }
        let field = commentField
        if gtk_widget_get_mapped(field) != 0 {
            gtk_widget_grab_focus(field)
            return
        }
        let handler = HandlerID()
        handler.id = connect(field, "map") { [weak self] in
            g_signal_handler_disconnect(raw(field), handler.id)
            guard self?.writing == id else { return }
            idle {
                gtk_widget_grab_focus(field)
                return false
            }
        }
    }

    /// The comment section shows once the request has a comment, or while you write one, with the
    /// request's comment in it, unless you're in it. A comment removed elsewhere while you're in
    /// its field takes what the field says with it, and the Comment button has the focus, rather
    /// than the hidden field, which would save it again as you leave. The field is about the
    /// request once its row is read, and takes its comment then, even with the focus, which
    /// libadwaita may give it as the details open over the list.
    private func showComment() {
        let comment = summary?.annotation.comment
        let about = summary == nil ? nil : shown
        let shows = comment != nil || (writing != nil && writing == shown)
        if !shows, isInComment, commentOf != nil {
            isInComment = false
            gtk_editable_set_text(cast(commentField), "")
            commentOf = about
            gtk_widget_grab_focus(headingView.commentButton)
        }
        gtk_widget_set_visible(commentSection, cBool(shows))
        guard !isInComment || commentOf == nil else { return }
        gtk_editable_set_text(cast(commentField), comment ?? "")
        commentOf = about
    }

    /// Enter saves the comment. With nothing in it, the comment goes, and so does its section, and
    /// the Comment button has the focus.
    private func commentEntered() {
        saveComment()
        writing = nil
        if summary?.annotation.comment == nil {
            isInComment = false
            gtk_widget_grab_focus(headingView.commentButton)
        }
        showComment()
    }

    /// Leaving the field saves the comment. The window going inactive leaves the focus in the
    /// field, as while the menu Add Comment… came from closes, so you're still writing. So does
    /// leaving it before the request's row is read, as libadwaita gives it the focus it had in
    /// the details as they open over the list, and takes it away: you haven't written in it yet.
    /// As the tabs move, or a breakpoint of the window's changes, GTK and libadwaita take the focus
    /// out of the field for a frame, and the pane gives it back: what leaving does waits till then,
    /// and happens only if it didn't.
    private func commentLeft() {
        let focus = gtk_widget_get_root(commentField).flatMap { gtk_root_get_focus($0) }
        if let focus, focus == commentField || gtk_widget_is_ancestor(focus, commentField) != 0 {
            return
        }
        if focusComesBack(to: commentField) {
            commentLeftAsTabsMoved = true
            return
        }
        isInComment = false
        guard commentOf != nil else { return }
        saveComment()
        if writing == shown {
            writing = nil
        }
        showComment()
    }

    /// Saves what the field says as the comment of the request it's about, when that differs: an
    /// empty one removes it. The heading and the list show it at once.
    private func saveComment() {
        guard let id = commentOf, id == shown, let session = model.session else { return }
        let text = string(gtk_editable_get_text(cast(commentField))) ?? ""
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let comment = trimmed.isEmpty ? nil : trimmed
        guard comment != summary?.annotation.comment else { return }
        summary?.annotation.comment = comment
        annotated()
        Task { try? await session.annotate(id, comment: .set(text)) }
    }

    // MARK: - Actions and the menu

    private func addActions() {
        add("pin") { [weak self] in self?.togglePin() }
        add("comment") { [weak self] in self?.editComment() }
        add("decrypt") { [weak self] in self?.toggleDecrypting() }
        for command in RequestCommand.detailsCommands {
            let action = g_simple_action_new(command.actionName, nil)!
            connect(action, "activate") { [weak self] in
                guard let self, let summary, summary.id == shown else { return }
                onCommand?(command, summary)
            }
            g_action_map_add_action(cast(actions), cast(action))
            g_object_unref(raw(action))
            commands[command] = action
        }
        connect(colorAction, "activate") { [weak self] (arguments: Arguments) in
            guard let name = arguments.variant(1).flatMap({ string(g_variant_get_string($0, nil)) }) else { return }
            self?.mark(MarkColor(rawValue: name))
        }
        g_action_map_add_action(cast(actions), cast(colorAction))
    }

    /// Adds the action `details.<name>`, which runs `body`.
    private func add(_ name: String, _ body: @escaping @MainActor () -> Void) {
        let action = g_simple_action_new(name, nil)!
        connect(action, "activate") { body() }
        g_action_map_add_action(cast(actions), cast(action))
        g_object_unref(raw(action))
    }

    private func action(_ name: String) -> OpaquePointer? {
        g_action_map_lookup_action(cast(actions), name)
    }

    /// The colors: None, then the seven. And the details' menu, in the Mac's Request menu's order:
    /// Copy URL, Copy as cURL and Copy Response Body; Resend and Edit and Resend…; Pin or Unpin
    /// Request, Color and Add or Edit Comment…; Add Rule, with each kind; then Decrypt or Stop
    /// Decrypting the host.
    private func makeMenus() {
        g_menu_append(colors, "None", "details.color::none")
        let marks = g_menu_new()!
        for color in MarkColor.allCases {
            g_menu_append(marks, color.title, "details.color::\(color.rawValue)")
        }
        g_menu_append_section(colors, nil, cast(marks))
        g_object_unref(raw(marks))
        g_menu_append(marksMenu, "Pin Request", "details.pin")
        g_menu_append_submenu(marksMenu, "Color", cast(colors))
        g_menu_append(marksMenu, "Add Comment…", "details.comment")
        let copies = g_menu_new()!
        let sending = g_menu_new()!
        let rules = g_menu_new()!
        for command in RequestCommand.detailsCommands {
            switch command {
            case .resend, .editAndResend: g_menu_append(sending, command.title, "details.\(command.actionName)")
            case .addRule: g_menu_append(rules, command.title, "details.\(command.actionName)")
            default: g_menu_append(copies, command.title, "details.\(command.actionName)")
            }
        }
        let addRule = g_menu_new()!
        g_menu_append_submenu(addRule, "Add Rule", cast(rules))
        g_object_unref(raw(rules))
        for section in [copies, sending, marksMenu, addRule, httpsMenu] {
            g_menu_append_section(menu, nil, cast(section))
        }
        for section in [copies, sending, addRule] {
            g_object_unref(raw(section))
        }
    }

    /// The actions on while there's a request, and Decrypt while the request is HTTPS, in the live
    /// session, whose hosts Reqly decrypts; and the menu's entries as they fit the request: Pin or Unpin Request,
    /// Color, Add or Edit Comment…, then Decrypt or Stop Decrypting its host.
    private func updateActions() {
        let annotation = summary?.annotation ?? Annotation()
        let host = details?.exchange.request.host ?? ""
        // HTTPS is all there is to decrypt, as in the row's menu.
        let isHTTPS = details?.exchange.request.scheme == "https"
        // A saved session's hosts are the live session's to decrypt, as in the row's menu.
        let decrypts = host.isEmpty || !isHTTPS || model.isSaved ? nil : model.https.decrypts(host)
        // The menu reads an underscore as the next letter's shortcut.
        let shownHost = host.replacingOccurrences(of: "_", with: "__")
        let hasRequest = shown != nil && summary != nil
        for name in ["pin", "comment"] {
            g_simple_action_set_enabled(action(name), cBool(hasRequest))
        }
        g_simple_action_set_enabled(colorAction, cBool(hasRequest))
        for (command, action) in commands {
            g_simple_action_set_enabled(
                action, cBool(summary.map { hasRequest && command.isAvailable(for: $0) } ?? false))
        }
        g_simple_action_set_enabled(action("decrypt"), cBool(hasRequest && decrypts != nil))
        g_simple_action_set_state(colorAction, g_variant_new_string(annotation.color?.rawValue ?? "none"))
        let entries = [
            annotation.isPinned ? "Unpin Request" : "Pin Request",
            annotation.comment == nil ? "Add Comment…" : "Edit Comment…",
            decrypts.map { $0 ? "Stop Decrypting \(shownHost)" : "Decrypt \(shownHost)" } ?? "",
        ]
        // Pin's is the first of its section, and Comment's the third, after Color.
        for (index, place) in [(0, 0), (1, 2)] where entries[index] != menuEntries[index] {
            g_menu_remove(marksMenu, Int32(place))
            g_menu_insert(marksMenu, Int32(place), entries[index], index == 0 ? "details.pin" : "details.comment")
        }
        if entries[2] != menuEntries[2] {
            g_menu_remove_all(httpsMenu)
            if !entries[2].isEmpty {
                g_menu_append(httpsMenu, entries[2], "details.decrypt")
            }
        }
        menuEntries = entries
    }

    private func togglePin() {
        guard let id = shown, let isPinned = summary.map({ !$0.annotation.isPinned }), let session = model.session
        else { return }
        summary?.annotation.isPinned = isPinned
        annotated()
        Task { try? await session.annotate(id, isPinned: isPinned) }
    }

    private func mark(_ color: MarkColor?) {
        guard let id = shown, summary != nil, let session = model.session else { return }
        summary?.annotation.color = color
        annotated()
        let change: ValueChange<MarkColor> = color.map { .set($0) } ?? .remove
        Task { try? await session.annotate(id, color: change) }
    }

    /// Shows a pin, color or comment you just chose, before the list's row says so too.
    private func annotated() {
        if let summary {
            headingView.show(summary.annotation)
        }
        updateActions()
    }

    private func toggleDecrypting() {
        guard !model.isSaved, let host = details?.exchange.request.host, let decrypts = model.https.decrypts(host)
        else { return }
        decrypt(!decrypts, host)
    }

    /// Decrypts `host` from now on, or stops, as the menu and Overview's note do.
    func decrypt(_ isOn: Bool, _ host: String) {
        let https = model.https
        Task { await https.setDecrypts(isOn, host: host) }
    }

    /// The hosts to decrypt changed: the menu and Overview's note say what happens now.
    private func httpsChanged() {
        updateActions()
        refresh(visiblePage)
    }

    // MARK: - The tabs

    /// Gives the keyboard's focus to the tab of the page that shows, in the header bar or under the
    /// pages, whichever shows, and says whether it could.
    @discardableResult
    func focusTab() -> Bool {
        guard shown != nil else { return false }
        for tabs in [switcher, switcherBar] where gtk_widget_is_visible(tabs) != 0 {
            if let tab = Self.chosenTab(in: tabs), gtk_widget_grab_focus(tab) != 0 {
                return true
            }
        }
        return false
    }

    /// The tabs moved to the header bar or under the pages, as the pane widened or narrowed. As the
    /// pane is first laid out after it shows, a focus on a tab that hid goes at once to the tab
    /// that shows, rather than to wherever GTK would move it a frame later, as when a composer's
    /// response first comes over the request wider than it was beside it, just after its tab took
    /// the focus. Laid out again, as its window narrows or widens, the pane hides what it holds for
    /// the frame in which the tabs move, as libadwaita's breakpoint bin does, and GTK and libadwaita
    /// move the focus that was in it meanwhile, in the pane or out of it: a focus that was on a tab
    /// goes wherever they move it, and then to the tab that shows, once it shows, if that's within
    /// half a second of the next frame and the tabs haven't moved again; and one elsewhere in the
    /// pane goes back to its widget once the pane shows again, as ``BreakpointFocus`` has it.
    private func tabsMoved() {
        tabMoves += 1
        guard let focus = gtk_widget_get_root(widget).flatMap({ gtk_root_get_focus($0) }),
            Self.isInside(focus, switcher) || Self.isInside(focus, switcherBar)
        else { return }
        let hid =
            (Self.isInside(focus, switcher) && gtk_widget_get_visible(switcher) == 0)
            || (Self.isInside(focus, switcherBar) && adw_view_switcher_bar_get_reveal(cast(switcherBar)) == 0)
        guard hid, !focusTab(), gtk_widget_get_mapped(widget) != 0 else { return }
        let move = tabMoves
        // From the next frame, however late it comes.
        var until: Int?
        tick(widget) { [weak self] in
            guard let self, tabMoves == move, !focusTab() else { return false }
            let now = monotonicMicroseconds()
            let deadline = until ?? now + 500_000
            until = deadline
            return now < deadline
        }
    }

    /// As `window`'s own breakpoints change, the focus in the pane goes back to its widget too, as
    /// when the tabs move: the window's breakpoint bin hides all it holds for that frame, the pane
    /// with it. So does a focus on the chosen tab. A tab that hid as the tabs moved, as the pane
    /// was laid out for the window's change, just before it, doesn't show in the next frame
    /// either, and tabsMoved() gives the focus to the one that shows. Where the change folds the
    /// pane away, as when a composer's response goes under its request, the widget doesn't show,
    /// and what leaving it does happens once the window shows again.
    func keepFocus(in window: Widget) {
        let pane = widget
        guard let kept = BreakpointFocus(window: window, keeps: { Self.isInside($0, pane) }) else { return }
        keepFocus(with: kept)
    }

    /// Gives the focus in the pane back to its widget, for which `keeps` is true, as `bin`'s
    /// breakpoint changes.
    private func keepFocus(through bin: Widget, keeps: @escaping (Widget) -> Bool) {
        keepFocus(
            with: BreakpointFocus(bin) { [weak self] focus in
                guard let self else { return false }
                return Self.isInside(focus, widget) && keeps(focus)
            })
    }

    /// What the comment field, the paused editor and a live page do as the focus leaves them waits
    /// while `kept`, which watches the pane's breakpoint bin or its window's, waits to give their
    /// widget the focus back, and happens once each wait has ended, if the focus didn't come back.
    /// The live window gives the pane its own, which keeps a focus anywhere in the window, so that
    /// no second keeper of the window's takes the focus GTK moves meanwhile for its own.
    func keepFocus(with kept: BreakpointFocus) {
        kept.onEnd = { [weak self] in
            guard let self else { return }
            if commentLeftAsTabsMoved {
                commentLeftAsTabsMoved = false
                commentLeft()
            }
            pausedEditor?.focusWaitEnded()
            focusMoved()
        }
        keptFocus.append(kept)
    }

    /// Whether the focus goes back to a widget in `ancestor` once the pane, or its window, shows
    /// what it holds again.
    private func focusComesBack(to ancestor: Widget) -> Bool {
        keptFocus.contains { $0.keeps(in: ancestor) }
    }

    /// The tab that's on among `tabs`, the button that takes the focus and shows checked, if it
    /// shows.
    static func chosenTab(in tabs: Widget) -> Widget? {
        var child = gtk_widget_get_first_child(tabs)
        while let widget = child {
            let isChecked = gtk_widget_get_state_flags(widget).rawValue & GTK_STATE_FLAG_CHECKED.rawValue != 0
            if gtk_widget_get_focusable(widget) != 0, isChecked, gtk_widget_get_mapped(widget) != 0 {
                return widget
            }
            if let found = chosenTab(in: widget) {
                return found
            }
            child = gtk_widget_get_next_sibling(widget)
        }
        return nil
    }

    /// A click on a tab gives it the keyboard's focus, as a click on a button does, which
    /// libadwaita's tabs don't: the widget clicked that takes the focus has it, before the tab
    /// sees the click.
    private func focusTabOnClick(_ tabs: Widget) {
        let click = gtk_gesture_click_new()!
        gtk_event_controller_set_propagation_phase(cast(click), GTK_PHASE_CAPTURE)
        connect(click, "pressed") { (arguments: Arguments) in
            var picked = gtk_widget_pick(tabs, arguments.double(2), arguments.double(3), GTK_PICK_DEFAULT)
            while let found = picked, found != tabs {
                if gtk_widget_get_focusable(found) != 0 {
                    gtk_widget_grab_focus(found)
                    return
                }
                picked = gtk_widget_get_parent(found)
            }
        }
        gtk_widget_add_controller(tabs, cast(click))
    }
}

/// A signal handler's ID, for a handler that disconnects itself.
@MainActor
private final class HandlerID {
    var id: UInt = 0
}
