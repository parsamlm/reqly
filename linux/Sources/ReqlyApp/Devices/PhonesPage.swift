import CGtk
import Capture
import CoreInterface
import Foundation
import GtkBinding
import LinuxApps
import Presentation

/// The Devices window's Phones and Tablets page, as the Mac's: the devices' problem, in a banner;
/// Allow Devices on This Network; the devices waiting for you, each with Don't Allow and Allow;
/// while devices are allowed, the setup code and the proxy settings to enter on a device, or that
/// this computer isn't on a network devices can reach; and the devices you let in, each with
/// Forget. While ufw is on, a row says how to let Reqly's port through it. Under the setup code,
/// whose page has the steps for Android, Your Android App… says how your own app's debug builds
/// trust Reqly's certificate.
///
/// It shows a ``State``, from the app's model as it changes, or one a check gives it with
/// ``preview(_:)``, such as a setup code for a made-up address, since the real one shows only while
/// devices on the network are allowed, which a check never does.
@MainActor
final class PhonesPage {
    /// What the page shows.
    struct State: Equatable {
        /// The devices, once the live session has opened them.
        var devices: DevicesState?
        /// The devices that wait, the live session's and the one the latest event named, if it
        /// hasn't said it yet.
        var waiting: [DevicesBook.Request] = []
        var isCapturing = false
        /// Whether capturing is starting or stopping, so Start Capturing waits.
        var captureIsBusy = false
        /// The port devices connect to: the one Reqly listens on, or will.
        var port = 9090
        /// The certificate devices need, while it's trusted, by its name.
        var certificateName: String?
        var ufwIsOn = false
    }

    /// The banner, then the page.
    let widget: Widget
    let page: Widget
    let problemBanner: Widget
    let allowRow: Widget
    let ufwRow: Widget
    let waitingGroup: Widget
    let setUpGroup: Widget
    let code: QRCard
    let captureRow: Widget
    let startCapturingButton: Widget
    let httpsRow: Widget
    let setUpHTTPSButton: Widget
    /// Your own Android app's line, with Your Android App…, which goes under it while the window
    /// is narrow.
    let androidAppRow: ButtonsRow
    let androidAppButton: Widget
    let proxyGroup: Widget
    let serverRow: Widget
    let portRow: Widget
    let noNetworkGroup: Widget
    let knownGroup: Widget
    let knownEmptyRow: Widget
    /// What it shows now.
    private(set) var shown = State()
    /// The state a check shows in place of the app's, while it does.
    private(set) var previewed: State?
    private let waitingRows: KeyedRows
    private let otherAddressRows: KeyedRows
    private let knownRows: KeyedRows
    /// Each device you let in's Forget, by its ID.
    private var forgetButtons: [String: Widget] = [:]
    /// Each waiting device's row, by its ID.
    private var waitingButtonsRows: [String: ButtonsRow] = [:]
    /// Whether the window is narrow, so the code goes over its words and a waiting device's
    /// buttons under its address.
    private(set) var isNarrow = false
    private var isShowing = false
    /// Runs as you turn Allow Devices on This Network on or off, Allow or Don't Allow a device,
    /// Forget one, or Start Capturing.
    var onAllow: ((Bool) -> Void)?
    var onDecide: ((DevicesBook.Request, Bool) -> Void)?
    var onForget: ((DevicesState.Known) -> Void)?
    var onStartCapturing: (() -> Void)?
    /// Runs as you press Your Android App….
    var onAndroidApp: (() -> Void)?
    /// Runs as something is copied, to say so.
    var onCopied: (() -> Void)?

