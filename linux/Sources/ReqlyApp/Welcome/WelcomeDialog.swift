import CGtk
import CoreInterface
import Foundation
import GtkBinding

/// Welcome to Reqly: an AdwDialog over the live window, with the app's icon, "Welcome to Reqly"
/// and "See what your apps send and receive.", then three steps in a boxed list, as the Mac's
/// window has them: capturing, setting up HTTPS, and choosing the hosts to decrypt, each with its
/// number, or a check once it's done, its words, and its button. The first step that isn't done is
/// the next one: tinted, with the suggested button, which has the keyboard's focus as Welcome
/// opens. The others keep plain buttons, so any order works. Under them, "You can change all of
/// this later in Settings." and Skip for Now, or Get Started once every step is done. Screen
/// readers hear each step once, as "Step 1, next: Capture your computer's traffic. …": with its
/// button, which takes the keyboard's focus in its row's place, or, for a step with none, as its
/// row. On a narrow window, libadwaita shows it as a bottom sheet.
@MainActor
final class WelcomeDialog {
    /// The one that shows, while it does.
    private(set) static var current: WelcomeDialog?

    let dialog: Widget
    /// The steps' rows, in order, and what each holds now.
    let rows: [Widget]
    private(set) var steps: [WelcomeStep] = []
    /// Each row's badge: its number, and the check that takes its place once it's done.
    private let badges: [(box: Widget, number: Widget, check: Widget)]
    /// Each row's suffix, which holds its button, spinner, word or link.
    private let suffixes: [Widget]
    /// Each row's title, and its words and problem under it.
    private let titles: [Widget]
    private let details: [Widget]
    /// Each row's words and its suffix, side by side, or the suffix under the words.
    let lines: [Widget]
    /// Each row's button or link, while it has one.
    private(set) var buttons: [WelcomeStep.Kind: Widget] = [:]
    let finishButton: Widget
    private unowned let window: MainWindow
    private var observer: Int?
    private var httpsObserver: Int?
    /// Whether the next step's button takes the keyboard's focus once it shows: the button that had
    /// it went, as a spinner took its place while its step changed.
    private var refocuses = false
    /// Whether capturing points a proxy setting of your desktop at Reqly, as Welcome opens: this
    /// copy sets your proxy, and GNOME's or KDE's settings are there, as Settings' General page
    /// says. Read once, as a stand-in for your settings is a file.
    private let changesDesktopProxy: Bool

