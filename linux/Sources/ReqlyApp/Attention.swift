import CGtk
import CoreInterface
import Foundation
import GtkBinding
import Presentation
import ReqlyModel

/// What needs you, though nothing in Reqly answers it for you: a request or a response a
/// breakpoint holds, which holds up its app, or a device on the network that waits to be let in.
/// GTK 4 has no urgency hint, and GNOME doesn't bring a window forward that asks without your
/// say, so Reqly says it where you are: see ``AttentionWay``. Its notifications carry the
/// one-time notice that Reqly runs on in the panel too, which needs nothing of you, and that a
/// new version is out, once for each.
struct Attention: Equatable, Sendable {
    enum Subject: Equatable, Sendable {
        /// What a breakpoint holds: a request, by its method and host, or a response, by its
        /// status and reason.
        case paused(ExchangeID, breakpoint: String, message: String)
        case deviceWaiting(id: String, address: String)
        /// The live window hid into the panel, the first time, while Reqly captures or doesn't.
        case stillRunning(isCapturing: Bool)
        /// A newer version is out, as its app version, such as 1.1.0, and whether apt has Reqly's
        /// repository, so the system's updates install it.
        case updateOut(version: String, sourceIsOn: Bool)
    }

    var subject: Subject
    /// Whether a breakpoint holds a request or a response, which its title says.
    var part: MessagePart = .request

    /// What a breakpoint holds, with the words its edit gives.
    init(paused id: ExchangeID, _ edit: PausedEdit) {
        let message =
            switch edit.original {
            case .request: Self.request(method: edit.method, url: edit.url)
            case .response: [edit.status, edit.reason].filter { !$0.isEmpty }.joined(separator: " ")
            }
        subject = .paused(id, breakpoint: edit.breakpoint, message: message)
        part = edit.part
    }

    /// A held request's words: its method and its host, as “GET to example.com”. Not its URL,
    /// which GNOME Shell shows as a link in a notification, where a click opens it in the browser
    /// rather than showing the request.
    static func request(method: String, url: String) -> String {
        let host = URLComponents(string: url)?.host ?? ""
        return [method, host.isEmpty ? "" : "to \(host)"].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// A device that waits.
    init(deviceWaiting id: String, address: String) {
        subject = .deviceWaiting(id: id, address: address)
    }

    init(_ subject: Subject) {
        self.subject = subject
    }

    /// The notification's ID, which takes the place of the one before about the same, and goes
    /// once it's answered.
    var id: String {
        switch subject {
        case .paused(let id, _, _): "paused-\(id.rawValue)"
        case .deviceWaiting(let id, _): "device-\(id)"
        case .stillRunning: "goes-on"
        case .updateOut: "update"
        }
    }

    /// What the toast and the notification's title say.
    var title: String {
        switch subject {
        case .paused(_, let breakpoint, _): PausedWords.title(part, breakpoint: breakpoint)
        case .deviceWaiting: "A device wants to use Reqly"
        case .stillRunning: "Reqly is still running"
        case .updateOut(let version, _): UpdateWords.out(version)
        }
    }

    /// What the notification says under its title.
    var body: String {
        switch subject {
        case .paused(_, _, let message) where !message.isEmpty: "\(message) waits until you continue it."
        case .paused: "It waits until you continue it."
        case .deviceWaiting(_, let address):
            "A device at \(address) wants to send its traffic through Reqly. Allow it only if it's yours."
        case .stillRunning(let isCapturing): TrayWords.goesOn(isCapturing: isCapturing)
        case .updateOut(_, let sourceIsOn): UpdateWords.outBody(sourceIsOn: sourceIsOn)
        }
    }

    /// The toast's button, which shows the request, or the question, in the live window.
    var button: String {
        switch subject {
        case .paused: "Show"
        case .deviceWaiting: "Review…"
        case .stillRunning: "Open Reqly"
        case .updateOut: "Show"
        }
    }
}

/// How Reqly gets your attention: a notification while no Reqly window is active, as when you're
/// in another app; a toast in the Reqly window that's active, when it doesn't show what needs you;
/// or nothing, when the window that's active shows it already, as the live window does with its
/// banner.
enum AttentionWay: Equatable, Sendable {
    case notification, toast, nothing

