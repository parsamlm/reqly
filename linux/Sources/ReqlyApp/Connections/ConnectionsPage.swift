import CGtk
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

/// Settings › Connections: how Reqly's own connections go, as the Mac's Upstream Proxy, Reverse
/// Proxy and Client Certificates panes say, on one page: the upstream proxy's row, the reverse
/// proxies and the client certificates, each opening its editor as a subpage. The connections'
/// problem shows at the top, as a banner. Each time the page shows while the secrets couldn't be
/// read, as when your keyring stayed locked as Reqly opened them, the connections open again,
/// which reads their file and secrets anew; otherwise the reverse proxies are asked again, as they
/// listen only while Reqly captures. A problem saving them doesn't open them again, which would
/// lose the changes that couldn't be saved.
@MainActor
final class ConnectionsPage {
    static let name = "connections"
    let page: Widget
    /// The connections' problem.
    let banner: Banner
    /// While the connections open, or open again.
    let progress: (box: Widget, label: Widget)
    let upstreamRow: Widget
    let reverseGroup: Widget
    let addReverseButton: Widget
    let noReverse: Widget
    let certificatesGroup: Widget
    let addCertificateButton: Widget
    let noCertificates: Widget
    /// Each reverse proxy's row, and each certificate's, by its ID, in the list's order.
    private(set) var reverseRows: [(id: UUID, row: SettingsRow)] = []
    private(set) var certificateRows: [(id: UUID, row: SettingsRow)] = []
    /// The editor that shows, as a subpage.
    private(set) var editor: (any ConnectionEditor)?
    /// Whether the connections are being opened again.
    private(set) var isReopening = false

    private weak var settings: SettingsDialog?
    private let model: AppModel
    private let topGroup: Widget
    /// Whether the banner is in the first group, as before libadwaita 1.7.
    private let isBannerInGroup: Bool
    /// The row or button that opened the editor, which has the focus again once it's gone, or
    /// else the group's Add button, as when the row went with what it showed.
    private var opener: (widget: Widget, fallback: Widget)?

    init(settings: SettingsDialog) {
        self.settings = settings
        model = settings.model
        page = adw_preferences_page_new()
        adw_preferences_page_set_title(cast(page), "Connections")
        adw_preferences_page_set_name(cast(page), Self.name)
        adw_preferences_page_set_icon_name(cast(page), Icons.connections)

        // The banner goes at the page's top from libadwaita 1.7, and in the first group before.
        banner = Banner()
        topGroup = adw_preferences_group_new()
        progress = HTTPSWidgets.progress()
        typealias SetBanner = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
        if LibraryVersion.adwaita(atLeast: 7),
            let setBanner = Newer.lookup("adw_preferences_page_set_banner", as: SetBanner.self)
        {
            setBanner(raw(page), raw(banner.widget))
            isBannerInGroup = false
        } else {
            adw_preferences_group_add(cast(topGroup), banner.widget)
            isBannerInGroup = true
        }
        adw_preferences_group_add(cast(topGroup), progress.box)

        let upstream = adw_preferences_group_new()!
        upstreamRow = HTTPSWidgets.row("Upstream Proxy", "Off")
        gtk_list_box_row_set_activatable(cast(upstreamRow), 1)
        let arrow = gtk_image_new_from_icon_name("go-next-symbolic")!
        setAccessibleHidden(arrow, true)
        adw_action_row_add_suffix(cast(upstreamRow), arrow)
        adw_preferences_group_add(cast(upstream), upstreamRow)

        reverseGroup = SettingsSubpage.group("Reverse Proxies", description: ConnectionWords.reverseProxiesFooter)
        addReverseButton = SettingsLists.headerButton("Add Reverse Proxy")
        adw_preferences_group_set_header_suffix(cast(reverseGroup), addReverseButton)
        noReverse = SettingsLists.emptyRow(ConnectionWords.noReverseProxies)
        adw_preferences_group_add(cast(reverseGroup), noReverse)

        certificatesGroup = SettingsSubpage.group(
            "Client Certificates", description: ConnectionWords.certificatesFooter)
        addCertificateButton = SettingsLists.headerButton("Add Client Certificate")
        adw_preferences_group_set_header_suffix(cast(certificatesGroup), addCertificateButton)
        noCertificates = SettingsLists.emptyRow(ConnectionWords.noCertificates)
        adw_preferences_group_add(cast(certificatesGroup), noCertificates)

        for group in [topGroup, upstream, reverseGroup, certificatesGroup] {
            adw_preferences_page_add(cast(page), cast(group))
        }
        connect(upstreamRow, "activated") { [weak self] in self?.editUpstreamProxy() }
        connect(addReverseButton, "clicked") { [weak self] in self?.addReverseProxy() }
        connect(addCertificateButton, "clicked") { [weak self] in self?.addCertificate() }
        // Each time the page shows: Settings opens on it, or you come back to it.
        connect(page, "map") { [weak self] in self?.pageShows() }
        // An editor left open goes with Settings, as the Mac's sheets go with its window.
        connect(settings.dialog, "closed") { [weak self] in
            guard let self, editor != nil else { return }
            adw_preferences_dialog_pop_subpage(cast(settings.dialog))
        }
        model.observe { [weak self] in self?.show() }
        show()
    }

