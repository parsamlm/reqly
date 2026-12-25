import BodyKit
import CGtk
import CGtkSource
import GtkBinding

/// Your Android App…, from the Devices window's Android Emulators page and its Phones and Tablets
/// page: how your own Android app's debug builds trust Reqly's certificate, as the Mac's sheet and
/// Windows' dialog say it. An AdwDialog over the Devices window, its page in order: what Android
/// trusts; Add the Config, with the debug builds' network security config; Name It in the
/// Manifest, with the attribute and what Android ignores then; Run a Debug Build, and what an app
/// with a config of its own adds; Release Builds Too, an expander row closed at first, with the
/// config for every build and its warning, which scrolls into view as it opens; and what no
/// config changes, with More on reqly.net. Its words are ``AndroidAppWords``'.
///
/// Each snippet is the core's own, in a code view colored as a body's XML is, which keeps its
/// lines whole and scrolls sideways where the dialog is narrow, with Copy beside it, which copies
/// it exactly and says "Copied" in a toast over the dialog. Screen readers hear the dialog by its
/// title, described by what Android trusts, each code view by its file or what it is, described by
/// its step's words, and each Copy by what it copies. Code in the words stays on one line. Escape
/// and Ctrl+W close it, as its close button does.
///
/// The Devices window makes it once and presents it again each time, from the start: Release
/// Builds Too closed, and the page at its top, as Settings is, through presentKept(_:over:).
@MainActor
final class AndroidAppDialog {
    let dialog: Widget
    let page: Widget
    /// Release Builds Too, and its row that opens and closes it, which takes the keyboard's focus.
    let releaseRow: Widget
    let releaseHeader: Widget
    /// Each snippet's code view, and its Copy.
    let codes: [AndroidAppWords.Snippet: CodeView]
    let copyButtons: [AndroidAppWords.Snippet: Widget]
    let moreLink: Widget

