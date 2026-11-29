import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

// Opening, saving and exporting sessions, sending, and copying requests: what the main menu, the
// row's and the details' menus and their shortcuts ask of a window.

extension MainWindow {
    /// New Request, with the live window shown: a composer on a new draft, which starts as
    /// "https://".
    func newRequest() {
        openComposer(RequestDraft(url: "https://"))
    }

    /// Open…: sessions and HAR files, several at once, each in a window of its own, through
    /// ``App/open(_:)``, which brings forward a window that shows a file already.
    func openFiles() {
        Task {
            let files = await FileDialogs.openSeveral(title: "Open", over: window, filters: SessionWords.openFilters)
            guard !files.isEmpty, !app.isQuitting else { return }
            app.open(files)
        }
    }

    /// Save Session…: asks first whether to hide Authorization headers and cookies, remembered, off
    /// at first, as GTK's file dialog has no room for it; then where, starting from "Reqly Session
    /// 2026-11-14 at 09.41.reqly"; then saves the window's session there.
    func saveSession() {
        guard model.session != nil, hasRequests else { return }
        SaveSessionQuestion.show(over: self)
    }

    /// Save… in Save Session…'s question: its switch is remembered, then GTK's file dialog asks
    /// where.
    func saveSessionChosen(hidingSecrets: Bool) {
        do {
            try model.changeSettings { $0.hidesSecretsInSessions = hidingSecrets }
        } catch {
            AppLog.write("couldn't keep Save Session's choice: \(error)")
        }
        Task { await chooseWhereToSave(hidingSecrets: hidingSecrets) }
    }

    /// Whether the window's session has requests to save or export.
    private var hasRequests: Bool { max(list.total, sidebar.total) > 0 }

    /// Asks where to save the session, then saves it there, once you've said to replace a file of
    /// that name GTK's dialog didn't ask about.
    private func chooseWhereToSave(hidingSecrets: Bool) async {
        guard
            let chosen = await SaveTarget.ask(
                title: SessionWords.saveTitle, over: window, name: SessionWords.sessionName(at: Date()),
                filters: SessionWords.sessionFilters), !isClosed
        else { return }
        let named = SessionWords.named(chosen, endingIn: ".reqly") { FileManager.default.fileExists(atPath: $0.path) }
        if named.isTaken {
            let replaces = await ReplaceQuestion.ask(named.file, over: window)
            guard replaces, !isClosed else {
                keepFocusAfterDialog()
                return
            }
        }
        await saveSession(to: named.file, hidingSecrets: hidingSecrets)
    }

    /// Saves the window's session to `file`, as Save Session… does once you've chosen where, and
    /// says so; or why it couldn't, in an alert. Whether it saved.
    @discardableResult
    func saveSession(to file: URL, hidingSecrets: Bool) async -> Bool {
        guard let session = model.session else { return false }
        do {
            try await session.saveSession(to: file, hidingSecrets: hidingSecrets)
            toast(SessionWords.saved)
            return true
        } catch {
            AppLog.write("couldn't save the session to \(file.path): \(error.message)")
            guard !isClosed else { return false }
            let alert: Widget = cast(
                adw_alert_dialog_new(SessionWords.saveFailed, SessionWords.saveProblem(error.message)))
            adw_alert_dialog_add_response(cast(alert), "close", "Close")
            adw_alert_dialog_set_default_response(cast(alert), "close")
            adw_alert_dialog_set_close_response(cast(alert), "close")
            connect(alert, "closed") { [weak self] in self?.keepFocusAfterDialog() }
            adw_dialog_present(cast(alert), window)
            return false
        }
    }

    /// Export as HAR…: the window's list, or `selected`, chosen, when a HAR file can hold it, as a
    /// row's menu asks, or the request the details show. See ``HARExportDialog``.
    func exportHAR(selecting selected: ExchangeID?) {
        guard let session = model.session, hasRequests else { return }
        Task {
            let rows = await session.exportRows()
            var summary: ExchangeSummary?
            if let selected {
                summary = await session.rows([selected]).first
            }
            guard !isClosed, visibleDialog(over: window) == nil else { return }
            let chosen = summary.flatMap { $0.kind == .http ? (id: $0.id, host: $0.host) : nil }
            HARExportDialog.show(over: self, session: session, rows: rows, selected: chosen)
        }
    }

    /// Copy URL: the request's URL, as text. See ``Copies``.
    func copyURL(of summary: ExchangeSummary) {
        copies.url(of: summary)
    }

    /// Copy as cURL: a curl command that sends the request again, as the core writes it.
    func copyCurl(of id: ExchangeID) {
        copies.curl(of: id)
    }

    /// Copy Response Body: the response's body, unpacked, as text when it's text, as a picture
    /// when it's one, or else its first megabyte as hex.
    func copyResponseBody(of id: ExchangeID) {
        copies.responseBody(of: id)
    }

    /// The copies from this window's session, which say so in its toasts.
    var copies: Copies {
        Copies(window: window, session: model.session, isGone: { [weak self] in self?.isClosed ?? true }) {
            [weak self] words in self?.toast(words)
        }
    }