    private var context: ConnectionsContext? {
        guard let settings, let session = model.session else { return nil }
        return ConnectionsContext(model: model, session: session, dialog: settings.dialog)
    }

    // MARK: - Showing

    /// Shows the connections as the live session last said, or that they're opening, while the
    /// page shows, and again each time it shows, so nothing changes in it while Settings is closed
    /// or on another page.
    func show() {
        guard gtk_widget_get_mapped(page) != 0 else { return }
        let state = model.connections
        if let problem = state?.problem {
            banner.show(problem)
        } else {
            banner.hide()
        }
        let opening = isReopening ? "Reading your connection settings again…" : "Reading your connection settings…"
        HTTPSWidgets.show(progress, state == nil || isReopening ? opening : nil)
        gtk_widget_set_visible(topGroup, cBool(state == nil || isReopening || (isBannerInGroup && banner.isShowing)))
        let isReady = state != nil && !isReopening
        for widget in [upstreamRow, addReverseButton, addCertificateButton] {
            gtk_widget_set_sensitive(widget, cBool(isReady))
        }
        guard let state else { return }
        adw_action_row_set_subtitle(cast(upstreamRow), ConnectionWords.upstreamProxy(state))
        showReverseProxies(state)
        showCertificates(state)
    }

    /// The reverse proxies' rows, changed in place while their IDs stay, so a switch keeps the
    /// focus.
    private func showReverseProxies(_ state: ConnectionsState) {
        let isCapturing = model.isCapturing
        reverseRows = sync(
            reverseRows, with: state.reverseProxies.map(\.proxy.id), in: reverseGroup,
            make: { id in
                let row = SettingsRow(switchName: "Use This Reverse Proxy", lineCount: 1, monospaceTitle: true)
                row.onSwitch = { [weak self] isOn in self?.setReverseProxy(id, isOn: isOn) }
                row.onActivate = { [weak self] in self?.editReverseProxy(id) }
                return row
            })
        for (index, entry) in state.reverseProxies.enumerated() {
            let title = ConnectionWords.reverseProxyTitle(entry.proxy)
            let status = ConnectionWords.reverseProxyStatus(entry, isCapturing: isCapturing)
            reverseRows[index].row.show(
                title: title.text, spoken: title.spoken,
                lines: [SettingsRow.Line(text: status, isProblem: entry.proxy.isOn && entry.problem != nil)],
                isOn: entry.proxy.isOn)
        }
        gtk_widget_set_visible(noReverse, cBool(state.reverseProxies.isEmpty))
    }

    private func showCertificates(_ state: ConnectionsState) {
        certificateRows = sync(
            certificateRows, with: state.clientCertificates.map(\.certificate.id), in: certificatesGroup,
            make: { id in
                let row = SettingsRow(switchName: "Use This Certificate", lineCount: 2)
                row.onSwitch = { [weak self] isOn in self?.setCertificate(id, isOn: isOn) }
                row.onActivate = { [weak self] in self?.editCertificate(id) }
                return row
            })
        for (index, entry) in state.clientCertificates.enumerated() {
            let details = ConnectionWords.certificateDetails(entry)
            certificateRows[index].row.show(
                title: entry.certificate.name,
                lines: [
                    SettingsRow.Line(text: HostList.text(entry.certificate.hosts), isMonospace: true),
                    SettingsRow.Line(text: details.text, isProblem: details.isProblem),
                ], isOn: entry.certificate.isOn)
        }
        gtk_widget_set_visible(noCertificates, cBool(state.clientCertificates.isEmpty))
    }

    /// The rows for `ids`, in their order: the ones kept, moved where they now go, and new ones,
    /// made with `make`, in `group`. Rows whose IDs have gone are taken out.
    private func sync(
        _ rows: [(id: UUID, row: SettingsRow)], with ids: [UUID], in group: Widget,
        make: (UUID) -> SettingsRow
    ) -> [(id: UUID, row: SettingsRow)] {
        let wanted = Set(ids)
        for entry in rows where !wanted.contains(entry.id) {
            adw_preferences_group_remove(cast(group), entry.row.row)
        }
        let kept = Dictionary(rows.filter { wanted.contains($0.id) }.map { ($0.id, $0.row) }) { first, _ in first }
        let order = rows.filter { wanted.contains($0.id) }.map(\.id)
        let result = ids.map { id in (id: id, row: kept[id] ?? make(id)) }
        // The rows kept stay put, and new ones go after them, as the core adds them last: GTK 4.14
        // warns as a row screen readers have read is put in a list again. Only a list in another
        // order, which the core never gives, is made again.
        if order == Array(ids.prefix(order.count)) {
            for entry in result where !SettingsLists.isShown(entry.row.row) {
                adw_preferences_group_add(cast(group), entry.row.row)
            }
        } else {
            for entry in result where SettingsLists.isShown(entry.row.row) {
                adw_preferences_group_remove(cast(group), entry.row.row)
            }
            for entry in result {
                adw_preferences_group_add(cast(group), entry.row.row)
            }
        }
        if let first = result.first {
            SettingsLists.follow(group, row: first.row.row) { [weak self] activated in
                self?.activated(activated)
            }
        }
        return result
    }