    init() {
        page = adw_preferences_page_new()
        adw_preferences_page_set_title(cast(page), DeviceWords.phonesTitle)
        problemBanner = adw_banner_new("")
        adw_banner_set_use_markup(cast(problemBanner), 0)

        let allowGroup = adw_preferences_group_new()!
        allowRow = adw_switch_row_new()
        adw_preferences_row_set_use_markup(cast(allowRow), 0)
        adw_preferences_row_set_title(cast(allowRow), DeviceWords.allowTitle)
        adw_action_row_set_subtitle(cast(allowRow), DeviceWords.allowSubtitle)
        adw_preferences_group_add(cast(allowGroup), allowRow)
        ufwRow = HTTPSWidgets.row(DeviceWords.ufwNote)
        adw_action_row_add_prefix(cast(ufwRow), Self.icon(Icons.warning, style: "warning"))
        adw_preferences_group_add(cast(allowGroup), ufwRow)

        waitingGroup = adw_preferences_group_new()
        adw_preferences_group_set_title(cast(waitingGroup), DeviceWords.waitingTitle)

        setUpGroup = adw_preferences_group_new()
        adw_preferences_group_set_title(cast(setUpGroup), DeviceWords.setUpTitle)
        code = QRCard()
        // A preferences row, as libadwaita puts only those in the group's list.
        let codeRow = adw_preferences_row_new()!
        gtk_list_box_row_set_activatable(cast(codeRow), 0)
        gtk_list_box_row_set_selectable(cast(codeRow), 0)
        gtk_list_box_row_set_child(cast(codeRow), code.widget)
        adw_preferences_group_add(cast(setUpGroup), codeRow)
        captureRow = HTTPSWidgets.row(DeviceWords.startCapturing)
        adw_action_row_add_prefix(cast(captureRow), Self.icon(Icons.warning, style: "warning"))
        startCapturingButton = HTTPSWidgets.suffixButton(DeviceWords.startCapturingButton)
        adw_action_row_add_suffix(cast(captureRow), startCapturingButton)
        adw_preferences_group_add(cast(setUpGroup), captureRow)
        httpsRow = HTTPSWidgets.row(DeviceWords.setUpHTTPS)
        setUpHTTPSButton = HTTPSWidgets.suffixButton(DeviceWords.setUpHTTPSButton)
        gtk_actionable_set_action_name(cast(setUpHTTPSButton), "app.set-up-https")
        adw_action_row_add_suffix(cast(httpsRow), setUpHTTPSButton)
        adw_preferences_group_add(cast(setUpGroup), httpsRow)
        androidAppButton = HTTPSWidgets.suffixButton(AndroidAppWords.button)
        androidAppRow = ButtonsRow(buttons: [androidAppButton], isNarrow: false)
        androidAppRow.show(title: AndroidAppWords.phonesLine, subtitle: "")
        adw_preferences_group_add(cast(setUpGroup), androidAppRow.row)

        proxyGroup = adw_preferences_group_new()
        adw_preferences_group_set_title(cast(proxyGroup), DeviceWords.proxyTitle)
        adw_preferences_group_set_description(cast(proxyGroup), DeviceWords.proxyNote)
        serverRow = HTTPSWidgets.row(DeviceWords.server)
        portRow = HTTPSWidgets.row(DeviceWords.port)
        for row in [serverRow, portRow] {
            gtk_widget_add_css_class(row, "property")
            adw_preferences_group_add(cast(proxyGroup), row)
        }

        noNetworkGroup = adw_preferences_group_new()
        let noNetwork = HTTPSWidgets.row(DeviceWords.noNetwork)
        adw_action_row_add_prefix(cast(noNetwork), Self.icon("network-wireless-offline-symbolic", style: "dim-label"))
        adw_preferences_group_add(cast(noNetworkGroup), noNetwork)

        knownGroup = adw_preferences_group_new()
        adw_preferences_group_set_title(cast(knownGroup), DeviceWords.knownTitle)
        knownEmptyRow = HTTPSWidgets.row(DeviceWords.knownEmpty)
        gtk_widget_add_css_class(knownEmptyRow, "dim-label")
        adw_preferences_group_add(cast(knownGroup), knownEmptyRow)

        for group in [allowGroup, waitingGroup, setUpGroup, proxyGroup, noNetworkGroup, knownGroup] {
            adw_preferences_page_add(cast(page), cast(group))
        }
        gtk_widget_set_vexpand(page, 1)
        widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        gtk_box_append(cast(widget), problemBanner)
        gtk_box_append(cast(widget), page)

        waitingRows = KeyedRows(waitingGroup)
        otherAddressRows = KeyedRows(proxyGroup)
        knownRows = KeyedRows(knownGroup)
        // The last device answered or forgotten leaves the focus with the switch over them, or the
        // line that says none is let in yet.
        waitingRows.fallbackFocus = { [weak self] in self?.allowRow }
        knownRows.fallbackFocus = { [weak self] in self?.knownEmptyRow }

        // Each copies what its row says, as it is then.
        for (row, label) in [(serverRow, "Copy the Server"), (portRow, "Copy the Port"), (ufwRow, "Copy the Command")] {
            let copy = HTTPSWidgets.copyButton(string(adw_action_row_get_subtitle(cast(row))) ?? "", label: label) {
                [weak self] in self?.onCopied?()
            }
            adw_action_row_add_suffix(cast(row), copy)
        }

        connect(allowRow, "notify::active") { [weak self] in
            guard let self, !isShowing else { return }
            onAllow?(adw_switch_row_get_active(cast(allowRow)) != 0)
        }
        connect(startCapturingButton, "clicked") { [weak self] in self?.onStartCapturing?() }
        connect(androidAppButton, "clicked") { [weak self] in self?.onAndroidApp?() }
        code.onCopied = { [weak self] in self?.onCopied?() }
        show(State())
    }

