import AppSetup
import CGtk
import Foundation
import GtkBinding
import LinuxDesktop

// Reqly's reports of its own crashes, in the app: the run's own file, the crash an earlier run
// left, and the offer to report it, as the Mac and Windows make it. The files and the issue's
// words are ``CrashReports``'.

extension App {
    /// What this run says of itself, in its file, in issues and on About's Troubleshooting page:
    /// Reqly's version, the program, the system, the desktop and its display, and the libraries.
    var runDetails: CrashReports.Details {
        let display: String
        switch gdk_display_get_default().map({ typeName(raw($0)) }) {
        case "GdkWaylandDisplay": display = "Wayland"
        case "GdkX11Display": display = "X11"
        case let other?: display = other
        case nil: display = "no display"
        }
        let desktop = ProcessInfo.processInfo.environment["XDG_CURRENT_DESKTOP"].flatMap { $0.isEmpty ? nil : $0 }
        let libraries = [
            "GTK \(LibraryVersion.gtk)", "libadwaita \(LibraryVersion.adwaita)",
            "GtkSourceView \(LibraryVersion.sourceView)", "GLib \(LibraryVersion.glib)",
        ]
        return CrashReports.Details(
            version: Self.version, program: ProxyGuard.currentExecutable, system: CrashReports.systemName,
            desktop: desktop.map { "\($0) on \(display)" } ?? display, libraries: libraries.joined(separator: ", "))
    }

    /// As the first Reqly starts: makes this run's file, which takes its standard error unless
    /// something else has it. A launch that hands its files to the Reqly that's running never gets
    /// here, so it makes no file.
    func startCrashReports() {
        let details = runDetails
        let folder = model.folders.crashReportsFolder
        let takesStandardError = CrashReports.RunFile.takesStandardError(
            options: options, isTerminal: isatty(STDERR_FILENO) != 0)
        do {
            runFile = try CrashReports.RunFile.make(
                in: folder, details: details, takesStandardError: takesStandardError)
            if takesStandardError {
                // GLib may have taken the standard error for the journal's, as it was until now.
                logToStandardStreams()
            }
        } catch {
            AppLog.write("couldn't make this run's file in \(folder.path): \(error)")
        }
    }

    /// As the live window first shows: looks on a thread of its own for a crash an earlier run
    /// left, to offer over it. Not before: a launch with only files may never show the live
    /// window, and leaves the crash for the next launch that does.
    private func lookForCrashes() {
        let details = runDetails
        let folder = model.folders.crashReportsFolder
        let since = model.settings.crashReportsCheckedAt
        let checked = Date()
        Task.detached { [weak self] in
            let crash = CrashReports.find(in: folder, since: since, details: details)
            await self?.crashFound(crash, checkedAt: checked)
        }
    }

    /// The look for a crash is done, at `checkedAt`, which your settings keep, so each crash is
    /// offered once.
    private func crashFound(_ crash: CrashReports.Crash?, checkedAt: Date) {
        do {
            try model.changeSettings { $0.crashReportsCheckedAt = checkedAt }
        } catch {
            AppLog.write("couldn't save when Reqly looked for its crashes: \(error.localizedDescription)")
        }
        guard let crash else { return }
        AppLog.write("found a crash to offer, in \(crash.file.lastPathComponent)")
        foundCrash = crash
        offerCrash()
    }

    /// The live window shows: the first time, Reqly looks for a crash, and once it's on the
    /// screen, the crash found is offered, after Welcome if that shows by itself; and the first
    /// time, a run given `--smoke-crash` crashes.
    func liveWindowPresented(_ window: MainWindow) {
        if !hasLookedForCrashes {
            hasLookedForCrashes = true
            lookForCrashes()
        }
        window.whenMapped { [weak self] in self?.offerCrash() }
        if let kind = options.smokeCrash, !hasCrashedOnPurpose {
            hasCrashedOnPurpose = true
            SmokeCrash.start(kind, app: self)
        }
    }

