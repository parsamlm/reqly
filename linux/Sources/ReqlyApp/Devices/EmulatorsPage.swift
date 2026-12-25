import CGtk
import CoreInterface
import DeviceBridge
import Foundation
import GtkBinding

/// The Devices window's Android Emulators page, as the Mac's: what Reqly does with adb, and that
/// capturing comes first; the emulators that run, each with its status, a spinner while Reqly
/// changes it, Use Reqly or Stop Using Reqly, and Copy Certificate, which waits for HTTPS to be set
/// up, with what happened last under it; adb's problem, in Linux's words when there's no adb, with
/// the command that installs it; and the steps to install the certificate, with Your Android App…,
/// which says how your own app's debug builds trust it. Refresh asks adb again.
@MainActor
final class EmulatorsPage {
    /// What the page shows.
    struct State: Equatable {
        /// The emulators, once adb has been asked.
        var emulators: Emulators?
        var isRefreshing = false
        /// The emulators Reqly is changing now, by serial.
        var busy: Set<String> = []
        /// What happened last with each emulator, such as a failure, by serial.
        var notes: [String: String] = [:]
        var isCapturing = false
        /// The port emulators send their traffic to: the one Reqly listens on, or will.
        var port = 9090
        /// Whether HTTPS is set up, so Copy Certificate has a certificate to copy.
        var hasCertificate = false
    }

    let page: Widget
    let captureRow: Widget
    let runningGroup: Widget
    let refreshButton: Widget
    let problemRow: Widget
    let installButton: Widget
    let noneRow: Widget
    let androidAppButton: Widget
    /// What it shows now.
    private(set) var shown = State()
    private let emulatorRows: KeyedRows
    /// Each emulator's row, buttons and spinner, by serial.
    private var parts: [String: (row: ButtonsRow, useReqly: Widget, copy: Widget, spinner: Widget)] = [:]
    /// Whether the window is narrow, so each emulator's buttons go under its name.
    private(set) var isNarrow = false
    /// Runs as you press Refresh, Use Reqly or Stop Using Reqly, or Copy Certificate.
    var onRefresh: (() -> Void)?
    var onUseReqly: ((AndroidEmulator, Bool) -> Void)?
    var onCopyCertificate: ((AndroidEmulator) -> Void)?
    /// Runs as the command that installs adb is copied, to say so.
    var onCopied: (() -> Void)?
    /// Runs as you press Your Android App….
    var onAndroidApp: (() -> Void)?