    /// Shows `state`, from the app's model, unless a check previews another.
    func update(_ state: State) {
        guard previewed == nil else { return }
        show(state)
    }

    /// Shows `state` in place of the app's, for a check, until ``endPreview(_:)``.
    func preview(_ state: State) {
        previewed = state
        show(state)
    }

    /// Shows the app's `state` again, after a preview.
    func endPreview(_ state: State) {
        previewed = nil
        show(state)
    }

    private func show(_ state: State) {
        shown = state
        isShowing = true
        defer { isShowing = false }
        let devices = state.devices
        let allows = devices?.allowsNetworkDevices ?? false
        if let problem = devices?.problem {
            adw_banner_set_title(cast(problemBanner), problem)
            if !boolProperty(raw(problemBanner), "revealed") {
                adw_banner_set_revealed(cast(problemBanner), 1)
                // From its window, as GTK says nothing from a widget only now coming into view.
                announce(gtk_widget_get_root(problemBanner).map { cast($0) as Widget } ?? problemBanner, problem)
            }
        } else {
            adw_banner_set_revealed(cast(problemBanner), 0)
        }
        if (adw_switch_row_get_active(cast(allowRow)) != 0) != allows {
            adw_switch_row_set_active(cast(allowRow), cBool(allows))
        }
        gtk_widget_set_sensitive(allowRow, cBool(devices != nil))
        gtk_widget_set_visible(ufwRow, cBool(allows && state.ufwIsOn))
        adw_action_row_set_subtitle(cast(ufwRow), DeviceWords.ufwCommand(port: state.port))

        showWaiting(state.waiting)
        let addresses = devices?.addresses ?? []
        let primary = allows ? addresses.first : nil
        gtk_widget_set_visible(setUpGroup, cBool(primary != nil))
        gtk_widget_set_visible(proxyGroup, cBool(primary != nil))
        gtk_widget_set_visible(noNetworkGroup, cBool(allows && primary == nil))
        if let primary {
            let url = DeviceWords.setupAddress(primary.address, port: state.port)
            if let qrCode = QRCode(url) {
                code.show(url, code: qrCode)
            }
            // Start Capturing pressed leaves the focus with the HTTPS row, under it, as its row hides.
            Self.setVisible(captureRow, !state.isCapturing, focusing: httpsRow)
            gtk_widget_set_sensitive(startCapturingButton, cBool(!state.captureIsBusy))
            showCertificate(state.certificateName)
            adw_action_row_set_subtitle(cast(serverRow), primary.address)
            adw_action_row_set_subtitle(cast(portRow), String(state.port))
            showOtherAddresses(Array(addresses.dropFirst()))
        }
        showKnown(devices?.known ?? [])
    }

