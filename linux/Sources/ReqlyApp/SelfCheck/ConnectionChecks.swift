import CGtk
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

extension SelfCheck {
    /// Settings › Connections: a reverse proxy, an upstream proxy, a client certificate and the
    /// secrets' problem.
    static let connectionsParts: [Part] = [
        Part(name: "connections", seconds: 150) { try await $0.checkConnections() }
    ]

    /// Settings › Connections, as the Mac's Upstream Proxy, Reverse Proxy and Client Certificates
    /// panes: a reverse proxy to the test server, listening on 127.0.0.1 only while Reqly captures,
    /// in the status line, and General's port check against it; an upstream proxy, with the checks
    /// of what's typed, Reqly's own address among them, the test server answering whole addresses
    /// as one, the status line and Overview's row; a client certificate from PEM files openssl
    /// makes, its key in the secrets stand-in and not in Connections.json, then removed; and a
    /// secrets file that can't be read, its banner, and the page opening the connections again as
    /// it shows. Pictures of the page and each editor in light and dark. Every step fails on any
    /// warning from GTK, libadwaita or GLib, and the rows', buttons' and switches' names are
    /// checked in the accessibility tree.
    func checkConnections() async throws {
        let session = try await session()
        try await until("the connections to open", seconds: 20) { model.connections != nil }
        let server = try TestServer()
        defer { server.stop() }
        _ = try await openSettingsPage(ConnectionsPage.name)
        let connections = try present(window.settings?.connectionsPage, "Settings has no Connections page")
        do {
            try await withoutWarnings {
                try await checkConnectionsPage(connections)
                try await checkReverseProxy(connections, server: server, session: session)
                try await checkUpstreamProxy(connections, server: server)
                try await checkClientCertificate(connections)
                try await checkSecretsProblem(connections, session: session)
                try await removeTheCertificate(connections)
            }
        } catch {
            try? await stopTraffic()
            try? await closeSettingsDialog()
            throw error
        }
        try await closeSettingsDialog()
    }

    /// The page as it opens, with nothing on it yet: its words, the empty lists, the Upstream
    /// Proxy row saying "Off", and its icon, Reqly's own.
    private func checkConnectionsPage(_ page: ConnectionsPage) async throws {
        try require(
            string(adw_preferences_page_get_title(cast(page.page))) == "Connections",
            "the page isn't called Connections")
        let theme = gtk_icon_theme_get_for_display(gdk_display_get_default())
        try require(
            gtk_icon_theme_has_icon(theme, Icons.connections) != 0
                && gtk_icon_theme_has_icon(theme, Icons.protobuf) != 0,
            "the pages' icons aren't in the icon theme")
        try require(
            rowSubtitle(page.upstreamRow) == "Off", "the Upstream Proxy row says \(rowSubtitle(page.upstreamRow))")
        try require(
            gtk_widget_get_visible(page.noReverse) != 0 && gtk_widget_get_visible(page.noCertificates) != 0,
            "the empty lists don't say so")
        try require(!page.banner.isShowing, "the banner shows \(page.banner.title ?? "")")
        let tree = try await AccessibilityTree.read()
        for (role, name) in [("button", "Add Reverse Proxy"), ("button", "Add Client Certificate")] {
            try require(
                tree.nodes.contains { $0.role.contains(role) && $0.name == name },
                "the accessibility tree has no \(role) “\(name)”")
        }
        try require(tree.nodes.contains { $0.name == "Upstream Proxy" }, "the accessibility tree has no Upstream Proxy")
        note("the page: Upstream Proxy Off, no reverse proxies or certificates; its buttons named for screen readers")
        try await settingsPictures("connections-empty")
    }

    // MARK: - A reverse proxy

