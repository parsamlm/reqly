import CGtk
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

/// An editor Settings › Connections pushes as a subpage.
@MainActor
protocol ConnectionEditor: AnyObject {
    var subpage: SettingsSubpage { get }
}

/// What the editors share: the live session, the port Reqly's next capture uses, and the page,
/// which shows the connections as each change leaves them.
@MainActor
struct ConnectionsContext {
    let model: AppModel
    let session: SessionHost
    /// Settings' dialog, which the editors' pages are pushed in and toast in.
    let dialog: Widget

    /// The port Settings › General has, which capturing uses once it starts again, as the Mac
    /// checks against: not the one Reqly listens on now, which General may have changed since.
    var proxyPort: Int { model.options.port ?? model.settings.proxyPort }

    /// The connections as a change left them, which the page and the status line show.
    func use(_ state: ConnectionsState) {
        model.connections = state
    }

    /// Back to the page from `subpage`, once its change is saved: only while it's the one that
    /// shows, as you may have gone back, closed Settings or opened another editor meanwhile.
    func back(from subpage: SettingsSubpage) {
        guard gtk_widget_get_mapped(subpage.page) != 0 else { return }
        adw_preferences_dialog_pop_subpage(cast(dialog))
    }
}

/// Runs `body` 150 ms after the last of a run of changes, so typing checks once it pauses, as on
/// Windows.
@MainActor
final class Pause {
    private var changes = 0

    func after(_ body: @escaping @MainActor () -> Void) {
        changes += 1
        let change = changes
        timeout(150) { [weak self] in
            if self?.changes == change {
                body()
            }
            return false
        }
    }
}

/// Counts what's asked, such as checks, so only the latest's answer shows.
@MainActor
final class CheckCount {
    private(set) var value = 0

    func next() -> Int {
        value += 1
        return value
    }
}

// MARK: - The upstream proxy

/// Settings › Connections › Upstream Proxy: another proxy Reqly sends its own traffic through.
/// Save applies it, which reconnects what goes another way now; going back without saving drops
/// your changes, as the Mac's Revert does.
@MainActor
final class UpstreamProxyEditor: ConnectionEditor {
    let subpage = SettingsSubpage(title: "Upstream Proxy", action: "Save")
    let onRow: Widget
    let serverRow: Widget
    let portRow: Widget
    let userRow: Widget
    let passwordRow: Widget
    let hostsRow: Widget
    let localRow: Widget
    private let proxyGroup: Widget
    private let directGroup: Widget
    private let context: ConnectionsContext
    private let saved: UpstreamProxyDraft
    private let pause = Pause()

    init(context: ConnectionsContext, saved: UpstreamProxyDraft) {
        self.context = context
        self.saved = saved
        let on = SettingsSubpage.group()
        onRow = SettingsSubpage.switchRow(
            ConnectionWords.upstreamSwitch, subtitle: ConnectionWords.upstreamSwitchDetail)
        adw_preferences_group_add(cast(on), onRow)
        proxyGroup = SettingsSubpage.group("Proxy", description: ConnectionWords.upstreamProxyGroup)
        serverRow = SettingsSubpage.entry("Server", purpose: GTK_INPUT_PURPOSE_URL)
        portRow = SettingsSubpage.entry("Port", purpose: GTK_INPUT_PURPOSE_DIGITS)
        userRow = SettingsSubpage.entry("User name")
        passwordRow = SettingsSubpage.password("Password")
        for row in [serverRow, portRow, userRow, passwordRow] {
            adw_preferences_group_add(cast(proxyGroup), row)
        }
        directGroup = SettingsSubpage.group("Reach Directly", description: ConnectionWords.reachDirectlyGroup)
        hostsRow = SettingsSubpage.entry("Hosts")
        localRow = SettingsSubpage.switchRow(
            ConnectionWords.localAddresses, subtitle: ConnectionWords.localAddressesDetail)
        adw_preferences_group_add(cast(directGroup), hostsRow)
        adw_preferences_group_add(cast(directGroup), localRow)
        let footer = SettingsSubpage.group(description: ConnectionWords.upstreamFooter)
        for group in [on, proxyGroup, directGroup, footer] {
            subpage.add(group)
        }
        subpage.firstFocus = onRow

        adw_switch_row_set_active(cast(onRow), cBool(saved.isOn))
        gtk_editable_set_text(cast(serverRow), saved.host)
        gtk_editable_set_text(cast(portRow), saved.port)
        gtk_editable_set_text(cast(userRow), saved.username)
        gtk_editable_set_text(cast(passwordRow), saved.password)
        gtk_editable_set_text(cast(hostsRow), saved.bypass)
        adw_switch_row_set_active(cast(localRow), cBool(saved.bypassesLocalAddresses))
        for row in [serverRow, portRow, userRow, passwordRow, hostsRow] {
            connect(row, "changed") { [weak self] in self?.changed() }
            connect(row, "entry-activated") { [weak self] in self?.save() }
        }
        for row in [onRow, localRow] {
            connect(row, "notify::active") { [weak self] in self?.changed() }
        }
        connect(subpage.actionButton, "clicked") { [weak self] in self?.save() }
        showState()
        check()
    }