    private init(window: MainWindow) {
        self.window = window
        changesDesktopProxy = !window.appModel.desktopProxy.partsToChange.isEmpty
        WelcomeStyles.install()
        dialog = cast(adw_dialog_new())
        adw_dialog_set_title(cast(dialog), WelcomeWords.title)
        adw_dialog_set_content_width(cast(dialog), 560)
        adw_dialog_set_content_height(cast(dialog), 580)

        let list = gtk_list_box_new()!
        gtk_list_box_set_selection_mode(cast(list), GTK_SELECTION_NONE)
        gtk_widget_add_css_class(list, "boxed-list")
        var rows: [Widget] = []
        var badges: [(Widget, Widget, Widget)] = []
        var suffixes: [Widget] = []
        var titles: [Widget] = []
        var details: [Widget] = []
        var lines: [Widget] = []
        for kind in WelcomeStep.Kind.allCases {
            // A row as libadwaita's action rows are, but with the button under the words where
            // they'd be squeezed beside it, as in a narrow window or with larger text.
            let row = gtk_list_box_row_new()!
            gtk_list_box_row_set_activatable(cast(row), 0)
            gtk_widget_add_css_class(row, "welcome-step")
            // A ring 26 pixels wide, its number or the check in its middle.
            let badge = gtk_stack_new()!
            gtk_widget_add_css_class(badge, "welcome-badge")
            gtk_widget_set_valign(badge, GTK_ALIGN_CENTER)
            gtk_widget_set_halign(badge, GTK_ALIGN_CENTER)
            let number = gtk_label_new(String(kind.rawValue))!
            let check = gtk_image_new_from_icon_name("object-select-symbolic")!
            for child in [number, check] {
                gtk_widget_set_halign(child, GTK_ALIGN_CENTER)
                gtk_widget_set_valign(child, GTK_ALIGN_CENTER)
                gtk_stack_add_child(cast(badge), child)
            }
            // The row's words say where the step stands.
            setAccessibleHidden(badge, true)
            let title = gtk_label_new(nil)!
            let detail = gtk_label_new(nil)!
            for label in [title, detail] {
                gtk_label_set_wrap(cast(label), 1)
                gtk_label_set_wrap_mode(cast(label), PANGO_WRAP_WORD_CHAR)
                gtk_label_set_xalign(cast(label), 0)
                // The row's words say them, with where the step stands.
                setAccessibleHidden(label, true)
            }
            gtk_widget_add_css_class(detail, "dim-label")
            gtk_widget_add_css_class(detail, "welcome-detail")
            let words = gtk_box_new(GTK_ORIENTATION_VERTICAL, 3)!
            gtk_widget_set_valign(words, GTK_ALIGN_CENTER)
            gtk_box_append(cast(words), title)
            gtk_box_append(cast(words), detail)
            let suffix = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
            gtk_widget_set_valign(suffix, GTK_ALIGN_CENTER)
            gtk_widget_set_halign(suffix, GTK_ALIGN_START)
            // The number, then the words, which get at least one and a half times the button's
            // width beside it.
            let line = WrapLine.make(spacing: 12, share: 1.5, leads: true)
            gtk_widget_add_css_class(line, "welcome-step-content")
            gtk_box_append(cast(line), badge)
            gtk_box_append(cast(line), words)
            gtk_box_append(cast(line), suffix)
            gtk_list_box_row_set_child(cast(row), line)
            gtk_list_box_append(cast(list), row)
            rows.append(row)
            badges.append((badge, number, check))
            suffixes.append(suffix)
            titles.append(title)
            details.append(detail)
            lines.append(line)
        }
        self.rows = rows
        self.titles = titles
        self.details = details
        self.lines = lines
        self.badges = badges
        self.suffixes = suffixes

        let footer = gtk_label_new(WelcomeWords.footer)!
        gtk_label_set_wrap(cast(footer), 1)
        gtk_label_set_justify(cast(footer), GTK_JUSTIFY_CENTER)
        gtk_widget_add_css_class(footer, "dim-label")
        finishButton = gtk_button_new_with_label(WelcomeWords.finish(WelcomeFacts()))
        gtk_widget_add_css_class(finishButton, "pill")
        gtk_widget_set_halign(finishButton, GTK_ALIGN_CENTER)
        let content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 18)!
        for child in [list, footer, finishButton] {
            gtk_box_append(cast(content), child)
        }
        // Up and Down go to the step before or after, and Home, End, Page Up and Page Down to the
        // first or last, as GtkListBox's would go among rows: it would go to the row, which takes
        // no focus while its step has a button, so they did nothing. Past the first or last step,
        // the focus stays, as GtkListBox has it, with the bell.
        let keys = gtk_event_controller_key_new()!
        gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
        connect(keys, "key-pressed") { [weak self] (arguments: Arguments) in
            let modifiers = GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue | GDK_ALT_MASK.rawValue
            guard let self, arguments.flags(3) & modifiers == 0, let move = Self.move(arguments.uint(1)) else {
                return
            }
            arguments.returns(go(move, in: list))
        }
        gtk_widget_add_controller(list, keys)