    init() {
        page = adw_preferences_page_new()
        adw_preferences_page_set_title(cast(page), DeviceWords.emulatorsTitle)

        let introGroup = adw_preferences_group_new()!
        adw_preferences_group_set_description(cast(introGroup), EmulatorWords.intro)
        captureRow = HTTPSWidgets.row(EmulatorWords.startCapturing)
        adw_action_row_add_prefix(cast(captureRow), PhonesPage.icon(Icons.warning, style: "warning"))
        adw_preferences_group_add(cast(introGroup), captureRow)

        runningGroup = adw_preferences_group_new()
        adw_preferences_group_set_title(cast(runningGroup), EmulatorWords.runningTitle)
        refreshButton = gtk_button_new_from_icon_name("view-refresh-symbolic")
        gtk_widget_add_css_class(refreshButton, "flat")
        gtk_widget_set_valign(refreshButton, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(refreshButton, EmulatorWords.refresh)
        setAccessibleLabel(refreshButton, EmulatorWords.refresh)
        adw_preferences_group_set_header_suffix(cast(runningGroup), refreshButton)
        problemRow = HTTPSWidgets.row("")
        adw_action_row_add_prefix(cast(problemRow), PhonesPage.icon(Icons.warning, style: "warning"))
        installButton = HTTPSWidgets.copyButton(EmulatorWords.installCommand, label: "Copy the Command") {}
        adw_action_row_add_suffix(cast(problemRow), installButton)
        adw_preferences_group_add(cast(runningGroup), problemRow)
        noneRow = HTTPSWidgets.row(EmulatorWords.none)
        gtk_widget_add_css_class(noneRow, "dim-label")
        adw_preferences_group_add(cast(runningGroup), noneRow)

        let httpsGroup = adw_preferences_group_new()!
        adw_preferences_group_set_title(cast(httpsGroup), EmulatorWords.httpsTitle)
        adw_preferences_group_add(cast(httpsGroup), Self.paragraph(EmulatorWords.httpsSteps))
        let optIn = Self.paragraph(EmulatorWords.httpsOptIn)
        gtk_widget_add_css_class(optIn, "dim-label")
        gtk_widget_set_margin_top(optIn, 8)
        adw_preferences_group_add(cast(httpsGroup), optIn)
        // After the note that says your own app can.
        androidAppButton = gtk_button_new_with_label(AndroidAppWords.button)
        gtk_widget_set_halign(androidAppButton, GTK_ALIGN_START)
        gtk_widget_set_margin_top(androidAppButton, 12)
        adw_preferences_group_add(cast(httpsGroup), androidAppButton)

        for group in [introGroup, runningGroup, httpsGroup] {
            adw_preferences_page_add(cast(page), cast(group))
        }
        emulatorRows = KeyedRows(runningGroup)
        // An emulator that goes while one of its buttons has the focus leaves it with Refresh.
        emulatorRows.fallbackFocus = { [weak self] in self?.refreshButton }
        connect(refreshButton, "clicked") { [weak self] in self?.onRefresh?() }
        connect(installButton, "clicked") { [weak self] in self?.onCopied?() }
        connect(androidAppButton, "clicked") { [weak self] in self?.onAndroidApp?() }
        show(State())
    }

    func show(_ state: State) {
        shown = state
        gtk_widget_set_visible(captureRow, cBool(!state.isCapturing))
        let problem = state.emulators.flatMap(EmulatorWords.problem(of:))
        adw_preferences_row_set_title(cast(problemRow), problem ?? "")
        gtk_widget_set_visible(problemRow, cBool(problem != nil))
        gtk_widget_set_visible(installButton, cBool(state.emulators?.hasAdb == false))
        let rows = problem == nil ? state.emulators?.emulators ?? [] : []
        // Meanwhile too, as the Mac's, while adb is first asked, which can take a while.
        gtk_widget_set_visible(noneRow, cBool(problem == nil && rows.isEmpty))
        // On while it refreshes, which a second press doesn't start again, so it keeps the focus.
        gtk_widget_set_sensitive(refreshButton, cBool(state.emulators?.hasAdb != false))
        emulatorRows.update(keys: rows.map(\.emulator.id)) { [weak self] serial in
            self?.makeRow(serial) ?? HTTPSWidgets.row("")
        } fill: { serial, row in
            guard let emulator = rows.first(where: { $0.emulator.id == serial }) else { return }
            fill(row, emulator, state)
        }
        parts = parts.filter { serial, _ in rows.contains { $0.emulator.id == serial } }
    }

    /// Puts each emulator's buttons under its name, while the window is narrow, or beside it.
    func narrow(_ isNarrow: Bool) {
        self.isNarrow = isNarrow
        for part in parts.values {
            part.row.narrow(isNarrow)
        }
    }

    /// An emulator's row: its name and status, and at its end a spinner, Use Reqly and Copy
    /// Certificate.
    private func makeRow(_ serial: String) -> Widget {
        let spinner = HTTPSWidgets.spinner()
        gtk_widget_set_valign(spinner, GTK_ALIGN_CENTER)
        // In a box of its own, so it shows and hides without GTK 4.14's complaint about a spinner
        // hidden by itself.
        let spinnerBox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_box_append(cast(spinnerBox), spinner)
        gtk_widget_set_visible(spinnerBox, 0)
        let useReqly = HTTPSWidgets.suffixButton(EmulatorWords.useReqly)
        let copy = HTTPSWidgets.suffixButton(EmulatorWords.copyCertificate)
        let row = ButtonsRow(buttons: [useReqly, copy], spinner: spinnerBox, isNarrow: isNarrow)
        parts[serial] = (row, useReqly, copy, spinnerBox)
        connect(useReqly, "clicked") { [weak self] in
            guard let self, let row = shown.emulators?.emulators.first(where: { $0.emulator.id == serial }) else {
                return
            }
            onUseReqly?(row.emulator, !row.usesReqly)
        }
        connect(copy, "clicked") { [weak self] in
            guard let self, let row = shown.emulators?.emulators.first(where: { $0.emulator.id == serial }) else {
                return
            }
            onCopyCertificate?(row.emulator)
        }
        return row.row
    }

    private func fill(_ row: Widget, _ emulator: Emulators.Row, _ state: State) {
        let serial = emulator.emulator.id
        guard let parts = parts[serial] else { return }
        let status = EmulatorWords.status(of: emulator.emulator, usesReqly: emulator.usesReqly)
        parts.row.show(
            title: emulator.emulator.name,
            subtitle: [status, state.notes[serial]].compactMap { $0 }.joined(separator: "\n"))
        let isBusy = state.busy.contains(serial)
        gtk_widget_set_visible(parts.spinner, cBool(isBusy))
        if let spinner = gtk_widget_get_first_child(parts.spinner) {
            setAccessibleLabel(spinner, EmulatorWords.changing(emulator.emulator.name))
        }
        gtk_button_set_label(
            cast(parts.useReqly), emulator.usesReqly ? EmulatorWords.stopUsingReqly : EmulatorWords.useReqly)
        gtk_widget_set_sensitive(parts.copy, cBool(state.hasCertificate))
        gtk_widget_set_tooltip_text(parts.copy, state.hasCertificate ? nil : EmulatorWords.setUpHTTPSFirst)
        // Said with the emulator, as the buttons' words don't say which, and why Copy Certificate
        // waits.
        setAccessibleDescription(parts.useReqly, emulator.emulator.name)
        setAccessibleDescription(
            parts.copy,
            state.hasCertificate
                ? emulator.emulator.name : "\(emulator.emulator.name). \(EmulatorWords.setUpHTTPSFirst)")
        // Its buttons stay on while Reqly changes it, which a second press doesn't start again, so
        // they keep the focus; the spinner says it's busy.
        gtk_widget_set_sensitive(row, cBool(emulator.emulator.isReady))
    }

    /// The buttons of the emulator with `serial`, for checks.
    func buttons(of serial: String) -> (useReqly: Widget, copy: Widget)? {
        parts[serial].map { ($0.useReqly, $0.copy) }
    }

    /// The row of the emulator with `serial`, for checks.
    func row(of serial: String) -> Widget? {
        emulatorRows.row(serial)
    }

    /// The emulator with `serial`'s row, with its words, for checks.
    func buttonsRow(of serial: String) -> ButtonsRow? {
        parts[serial]?.row
    }

    /// A paragraph in a group, outside its list.
    private static func paragraph(_ text: String) -> Widget {
        let label = gtk_label_new(text)!
        gtk_label_set_wrap(cast(label), 1)
        gtk_label_set_xalign(cast(label), 0)
        return label
    }
}
