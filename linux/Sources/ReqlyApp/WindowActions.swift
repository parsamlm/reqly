import CGtk
import GtkBinding
import ReqlyModel

extension MainWindow {
    /// The window's actions, `win.<name>`, each with its keyboard shortcut, as GNOME's apps have
    /// them, and the Mac's where GNOME has none: F9 shows and hides the sidebar; Ctrl+F searches;
    /// Ctrl+1 to Ctrl+5 choose the details' pages, `win.page::overview` to `win.page::timing`, and
    /// Ctrl+6 a WebSocket's Messages;
    /// Ctrl+K clears the traffic, but for pinned requests; Ctrl+R starts or stops capturing. Ctrl+S
    /// saves the window's session and Shift+Ctrl+E exports it as HAR; Shift+Ctrl+C and Ctrl+Alt+C
    /// copy the request shown's URL and a cURL command; Ctrl+W closes a file's window, but not the
    /// live one, which only its close button hides. F10 opens the main menu that shows, as its
    /// button is GTK's primary menu, and Escape goes back, in its own order: see ``escape()``.
    /// While a dialog shows over the window, they wait, but for Ctrl+W, which closes Keyboard
    /// Shortcuts.
    func addActions() {
        add("toggle-sidebar", accelerator: "F9") { [weak self] in self?.toggleSidebar() }
        add("search", accelerator: "<Control>f") { [weak self] in self?.openSearch() }
        clearAction = add("clear", accelerator: "<Control>k") { [weak self] in self?.clear() }
        add("toggle-capture", accelerator: "<Control>r") { [weak self] in self?.toggleCapture() }
        saveAction = add("save-session", accelerator: "<Control>s") { [weak self] in self?.saveSession() }
        exportAction = add("export-har", accelerator: "<Shift><Control>e") { [weak self] in
            self?.exportHAR(selecting: self?.details.shown)
        }
        // Behind Keyboard Shortcuts, Ctrl+W closes it, as it does over the windows where the dialog
        // gets the key itself.
        let close = add("close", accelerator: "<Control>w", behindADialog: ShortcutsDialog.close(ifItIs:)) {
            [weak self] in
            guard let self else { return }
            app.closeWindow(self)
        }
        // One key never stops capturing or ends the session by accident.
        g_simple_action_set_enabled(close, cBool(!model.isLive))
        copyURLAction = add("copy-url", accelerator: "<Shift><Control>c") { [weak self] in
            self?.runOnShown(.copyURL)
        }
        copyCurlAction = add("copy-curl", accelerator: "<Control><Alt>c") { [weak self] in
            self?.runOnShown(.copyCurl)
        }
        for action in [copyURLAction, copyCurlAction] {
            g_simple_action_set_enabled(action, cBool(details.shown != nil))
        }

        let pageType = g_variant_type_new("s")
        let pageAction = g_simple_action_new("page", pageType)!
        g_variant_type_free(pageType)
        connect(pageAction, "activate") { [weak self] (arguments: Arguments) in
            guard let name = arguments.variant(1).flatMap({ string(g_variant_get_string($0, nil)) }),
                let chosen = DetailsPane.Page(rawValue: name)
            else { return }
            self?.choose(chosen)
        }
        // On once the details show a request.
        g_simple_action_set_enabled(pageAction, cBool(details.shown != nil))
        g_action_map_add_action(cast(window), cast(pageAction))
        g_object_unref(raw(pageAction))
        self.pageAction = pageAction
        for page in DetailsPane.Page.allCases {
            withCStrings(["<Control>\(page.key)"]) {
                gtk_application_set_accels_for_action(cast(app.application), "win.page::\(page.rawValue)", $0)
            }
        }

        // Before the widgets in the window, which would take Escape for themselves first, and
        // Alt+← (Alt+→ right to left), which a body's code view takes to move by words, even
        // though you can't edit it.
        let keys = gtk_event_controller_key_new()!
        gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
        connect(keys, "key-pressed") { [weak self] (arguments: Arguments) in
            let modifiers = GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue | GDK_ALT_MASK.rawValue
            guard let self else { return }
            let key = Int32(arguments.uint(1))
            let held = arguments.flags(3) & modifiers
            if key == GDK_KEY_Escape, held == 0 {
                arguments.returns(self.escape())
            } else if held == GDK_ALT_MASK.rawValue, self.isBack(key) {
                arguments.returns(self.goBack())
            }
        }
        // The key that chose an entry of the main menu goes up here, once the menu has gone.
        connect(keys, "key-released") { (arguments: Arguments) in
            ActivationToken.keyWentUp(arguments.uint(2))
        }
        gtk_widget_add_controller(window, keys)
    }

    /// F9: shows the sidebar, or hides it, at any width.
    func toggleSidebar() {
        guard visibleDialog(over: window) == nil else { return }
        if adw_overlay_split_view_get_show_sidebar(outer) != 0 {
            hideSidebar()
        } else {
            adw_overlay_split_view_set_show_sidebar(outer, 1)
        }
    }

    /// Ctrl+F: the search bar, with the keyboard's focus in its field. Over the details, it's the
    /// list's again first.
    func openSearch() {
        guard visibleDialog(over: window) == nil else { return }
        if detailsAreOver {
            adw_navigation_split_view_set_show_content(inner, 0)
        }
        search.open()
    }