    /// The proxy as the page has it now.
    var draft: UpstreamProxyDraft {
        var draft = UpstreamProxyDraft()
        draft.isOn = SettingsSubpage.isOn(onRow)
        draft.host = SettingsSubpage.text(serverRow)
        draft.port = SettingsSubpage.text(portRow)
        draft.username = SettingsSubpage.text(userRow)
        draft.password = SettingsSubpage.text(passwordRow)
        draft.bypass = SettingsSubpage.text(hostsRow)
        draft.bypassesLocalAddresses = SettingsSubpage.isOn(localRow)
        return draft
    }

    private func changed() {
        showState()
        // Save waits for the check.
        gtk_widget_set_sensitive(subpage.actionButton, 0)
        pause.after { [weak self] in self?.check() }
    }

    /// The proxy's rows are for it while it's on; the password is for a user name.
    private func showState() {
        let draft = draft
        gtk_widget_set_sensitive(proxyGroup, cBool(draft.isOn))
        gtk_widget_set_sensitive(directGroup, cBool(draft.isOn))
        gtk_widget_set_sensitive(passwordRow, cBool(!draft.username.trimmingCharacters(in: .whitespaces).isEmpty))
    }

    /// What's wrong with the proxy as typed, as the session says, with Reqly's own address among
    /// what it can't be. Save goes once something has changed and nothing's wrong.
    func check() {
        let draft = draft
        let problem = context.session.checkUpstreamProxy(draft, proxyPort: context.proxyPort)
        subpage.show(problem: problem, canAct: draft != saved)
    }

    func save() {
        let draft = draft
        guard draft != saved else { return }
        guard context.session.checkUpstreamProxy(draft, proxyPort: context.proxyPort) == nil else {
            check()
            subpage.sayProblem()
            return
        }
        gtk_widget_set_sensitive(subpage.actionButton, 0)
        let (context, subpage) = (context, subpage)
        Task { [weak self] in
            do throws(Problem) {
                context.use(try await context.session.setUpstreamProxy(draft, proxyPort: context.proxyPort))
                context.back(from: subpage)
            } catch {
                self?.subpage.show(problem: error.message, canAct: true)
                self?.subpage.sayProblem()
            }
        }
    }
}

// MARK: - Reverse proxies

/// Settings › Connections › a reverse proxy: a local port that sends every request on to a
/// server, with Add for a new one, or Save and Remove.
@MainActor
final class ReverseProxyEditor: ConnectionEditor {
    let subpage: SettingsSubpage
    let portRow: Widget
    let serverRow: Widget
    let redirectsRow: Widget
    let removeButton: Widget?
    let isNew: Bool
    /// What the session last said of the proxy as typed.
    private(set) var result: CheckResult?
    private let context: ConnectionsContext
    private let id: UUID
    private let isOn: Bool
    private let pause = Pause()
    /// Counts the checks asked for, so only the latest's answer shows.
    private var checks = 0

    init(context: ConnectionsContext, draft: ReverseProxyDraft, isNew: Bool) {
        self.context = context
        self.isNew = isNew
        id = draft.id
        isOn = draft.isOn
        subpage = SettingsSubpage(title: isNew ? "New Reverse Proxy" : "Reverse Proxy", action: isNew ? "Add" : "Save")
        let group = SettingsSubpage.group(description: ConnectionWords.reverseProxyGroup)
        portRow = SettingsSubpage.entry("Local port", purpose: GTK_INPUT_PURPOSE_DIGITS)
        serverRow = SettingsSubpage.entry("Server", purpose: GTK_INPUT_PURPOSE_URL)
        redirectsRow = SettingsSubpage.switchRow(
            ConnectionWords.keepRedirects, subtitle: ConnectionWords.keepRedirectsDetail)
        for row in [portRow, serverRow, redirectsRow] {
            adw_preferences_group_add(cast(group), row)
        }
        subpage.add(group)
        if isNew {
            removeButton = nil
        } else {
            let (id, subpage) = (draft.id, subpage)
            let remove = SettingsSubpage.removeGroup("Remove") { [weak subpage] in
                Task { [weak subpage] in
                    context.use(await context.session.removeReverseProxy(id))
                    if let subpage {
                        context.back(from: subpage)
                    }
                }
            }
            subpage.add(remove.group)
            removeButton = remove.button
        }
        subpage.firstFocus = portRow
        gtk_editable_set_text(cast(portRow), draft.port)
        gtk_editable_set_text(cast(serverRow), draft.serverURL)
        adw_switch_row_set_active(cast(redirectsRow), cBool(draft.rewritesRedirects))
        for row in [portRow, serverRow] {
            connect(row, "changed") { [weak self] in self?.changed() }
            connect(row, "entry-activated") { [weak self] in self?.save() }
        }
        connect(redirectsRow, "notify::active") { [weak self] in self?.changed() }
        connect(subpage.actionButton, "clicked") { [weak self] in self?.save() }
        check()
    }