    private func checkReverseProxy(_ page: ConnectionsPage, server: TestServer, session: SessionHost) async throws {
        // A port no one listens on, as the kernel picked it a moment ago.
        let (probe, port) = try Loopback.listen()
        close(probe)
        page.addReverseProxy()
        let editor = try await shownEditor(page, ReverseProxyEditor.self)
        try require(
            title(of: editor.subpage) == "New Reverse Proxy" && actionLabel(editor.subpage) == "Add",
            "the editor is “\(title(of: editor.subpage))” with “\(actionLabel(editor.subpage))”")
        let suggested = SettingsSubpage.text(editor.portRow)
        try require(suggested == "8080", "the new proxy's port is \(suggested)")
        try await until("the editor's first row to have the focus", seconds: 5) { focusIsIn(editor.portRow) }
        try await until("the empty server's problem", seconds: 5) {
            problem(of: editor.subpage) == "Enter the server that requests go to."
        }
        try require(!canAct(editor.subpage), "Add is on with no server")
        gtk_editable_set_text(cast(editor.serverRow), "http://\(server.origin)")
        gtk_editable_set_text(cast(editor.portRow), String(model.port))
        let ownPort = "Port \(model.port) is the one Reqly's proxy uses."
        try await until("Reqly's own port's problem", seconds: 5) { problem(of: editor.subpage) == ownPort }
        // Enter in Local port says it, as screen readers hear nothing of Add being off.
        gtk_widget_grab_focus(editor.portRow)
        await settle()
        // GTK tells screen readers of an element only once they've read it, as Orca has.
        _ = try await AccessibilityTree.read(depth: 60, children: 60)
        let heard = try await AccessibilityTree.events(["object:announcement"], seconds: 4) {
            // The reader takes a moment to start listening.
            try? await Task.sleep(for: .milliseconds(1500))
            try? FakeInput.press("Return", in: self.window.window)
            try? await Task.sleep(for: .milliseconds(1000))
        }
        let said = heard.filter { $0.detail == ownPort }.count
        try require(said == 1, "Enter in Local port said “\(ownPort)” \(said) times, not once")
        try require(
            page.editor === editor && page.reverseRows.isEmpty && problem(of: editor.subpage) == ownPort,
            "Enter on Reqly's own port added the proxy, or closed the editor")
        gtk_editable_set_text(cast(editor.portRow), String(port))
        let reaches = "Apps that use http://localhost:\(port) reach http://\(server.origin)."
        try await until("the note on where it sends requests", seconds: 5) {
            note(of: editor.subpage) == reaches && problem(of: editor.subpage) == nil && canAct(editor.subpage)
        }
        note(
            "a new reverse proxy: port 8080 at first, the focus on Local port, its problems, Enter saying "
                + "Reqly's own, then “\(reaches)”")
        try await settingsPictures("connections-reverse-proxy")
        emit(raw(editor.subpage.actionButton), "clicked")
        try await until("the editor to go, and the reverse proxy's row to show", seconds: 5) {
            page.editor == nil && page.reverseRows.count == 1
        }
        let row = page.reverseRows[0].row
        let rowTitle = "localhost:\(port) → http://\(server.origin)"
        let shown = string(gtk_label_get_text(cast(row.title))) ?? ""
        try require(
            shown == rowTitle && row.lineTexts == ["Listens once you start capturing"],
            "the row says \(shown) · \(row.lineTexts)")
        try require(gtk_switch_get_active(cast(row.toggle)) != 0, "the new reverse proxy is off")
        try await until("the focus to go back to Add Reverse Proxy", seconds: 5) { focusIsIn(page.addReverseButton) }
        let tree = try await AccessibilityTree.read()
        let spoken = "localhost:\(port) to http://\(server.origin)"
        try require(
            tree.nodes.contains { $0.name == spoken && $0.description.contains("Listens once you start capturing") },
            "the accessibility tree has no row “\(spoken)”, described by its status")
        let toggle = try present(
            tree.nodes.first { $0.name == "Use This Reverse Proxy" },
            "the accessibility tree has no “Use This Reverse Proxy”")
        try require(
            toggle.description == spoken && toggle.has("checked"),
            "“Use This Reverse Proxy” is a \(toggle.role), “\(toggle.description)”, \(toggle.states)")
        note("its row: \(rowTitle), Listens once you start capturing; read as “\(spoken)”; the focus back on Add")
        note("its switch: a \(toggle.role) “Use This Reverse Proxy”, “\(spoken)”, on")

        try await checkThePort(against: port, session: session)

        // Capturing: it listens on 127.0.0.1, and the status line says so.
        _ = try await startTraffic()
        try await until("the row to say Listening", seconds: 5) { row.lineTexts == ["Listening"] }
        let sentence = "A reverse proxy on localhost:\(port) sends requests to http://\(server.origin)."
        try await until("the status line's reverse proxy", seconds: 5) {
            (window.statusWords?.text.contains(" · 1 reverse proxy") ?? false)
                && window.statusWords?.description == sentence
        }
        let listeners = Self.listeners(on: port)
        try require(listeners == ["127.0.0.1"], "port \(port) listens on \(listeners), not on 127.0.0.1 alone")
        // A target of its own, as earlier parts' requests to /json may still be in the list.
        let target = "/json?reverse-proxy=\(port)"
        let answer = try await Self.fetch(target, from: port)
        try require(
            answer.status == 200 && answer.text.contains("Tehran"), "the reverse proxy answered \(answer.status)")
        let id = try await newestExchange(session) { $0.target == target }
        let details = try await session.details(id)
        try require(
            details.exchange.reverseProxy == "localhost:\(port)",
            "the request's reverse proxy is \(details.exchange.reverseProxy ?? "none")")
        try require(
            OverviewWords(details).sections.flatMap(\.rows).contains(
                DetailsRow(name: "Reverse proxy", value: "The app sent it to localhost:\(port)")),
            "Overview has no Reverse proxy row")
        note(
            "capturing: Listening, on 127.0.0.1 only; the status line “… · 1 reverse proxy”, “\(sentence)”; a request "
                + "to localhost:\(port) reached the server, and Overview says “The app sent it to localhost:\(port)”")
        try await stopTraffic()
        try await until("the row to say it listens once capturing starts", seconds: 5) {
            row.lineTexts == ["Listens once you start capturing"]
        }
        try require(Self.listeners(on: port).isEmpty, "port \(port) still listens once capturing stopped")
        try require(
            !(window.statusWords?.text.contains("reverse proxy") ?? true),
            "the status line still says the reverse proxy")

        // Off with its switch, then removed in its editor.
        gtk_switch_set_active(cast(row.toggle), 0)
        try await until("the row to say Off", seconds: 5) { row.lineTexts == ["Off"] }
        page.editReverseProxy(page.reverseRows[0].id)
        let editing = try await shownEditor(page, ReverseProxyEditor.self)
        try require(
            title(of: editing.subpage) == "Reverse Proxy" && actionLabel(editing.subpage) == "Save"
                && SettingsSubpage.text(editing.portRow) == String(port) && editing.removeButton != nil,
            "the editor of the reverse proxy isn't as saved")
        emit(raw(try present(editing.removeButton, "no Remove")), "clicked")
        try await until("the reverse proxy to go", seconds: 5) {
            page.editor == nil && page.reverseRows.isEmpty && gtk_widget_get_visible(page.noReverse) != 0
        }
        note("off with its switch: Off; then removed in its editor: the list says it's empty")
    }