    init() {
        // A dialog for screen readers itself, as an alert is, named by its title and described by
        // what Android trusts, said as it opens. libadwaita 1.5.0 gives the role only to its sheet
        // inside, which it names nothing, so screen readers heard just "dialog"; 1.6 and later
        // give it to the dialog, named by its title, as this does, and describe it by nothing.
        dialog = makeWidget(adw_dialog_get_type(), role: GTK_ACCESSIBLE_ROLE_DIALOG)
        // Kept for as long as the Devices window is, rather than freed as it closes.
        g_object_ref_sink(raw(dialog))
        adw_dialog_set_title(cast(dialog), AndroidAppWords.title)
        // Wide enough for the manifest attribute's line whole, where the window has room.
        adw_dialog_set_content_width(cast(dialog), 700)
        adw_dialog_set_content_height(cast(dialog), 640)
        if !LibraryVersion.adwaita(atLeast: 6) {
            setAccessibleLabel(dialog, AndroidAppWords.title)
        }
        setAccessibleDescription(dialog, AndroidAppWords.intro)

        // Over the page, so Copy's toast shows in the dialog rather than behind it.
        let toasts: Widget = adw_toast_overlay_new()
        var codes: [AndroidAppWords.Snippet: CodeView] = [:]
        var copyButtons: [AndroidAppWords.Snippet: Widget] = [:]
        var lines: [AndroidAppWords.Snippet: Widget] = [:]
        for snippet in AndroidAppWords.Snippet.allCases {
            let code = CodeView(Self.codeText(snippet), label: snippet.name)
            // A snippet to copy whole, so without the line numbers a body has.
            gtk_source_view_set_show_line_numbers(cast(code.view), 0)
            gtk_widget_set_hexpand(code.widget, 1)
            let copy = HTTPSWidgets.copyButton(snippet.text, label: snippet.copy) {
                DetailsBlocks.toast("Copied", from: toasts)
            }
            gtk_widget_set_valign(copy, GTK_ALIGN_START)
            let line = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
            gtk_box_append(cast(line), code.widget)
            gtk_box_append(cast(line), copy)
            codes[snippet] = code
            copyButtons[snippet] = copy
            lines[snippet] = line
        }
        self.codes = codes
        self.copyButtons = copyButtons

        page = adw_preferences_page_new()
        let intro = adw_preferences_group_new()!
        adw_preferences_group_add(cast(intro), Self.paragraph(AndroidAppWords.intro))

        // Screen readers hear each step's words with what takes the keyboard's focus in it: the
        // code, Release Builds Too and More on reqly.net, described by them. Run a Debug Build's,
        // with nothing to focus, can be selected, which Tab goes to, so they hear them too.
        let config = Self.group(AndroidAppWords.configTitle)
        let saveIt = Self.paragraph(AndroidAppWords.config)
        adw_preferences_group_add(cast(config), saveIt)
        adw_preferences_group_add(cast(config), lines[.config]!)
        setAccessibleRelation(codes[.config]!.view, GTK_ACCESSIBLE_RELATION_DESCRIBED_BY, [saveIt])

        let manifest = Self.group(AndroidAppWords.manifestTitle)
        let addIt = Self.paragraph(AndroidAppWords.manifest)
        adw_preferences_group_add(cast(manifest), addIt)
        adw_preferences_group_add(cast(manifest), lines[.manifestAttribute]!)
        setAccessibleRelation(codes[.manifestAttribute]!.view, GTK_ACCESSIBLE_RELATION_DESCRIBED_BY, [addIt])
        // A note on what follows from the attribute, after it, which Tab goes to, as Run a Debug
        // Build's paragraphs.
        let cleartext = Self.paragraph(AndroidAppWords.cleartext, selectable: true)
        gtk_widget_add_css_class(cleartext, "dim-label")
        gtk_widget_set_margin_top(cleartext, 8)
        adw_preferences_group_add(cast(manifest), cleartext)

        let run = Self.group(AndroidAppWords.runTitle)
        adw_preferences_group_add(cast(run), Self.paragraph(AndroidAppWords.run, selectable: true))
        let existing = Self.paragraph(AndroidAppWords.existingConfig, selectable: true)
        gtk_widget_add_css_class(existing, "dim-label")
        gtk_widget_set_margin_top(existing, 8)
        adw_preferences_group_add(cast(run), existing)

        // Closed at first: a build you publish that trusts the certificates you install lets
        // anyone who installs one read its HTTPS, which screen readers hear before it opens.
        releaseRow = adw_expander_row_new()
        adw_preferences_row_set_use_markup(cast(releaseRow), 0)
        adw_preferences_row_set_title(cast(releaseRow), AndroidAppWords.releaseTitle)
        releaseHeader = Self.firstDescendant(of: releaseRow, type: adw_action_row_get_type()) ?? releaseRow
        let releaseWords = gtk_box_new(GTK_ORIENTATION_VERTICAL, 12)!
        gtk_widget_set_margin_start(releaseWords, 12)
        gtk_widget_set_margin_end(releaseWords, 12)
        gtk_widget_set_margin_top(releaseWords, 12)
        gtk_widget_set_margin_bottom(releaseWords, 12)
        let useIt = Self.paragraph(AndroidAppWords.release)
        gtk_box_append(cast(releaseWords), useIt)
        gtk_box_append(cast(releaseWords), lines[.releaseBuilds]!)
        setAccessibleRelation(codes[.releaseBuilds]!.view, GTK_ACCESSIBLE_RELATION_DESCRIBED_BY, [useIt])
        // Described by the warning's words, rather than by its paragraph, which is in what it opens,
        // so screen readers hear it while it's closed. An action row's template describes it by
        // its subtitle, which GTK 4.14 says in place of the description, and which this one
        // doesn't have, as in ChoiceRows.
        gtk_accessible_reset_relation(cast(releaseHeader), GTK_ACCESSIBLE_RELATION_DESCRIBED_BY)
        setAccessibleDescription(releaseHeader, AndroidAppWords.shown(AndroidAppWords.release))
        // A row that holds them, which neither takes the keyboard's focus nor does anything
        // pressed, so Tab goes from the expander straight to the code.
        let releaseHolder = gtk_list_box_row_new()!
        gtk_list_box_row_set_activatable(cast(releaseHolder), 0)
        gtk_list_box_row_set_selectable(cast(releaseHolder), 0)
        gtk_widget_set_focusable(releaseHolder, 0)
        gtk_list_box_row_set_child(cast(releaseHolder), releaseWords)
        adw_expander_row_add_row(cast(releaseRow), releaseHolder)
        let release = adw_preferences_group_new()!
        adw_preferences_group_add(cast(release), releaseRow)
        // At the page's bottom edge, what it opens would open out of sight, so the page scrolls to
        // it as it opens, by a click as by the keyboard, as on the Mac and Windows.
        let opens = releaseRow
        let revealer = Self.firstDescendant(of: releaseRow, type: gtk_revealer_get_type())
        connect(releaseRow, "notify::expanded") { AndroidAppDialog.scrollIntoView(opens, once: revealer) }

        let after = adw_preferences_group_new()!
        let pins = Self.paragraph(AndroidAppWords.pins)
        gtk_widget_add_css_class(pins, "dim-label")
        adw_preferences_group_add(cast(after), pins)
        moreLink = gtk_link_button_new_with_label(AndroidAppWords.help, AndroidAppWords.more)
        gtk_widget_set_halign(moreLink, GTK_ALIGN_START)
        setAccessibleRelation(moreLink, GTK_ACCESSIBLE_RELATION_DESCRIBED_BY, [pins])
        Self.addStyles()
        gtk_widget_add_css_class(moreLink, "android-app-link")
        adw_preferences_group_add(cast(after), moreLink)

        for group in [intro, config, manifest, run, release, after] {
            adw_preferences_page_add(cast(page), cast(group))
        }
        let header = adw_header_bar_new()!
        let toolbar = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(toolbar), header)
        adw_toolbar_view_set_content(cast(toolbar), page)
        adw_toast_overlay_set_child(cast(toasts), toolbar)
        adw_dialog_set_child(cast(dialog), toasts)