    private func showWaiting(_ waiting: [DevicesBook.Request]) {
        // The group hides once its rows have gone, which moves the focus off them first.
        defer { gtk_widget_set_visible(waitingGroup, cBool(!waiting.isEmpty)) }
        // A device that starts waiting while the page shows is said, as Reqly asks for your
        // attention no other way then.
        let added = waiting.filter { request in !waitingRows.rows.contains { $0.key == request.id } }
        if !added.isEmpty, gtk_widget_get_mapped(page) != 0, let root = gtk_widget_get_root(page) {
            announce(cast(root), DeviceQuestionWords.banner(waiting: added.count))
        }
        waitingRows.update(keys: waiting.map(\.id)) { [weak self] key in
            guard let self else { return HTTPSWidgets.row("") }
            let request = waiting.first { $0.id == key }!
            let dontAllow = HTTPSWidgets.suffixButton(DeviceWords.dontAllow)
            gtk_widget_add_css_class(dontAllow, "flat")
            let allow = HTTPSWidgets.suffixButton(DeviceWords.allow)
            gtk_widget_add_css_class(allow, "suggested-action")
            let row = ButtonsRow(
                buttons: [dontAllow, allow], prefix: Self.icon("phone-symbolic", style: "accent"), isNarrow: isNarrow)
            row.show(title: DeviceWords.waiting(at: request.address), subtitle: "")
            for button in [dontAllow, allow] {
                // Said with the device, as the buttons' words don't say which.
                setAccessibleDescription(button, DeviceWords.waiting(at: request.address))
            }
            connect(dontAllow, "clicked") { [weak self] in self?.onDecide?(request, false) }
            connect(allow, "clicked") { [weak self] in self?.onDecide?(request, true) }
            waitingButtonsRows[key] = row
            return row.row
        } fill: { _, _ in
        }
        waitingButtonsRows = waitingButtonsRows.filter { key, _ in waiting.contains { $0.id == key } }
    }

    /// Puts the code over its words, each waiting device's buttons under its address, and Your
    /// Android App… under its line, while the window is narrow, or beside them.
    func narrow(_ isNarrow: Bool) {
        self.isNarrow = isNarrow
        code.narrow(isNarrow)
        androidAppRow.narrow(isNarrow)
        for row in waitingButtonsRows.values {
            row.narrow(isNarrow)
        }
    }

    /// The row of the waiting device with `id`, for checks.
    func waitingRow(_ id: String) -> ButtonsRow? {
        waitingButtonsRows[id]
    }

    private func showCertificate(_ name: String?) {
        if let name {
            adw_preferences_row_set_title(cast(httpsRow), DeviceWords.currentCertificate(name))
            adw_action_row_set_subtitle(cast(httpsRow), DeviceWords.currentCertificateNote)
        } else {
            adw_preferences_row_set_title(cast(httpsRow), DeviceWords.setUpHTTPS)
            adw_action_row_set_subtitle(cast(httpsRow), "")
        }
        Self.setVisible(setUpHTTPSButton, name == nil, focusing: httpsRow)
    }

    /// Shows or hides `widget`; one that hides while it, or something in it, has the keyboard's
    /// focus gives it to `next` first, as GTK would leave it nowhere.
    static func setVisible(_ widget: Widget, _ isVisible: Bool, focusing next: Widget) {
        if !isVisible, let root = gtk_widget_get_root(widget), let focus = gtk_root_get_focus(root),
            focus == widget || gtk_widget_is_ancestor(focus, widget) != 0
        {
            gtk_widget_grab_focus(next)
        }
        gtk_widget_set_visible(widget, cBool(isVisible))
    }

    private func showOtherAddresses(_ others: [SystemParts.Address]) {
        otherAddressRows.update(keys: others.map { "\($0.interface)\u{1F}\($0.address)" }) { [weak self] key in
            let other = others.first { "\($0.interface)\u{1F}\($0.address)" == key }!
            let row = HTTPSWidgets.row(DeviceWords.on(other.interface), other.address)
            gtk_widget_add_css_class(row, "property")
            let copy = HTTPSWidgets.copyButton(other.address, label: "Copy the Address") { [weak self] in
                self?.onCopied?()
            }
            adw_action_row_add_suffix(cast(row), copy)
            return row
        } fill: { _, _ in
        }
    }