    /// Settings › General refuses the port a reverse proxy listens on, as the Mac does, and keeps
    /// the one it had.
    private func checkThePort(against port: Int, session: SessionHost) async throws {
        let refused = "A reverse proxy listens on port \(port). Choose another port."
        let checked = await session.checkProxyPort(String(port))
        try require(checked.port == nil && checked.problem == refused, "the session said \(checked)")
        let settings = try present(window.settings, "Settings isn't open")
        adw_preferences_dialog_set_visible_page_name(cast(settings.dialog), "general")
        let general = try present(
            Self.find(in: settings.dialog) {
                typeName(raw($0)) == "AdwSpinRow" && string(adw_preferences_row_get_title(cast($0))) == "Port"
            }, "General has no Port row")
        try await until("General to show", seconds: 5) { gtk_widget_get_mapped(general) != 0 }
        let before = model.settings.proxyPort
        let typed = string(gtk_editable_get_text(cast(general))) ?? ""
        gtk_editable_set_text(cast(general), String(port))
        try await until("General's port to be refused", seconds: 5) { rowSubtitle(general) == refused }
        adw_spin_row_update(cast(general))
        try? await Task.sleep(for: .milliseconds(300))
        try require(rowSubtitle(general) == refused, "General's port says “\(rowSubtitle(general))” once it's entered")
        try require(model.settings.proxyPort == before, "General saved port \(model.settings.proxyPort)")
        gtk_editable_set_text(cast(general), typed)
        adw_spin_row_update(cast(general))
        try await until("General's port to be as before", seconds: 5) { rowSubtitle(general) != refused }
        try require(model.settings.proxyPort == before, "General's port changed to \(model.settings.proxyPort)")
        note("General: port \(port) said “\(refused)”, and \(before) stayed")
        adw_preferences_dialog_set_visible_page_name(cast(settings.dialog), ConnectionsPage.name)
        try await until("Connections to show again", seconds: 5) {
            settings.connectionsPage.map { gtk_widget_get_mapped($0.page) != 0 } ?? false
        }
        await settle()
    }

    // MARK: - An upstream proxy