    var draft: ReverseProxyDraft {
        ReverseProxyDraft(
            id: id, isOn: isOn, port: SettingsSubpage.text(portRow), serverURL: SettingsSubpage.text(serverRow),
            rewritesRedirects: SettingsSubpage.isOn(redirectsRow))
    }

    private func changed() {
        gtk_widget_set_sensitive(subpage.actionButton, 0)
        pause.after { [weak self] in self?.check() }
    }

    /// Asks the session what's wrong with the proxy as typed, such as a port another uses or one
    /// below what Linux lets an ordinary user listen on, or where it sends requests.
    func check() {
        checks += 1
        let (check, draft, context) = (checks, draft, context)
        Task { [weak self] in
            let result = await context.session.checkReverseProxy(draft, proxyPort: context.proxyPort)
            guard let self, check == checks else { return }
            self.result = result
            subpage.show(problem: result.problem, canAct: true)
            subpage.show(note: result.problem == nil ? result.note : nil)
        }
    }

    func save() {
        let (draft, context, subpage) = (draft, context, subpage)
        gtk_widget_set_sensitive(subpage.actionButton, 0)
        Task { [weak self] in
            do throws(Problem) {
                context.use(try await context.session.saveReverseProxy(draft, proxyPort: context.proxyPort))
                context.back(from: subpage)
            } catch {
                self?.subpage.show(problem: error.message, canAct: true)
                self?.subpage.sayProblem()
                self?.subpage.show(note: nil)
            }
        }
    }
}

// MARK: - Client certificates

/// Settings › Connections › Add Client Certificate: its hosts, its files, from Choose…, and the
/// password of a locked one.
@MainActor
final class ClientCertificateAdder: ConnectionEditor {
    let subpage = SettingsSubpage(title: "New Client Certificate", action: "Add")
    let hostsRow: Widget
    let filesRow: Widget
    let chooseButton: Widget
    let passwordRow: Widget
    /// The files chosen.
    private(set) var files: [URL] = []
    /// Whether the certificate is being added, so a second Return, in Hosts or Password, doesn't
    /// add it twice.
    private(set) var isAdding = false
    private let context: ConnectionsContext

    init(context: ConnectionsContext) {
        self.context = context
        let group = SettingsSubpage.group(description: ConnectionWords.certificateGroup)
        hostsRow = SettingsSubpage.entry("Hosts")
        filesRow = HTTPSWidgets.row("Certificate", ConnectionWords.files([]))
        chooseButton = HTTPSWidgets.suffixButton("Choose…")
        setAccessibleLabel(chooseButton, "Choose the Certificate's Files")
        adw_action_row_add_suffix(cast(filesRow), chooseButton)
        passwordRow = SettingsSubpage.password("Password")
        for row in [hostsRow, filesRow, passwordRow] {
            adw_preferences_group_add(cast(group), row)
        }
        subpage.add(group)
        subpage.firstFocus = hostsRow
        for row in [hostsRow, passwordRow] {
            // Typing clears the problem, as on the Mac.
            connect(row, "changed") { [weak self] in self?.showState() }
            connect(row, "entry-activated") { [weak self] in self?.add() }
        }
        connect(chooseButton, "clicked") { [weak self] in self?.choose() }
        connect(subpage.actionButton, "clicked") { [weak self] in self?.add() }
        showState()
    }

    /// The hosts as typed.
    var hosts: String { SettingsSubpage.text(hostsRow) }

    /// Add goes once there are files and a host.
    private func showState(problem: String? = nil) {
        subpage.show(problem: problem, canAct: !files.isEmpty && !HostList(hosts).patterns.isEmpty)
        subpage.show(note: problem == nil ? ConnectionWords.certificateNote : nil)
    }