    /// The way for where the keyboard's focus is: in no Reqly window, `nil`, or in one that
    /// shows what needs you, or doesn't.
    static func choose(activeWindowShowsIt: Bool?) -> AttentionWay {
        switch activeWindowShowsIt {
        case nil: .notification
        case true?: .nothing
        case false?: .toast
        }
    }
}

/// A window that may show what needs you itself, such as a composer whose request a breakpoint
/// holds, which shows the paused editor, or Devices, which shows the device that waits: there's no
/// toast in it then.
@MainActor
protocol ShowsAttention: AnyObject {
    func shows(_ attention: Attention) -> Bool
}

extension MainWindow: ShowsAttention {
    /// Whether the live window shows `attention` itself: its banners do, under the list's header
    /// bar, while the list's pane shows, and so does the paused editor, while the details show the
    /// request held, or are about to, as its row is selected once it shows. A narrow window's
    /// details over the list hide the banners.
    func shows(_ attention: Attention) -> Bool {
        if case .paused(let id, _, _) = attention.subject, details.shown == id || list.awaitedID == id,
            gtk_widget_get_mapped(details.widget) != 0
        {
            return true
        }
        return gtk_widget_get_mapped(listPane) != 0
    }
}

extension App {
    /// Follows what needs you in the app's model, as breakpoints hold requests and devices ask:
    /// each new one gets your attention, once, and its notification goes once it's answered, or
    /// gone. The notifications' actions show the request or the question in the live window.
    func followAttention() {
        addAttentionActions()
        model.observe { [weak self] in self?.attentionChanged() }
    }

    /// What needs you now, from the app's model.
    private var needsYou: [Attention] {
        model.paused.map { Attention(paused: $0.id, $0.edit) }
            + (model.waitingDevice.map { [Attention(deviceWaiting: $0.id, address: $0.address)] } ?? [])
    }

    private func attentionChanged() {
        let now = needsYou
        let ids = Set(now.map(\.id))
        for gone in attended.subtracting(ids) {
            withdrawNotification(gone)
            dismissToast(gone)
        }
        for attention in now where !attended.contains(attention.id) {
            getAttention(attention, activeWindow: activeReqlyWindow)
        }
        attended = ids
    }

    /// The Reqly window the keyboard's focus is in, or `nil` while it's in none, as when you're in
    /// another app.
    var activeReqlyWindow: Widget? {
        let windows = [liveWindow?.window].compactMap { $0 } + fileWindows.map(\.window) + secondaries.map(\.window)
        return windows.first { gtk_window_is_active(cast($0)) != 0 }
    }

    /// Gets your attention for `attention`, as ``AttentionWay`` says for `activeWindow`, the Reqly
    /// window that's active, or none: a toast in the live window or a file's, or in one of the
    /// windows that belong to the live window, each of which has a toast overlay, or in the dialog
    /// over it, and once the dialog closes, again where you are then: see
    /// ``toastPlace(in:toasts:)``. A dialog over one of the live window's own windows hides what it
    /// shows; the live window still shows it under a dialog, as the Mac's window does under a
    /// sheet. Where no toast could show, a notification, so it's never lost. Says which way it
    /// took, for the self-check.
    @discardableResult
    func getAttention(_ attention: Attention, activeWindow: Widget?) -> AttentionWay {
        let showsIt = activeWindow.map { active -> Bool in
            // Under a dialog too: the row it selects, and its banner or its paused editor, show
            // behind the dialog, are said as they show, and stay once it closes, where a toast in
            // the dialog would go after its 5 s.
            if let liveWindow, active == liveWindow.window {
                return liveWindow.shows(attention)
            }
            let secondary = secondaries.first { $0.window == active }
            // A dialog over it hides what it shows.
            return !showsDialog(active) && ((secondary as? ShowsAttention)?.shows(attention) ?? false)
        }
        var way = AttentionWay.choose(activeWindowShowsIt: showsIt)
        switch way {
        case .notification:
            sendNotification(attention)
        case .toast:
            guard let active = activeWindow else { break }
            // In a dialog over the live window, Show closes the dialog, which hides the request,
            // unless that would drop something of yours.
            let over = active == liveWindow?.window ? visibleDialog(over: active).map(WeakWidget.init) : nil
            let show: @MainActor () -> Void = { [weak self] in self?.show(attention, closing: over) }
            // Its toast overlay: the live window's or a file's, while it's open, or that of one of
            // the live window's own windows.
            let toasts: Widget? =
                if let window = ([liveWindow].compactMap { $0 } + fileWindows).first(where: { $0.window == active }) {
                    window.isClosed ? nil : window.toasts
                } else {
                    secondaries.first { $0.window == active }?.toasts
                }
            let toast = toasts.flatMap { toastPlace(in: active, toasts: $0) }.flatMap { place in
                DetailsBlocks.toast(
                    attention.title, from: place, button: attention.button, isUrgent: true, onButton: show)
            }
            guard let toast else {
                way = .notification
                sendNotification(attention)
                break
            }
            keepToast(toast, for: attention.id)
            if let dialog = visibleDialog(over: active) {
                sayAgain(attention, as: dialog, closes: toast)
            }
        case .nothing:
            break
        }
        return way
    }