    private func checkUpstreamProxy(_ page: ConnectionsPage, server: TestServer) async throws {
        page.editUpstreamProxy()
        let editor = try await shownEditor(page, UpstreamProxyEditor.self)
        try require(title(of: editor.subpage) == "Upstream Proxy", "the editor is \(title(of: editor.subpage))")
        try await until("the switch to have the focus", seconds: 5) { focusIsIn(editor.onRow) }
        try require(gtk_widget_is_sensitive(editor.serverRow) == 0, "the proxy's rows are on while the proxy is off")
        try require(!canAct(editor.subpage), "Save is on with nothing changed")
        adw_switch_row_set_active(cast(editor.onRow), 1)
        let checks: [(server: String, port: String, hosts: String, problem: String)] = [
            ("", "", "", "Enter the proxy's server."),
            (
                "http://proxy.example.com", "8080", "",
                "The server is a host name or an address, without http:// or a path."
            ),
            ("127.0.0.1", "", "", "The port is a number from 1 to 65535."),
            ("127.0.0.1", String(model.port), "", "That's Reqly's own address. Enter the other proxy's."),
            (
                "127.0.0.1", String(server.port), "intranet.example.com, bad/host",
                "“bad/host” isn't a host name or a pattern such as *.example.com."
            ),
        ]
        for check in checks {
            gtk_editable_set_text(cast(editor.serverRow), check.server)
            gtk_editable_set_text(cast(editor.portRow), check.port)
            gtk_editable_set_text(cast(editor.hostsRow), check.hosts)
            try await until("“\(check.problem)”", seconds: 5) {
                problem(of: editor.subpage) == check.problem && !canAct(editor.subpage)
            }
            let tooltip = stringProperty(raw(editor.subpage.actionButton), "tooltip-text")
            try require(tooltip == check.problem, "Save's tooltip says \(tooltip ?? "nothing"), not why it's off")
        }
        try require(gtk_widget_is_sensitive(editor.serverRow) != 0, "the proxy's rows are off while the proxy is on")
        try require(gtk_widget_get_sensitive(editor.passwordRow) == 0, "the password is on with no user name")
        gtk_editable_set_text(cast(editor.hostsRow), "intranet.example.com")
        gtk_editable_set_text(cast(editor.userRow), "reqly")
        try require(gtk_widget_get_sensitive(editor.passwordRow) != 0, "the password is off with a user name")
        gtk_editable_set_text(cast(editor.passwordRow), "self-check-secret")
        try await until("Save to go on", seconds: 5) { problem(of: editor.subpage) == nil && canAct(editor.subpage) }
        note("the upstream proxy's checks, Reqly's own address among them, each also as Save's tooltip")
        try await settingsPictures("connections-upstream-proxy")
        emit(raw(editor.subpage.actionButton), "clicked")
        let address = "127.0.0.1:\(server.port)"
        try await until("the editor to go, and the row to say \(address)", seconds: 5) {
            page.editor == nil && rowSubtitle(page.upstreamRow) == address
        }
        let secrets = try String(contentsOf: model.folders.secretsFile, encoding: .utf8)
        let saved = try String(contentsOf: model.folders.connectionsFile, encoding: .utf8)
        try require(secrets.contains("Reqly Upstream Proxy/password"), "the secrets stand-in has no password")
        try require(
            !saved.contains("self-check-secret") && saved.contains("intranet.example.com"),
            "Connections.json has the password, or not the proxy")

        // Capturing: plain HTTP goes to the proxy with its whole address, and this computer is
        // reached directly.
        let traffic = try await startTraffic()
        try await until("the status line's upstream proxy", seconds: 5) {
            (window.statusWords?.text.contains(" · Via \(address)") ?? false)
                && (window.statusWords?.description.contains("Traffic goes through the upstream proxy at \(address).")
                    ?? false)
        }
        let through = try await traffic.client.send("http://weather.invalid/json")
        try require(
            through.status == 200 && HTTPWire.value("Via", in: through.headers) == "1.1 reqly-self-check",
            "the request through the upstream proxy got \(through.status)")
        try require(server.proxied.contains("http://weather.invalid/json"), "the upstream proxy wasn't asked")
        let asked = server.proxied.count
        _ = try await traffic.client.send(server.url(.ok, "direct"))
        try require(server.proxied.count == asked, "a request to this computer went through the upstream proxy")
        let session = try await self.session()
        let id = try await newestExchange(session) { $0.host == "weather.invalid" }
        let details = try await session.details(id)
        try require(
            details.exchange.upstreamProxy == address,
            "the request's upstream proxy is \(details.exchange.upstreamProxy ?? "none")")
        try require(
            OverviewWords(details).sections.flatMap(\.rows).contains(
                DetailsRow(name: "Upstream proxy", value: address)),
            "Overview has no Upstream proxy row")
        note(
            "saved: the row says \(address), the password only in the secrets stand-in; capturing: “· Via \(address)”, "
                + "weather.invalid answered through it as a whole address, 127.0.0.1 directly, Overview's row")
        try await stopTraffic()

        // Off again, for the parts after.
        page.editUpstreamProxy()
        let off = try await shownEditor(page, UpstreamProxyEditor.self)
        try require(SettingsSubpage.text(off.serverRow) == "127.0.0.1", "the editor doesn't start from what was saved")
        adw_switch_row_set_active(cast(off.onRow), 0)
        try await until("Save to go on", seconds: 5) { canAct(off.subpage) }
        emit(raw(off.subpage.actionButton), "clicked")
        try await until("the row to say Off", seconds: 5) {
            page.editor == nil && rowSubtitle(page.upstreamRow) == "Off"
        }
        try await until("the focus to go back to the row", seconds: 5) { focusIsIn(page.upstreamRow) }
        note("off again; the focus back on the Upstream Proxy row")
    }