    private func choose() {
        guard let window = gtk_widget_get_root(chooseButton).map({ cast($0) as Widget }) else { return }
        Task { [weak self] in
            let chosen = await FileDialogs.openSeveral(
                title: "Choose a Certificate", over: window,
                filters: [
                    FileDialogs.Filter(name: "Certificates and Keys", suffixes: ConnectionWords.certificateSuffixes)
                ])
            if !chosen.isEmpty {
                self?.use(chosen)
            }
        }
    }

    /// Takes `chosen` as the certificate's files, as Choose… does once you choose them.
    func use(_ chosen: [URL]) {
        files = chosen
        adw_action_row_set_subtitle(cast(filesRow), ConnectionWords.files(chosen))
        showState()
    }

    func add() {
        guard !isAdding, !files.isEmpty else { return }
        // Before the hosts' count, as hosts that are all wrong leave none.
        if let problem = HostList(hosts).problem {
            showState(problem: problem)
            subpage.sayProblem()
            return
        }
        guard !HostList(hosts).patterns.isEmpty else { return }
        let (files, hosts, password, context, subpage) = (
            files, hosts, SettingsSubpage.text(passwordRow), context, subpage
        )
        isAdding = true
        gtk_widget_set_sensitive(subpage.actionButton, 0)
        Task { [weak self] in
            let before = context.model.connections?.clientCertificates.count ?? 0
            do throws(Problem) {
                let state = try await context.session.addClientCertificate(
                    files: files, password: password, hosts: hosts)
                context.use(state)
                // A certificate that couldn't be kept isn't added, and the problem says why.
                guard state.clientCertificates.count > before else {
                    self?.isAdding = false
                    self?.showState(problem: state.problem ?? "Reqly couldn't keep the certificate.")
                    self?.subpage.sayProblem()
                    return
                }
                context.back(from: subpage)
            } catch {
                self?.isAdding = false
                self?.showState(problem: error.message)
                self?.subpage.sayProblem()
            }
        }
    }
}

/// Settings › Connections › a client certificate: the hosts it's presented to, and Remove.
@MainActor
final class CertificateHostsEditor: ConnectionEditor {
    let subpage: SettingsSubpage
    let hostsRow: Widget
    let removeButton: Widget
    private let context: ConnectionsContext
    private let id: UUID
    private let saved: String

    init(context: ConnectionsContext, certificate: ClientCertificate) {
        self.context = context
        id = certificate.id
        saved = HostList.text(certificate.hosts)
        subpage = SettingsSubpage(title: certificate.name, action: "Save")
        let group = SettingsSubpage.group(description: ConnectionWords.certificateGroup)
        hostsRow = SettingsSubpage.entry("Hosts")
        adw_preferences_group_add(cast(group), hostsRow)
        subpage.add(group)
        let (id, subpage) = (certificate.id, subpage)
        let remove = SettingsSubpage.removeGroup("Remove") { [weak subpage] in
            Task { [weak subpage] in
                context.use(await context.session.removeClientCertificate(id))
                if let subpage {
                    context.back(from: subpage)
                }
            }
        }
        subpage.add(remove.group)
        removeButton = remove.button
        subpage.firstFocus = hostsRow
        gtk_editable_set_text(cast(hostsRow), saved)
        connect(hostsRow, "changed") { [weak self] in self?.showState() }
        connect(hostsRow, "entry-activated") { [weak self] in self?.save() }
        connect(subpage.actionButton, "clicked") { [weak self] in self?.save() }
        showState()
    }

    /// The hosts' problem as you type, and Save once they've changed, with at least one host.
    private func showState() {
        let hosts = SettingsSubpage.text(hostsRow)
        let list = HostList(hosts)
        subpage.show(problem: list.problem, canAct: !list.patterns.isEmpty && hosts != saved)
    }

    func save() {
        let hosts = SettingsSubpage.text(hostsRow)
        let list = HostList(hosts)
        guard list.problem == nil else {
            showState()
            subpage.sayProblem()
            return
        }
        guard !list.patterns.isEmpty, hosts != saved else { return }
        let (id, context, subpage) = (id, context, subpage)
        Task { [weak self] in
            do throws(Problem) {
                context.use(try await context.session.setClientCertificateHosts(id, hosts: hosts))
                context.back(from: subpage)
            } catch {
                self?.subpage.show(problem: error.message, canAct: true)
                self?.subpage.sayProblem()
            }
        }
    }
}