    /// Ctrl+K: Clear Traffic, which keeps pinned requests. A second after, once the list has let
    /// go of its rows too, what the requests took goes back to the system, away from the window's
    /// thread, rather than staying with malloc. The keyboard's focus, on a row that goes, or on
    /// Clear's button as it turns off, goes to the pane that shows: see showTitle().
    func clear() {
        guard visibleDialog(over: window) == nil, let session = model.session else { return }
        Task {
            await session.clear()
            timeout(1_000) {
                Task.detached(priority: .background) { Malloc.trim() }
                return false
            }
        }
    }

    /// Ctrl+R: starts or stops capturing, as the switch does, when it can, and screen readers hear
    /// what the status line says once it's done, such as why it couldn't start, as the switch may
    /// not have the focus.
    func toggleCapture() {
        guard visibleDialog(over: window) == nil, gtk_widget_get_sensitive(captureSwitch) != 0 else { return }
        saysCapturing = true
        gtk_switch_set_active(cast(captureSwitch), cBool(gtk_switch_get_active(cast(captureSwitch)) == 0))
    }

    /// Ctrl+1 to Ctrl+6: the details' page, which screen readers then say, since only the tabs
    /// show it. Folded away under the list, the details come over it, and only the page is said.
    /// With no request, as on the Mac, they do nothing: the action is off. Nor does Ctrl+6 for a
    /// request that isn't a WebSocket's, which has no Messages.
    func choose(_ page: DetailsPane.Page) {
        guard visibleDialog(over: window) == nil, details.shown != nil, details.has(page) else { return }
        details.show(page: page)
        if !openDetails(saying: page.title) {
            announce(window, page.title)
        }
    }

    /// Escape, before the window's own widgets: it closes the search bar while it shows, then the
    /// sidebar shown over the list, then goes back from the details over the list, one at a time,
    /// and the keyboard's focus goes back to the pane that shows. A search left open under the
    /// details closes once they've gone. A dialog and a menu that's open close themselves, and a
    /// search field of the details' own empties itself while it has words. Whether Escape did
    /// something.
    func escape() -> Bool {
        let focus = gtk_root_get_focus(cast(window))
        if visibleDialog(over: window) != nil {
            return false
        }
        if let focus, gtk_widget_get_ancestor(focus, gtk_popover_get_type()) != nil {
            return false
        }
        // A search field of the details' own empties itself first; empty, it lets Escape go on.
        if let field = focus.flatMap({ gtk_widget_get_ancestor($0, gtk_search_entry_get_type()) }),
            field != search.entry, !(string(gtk_editable_get_text(cast(field))) ?? "").isEmpty
        {
            return false
        }
        if search.isOpen, !detailsAreOver {
            search.close()
            return true
        }
        if sidebarIsOver {
            hideSidebar()
            return true
        }
        if detailsAreOver {
            adw_navigation_split_view_set_show_content(inner, 0)
            return true
        }
        return false
    }

    /// Whether `key`, with Alt, goes back: ←, or → in a right-to-left layout, as libadwaita has it.
    private func isBack(_ key: Int32) -> Bool {
        if gtk_widget_get_direction(window) == GTK_TEXT_DIR_RTL {
            return key == GDK_KEY_Right || key == GDK_KEY_KP_Right
        }
        return key == GDK_KEY_Left || key == GDK_KEY_KP_Left
    }

    /// Alt+← (Alt+→ right to left): back from the details over the list, as libadwaita's own goes,
    /// unless a dialog or a menu shows, or the sidebar over them, which libadwaita's leaves be too.
    /// Whether it went back.
    func goBack() -> Bool {
        guard detailsAreOver, !sidebarIsOver, visibleDialog(over: window) == nil else { return false }
        if let focus = gtk_root_get_focus(cast(window)), gtk_widget_get_ancestor(focus, gtk_popover_get_type()) != nil {
            return false
        }
        adw_navigation_split_view_set_show_content(inner, 0)
        return true
    }

    /// One of the Request menu's commands, from a row's menu, the details' menu or a shortcut, on
    /// `summary`'s request, in this window's session, when it works on it.
    func run(_ command: RequestCommand, on summary: ExchangeSummary) {
        guard command.isAvailable(for: summary) else { return }
        switch command {
        case .copyURL: copyURL(of: summary)
        case .copyCurl: copyCurl(of: summary.id)
        case .copyResponseBody: copyResponseBody(of: summary.id)
        case .exportHAR: exportHAR(selecting: summary.id)
        case .resend: resend(summary.id)
        case .editAndResend: editAndResend(summary.id)
        case .addRule(let kind): addRule(kind, for: summary)
        }
    }

    /// A shortcut's command, on the request the details show.
    private func runOnShown(_ command: RequestCommand) {
        guard visibleDialog(over: window) == nil, let summary = details.summary, summary.id == details.shown else {
            return
        }
        run(command, on: summary)
    }

    /// Adds the action `win.<name>`, which runs `body`, with its keyboard shortcut, and gives it.
    /// While a dialog shows over the window, it runs `behindADialog` with the dialog instead, if
    /// it's given.
    @discardableResult
    private func add(
        _ name: String, accelerator: String, behindADialog: (@MainActor (Widget) -> Void)? = nil,
        _ body: @escaping @MainActor () -> Void
    ) -> OpaquePointer {
        let action = g_simple_action_new(name, nil)!
        connect(action, "activate") { [weak self] in
            guard let self else { return }
            // While a dialog shows over the window, its keys wait, as the others' do in their own
            // handlers.
            if let dialog = visibleDialog(over: window) {
                behindADialog?(dialog)
                return
            }
            body()
        }
        g_action_map_add_action(cast(window), cast(action))
        g_object_unref(raw(action))
        withCStrings([accelerator]) { gtk_application_set_accels_for_action(cast(app.application), "win.\(name)", $0) }
        return action
    }
}