    // MARK: - A client certificate

    private func checkClientCertificate(_ page: ConnectionsPage) async throws {
        let folder = try scratchFolder("client-certificate")
        let certificate = folder.appending(path: "client.crt")
        let key = folder.appending(path: "client.key")
        let made = try await Program.run(
            [
                "openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
                "-keyout", key.path, "-out", certificate.path, "-days", "30", "-subj", "/CN=Reqly Self-Check Client",
            ], seconds: 30)
        if let problem = made.problem {
            throw Failure("openssl didn't make the certificate: \(problem)")
        }
        page.addCertificate()
        let adder = try await shownEditor(page, ClientCertificateAdder.self)
        try require(
            title(of: adder.subpage) == "New Client Certificate" && actionLabel(adder.subpage) == "Add",
            "the editor is \(title(of: adder.subpage))")
        try require(rowSubtitle(adder.filesRow) == "None" && !canAct(adder.subpage), "the new certificate isn't empty")
        try require(
            note(of: adder.subpage) == ConnectionWords.certificateNote,
            "the editor's note is \(note(of: adder.subpage) ?? "none")")
        try await until("Hosts to have the focus", seconds: 5) { focusIsIn(adder.hostsRow) }
        gtk_editable_set_text(cast(adder.hostsRow), "api.weatherly.dev, *.weatherly.dev")
        adder.use([certificate])
        try require(
            rowSubtitle(adder.filesRow) == "client.crt" && canAct(adder.subpage), "Add is off with a file and hosts")
        emit(raw(adder.subpage.actionButton), "clicked")
        let noKey =
            "The file has no private key. Choose a .p12 file, or a PEM file with both the certificate and its key."
        try await until("the missing key's problem", seconds: 5) { problem(of: adder.subpage) == noKey }
        adder.use([certificate, key])
        try require(problem(of: adder.subpage) == nil, "choosing again kept the problem")
        try await settingsPictures("connections-client-certificate")
        // Return twice in Hosts, as a quick hand may press it: the certificate is added once.
        emit(raw(adder.hostsRow), "entry-activated")
        emit(raw(adder.hostsRow), "entry-activated")
        do {
            try await until("the certificate's row", seconds: 5) {
                page.editor == nil && page.certificateRows.count == 1
            }
        } catch {
            let editor = page.editor.map { String(describing: type(of: $0)) } ?? "none"
            throw Failure(
                "the certificate's row didn't show: the editor \(editor), its problem "
                    + "\(problem(of: adder.subpage) ?? "none"), \(page.certificateRows.count) rows, "
                    + "\(model.connections?.clientCertificates.count ?? -1) certificates, the page "
                    + (gtk_widget_get_mapped(page.page) != 0 ? "shows" : "doesn't show"))
        }
        await settle()
        let count = model.connections?.clientCertificates.count ?? -1
        try require(count == 1 && page.certificateRows.count == 1, "Return twice added \(count) certificates")
        let (id, row) = page.certificateRows[0]
        let lines = row.lineTexts
        try require(
            string(gtk_label_get_text(cast(row.title))) == "Reqly Self-Check Client" && lines.count == 2
                && lines[0] == "api.weatherly.dev, *.weatherly.dev"
                && lines[1].hasPrefix("Issued by Reqly Self-Check Client · Expires on "),
            "the row says \(lines)")
        try require(gtk_widget_get_visible(row.warning) == 0, "the row warns")
        let secrets = try String(contentsOf: model.folders.secretsFile, encoding: .utf8)
        let saved = try String(contentsOf: model.folders.connectionsFile, encoding: .utf8)
        let keyText = try String(contentsOf: key, encoding: .utf8)
        let keyLine = keyText.split(separator: "\n").dropFirst().first.map(String.init) ?? "-"
        try require(
            secrets.contains("Reqly Client Certificate/\(id.uuidString)"), "the key isn't in the secrets stand-in")
        try require(
            saved.contains("Reqly Self-Check Client") && !saved.contains("PRIVATE") && !saved.contains(keyLine),
            "Connections.json has the key, or not the certificate")
        note("a certificate from openssl's PEM files: the key's problem with the certificate alone; then “\(lines[1])”")
        note("Return pressed twice in Hosts added it once")
        note("its key is in the secrets stand-in, and not in Connections.json")
        try await settingsPictures("connections-filled")
        try await atNarrowWidth { try await settingsPictures("connections-narrow") }

        page.editCertificate(id)
        let hosts = try await shownEditor(page, CertificateHostsEditor.self)
        try require(
            title(of: hosts.subpage) == "Reqly Self-Check Client", "the hosts' editor is \(title(of: hosts.subpage))")
        gtk_editable_set_text(cast(hosts.hostsRow), "api.weatherly.dev bad/host")
        try await until("the hosts' problem", seconds: 5) {
            problem(of: hosts.subpage) == "“bad/host” isn't a host name or a pattern such as *.example.com."
        }
        gtk_editable_set_text(cast(hosts.hostsRow), "api.weatherly.dev")
        try await until("Save to go on", seconds: 5) { canAct(hosts.subpage) }
        emit(raw(hosts.subpage.actionButton), "clicked")
        try await until("the row's hosts", seconds: 5) {
            page.editor == nil && row.lineTexts.first == "api.weatherly.dev"
        }
        note("its hosts changed in its editor")
    }