        // As Keyboard Shortcuts: the Devices window's own Ctrl+W waits while a dialog shows.
        let shown = dialog
        addKeys("<Control>w", to: dialog) {
            adw_dialog_close(cast(shown))
            return true
        }
    }

    isolated deinit {
        g_object_unref(raw(dialog))
    }

    /// Shows the dialog over `window`, the Devices window, from the start.
    func present(over window: Widget) {
        if gtk_widget_get_mapped(dialog) == 0 {
            adw_expander_row_set_expanded(cast(releaseRow), 0)
            adw_preferences_page_scroll_to_top(cast(page))
        }
        presentKept(dialog, over: window)
    }

    /// Whether it shows over its window.
    var isShowing: Bool {
        gtk_widget_get_root(dialog).map { visibleDialog(over: cast($0)) == dialog } ?? false
    }

    /// `snippet`'s text, colored as XML: the attribute as it is in its element.
    nonisolated static func codeText(_ snippet: AndroidAppWords.Snippet) -> CodeText {
        let text = snippet.text
        guard snippet == .manifestAttribute else {
            return CodeText(text: text, tokens: MarkupSyntax.tokens(in: text), isCode: true)
        }
        let element = "<application "
        let start = element.utf16.count
        let tokens = MarkupSyntax.tokens(in: element + text).compactMap { token in
            var token = token
            token.location -= start
            return token.location >= 0 ? token : nil
        }
        return CodeText(text: text, tokens: tokens, isCode: true)
    }

    /// Scrolls the page until all of `row`, Release Builds Too, is in view as it opens, or, if it's
    /// taller than the page shows, until its title is at the top. It waits until `revealer` has
    /// slid it open and GTK has laid it out so, as before then it isn't as tall yet, and gives up
    /// after about two seconds, or once it closes again.
    private static func scrollIntoView(_ row: Widget, once revealer: Widget?) {
        guard adw_expander_row_get_expanded(cast(row)) != 0,
            let scroller = gtk_widget_get_ancestor(row, gtk_scrolled_window_get_type()),
            let scroll = gtk_scrolled_window_get_vadjustment(cast(scroller))
        else { return }
        var frames = 0
        var revealedAt: Int?
        tick(row) {
            frames += 1
            guard adw_expander_row_get_expanded(cast(row)) != 0, frames <= 120 else { return false }
            if revealedAt == nil, revealer.map({ gtk_revealer_get_child_revealed(cast($0)) != 0 }) ?? true {
                revealedAt = frames
            }
            // From the second frame after, once GTK has laid it out open.
            guard let revealedAt, frames >= revealedAt + 2 else { return true }
            var bounds = graphene_rect_t()
            guard gtk_widget_compute_bounds(row, scroller, &bounds) != 0 else { return false }
            let top = Double(bounds.origin.y)
            let below = top + Double(bounds.size.height) - gtk_adjustment_get_page_size(scroll)
            if below > 0 {
                // GTK keeps it within the page's ends.
                gtk_adjustment_set_value(scroll, gtk_adjustment_get_value(scroll) + min(below, top))
            }
            return false
        }
    }

    private static func group(_ title: String) -> Widget {
        let group = adw_preferences_group_new()!
        adw_preferences_group_set_title(cast(group), title)
        return group
    }

    private static var hasStyles = false

    /// The link in line with the paragraph over it, without a button's padding at its sides.
    private static func addStyles() {
        guard !hasStyles, let display = gdk_display_get_default() else { return }
        hasStyles = true
        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(provider, "button.android-app-link { padding-left: 0; padding-right: 0; }")
        gtk_style_context_add_provider_for_display(
            display, cast(provider), UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    }

    /// A paragraph in a group, outside its list, its code in monospace. A long path breaks where
    /// it must, so it never makes the dialog wider than a narrow window. One that's `selectable`
    /// takes the keyboard's focus, as the details' notes do.
    private static func paragraph(_ words: String, selectable: Bool = false) -> Widget {
        let label = gtk_label_new(nil)!
        gtk_label_set_markup(cast(label), AndroidAppWords.markup(words))
        gtk_label_set_wrap(cast(label), 1)
        gtk_label_set_wrap_mode(cast(label), PANGO_WRAP_WORD_CHAR)
        gtk_label_set_xalign(cast(label), 0)
        gtk_label_set_selectable(cast(label), cBool(selectable))
        return label
    }

    /// The first widget of `type` under `widget`, depth first, such as the row an expander row
    /// opens and closes by.
    private static func firstDescendant(of widget: Widget, type: GType) -> Widget? {
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
            if g_type_check_instance_is_a(cast(current), type) != 0 {
                return current
            }
            if let found = firstDescendant(of: current, type: type) {
                return found
            }
            child = gtk_widget_get_next_sibling(current)
        }
        return nil
    }
}