    /// Resend: the request again, as it was, through the live session, with the live window shown,
    /// where its new row is selected once it shows. From a file's window, the request is read from
    /// the file's session, and sent through the live one.
    func resend(_ id: ExchangeID) {
        guard let session = model.session else { return }
        let isLive = model.isLive
        Task {
            do {
                let draft = isLive ? nil : try await session.draft(id)
                guard let live = app.presentLive(), let liveSession = await app.liveSessionReady() else { return }
                let sent: ExchangeID
                if let draft {
                    sent = try await liveSession.send(draft)
                } else {
                    sent = try await liveSession.resend(id)
                }
                live.list.selectOnceShown(sent)
            } catch {
                toast(Self.words(error))
            }
        }
    }

    /// Edit and Resend…: a composer on the request, read from the window's session, which sends
    /// through the live session, with the live window shown.
    func editAndResend(_ id: ExchangeID) {
        guard let session = model.session else { return }
        Task {
            do {
                let draft = try await session.draft(id)
                guard !app.isQuitting else { return }
                openComposer(draft)
            } catch {
                toast(Self.words(error))
            }
        }
    }

    /// What went wrong, in the core's words.
    static func words(_ error: any Error) -> String {
        (error as? Problem)?.message ?? error.localizedDescription
    }

    /// A composer on `draft`, over the live window, shown first.
    private func openComposer(_ draft: RequestDraft) {
        guard app.presentLive() != nil else { return }
        let composer = ComposerWindow(app: app, draft: draft)
        app.addSecondary(composer)
        composer.present()
    }
}

/// The Request menu's copies, from a window, which says "Copied", or what went wrong, in its own
/// toasts: a main window, from its session, or a composer, from the live session.
@MainActor
final class Copies {
    /// The window whose clipboard takes the copy.
    let window: Widget
    let session: SessionHost?
    /// Whether the window has gone: a copy that finishes later does nothing.
    let isGone: @MainActor () -> Bool
    let say: @MainActor (String) -> Void

    init(
        window: Widget, session: SessionHost?, isGone: @escaping @MainActor () -> Bool,
        say: @escaping @MainActor (String) -> Void
    ) {
        self.window = window
        self.session = session
        self.isGone = isGone
        self.say = say
    }

    /// Copy URL: the request's URL, as text.
    func url(of summary: ExchangeSummary) {
        guard let url = summary.url?.absoluteString else { return }
        gdk_clipboard_set_text(gtk_widget_get_clipboard(window), url)
        say("Copied")
    }

    /// Copy as cURL: a curl command that sends the request again, as the core writes it.
    func curl(of id: ExchangeID) {
        guard let session else { return }
        Task {
            do {
                let command = try await session.curl(id)
                guard !isGone() else { return }
                gdk_clipboard_set_text(gtk_widget_get_clipboard(window), command)
                say("Copied")
            } catch {
                say(MainWindow.words(error))
            }
        }
    }

    /// Copy Response Body: the response's body, unpacked, as the core gives it. See ``copy(_:)``.
    func responseBody(of id: ExchangeID) {
        guard let session else { return }
        Task {
            do {
                await copy(try await session.copyableBody(id))
            } catch {
                say(MainWindow.words(error))
            }
        }
    }

    /// Puts `body` on the clipboard, as Copy Response Body does: text as text, and a picture as
    /// one, read away from the window, as a big one takes a moment; or, when GTK can't read it,
    /// as for an AVIF or HEIC picture without their loaders, its first megabyte as hex, as the
    /// Mac copies it, so the command always copies something.
    func copy(_ body: CopyableBody) async {
        guard !isGone() else { return }
        switch body {
        case .text(let text), .hex(let text):
            gdk_clipboard_set_text(gtk_widget_get_clipboard(window), text)
        case .image(let data):
            let read = await Task.detached(priority: .userInitiated) { () -> Unchecked<OpaquePointer?> in
                let bytes = data.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
                defer { g_bytes_unref(bytes) }
                return Unchecked(gdk_texture_new_from_bytes(bytes, nil).map { cast($0) })
            }.value
            guard !isGone() else {
                read.value.map { g_object_unref(raw($0)) }
                return
            }
            let clipboard = gtk_widget_get_clipboard(window)
            if let texture = read.value {
                gdk_clipboard_set_texture(clipboard, cast(texture))
                g_object_unref(raw(texture))
            } else {
                gdk_clipboard_set_text(clipboard, SessionWords.hex(data))
            }
        }
        say("Copied")
    }
}

extension App {
    /// The live session, once it has opened and so have its connections, as they do once the live
    /// window has shown, so a request sent through it goes through your upstream proxy, if you
    /// have one; `nil` if it couldn't open, or Reqly quits meanwhile. Present the live window
    /// first.
    func liveSessionReady() async -> SessionHost? {
        while !isQuitting {
            if let session = model.session, model.connections != nil {
                return session
            }
            if model.session == nil, model.problem != nil {
                return nil
            }
            await model.nextChange()
        }
        return nil
    }
}

extension AppModel {
    /// Returns after the app's state next changes.
    func nextChange() async {
        let waiting = ChangeWaiter()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            waiting.observer = observe { [weak self] in
                guard let observer = waiting.observer else { return }
                waiting.observer = nil
                self?.stopObserving(observer)
                done.resume()
            }
        }
    }
}

/// The observer ``AppModel/nextChange()`` waits with, until the change comes.
@MainActor
private final class ChangeWaiter {
    var observer: Int?
}