    /// Gets your attention for `id`, held, after all, unless a toast or a notification said it
    /// already: the live window counted it as shown as it paused, as its row was about to be
    /// selected, and then it wasn't, as another that paused since took its place, or you chose
    /// another. As it would have as it paused, for where you are now: nothing when the window
    /// you're in shows it, as the live window's banner does beside its list, and a toast there
    /// while its details over the list show another request.
    func getAttentionIfUnsaid(_ id: ExchangeID) {
        guard let held = model.paused.first(where: { $0.id == id }) else { return }
        let attention = Attention(paused: held.id, held.edit)
        guard attended.contains(attention.id), attentionToasts[attention.id] == nil,
            !notified.contains(where: { $0.id == attention.id })
        else { return }
        getAttention(attention, activeWindow: activeReqlyWindow)
    }

    /// Once `dialog`, over the window you're in, closes, with `toast` in it, which says
    /// `attention`, gets your attention for it again where you are then, unless it's answered by
    /// then: the toast would go with the dialog, or stay out of sight in it until it shows again,
    /// as Your Android App… does, while what it says still waits for you. Not once the toast has
    /// gone, by itself after its time, or as its button was used or it was closed: it said it in
    /// full, and doesn't come back, as a toast in the window doesn't.
    private func sayAgain(_ attention: Attention, as dialog: Widget, closes toast: OpaquePointer) {
        let handler = ClosedHandler()
        handler.id = connect(dialog, "closed") { [weak self] in
            g_signal_handler_disconnect(raw(dialog), handler.id)
            guard let self, attentionToasts[attention.id] == toast, DetailsBlocks.isUp(toast) else { return }
            dismissToast(attention.id)
            getAttention(attention, activeWindow: activeReqlyWindow)
        }
    }

    /// Keeps `toast`, which says what `id` is about, until that's answered, when it goes, in place
    /// of one that said it before, which goes now.
    private func keepToast(_ toast: OpaquePointer, for id: String) {
        dismissToast(id)
        g_object_ref(raw(toast))
        attentionToasts[id] = toast
    }

    /// Dismisses the toast that says what `id` is about, as it's answered: a toast that's kept up
    /// while a screen reader runs would otherwise stay after it. Gone already, it changes nothing.
    private func dismissToast(_ id: String) {
        guard let toast = attentionToasts.removeValue(forKey: id) else { return }
        DetailsBlocks.dismiss(toast)
        g_object_unref(raw(toast))
    }

    /// Shows what needs you, in the live window, presented first: the request, or the question.
    /// `fromDesktop` for the notification's action, as the display keeps what the desktop gave for
    /// it, if anything: the token the desktop sent with the click, or for a notification Reqly sent
    /// to the desktop's own server, on X11, when there's none X11 can take, X's time as the click
    /// comes. See ``presentLive(fromDesktop:)``. `dialog`, for Show in a toast in a dialog over the
    /// live window, closes as the request shows, unless that would drop something of yours: see
    /// ``MainWindow/showPaused(_:closing:)``. Review… asks its question over the dialog, where it
    /// has the keyboard.
    func show(_ attention: Attention, fromDesktop: Bool = false, closing dialog: WeakWidget? = nil) {
        guard let window = presentLive(fromDesktop: fromDesktop) else { return }
        switch attention.subject {
        case .paused(let id, _, _): window.showPaused(id, closing: dialog)
        case .deviceWaiting: window.reviewWaitingDevice(fromDesktop: fromDesktop)
        case .stillRunning: break
        case .updateOut: window.showUpdates()
        }
    }

    // MARK: - Notifications

    /// The notification for `attention`, whose default action shows it. A test run, which has no
    /// notification server, writes what it would notify to its log instead: GLib warns when it
    /// can't send one, and the self-check fails on GLib's warnings. Where nobody serves GTK's
    /// notifications, Reqly sends to the desktop's server itself: see ``NotificationServer``.
    func sendNotification(_ attention: Attention) {
        if options.isTestRun {
            AppLog.write("notification: \(attention.title). \(attention.body)")
            notified.append(attention)
            return
        }
        if let desktop = chooseNotificationServer() {
            desktop.send(attention)
            notified.append(attention)
            return
        }
        let notification = g_notification_new(attention.title)!
        defer { g_object_unref(raw(notification)) }
        g_notification_set_body(notification, attention.body)
        switch attention.subject {
        case .paused(let id, _, _):
            g_notification_set_priority(notification, G_NOTIFICATION_PRIORITY_HIGH)
            g_notification_set_default_action_and_target_value(
                notification, "app.show-paused", g_variant_new_uint64(guint64(id.rawValue)))
        case .deviceWaiting(let id, _):
            g_notification_set_default_action_and_target_value(
                notification, "app.review-device", g_variant_new_string(id))
        case .stillRunning, .updateOut:
            g_notification_set_default_action(notification, "app.\(attention.action)")
        }
        g_application_send_notification(cast(application), attention.id, notification)
        notified.append(attention)
    }