    // MARK: - The secrets' problem

    /// A secrets file that can't be read, as Reqly opens the connections: the banner says so, and
    /// the certificate's key is missing. Once it can be read again, the page opens the connections
    /// again as it shows, and the key is back.
    private func checkSecretsProblem(_ page: ConnectionsPage, session: SessionHost) async throws {
        let file = model.folders.secretsFile
        let kept = try Data(contentsOf: file)
        try Data("not the secrets".utf8).write(to: file)
        await model.openConnections(session)
        let problem = "Reqly couldn't read the passwords and keys it keeps."
        try await until("the banner", seconds: 5) { page.banner.title?.hasPrefix(problem) ?? false }
        try require(gtk_widget_get_mapped(page.banner.widget) != 0, "the banner doesn't show")
        let row = try present(page.certificateRows.first?.row, "the certificate's row has gone")
        try await until("the certificate to miss its key", seconds: 5) {
            row.lineTexts.last == ConnectionWords.missingKey && gtk_widget_get_visible(row.warning) != 0
        }
        note("secrets that can't be read: the banner “\(page.banner.title ?? "")”, the key missing")
        try await settingsPictures("connections-problem")

        // Switched off and on, which saves Connections.json: the secrets still weren't read, so
        // the banner stays, and the page will open the connections again.
        for isOn in [false, true] {
            gtk_switch_set_active(cast(row.toggle), cBool(isOn))
            try await until("the certificate to be \(isOn ? "on" : "off")", seconds: 5) {
                model.connections?.clientCertificates.first?.certificate.isOn == isOn
            }
        }
        try require(
            model.connections?.secretsUnread == true && (page.banner.title?.hasPrefix(problem) ?? false)
                && gtk_widget_get_mapped(page.banner.widget) != 0,
            "a change saved hid the secrets' problem: “\(page.banner.title ?? "")”")
        note("switched off and on, which saves Connections.json: the banner stays, as the secrets weren't read")

        // The key back as a debug build kept it, its chain in an array, which Linux's release
        // program still reads: in XML, as that program can't write an array.
        try Self.keepChainsInArrays(kept, to: file)
        let settings = try present(window.settings, "Settings isn't open")
        adw_preferences_dialog_set_visible_page_name(cast(settings.dialog), "general")
        try await until("General to show", seconds: 5) { gtk_widget_get_mapped(page.page) == 0 }
        adw_preferences_dialog_set_visible_page_name(cast(settings.dialog), ConnectionsPage.name)
        try await until("the connections to open again", seconds: 10) {
            !page.isReopening && !page.banner.isShowing && model.connections?.problem == nil
        }
        try await until("the certificate's key to be back", seconds: 5) {
            row.lineTexts.last?.hasPrefix("Issued by") == true && gtk_widget_get_visible(row.warning) == 0
        }
        note("back on the page, the connections opened again: no banner, the key back, its chain read from an array")
    }