    /// Offers the crash found, over the live window, once that's on the screen and Welcome, if it
    /// shows by itself, has closed.
    func offerCrash() {
        guard let crash = foundCrash, let window = liveWindow, gtk_widget_get_mapped(window.window) != 0,
            WelcomeDialog.current == nil, !MainWindow.welcomeIsDue, CrashOffer.current == nil
        else { return }
        foundCrash = nil
        CrashOffer.present(crash, over: window)
    }
}

/// The offer to report an earlier run's crash, as the Mac's and Windows' windows make it: an alert
/// over the live window that says when it happened and shows what the issue will say, with Show
/// in Files, which shows Swift's full report in your file manager, to attach, and Copy Details.
/// Report on GitHub… opens a new issue in your browser, filled in, for you to read and submit.
/// Nothing is sent by itself. A test run only notes the link: see ``Links``.
@MainActor
final class CrashOffer {
    /// The offer that shows, until it has closed.
    private(set) static var current: CrashOffer?

    static let heading = "Reqly Quit Unexpectedly"
    static let copy = "Copy Details"
    static let copied = "Copied"
    static let show = "Show in Files"
    static let showHelp = "Shows the full report, to attach to the issue."
    static let dontReport = "Don't Report"
    static let report = "Report on GitHub…"
    /// What screen readers call what the issue says.
    static let detailsName = "Crash details"

    /// What it says of the crash, as Windows' says it.
    static func body(_ date: Date) -> String {
        let day = date.formatted(date: .complete, time: .omitted)
        let time = date.formatted(date: .omitted, time: .shortened)
        return "It happened on \(day) at \(time). You can report it on GitHub, so it gets fixed. Reqly opens a new "
            + "issue in your browser with the details below. Add what you were doing, and attach the full report "
            + "if you like, then submit it yourself. Nothing is sent until you do."
    }

    let crash: CrashReports.Crash
    let alert: Widget
    let copyButton: Widget
    let showButton: Widget
    /// What the issue says, which you can select, and its box, which scrolls.
    let details: Widget
    let scrolled: Widget
    /// When the details first showed, in microseconds of the monotonic clock.
    private var shownAt: gint64?
    private weak var window: MainWindow?

    /// Offers `crash` over `window`, the live one.
    static func present(_ crash: CrashReports.Crash, over window: MainWindow) {
        let offer = CrashOffer(crash, window: window)
        current = offer
        presentHeard(offer.alert, over: window.window)
    }