    private func withdrawNotification(_ id: String) {
        guard notified.contains(where: { $0.id == id }) else { return }
        notified.removeAll { $0.id == id }
        if let desktopNotifications {
            desktopNotifications.withdraw(id)
        } else if !options.isTestRun {
            g_application_withdraw_notification(cast(application), id)
        }
    }

    /// Chooses who sends the notifications, as the first goes, as GLib chooses its way then: the
    /// desktop's server, which Reqly sends to itself, where nobody serves GTK's notifications
    /// outside a sandbox, or nil for GLib.
    private func chooseNotificationServer() -> DesktopNotifications? {
        if notificationServer == nil {
            let environment = ProcessInfo.processInfo.environment
            // With no session bus, GLib's, which can't send either, and GLib's too when the bus
            // doesn't say whether GTK's server runs, as GLib then chooses its way as it always has.
            let gtkServerRuns = sessionBus.flatMap {
                DesktopNotifications.nameHasOwner("org.gtk.Notifications", on: $0)
            }
            let server = NotificationServer.choose(
                gtkServerRuns: gtkServerRuns ?? true, environment: environment,
                isSandboxed: NotificationServer.isSandboxed(environment: environment))
            notificationServer = server
            if server == .freedesktop, let sessionBus {
                let appID = string(g_application_get_application_id(cast(application))) ?? Self.id
                desktopNotifications = DesktopNotifications(connection: sessionBus, desktopEntry: appID) {
                    [weak self] attention in self?.runNotificationAction(attention)
                }
            }
        }
        return desktopNotifications
    }

    /// Runs `attention`'s notification's default action, as GLib runs a GNotification's.
    func runNotificationAction(_ attention: Attention) {
        g_action_group_activate_action(cast(application), attention.action, attention.actionTarget())
    }

    /// Withdraws every notification still standing, as Reqly quits: the request held or the
    /// device waiting goes with it, and the desktop keeps a notification after its app has gone,
    /// where clicking it couldn't reach them.
    func withdrawNotifications() {
        for attention in notified {
            withdrawNotification(attention.id)
        }
    }

    /// The notifications' actions: `app.show-paused`, with the request's ID, `app.review-device`,
    /// with the device's, `app.show-live`, the one-time notice's, which brings the live window
    /// back, and `app.show-updates`, a new version's, which shows Settings › General over it, with
    /// the focus on Updates' version row. A click on a notification comes from the desktop, so none
    /// of them waits for a dialog, as the main menu's shortcuts do, and the display keeps what the
    /// desktop gave for it.
    private func addAttentionActions() {
        let addAction: (String, String, @escaping @MainActor (OpaquePointer) -> Void) -> Void = { name, type, body in
            let variantType = g_variant_type_new(type)
            let action = g_simple_action_new(name, variantType)!
            g_variant_type_free(variantType)
            connect(action, "activate") { (arguments: Arguments) in
                if let parameter = arguments.variant(1) {
                    body(parameter)
                }
            }
            g_action_map_add_action(cast(self.application), cast(action))
            g_object_unref(raw(action))
        }
        addAction("show-paused", "t") { [weak self] parameter in
            let id = ExchangeID(rawValue: UInt64(g_variant_get_uint64(parameter)))
            guard let self, let held = model.paused.first(where: { $0.id == id }) else {
                self?.presentLive(fromDesktop: true)
                return
            }
            show(Attention(paused: held.id, held.edit), fromDesktop: true)
        }
        addAction("review-device", "s") { [weak self] parameter in
            let id = string(g_variant_get_string(parameter, nil)) ?? ""
            guard let self else { return }
            show(Attention(deviceWaiting: id, address: model.waitingDevice?.address ?? ""), fromDesktop: true)
        }
        let showLive = g_simple_action_new("show-live", nil)!
        connect(showLive, "activate") { [weak self] in self?.presentLive(fromDesktop: true) }
        g_action_map_add_action(cast(application), cast(showLive))
        g_object_unref(raw(showLive))
        let showUpdates = g_simple_action_new("show-updates", nil)!
        connect(showUpdates, "activate") { [weak self] in self?.presentLive(fromDesktop: true)?.showUpdates() }
        g_action_map_add_action(cast(application), cast(showUpdates))
        g_object_unref(raw(showUpdates))
    }
}

/// The handler ``App/sayAgain(_:as:closes:)`` connects, which disconnects itself as it runs.
private final class ClosedHandler {
    var id: UInt = 0
}