        let page = adw_status_page_new()!
        // Its icon and title a size smaller, so the steps show whole in a window of usual height.
        gtk_widget_add_css_class(page, "compact")
        adw_status_page_set_icon_name(cast(page), App.id)
        adw_status_page_set_title(cast(page), WelcomeWords.title)
        adw_status_page_set_description(cast(page), WelcomeWords.description)
        adw_status_page_set_child(cast(page), content)
        let header = adw_header_bar_new()!
        adw_header_bar_set_show_title(cast(header), 0)
        let toolbar = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(toolbar), header)
        adw_toolbar_view_set_content(cast(toolbar), page)
        // Its toasts, such as Set Up HTTPS…'s when this test run can't, show over it.
        let overlay = adw_toast_overlay_new()!
        adw_toast_overlay_set_child(cast(overlay), toolbar)
        adw_dialog_set_child(cast(dialog), overlay)

        connect(finishButton, "clicked") { [weak self] in
            guard let self else { return }
            _ = adw_dialog_close(cast(dialog))
        }
        connect(dialog, "closed") { [weak self] in self?.closed() }
        // Back on top, as Set Up HTTPS… or Settings closes over it, the next step's button has
        // the keyboard's focus, once the window has given it back.
        let shown = dialog
        connect(raw(window.window), "notify::visible-dialog", whileAlive: raw(dialog)) { [weak self] in
            guard let self, visibleDialog(over: self.window.window) == shown else { return }
            var frames = 0
            tick(shown) { [weak self] in
                frames += 1
                guard frames >= 3 else { return true }
                if let self, visibleDialog(over: self.window.window) == shown {
                    focusNext()
                }
                return false
            }
        }
        let app = window.appModel
        observer = app.observe { [weak self] in self?.show() }
        httpsObserver = app.https.observe { [weak self] in self?.show() }
        show()
    }

    /// Shows Welcome over `window`, the live one, or brings it back to the front there, with the
    /// keyboard's focus on the next step's button.
    static func present(over window: MainWindow) {
        if let current {
            current.focusNext()
            return
        }
        let welcome = WelcomeDialog(window: window)
        current = welcome
        adw_dialog_set_focus(cast(welcome.dialog), welcome.nextButton)
        adw_dialog_present(cast(welcome.dialog), window.window)
        // libadwaita focuses the dialog's own first widget in its second frame, so the next
        // step's button takes it after that.
        var frames = 0
        tick(welcome.dialog) { [weak welcome] in
            frames += 1
            guard frames >= 3, let welcome else { return frames < 3 }
            welcome.focusNext()
            return false
        }
    }

    /// The button of the next step, or Get Started once every step is done.
    var nextButton: Widget {
        WelcomeWords.next(facts).flatMap { buttons[$0] } ?? finishButton
    }

    /// Gives the next step's button the keyboard's focus.
    private func focusNext() {
        gtk_widget_grab_focus(nextButton)
    }

    /// Where a key that goes up and down a list goes, if it's one.
    private static func move(_ key: UInt32) -> WelcomeKeys.Move? {
        let moves: [(keys: [Int32], move: WelcomeKeys.Move)] = [
            ([GDK_KEY_Up, GDK_KEY_KP_Up], .previous), ([GDK_KEY_Down, GDK_KEY_KP_Down], .next),
            ([GDK_KEY_Home, GDK_KEY_KP_Home, GDK_KEY_Page_Up, GDK_KEY_KP_Page_Up], .first),
            ([GDK_KEY_End, GDK_KEY_KP_End, GDK_KEY_Page_Down, GDK_KEY_KP_Page_Down], .last),
        ]
        return moves.first { $0.keys.contains { UInt32($0) == key } }?.move
    }

    /// Gives the keyboard's focus to the step `move` goes to from the one that has it in `list`:
    /// to its button, or its row while it has none. Says whether the key was Welcome's.
    private func go(_ move: WelcomeKeys.Move, in list: Widget) -> Bool {
        guard let root = gtk_widget_get_root(list), let focus = gtk_root_get_focus(root),
            let index = rows.firstIndex(where: { focus == $0 || gtk_widget_is_ancestor(focus, $0) != 0 })
        else { return false }
        let step = WelcomeKeys.step(move, from: index, of: rows.count)
        guard step == index else {
            let kind = steps.indices.contains(step) ? steps[step].kind : nil
            gtk_widget_grab_focus(kind.flatMap { buttons[$0] } ?? rows[step])
            return true
        }
        // As GtkListBox does at its ends: the bell, unless the list's keynav-failed handler
        // moves the focus on, past the list.
        let isUp = move == .previous || move == .first
        if gtk_widget_keynav_failed(list, isUp ? GTK_DIR_UP : GTK_DIR_DOWN) == 0 {
            gtk_widget_child_focus(cast(root), isUp ? GTK_DIR_TAB_BACKWARD : GTK_DIR_TAB_FORWARD)
        }
        return true
    }

    private func closed() {
        let app = window.appModel
        if let observer {
            app.stopObserving(observer)
        }
        if let httpsObserver {
            app.https.stopObserving(httpsObserver)
        }
        (observer, httpsObserver) = (nil, nil)
        if Self.current === self {
            Self.current = nil
            // The offer to report a crash waits for Welcome.
            let app = window.app
            idle {
                app.offerCrash()
                return false
            }
        }
    }

    // MARK: - The steps

    /// What the app knows now, as Welcome needs it.
    var facts: WelcomeFacts {
        let app = window.appModel
        let https = app.https
        let capture: WelcomeFacts.Capture =
            switch app.capture {
            case .capturing: .capturing
            case .starting: .starting
            case .stopping: .stopping
            case .stopped: .stopped
            }
        let hosts = https.state?.hosts
        return WelcomeFacts(
            capture: capture, captureProblem: app.problem, isSessionOpen: app.session != nil,
            isOpening: app.isOpening, changesDesktopProxy: changesDesktopProxy, port: app.port,
            https: https.state?.status,
            isHTTPSWorking: https.isWorking,
            httpsProblem: https.readProblem ?? (https.state == nil ? https.problem : nil),
            decryptsEveryHost: hosts?.includesEveryHost ?? false,
            hostsOn: hosts?.entries.filter(\.isOn).count ?? 0)
    }

    /// Each step as it stands now: its badge, its words and its action, changed only where they
    /// changed. A button that had the keyboard's focus and goes gives it to the next step's.
    private func show() {
        let facts = facts
        let new = WelcomeWords.steps(facts)
        let focus = gtk_widget_get_root(dialog).flatMap { gtk_root_get_focus($0) }
        var lostFocus = false
        for (index, step) in new.enumerated() {
            let old = steps.indices.contains(index) ? steps[index] : nil
            guard old != step else { continue }
            let row = rows[index]
            gtk_label_set_text(cast(titles[index]), step.title)
            let subtitle = [step.detail, step.problem].compactMap { $0 }.joined(separator: "\n")
            gtk_label_set_text(cast(details[index]), subtitle)
            // The row's label says its words, with where the step stands.
            setAccessibleLabel(row, step.spoken)
            for (progress, style) in [(WelcomeProgress.next, "welcome-next"), (.done, "welcome-done")] {
                if step.progress == progress {
                    gtk_widget_add_css_class(row, style)
                } else {
                    gtk_widget_remove_css_class(row, style)
                }
            }
            let badge = badges[index]
            for (progress, style) in [(WelcomeProgress.next, "next"), (.done, "done"), (.later, "later")] {
                if step.progress == progress {
                    gtk_widget_add_css_class(badge.box, style)
                } else {
                    gtk_widget_remove_css_class(badge.box, style)
                }
            }
            gtk_stack_set_visible_child(cast(badge.box), step.progress == .done ? badge.check : badge.number)
            if old?.action != step.action {
                if let button = buttons[step.kind], let focus,
                    focus == button || gtk_widget_is_ancestor(focus, button) != 0
                {
                    lostFocus = true
                }
                showAction(step, in: suffixes[index])
                // One stop for each step, so screen readers hear its words once, not the row's and
                // then its button's: the button, which says them too, or the row while there's none.
                let button = buttons[step.kind]
                gtk_widget_set_focusable(row, cBool(button == nil))
                if let button, focus == row {
                    gtk_widget_grab_focus(button)
                }
            }
            if let button = buttons[step.kind] {
                setAccessibleDescription(button, step.spoken)
                if case .button = step.action {
                    if step.progress == .next {
                        gtk_widget_add_css_class(button, "suggested-action")
                    } else {
                        gtk_widget_remove_css_class(button, "suggested-action")
                    }
                }
            }
        }
        steps = new
        let isFinished = WelcomeWords.next(facts) == nil
        gtk_button_set_label(cast(finishButton), WelcomeWords.finish(facts))
        if isFinished {
            gtk_widget_add_css_class(finishButton, "suggested-action")
        } else {
            gtk_widget_remove_css_class(finishButton, "suggested-action")
        }
        // Return takes Get Started once every step is done, as on the Mac.
        adw_dialog_set_default_widget(cast(dialog), isFinished ? finishButton : nil)
        // A button that had the focus and went gives it to the next step's, now or once there's
        // one, as when a spinner shows while capturing starts.
        if lostFocus || refocuses {
            let isWaiting = WelcomeWords.next(facts).map { buttons[$0] == nil } ?? false
            refocuses = isWaiting
            if !isWaiting {
                focusNext()
            }
        }
    }

    /// The step's button, spinner, word or link, in place of what `suffix` held.
    private func showAction(_ step: WelcomeStep, in suffix: Widget) {
        DetailsBlocks.empty(suffix)
        buttons[step.kind] = nil
        let made: Widget?
        switch step.action {
        case .button(let label):
            let button = gtk_button_new_with_label(label)!
            connect(button, "clicked") { [weak self] in self?.act(step.kind) }
            buttons[step.kind] = button
            made = button
        case .link(let label):
            let link = gtk_button_new_with_label(label)!
            gtk_widget_add_css_class(link, "flat")
            gtk_widget_add_css_class(link, "accent")
            gtk_widget_set_tooltip_text(link, WelcomeWords.hostsTooltip)
            connect(link, "clicked") { [weak self] in self?.act(step.kind) }
            buttons[step.kind] = link
            made = link
        case .tag(let word):
            let tag = gtk_label_new(word)!
            gtk_widget_add_css_class(tag, "dim-label")
            gtk_widget_add_css_class(tag, "welcome-tag")
            // The row's words say it's done.
            setAccessibleHidden(tag, true)
            made = tag
        case .working(let name):
            let spinner = HTTPSWidgets.spinner()
            gtk_widget_set_size_request(spinner, 16, 16)
            setAccessibleLabel(spinner, name)
            made = spinner
        case .none:
            made = nil
        }
        if let made {
            gtk_box_append(cast(suffix), made)
        }
    }

    /// A step's button: Start Capturing or Try Again; Set Up HTTPS…, over Welcome; Choose
    /// Hosts…, or the hosts' count, which opens Settings on HTTPS.
    private func act(_ kind: WelcomeStep.Kind) {
        switch kind {
        case .capture:
            let app = window.appModel
            Task { await app.setCapturing(true) }
        case .https:
            window.setUpHTTPS()
        case .hosts:
            window.showHTTPSSettings()
        }
    }

    /// Runs a step's button, as a click does, for the self-check.
    func press(_ kind: WelcomeStep.Kind) {
        if let button = buttons[kind] {
            emit(raw(button), "clicked")
        }
    }

    /// Closes Welcome, as Skip for Now does.
    func close() {
        _ = adw_dialog_close(cast(dialog))
    }
}

/// Welcome's styles on top of libadwaita's: the steps' numbers in rings, in the accent color on
/// the next step, and a check on the accent color once done; the next step's row tinted.
@MainActor
enum WelcomeStyles {
    private static let css = """
        .welcome-badge { min-width: 26px; min-height: 26px; border-radius: 13px; font-weight: bold; }
        .welcome-badge.next { box-shadow: inset 0 0 0 2px @accent_color; color: @accent_color; }
        .welcome-badge.later {
            box-shadow: inset 0 0 0 1.5px alpha(currentColor, 0.3);
            color: alpha(currentColor, 0.6);
        }
        .welcome-badge.done { background-color: @accent_bg_color; color: @accent_fg_color; }
        row.welcome-next { background-color: alpha(@accent_bg_color, 0.1); }
        .welcome-tag { font-weight: 500; }
        .welcome-step-content { min-height: 38px; margin: 6px 12px; }
        .welcome-detail { font-size: smaller; }
        """

    private static var isInstalled = false

    static func install() {
        guard !isInstalled, let display = gdk_display_get_default() else { return }
        isInstalled = true
        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(provider, css)
        gtk_style_context_add_provider_for_display(
            display, cast(provider), UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    }
}