    /// Writes the secrets stand-in `kept` holds to `file`, with each certificate's key as builds
    /// before Linux's own form kept it: its chain in an array under "chain", in an XML property
    /// list, where Linux keeps each certificate under "chain0", "chain1" and on.
    static func keepChainsInArrays(_ kept: Data, to file: URL) throws {
        var secrets = try JSONDecoder().decode([String: String].self, from: kept)
        for (name, value) in secrets where name.hasPrefix("Reqly Client Certificate/") {
            guard let data = Data(base64Encoded: value),
                let list = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Data],
                let key = list["key"]
            else { throw Failure("the certificate's key isn't kept as Linux keeps it") }
            let chain = (0..<list.count - 1).compactMap { list["chain\($0)"] }
            guard !chain.isEmpty, chain.count == list.count - 1 else {
                throw Failure("the certificate's chain isn't kept as Linux keeps it: \(list.keys.sorted())")
            }
            let items = chain.map { "<data>\($0.base64EncodedString())</data>" }.joined()
            let xml = """
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                <plist version="1.0"><dict><key>chain</key><array>\(items)</array>\
                <key>key</key><data>\(key.base64EncodedString())</data></dict></plist>
                """
            secrets[name] = Data(xml.utf8).base64EncodedString()
        }
        try JSONEncoder().encode(secrets).write(to: file)
    }

    private func removeTheCertificate(_ page: ConnectionsPage) async throws {
        let id = try present(page.certificateRows.first?.id, "no certificate to remove")
        page.editCertificate(id)
        let editor = try await shownEditor(page, CertificateHostsEditor.self)
        emit(raw(editor.removeButton), "clicked")
        try await until("the certificate to go", seconds: 5) {
            page.editor == nil && page.certificateRows.isEmpty && gtk_widget_get_visible(page.noCertificates) != 0
        }
        let secrets = try String(contentsOf: model.folders.secretsFile, encoding: .utf8)
        try require(!secrets.contains(id.uuidString), "the removed certificate's key is still in the secrets stand-in")
        try await until("the focus to go to Add Client Certificate", seconds: 5) {
            focusIsIn(page.addCertificateButton)
        }
        note("removed: its key went from the secrets stand-in, and the focus to Add Client Certificate")
    }

    // MARK: - What the parts share

    /// Opens Settings on the page called `name`, once it shows.
    @discardableResult
    func openSettingsPage(_ name: String) async throws -> Widget {
        let window = window
        activate("settings")
        try await until("Settings to open") {
            window.settings.map { $0.isShowing && gtk_widget_get_mapped($0.dialog) != 0 } ?? false
        }
        let settings = try present(window.settings, "Settings didn't open")
        adw_preferences_dialog_set_visible_page_name(cast(settings.dialog), name)
        let visible = try present(
            adw_preferences_dialog_get_visible_page(cast(settings.dialog)).map { cast($0) as Widget },
            "Settings shows no page")
        try await until("Settings › \(name) to show") { gtk_widget_get_mapped(visible) != 0 }
        await settle()
        return visible
    }

    func closeSettingsDialog() async throws {
        let window = window
        // libadwaita 1.5 doesn't close a dialog that's still opening.
        await settle()
        if let dialog = window.settings?.dialog {
            adw_dialog_close(cast(dialog))
        }
        try await until("Settings to close") { window.settings?.isShowing == false }
    }

    /// The editor Settings › Connections shows, of `type`, once it shows.
    func shownEditor<Editor: ConnectionEditor>(
        _ page: ConnectionsPage, _ type: Editor.Type
    ) async throws -> Editor {
        try await until("the editor to show", seconds: 5) {
            (page.editor as? Editor).map { gtk_widget_get_mapped($0.subpage.page) != 0 } ?? false
        }
        await settle()
        return try present(page.editor as? Editor, "the editor isn't a \(type)")
    }

    /// Pictures of Settings as it shows now, light and dark, as `name`-light.png and
    /// `name`-dark.png.
    func settingsPictures(_ name: String) async throws {
        let dialog = try present(window.settings?.dialog, "Settings isn't open")
        let manager = adw_style_manager_get_default()
        let scheme = adw_style_manager_get_color_scheme(manager)
        defer { adw_style_manager_set_color_scheme(manager, scheme) }
        var files: [String] = []
        for (style, forced) in [("light", ADW_COLOR_SCHEME_FORCE_LIGHT), ("dark", ADW_COLOR_SCHEME_FORCE_DARK)] {
            adw_style_manager_set_color_scheme(manager, forced)
            await settle()
            let file = try picture("\(name)-\(style).png")
            let size = try await ownPicture(dialog, to: file)
            files.append("\(file.lastPathComponent) (\(size))")
        }
        note("pictures: \(files.joined(separator: ", "))")
    }

    /// Runs `body` with the live window narrow, 380 pixels wide, so Settings is a bottom sheet,
    /// as libadwaita makes a dialog below 450, then puts the window's size back. Xvfb's window
    /// comes out up to 10 pixels narrower than asked, and libadwaita warns of a sheet in less than
    /// its 360 pixels, which the frame part's 360-pixel window has to answer for, not this.
    func atNarrowWidth(_ body: () async throws -> Void) async throws {
        let window = window
        var width: Int32 = 0
        var height: Int32 = 0
        gtk_window_get_default_size(cast(window.window), &width, &height)
        defer { gtk_window_set_default_size(cast(window.window), width, height) }
        gtk_window_set_default_size(cast(window.window), 380, height)
        try await until("the window to be 380 pixels wide", seconds: 5) {
            let shown = gtk_widget_get_width(window.window)
            return shown <= 380 && shown >= 360
        }
        await settle()
        if let dialog = window.settings?.dialog {
            let shown = gtk_widget_get_width(dialog)
            try require(
                shown <= gtk_widget_get_width(window.window),
                "Settings is \(shown) pixels wide in a window \(gtk_widget_get_width(window.window)) wide")
        }
        try await body()
        gtk_window_set_default_size(cast(window.window), width, height)
        await settle()
    }

    /// The newest finished exchange that matches, of the last 50.
    func newestExchange(_ session: SessionHost, _ matches: (ExchangeSummary) -> Bool) async throws -> ExchangeID {
        let deadline = monotonicMicroseconds() + 10_000_000
        while monotonicMicroseconds() < deadline {
            let newest = await session.trafficSummary().newest?.id.rawValue ?? 0
            if newest > 0 {
                let ids = (max(1, newest > 50 ? newest - 50 : 1)...newest).map { ExchangeID(rawValue: $0) }
                if let summary = await session.rows(ids).last(where: { matches($0) && $0.state == .completed }) {
                    return summary.id
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure("no finished exchange for the request")
    }

    /// The addresses `port` listens on, from the kernel's list of TCP sockets, such as
    /// ["127.0.0.1"].
    nonisolated static func listeners(on port: Int) -> [String] {
        let hex = String(format: "%04X", port)
        let lines = (try? String(contentsOfFile: "/proc/net/tcp", encoding: .utf8))?.split(separator: "\n") ?? []
        return lines.dropFirst().compactMap { line in
            let fields = line.split(separator: " ")
            guard fields.count > 3, fields[3] == "0A" else { return nil }
            let local = fields[1].split(separator: ":")
            guard local.count == 2, local[1] == hex, let address = UInt32(local[0], radix: 16) else { return nil }
            // The kernel writes the address's bytes in the machine's order.
            let bytes = withUnsafeBytes(of: address.littleEndian) { Array($0) }
            return bytes.map(String.init).joined(separator: ".")
        }
    }

    /// Asks the server at `port` on 127.0.0.1 for `path`, as an app pointed at a reverse proxy does.
    static func fetch(_ path: String, from port: Int) async throws -> ProxyClient.Response {
        try await onOwnThread { () -> Result<ProxyClient.Response, any Error> in
            Result {
                let wire = HTTPWire(try Loopback.connect(to: port))
                defer { close(wire.socket) }
                let request = "GET \(path) HTTP/1.1\r\nHost: localhost:\(port)\r\nConnection: close\r\n\r\n"
                guard wire.write(Array(request.utf8)), let response = wire.response() else {
                    throw Loopback.Failed(step: "asking localhost:\(port) for \(path)")
                }
                return response
            }
        }.get()
    }

    /// The first widget under `root`, depth first, that `matches`.
    static func find(in root: Widget, _ matches: (Widget) -> Bool) -> Widget? {
        var child = gtk_widget_get_first_child(root)
        while let widget = child {
            if matches(widget) {
                return widget
            }
            if let found = find(in: widget, matches) {
                return found
            }
            child = gtk_widget_get_next_sibling(widget)
        }
        return nil
    }

    private func title(of subpage: SettingsSubpage) -> String {
        string(adw_navigation_page_get_title(cast(subpage.page))) ?? ""
    }

    private func actionLabel(_ subpage: SettingsSubpage) -> String {
        string(gtk_button_get_label(cast(subpage.actionButton))) ?? ""
    }

    /// What a subpage's problem or note says, while it shows.
    private func problem(of subpage: SettingsSubpage) -> String? { shownText(subpage.problem) }
    private func note(of subpage: SettingsSubpage) -> String? { shownText(subpage.note) }

    func shownText(_ label: Widget) -> String? {
        gtk_widget_get_visible(label) != 0 ? string(gtk_label_get_text(cast(label))) : nil
    }

    private func canAct(_ subpage: SettingsSubpage) -> Bool {
        gtk_widget_get_sensitive(subpage.actionButton) != 0
    }

    func rowSubtitle(_ row: Widget) -> String {
        string(adw_action_row_get_subtitle(cast(row))) ?? ""
    }

    /// Whether `widget` has the keyboard's focus, or a widget inside it does, as an entry row's
    /// text does.
    func focusIsIn(_ widget: Widget) -> Bool {
        guard let root = gtk_widget_get_root(widget), let focus = gtk_root_get_focus(root) else { return false }
        return focus == widget || gtk_widget_is_ancestor(focus, widget) != 0
    }
}
