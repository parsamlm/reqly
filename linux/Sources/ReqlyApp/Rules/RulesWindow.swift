import CGtk
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

/// The Rules window (gnome-design §4.2): the seven kinds in a sidebar, Breakpoints, Map Local, Map
/// Remote, Rewrite, Block, Scripts and Slow Network, each with its icon and a dot, which says "On"
/// to screen readers, while the kind is on; and the chosen kind's page beside them, under a header
/// bar with its title and Add Rule, but for Slow Network, and the rules file's problem as a banner.
/// Up to 640 sp, the kinds and the page fold into one, the page pushed over the kinds as you choose
/// one, as GNOME's narrow windows go.
///
/// It belongs to the live window, beside it, never blocking it, so you can add rules from requests
/// while it's open, as on the Mac and Windows; it closes as the live window hides. Its rule editors
/// are dialogs over it, one at a time. Every change goes to the live session at once, which saves
/// the rules file, and the window shows the rules as the app's model has them.
@MainActor
final class RulesWindow: SecondaryWindow {
    unowned let app: App
    let window: Widget
    /// The kinds beside the page, folded into one up to 640 sp.
    let split: OpaquePointer
    let collapses: OpaquePointer
    let kindList: Widget
    /// Each kind's row in the sidebar, and its dot.
    private(set) var kindRows: [RuleKind: (row: Widget, dot: Widget)] = [:]
    let contentPage: Widget
    let addButton: Widget
    /// The rules file's problem.
    let problemBanner = Banner()
    private let stack: Widget
    private(set) var pages: [RuleKind: RuleListPage] = [:]
    private(set) var slowNetwork: SlowNetworkPage!
    let toasts: Widget
    /// The kind whose page shows.
    private(set) var kind: RuleKind = .breakpoint
    /// The rule editor that shows over the window, while it does.
    private(set) var editor: RuleEditor?
    /// The rule asked for while an editor showed, as from a request's Add Rule ▸, which opens once
    /// that editor closes: the latest asked for.
    private(set) var waitingDraft: RuleDraft?
    private var observer: Int?
    /// Whether the sidebar's selection is being set to the chosen kind, rather than by you.
    private var isChoosing = false
    /// Whether the window has gone, though this object may live on a moment, as a task finishes.
    private(set) var isClosed = false

    init(app: App) {
        self.app = app
        // Not held: it goes as it's destroyed, as it closes or the live window hides, and with it
        // this object, which the app keeps until then.
        window = adw_application_window_new(cast(app.application))
        gtk_window_set_title(cast(window), "Rules")
        gtk_window_set_icon_name(cast(window), App.id)
        gtk_window_set_default_size(cast(window), 860, 640)
        gtk_widget_set_size_request(window, 360, 294)
        RulesStyles.install()

        // The kinds, in a navigation sidebar.
        kindList = gtk_list_box_new()
        gtk_widget_add_css_class(kindList, "navigation-sidebar")
        gtk_list_box_set_selection_mode(cast(kindList), GTK_SELECTION_SINGLE)
        setAccessibleLabel(kindList, "Kinds of Rule")
        let kindScroller = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(cast(kindScroller), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(cast(kindScroller), kindList)
        let sidebarView = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(sidebarView), adw_header_bar_new())
        adw_toolbar_view_set_content(cast(sidebarView), kindScroller)
        let sidebarPage = adw_navigation_page_new(sidebarView, "Rules")!
        adw_navigation_page_set_tag(sidebarPage, "kinds")

        // The page, under its header bar, with Add Rule and the banner.
        addButton = gtk_button_new_from_icon_name("list-add-symbolic")
        gtk_widget_set_tooltip_text(addButton, "Add Rule")
        setAccessibleLabel(addButton, "Add Rule")
        let contentHeader = adw_header_bar_new()!
        adw_header_bar_pack_end(cast(contentHeader), addButton)
        stack = gtk_stack_new()
        gtk_widget_set_vexpand(stack, 1)
        // Sized by the page that shows, each scrolling its own rows, rather than by every page: GTK
        // 4.18 and later complain of the rows of a page out of sight, measured as the text grows.
        gtk_stack_set_hhomogeneous(cast(stack), 0)
        gtk_stack_set_vhomogeneous(cast(stack), 0)
        // The banner over the page rather than as a bar: libadwaita 1.5 gives bars the height they
        // need at any width, which, for a banner whose words wrap, is less than they need in a
        // narrow window.
        let content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_box_append(cast(content), problemBanner.widget)
        gtk_box_append(cast(content), stack)
        // Its words on as many lines as they need: libadwaita stops at three, which, in a narrow
        // window with larger text, cuts off what it says of your changes.
        if let words = Self.wordsLabel(of: problemBanner.widget) {
            gtk_label_set_lines(cast(words), -1)
            gtk_label_set_ellipsize(cast(words), PANGO_ELLIPSIZE_NONE)
        }
        let contentView = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(contentView), contentHeader)
        adw_toolbar_view_set_content(cast(contentView), content)
        contentPage = cast(adw_navigation_page_new(contentView, RuleKind.breakpoint.title))
        adw_navigation_page_set_tag(cast(contentPage), "kind")