    /// A reverse proxy's row or a certificate's was activated: its editor opens.
    private func activated(_ widget: Widget) {
        (reverseRows + certificateRows).first { $0.row.row == widget }?.row.onActivate?()
    }

    // MARK: - Opening again

    /// The page shows. While the secrets couldn't be read, the connections open again; otherwise
    /// the reverse proxies are asked again, as they listen only while Reqly captures.
    private func pageShows() {
        show()
        guard editor == nil, !isReopening else { return }
        guard model.connections?.secretsUnread == true else {
            model.readConnectionsAgain()
            return
        }
        reopen()
    }

    /// Opens the connections again, reading their file and their secrets anew, which may wait for
    /// you to unlock your keyring, with a spinner meanwhile.
    func reopen() {
        guard let session = model.session, !isReopening else { return }
        isReopening = true
        show()
        Task { [weak self] in
            guard let model = self?.model else { return }
            await model.openConnections(session)
            self?.isReopening = false
            self?.show()
        }
    }

    // MARK: - Editors

    /// Pushes `editor` over the page, while the page shows: not once Settings has closed, or you
    /// went to another page or editor, as while Add Reverse Proxy waited for the session.
    private func open(_ editor: any ConnectionEditor, from opener: Widget, fallback: Widget) {
        guard let settings, settings.isShowing, self.editor == nil, gtk_widget_get_mapped(page) != 0 else { return }
        self.editor = editor
        // Held while the editor shows, as its row may go with what it showed.
        g_object_ref(raw(opener))
        self.opener = (opener, fallback)
        editor.subpage.onHidden = { [weak self] in self?.editorWent() }
        editor.subpage.push(in: settings.dialog)
    }

    /// The editor has gone: the row or button that opened it has the focus again, or the group's
    /// Add button once its row has gone. Neither while the page doesn't show, as when Protobuf
    /// Settings… took Settings to its Protobuf page.
    private func editorWent() {
        editor = nil
        let went = opener
        opener = nil
        show()
        guard let went else { return }
        // Once the page is back, unless the row went meanwhile, and the reference held till then.
        idle { [weak self] in
            if let settings = self?.settings,
                let focus = [went.widget, went.fallback].first(where: {
                    SettingsLists.isShown($0) && gtk_widget_get_mapped($0) != 0
                })
            {
                refocus(focus, in: settings.dialog)
            }
            g_object_unref(raw(went.widget))
            return false
        }
    }

    func editUpstreamProxy() {
        guard let context, let state = model.connections else { return }
        open(
            UpstreamProxyEditor(context: context, saved: state.upstreamProxy), from: upstreamRow, fallback: upstreamRow)
    }

    func addReverseProxy() {
        guard let context else { return }
        Task { [weak self] in
            let draft = await context.session.newReverseProxy(proxyPort: context.proxyPort)
            guard let self else { return }
            open(
                ReverseProxyEditor(context: context, draft: draft, isNew: true), from: addReverseButton,
                fallback: addReverseButton)
        }
    }

    func editReverseProxy(_ id: UUID) {
        guard let context, let proxy = model.connections?.reverseProxies.first(where: { $0.proxy.id == id })?.proxy,
            let row = reverseRows.first(where: { $0.id == id })?.row
        else { return }
        open(
            ReverseProxyEditor(context: context, draft: ReverseProxyDraft(proxy), isNew: false), from: row.row,
            fallback: addReverseButton)
    }

    func addCertificate() {
        guard let context else { return }
        open(ClientCertificateAdder(context: context), from: addCertificateButton, fallback: addCertificateButton)
    }

    func editCertificate(_ id: UUID) {
        guard let context,
            let certificate = model.connections?.clientCertificates.first(where: { $0.certificate.id == id })?
                .certificate,
            let row = certificateRows.first(where: { $0.id == id })?.row
        else { return }
        open(
            CertificateHostsEditor(context: context, certificate: certificate), from: row.row,
            fallback: addCertificateButton)
    }

    private func setReverseProxy(_ id: UUID, isOn: Bool) {
        guard let session = model.session else { return }
        Task { [weak self] in
            let state = await session.setReverseProxyOn(id, isOn: isOn)
            self?.model.connections = state
        }
    }

    private func setCertificate(_ id: UUID, isOn: Bool) {
        guard let session = model.session else { return }
        Task { [weak self] in
            let state = await session.setClientCertificateOn(id, isOn: isOn)
            self?.model.connections = state
        }
    }
}