    private init(_ crash: CrashReports.Crash, window: MainWindow) {
        self.crash = crash
        self.window = window
        alert = cast(adw_alert_dialog_new(Self.heading, Self.body(crash.date)))
        // Wide, for the issue's lines, from libadwaita 1.6, which has the setting.
        typealias PreferWide = @convention(c) (Widget?, gboolean) -> Void
        if let preferWide = Newer.lookup("adw_alert_dialog_set_prefer_wide_layout", as: PreferWide.self) {
            preferWide(alert, 1)
        }
        details = gtk_label_new(crash.body)
        gtk_label_set_selectable(cast(details), 1)
        // A long line, as a frame's or GLib's can be, wraps, wherever it has to, so nothing of it
        // is out of sight to the side.
        gtk_label_set_wrap(cast(details), 1)
        gtk_label_set_wrap_mode(cast(details), PANGO_WRAP_WORD_CHAR)
        gtk_label_set_xalign(cast(details), 0)
        gtk_label_set_yalign(cast(details), 0)
        gtk_widget_add_css_class(details, "monospace")
        gtk_widget_set_margin_start(details, 12)
        gtk_widget_set_margin_end(details, 12)
        gtk_widget_set_margin_top(details, 8)
        gtk_widget_set_margin_bottom(details, 8)
        // And without a hyphen where a long name breaks, which isn't in the issue.
        let attributes = pango_attr_list_new()
        pango_attr_list_insert(attributes, pango_attr_insert_hyphens_new(0))
        gtk_label_set_attributes(cast(details), attributes)
        pango_attr_list_unref(attributes)
        setAccessibleLabel(details, Self.detailsName)
        scrolled = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(cast(scrolled), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(cast(scrolled), details)
        gtk_scrolled_window_set_min_content_height(cast(scrolled), 160)
        gtk_scrolled_window_set_max_content_height(cast(scrolled), 260)
        gtk_scrolled_window_set_propagate_natural_height(cast(scrolled), 1)
        gtk_widget_add_css_class(scrolled, "card")
        copyButton = gtk_button_new_with_label(Self.copy)
        showButton = gtk_button_new_with_label(Self.show)
        gtk_widget_set_tooltip_text(showButton, Self.showHelp)
        let buttons = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12)!
        gtk_widget_set_halign(buttons, GTK_ALIGN_CENTER)
        for button in [showButton, copyButton] {
            gtk_widget_add_css_class(button, "pill")
            gtk_box_append(cast(buttons), button)
        }
        let extra = gtk_box_new(GTK_ORIENTATION_VERTICAL, 12)!
        gtk_box_append(cast(extra), scrolled)
        gtk_box_append(cast(extra), buttons)
        adw_alert_dialog_set_extra_child(cast(alert), extra)
        adw_alert_dialog_add_response(cast(alert), "dont-report", Self.dontReport)
        adw_alert_dialog_add_response(cast(alert), "report", Self.report)
        adw_alert_dialog_set_response_appearance(cast(alert), "report", ADW_RESPONSE_SUGGESTED)
        adw_alert_dialog_set_default_response(cast(alert), "report")
        adw_alert_dialog_set_close_response(cast(alert), "dont-report")
        nameAlert(alert)
        connect(details, "map") { [weak self] in
            guard let self, shownAt == nil else { return }
            shownAt = g_get_monotonic_time()
        }
        let focus = gtk_event_controller_focus_new()!
        connect(focus, "leave") { [weak self] in self?.detailsLeft() }
        gtk_widget_add_controller(details, focus)
        connect(copyButton, "clicked") { [weak self] in self?.copyDetails() }
        connect(showButton, "clicked") { [weak self] in self?.showInFiles() }
        connect(alert, "response") { [weak self] (arguments: Arguments) in
            if arguments.string(1) == "report" {
                self?.openIssue()
            }
        }
        // libadwaita 1.5 says "closed" just before "response", and later ones after it, so the
        // offer goes once both have come.
        connect(alert, "closed") { [weak self, weak window] in
            guard let self else { return }
            idle {
                if Self.current === self {
                    Self.current = nil
                }
                return false
            }
            window?.keepFocusAfterDialog()
        }
    }

    /// libadwaita 1.9 gives the details the keyboard's focus for a moment as the offer shows, and
    /// GTK selects all of them as they take it, which scrolls them to their end. So as they lose a
    /// focus they had before they'd shown for a second, nothing is selected, and they show from the
    /// top, with what happened.
    private func detailsLeft() {
        guard shownAt.map({ g_get_monotonic_time() - $0 < 1_000_000 }) ?? true else { return }
        gtk_label_select_region(cast(details), 0, 0)
        gtk_adjustment_set_value(gtk_scrolled_window_get_vadjustment(cast(scrolled)), 0)
    }

    /// Copies what the issue says, and the button says so.
    func copyDetails() {
        gdk_clipboard_set_text(gtk_widget_get_clipboard(copyButton), crash.body)
        gtk_button_set_label(cast(copyButton), Self.copied)
    }

    /// Shows the full report in your file manager, to attach it to the issue.
    func showInFiles() {
        Links.showInFiles(crash.file, from: window?.window)
    }

    /// Opens the new issue, filled in, in your browser, as Report on GitHub… does.
    func openIssue() {
        let link = crash.link
        AppLog.write("reporting the crash: a new issue, \(link.utf8.count) characters long")
        Links.open(link, from: window?.window)
    }
}