        split = cast(adw_navigation_split_view_new())
        adw_navigation_split_view_set_sidebar(split, sidebarPage)
        adw_navigation_split_view_set_content(split, cast(contentPage))
        adw_navigation_split_view_set_sidebar_width_unit(split, ADW_LENGTH_UNIT_SP)
        adw_navigation_split_view_set_min_sidebar_width(split, 180)
        adw_navigation_split_view_set_max_sidebar_width(split, 260)
        adw_navigation_split_view_set_sidebar_width_fraction(split, 0.24)

        toasts = adw_toast_overlay_new()
        adw_toast_overlay_set_child(cast(toasts), cast(split))
        adw_application_window_set_content(cast(window), toasts)

        // The sidebar needs 180 sp and a kind's page 460, so up to 640 sp they fold into one.
        collapses = adw_breakpoint_new(adw_breakpoint_condition_parse("max-width: 640sp"))
        let view = split
        Value.bool(true).with { adw_breakpoint_add_setter(collapses, cast(view), "collapsed", $0) }
        adw_application_window_add_breakpoint(cast(window), collapses)

        for kind in RuleKind.allCases {
            addKindRow(kind)
            if kind == .slowNetwork {
                let page = SlowNetworkPage(window: self)
                slowNetwork = page
                gtk_stack_add_named(cast(stack), page.widget, kind.rawValue)
            } else {
                let page = RuleListPage(kind: kind, window: self)
                pages[kind] = page
                gtk_stack_add_named(cast(stack), page.widget, kind.rawValue)
            }
        }