    private func showKnown(_ known: [DevicesState.Known]) {
        gtk_widget_set_visible(knownEmptyRow, cBool(known.isEmpty))
        knownRows.update(keys: known.map(\.id)) { [weak self] key in
            let row = HTTPSWidgets.row("")
            let forget = HTTPSWidgets.suffixButton(DeviceWords.forget)
            gtk_widget_set_tooltip_text(forget, DeviceWords.forgetTip)
            adw_action_row_add_suffix(cast(row), forget)
            self?.forgetButtons[key] = forget
            connect(forget, "clicked") { [weak self] in
                guard let self, let device = shown.devices?.known.first(where: { $0.id == key }) else { return }
                onForget?(device)
            }
            return row
        } fill: { key, row in
            guard let device = known.first(where: { $0.id == key }) else { return }
            adw_preferences_row_set_title(cast(row), DeviceWords.name(of: device))
            adw_action_row_set_subtitle(cast(row), DeviceWords.details(of: device))
            // Said with the device, as Forget doesn't say which.
            if let forget = self.forgetButtons[key] {
                setAccessibleDescription(forget, DeviceWords.name(of: device))
            }
        }
        forgetButtons = forgetButtons.filter { key, _ in known.contains { $0.id == key } }
    }

    /// An icon at a row's start, which screen readers skip, as the row says what it means.
    static func icon(_ name: String, style: String) -> Widget {
        let icon = gtk_image_new_from_icon_name(name)!
        gtk_widget_add_css_class(icon, style)
        setAccessibleHidden(icon, true)
        return icon
    }
}

/// The rows of a group that change, each by a key, such as a device's ID: a row stays while its
/// key does, and is filled in again in place, so its buttons keep the keyboard's focus. New keys
/// at the end get rows of their own; keys that change order get new rows for all, as GTK 4.14
/// warns when a row screen readers have read is put back in a list. Other rows of the group, before
/// these, stay as they are.
@MainActor
final class KeyedRows {
    private let group: Widget
    private(set) var rows: [(key: String, row: Widget)] = []
    /// What gets the keyboard's focus when the row that had it goes, as its button was pressed,
    /// and no row is left to take it, such as the switch over the group.
    var fallbackFocus: (() -> Widget?)?

    init(_ group: Widget) {
        self.group = group
    }

    /// Rows for `keys`, in order: `make` makes a new key's row, and `fill` fills in each row. A row
    /// that goes while it, or a button in it, has the keyboard's focus gives it first to the next
    /// row that stays, or the one before, or ``fallbackFocus``, as GTK would leave it nowhere.
    func update(keys: [String], make: (String) -> Widget, fill: (String, Widget) -> Void) {
        let old = rows.map(\.key)
        if old != keys {
            let kept = old.filter(keys.contains)
            let focused = focusedIndex()
            if Array(keys.prefix(kept.count)) == kept {
                // Only some gone, and new ones at the end.
                if let focused, !keys.contains(rows[focused].key) {
                    let after = rows[(focused + 1)...].first { keys.contains($0.key) }
                    let before = rows[..<focused].last { keys.contains($0.key) }
                    if let next = (after ?? before)?.row ?? fallbackFocus?() {
                        gtk_widget_grab_focus(next)
                    }
                }
                for (key, row) in rows where !keys.contains(key) {
                    adw_preferences_group_remove(cast(group), row)
                }
                rows = rows.filter { keys.contains($0.key) }
                for key in keys.dropFirst(kept.count) {
                    let row = make(key)
                    adw_preferences_group_add(cast(group), row)
                    rows.append((key, row))
                }
            } else {
                for (_, row) in rows {
                    adw_preferences_group_remove(cast(group), row)
                }
                rows = keys.map { key in
                    let row = make(key)
                    adw_preferences_group_add(cast(group), row)
                    return (key, row)
                }
                if let focused, let next = rows.isEmpty ? fallbackFocus?() : rows[min(focused, rows.count - 1)].row {
                    gtk_widget_grab_focus(next)
                }
            }
        }
        for (key, row) in rows {
            fill(key, row)
        }
    }

    /// The row that has the keyboard's focus, or holds what has it.
    private func focusedIndex() -> Int? {
        guard let root = gtk_widget_get_root(group), let focus = gtk_root_get_focus(root) else { return nil }
        return rows.firstIndex { focus == $0.row || gtk_widget_is_ancestor(focus, $0.row) != 0 }
    }

    /// The row for `key`, while there is one.
    func row(_ key: String) -> Widget? {
        rows.first { $0.key == key }?.row
    }
}