        connect(kindList, "row-selected") { [weak self] (arguments: Arguments) in
            guard let self, !isChoosing, let row = arguments.pointer(1) else { return }
            let index = Int(gtk_list_box_row_get_index(cast(row)))
            if RuleKind.allCases.indices.contains(index) {
                show(RuleKind.allCases[index])
            }
        }
        connect(kindList, "row-activated") { [weak self] in
            guard let self else { return }
            adw_navigation_split_view_set_show_content(split, 1)
            focusPage()
        }
        connect(addButton, "clicked") { [weak self] in self?.addRule() }
        // Ctrl+Return in no editor does nothing; the editors take their own.
        observer = app.model.observe { [weak self] in self?.update() }
        connect(window, "destroy") { [weak self] in
            self?.isClosed = true
            self?.stopObserving()
        }
        choose(.breakpoint, showingPage: false)
        update()
    }

    isolated deinit {
        stopObserving()
    }

    private func stopObserving() {
        if let observer {
            app.model.stopObserving(observer)
            self.observer = nil
        }
    }

    /// The label of a banner's words, rather than its button's.
    static func wordsLabel(of banner: Widget) -> Widget? {
        var pending = [banner]
        while let widget = pending.popLast() {
            if typeName(raw(widget)) == "GtkLabel" {
                return widget
            }
            guard typeName(raw(widget)) != "GtkButton" else { continue }
            var child = gtk_widget_get_last_child(widget)
            while let previous = child {
                pending.append(previous)
                child = gtk_widget_get_prev_sibling(previous)
            }
        }
        return nil
    }

    /// Shows the window, or brings it to the front.
    func present() {
        guard !isClosed else { return }
        app.bringForward(window)
    }

    /// The live session, once it's open.
    var session: SessionHost? { app.model.session }

    /// The rules as the app's model has them.
    var rules: RulesState? { app.model.rules }

    // MARK: - The kinds

    private func addKindRow(_ kind: RuleKind) {
        let box = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12)!
        let icon = gtk_image_new_from_icon_name(kind.icon)!
        setAccessibleHidden(icon, true)
        let label = gtk_label_new(kind.title)!
        gtk_label_set_xalign(cast(label), 0)
        gtk_label_set_ellipsize(cast(label), PANGO_ELLIPSIZE_END)
        gtk_widget_set_hexpand(label, 1)
        // Reqly teal while the kind is on, as the status line's dot is while Reqly captures.
        let dot = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_add_css_class(dot, "status-dot")
        gtk_widget_add_css_class(dot, "capturing")
        gtk_widget_set_valign(dot, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(dot, "On")
        gtk_widget_set_visible(dot, 0)
        gtk_box_append(cast(box), icon)
        gtk_box_append(cast(box), label)
        gtk_box_append(cast(box), dot)
        let row = gtk_list_box_row_new()!
        gtk_list_box_row_set_child(cast(row), box)
        setAccessibleLabel(row, kind.title)
        gtk_list_box_append(cast(kindList), row)
        kindRows[kind] = (row, dot)
    }

    /// Chooses `kind`, its row selected and its page shown, pushed over the kinds when they've
    /// folded into one and `showingPage`.
    func choose(_ kind: RuleKind, showingPage: Bool) {
        isChoosing = true
        if let row = kindRows[kind]?.row {
            gtk_list_box_select_row(cast(kindList), cast(row))
        }
        isChoosing = false
        show(kind)
        if showingPage {
            adw_navigation_split_view_set_show_content(split, 1)
        }
    }

    /// Shows `kind`'s page.
    private func show(_ kind: RuleKind) {
        self.kind = kind
        gtk_stack_set_visible_child_name(cast(stack), kind.rawValue)
        adw_navigation_page_set_title(cast(contentPage), kind.title)
        gtk_widget_set_visible(addButton, cBool(kind != .slowNetwork))
    }

    /// Gives the keyboard's focus to the page's first row, its kind's switch, unless the window
    /// went before it could.
    func focusPage() {
        let page: Widget = kind == .slowNetwork ? slowNetwork.switchRow : pages[kind]!.switchRow
        idle { [weak self] in
            guard let self, !isClosed else { return false }
            gtk_widget_grab_focus(page)
            return false
        }
    }

    /// Whether the keyboard's focus is on `kind`'s switch, in the window you're in: screen
    /// readers hear the switch say its own state as it turns.
    func hasFocus(onSwitchOf kind: RuleKind) -> Bool {
        let row = kind == .slowNetwork ? slowNetwork?.switchRow : pages[kind]?.switchRow
        guard !isClosed, let row, gtk_window_is_active(cast(window)) != 0, let focus = gtk_root_get_focus(cast(window))
        else { return false }
        return focus == row || gtk_widget_is_ancestor(focus, row) != 0
    }

    /// The kinds' dots, the banner and the pages, as the rules are now.
    private func update() {
        guard !isClosed, let rules else { return }
        for (kind, row) in kindRows {
            let isOn = rules.set.kindsOn.contains(kind)
            gtk_widget_set_visible(row.dot, cBool(isOn))
            setAccessibleDescription(row.row, isOn ? "On" : "")
        }
        if let problem = rules.problem {
            problemBanner.show(problem)
        } else {
            problemBanner.hide()
        }
        for page in pages.values {
            page.show(rules)
        }
        slowNetwork.show(rules)
    }

    // MARK: - Rules and editors

    /// Add Rule, for the chosen kind: a new rule, in its editor.
    func addRule() {
        guard let session, kind != .slowNetwork, editor == nil else { return }
        let kind = kind
        Task { [weak self] in
            guard let draft = try? await session.newRuleDraft(kind: kind) else { return }
            self?.edit(draft)
        }
    }

    /// Edit…, or Enter, on a rule: its editor.
    func editRule(_ id: UUID) {
        guard let session, editor == nil else { return }
        Task { [weak self] in
            guard let draft = try? await session.ruleDraft(id) else { return }
            self?.edit(draft)
        }
    }

    /// Opens `draft` in its editor, over the window, its kind's page shown: a script in the script
    /// editor, every other kind in a rule editor. One rule editor at a time: while one shows, the
    /// page stays, and `draft` waits for it to close, as its toast says.
    func edit(_ draft: RuleDraft) {
        guard !isClosed else { return }
        if let editor {
            waitingDraft = draft
            present()
            editor.toast(RuleWords.waits(draft))
            return
        }
        choose(draft.kind, showingPage: true)
        present()
        if draft.kind == .script {
            // Over the Rules window, which may wait to come forward for the key that chose Add
            // Rule ▸ Script… in a menu to go up.
            ActivationToken.whenMenuKeyIsUp { [weak self] in
                guard let self, !isClosed else { return }
                app.editScript(draft, over: window)
            }
            return
        }
        guard let session else { return }
        let editor = RuleEditor(draft: draft, session: session, window: self)
        self.editor = editor
        editor.onClose = { [weak self, weak editor] saved in
            guard let self, let editor, self.editor === editor else { return }
            self.editor = nil
            if let saved {
                choose(saved.kind, showingPage: true)
                pages[saved.kind]?.focus(saved.id)
            }
            // The rule that waited, once this editor has gone.
            if let next = waitingDraft {
                waitingDraft = nil
                idle { [weak self] in
                    self?.edit(next)
                    return false
                }
            }
        }
        editor.present()
    }

    /// Says `words` in a toast at the window's bottom, with a button that runs `onButton`.
    func toast(_ words: String, button: String? = nil, onButton: (@MainActor () -> Void)? = nil) {
        guard !isClosed else { return }
        DetailsBlocks.toast(words, from: stack, button: button, onButton: onButton)
    }

    /// Changes the rules through `change`, in the live session, and keeps what it gives as the
    /// app's model's rules.
    func changeRules(_ change: @escaping @Sendable (SessionHost) async -> RulesState) async {
        guard let session else { return }
        app.model.rules = await change(session)
    }
}

/// The Rules window's styles on top of libadwaita's: a rule's match in a monospace font, its tag,
/// and a rule that's off dimmed, as on the Mac.
@MainActor
enum RulesStyles {
    private static var isInstalled = false

    static func install() {
        guard !isInstalled, let display = gdk_display_get_default() else { return }
        isInstalled = true
        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(
            provider,
            """
            row.rule-row label.subtitle { font-family: monospace; }
            .rule-tag { font-size: smaller; font-weight: 500; padding: 2px 8px; border-radius: 999px;
                background-color: alpha(currentColor, 0.1); }
            row.rule-row.off label.title, row.rule-row.off label.subtitle, row.rule-row.off .rule-tag { opacity: 0.6; }
            .rule-count { font-weight: 500; }
            .rule-count.matches { color: @accent_color; }
            .rule-dot { min-width: 7px; min-height: 7px; border-radius: 4px; background-color: alpha(currentColor, 0.3); }
            .rule-dot.matches { background-color: @accent_bg_color; }
            """)
        gtk_style_context_add_provider_for_display(
            display, cast(provider), UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    }
}
