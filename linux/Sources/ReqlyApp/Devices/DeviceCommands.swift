import CGtk
import CoreInterface
import GtkBinding

// The Devices window, which Devices in the main menu and Shift+Ctrl+D open, and the question a
// device that waits asks, which the live window's banner, a toast or the notification opens with
// Review….

extension App {
    /// Devices: the Devices window, brought to the front while it's open, which it is only while
    /// the live window shows, or else made, with the live window shown first. Not both brought
    /// forward, as Show Rules isn't: see ``showRules(on:)``. While Reqly quits, nothing.
    func showDevices() {
        guard !isQuitting else { return }
        if let devices = devicesWindow {
            devices.present()
        } else {
            presentLive()?.showDevices()
        }
    }
}

extension MainWindow {
    /// Devices, with the live window shown: the Devices window, made the first time, which
    /// belongs to it.
    func showDevices() {
        if let devices = app.devicesWindow {
            devices.present()
            return
        }
        let devices = DevicesWindow(app: app)
        app.addSecondary(devices)
        devices.present()
    }

    /// Review…, in the live window's banner, a toast, or the notification, as a device waits: the
    /// question for the device that waits, over the live window, presented first, with
    /// `fromDesktop` passed on for the notification's action: see ``App/presentLive(fromDesktop:)``.
    func reviewWaitingDevice(fromDesktop: Bool = false) {
        guard let device = appModel.waitingDevice, let live = app.presentLive(fromDesktop: fromDesktop) else { return }
        DeviceQuestion.ask(about: device, over: live)
    }

    /// The live window's banner, while a device waits: "A device wants to use Reqly", with
    /// Review…, said once as it shows. It reads who still waits from the app's model, which hears
    /// it from the devices read again after each answer, as no event says a device stopped waiting.
    func followWaitingDevices() {
        guard model.isLive else { return }
        appModel.observe { [weak self] in self?.showDeviceBanner() }
        showDeviceBanner()
    }

    private func showDeviceBanner() {
        guard !isClosed else { return }
        guard let device = appModel.waitingDevice else {
            deviceBanner.hide()
            return
        }
        deviceBanner.show(DeviceQuestionWords.banner(waiting: device.waiting), button: DeviceQuestionWords.review) {
            [weak self] in self?.reviewWaitingDevice()
        }
    }
}

/// The question a device that waits asks, over the live window, as Review… opens it: "Let This
/// Device Use Reqly?", with the device's address, a name for it, if you like, and how many more
/// wait, then Don't Allow, which Escape chooses too, and Allow, which Return chooses, as you opened
/// it yourself. Devices are asked about one at a time: once one is answered, the next that waits
/// is asked about. How many more wait follows the app's model, and the question closes, unanswered,
/// once its device no longer waits, as it was answered in the Devices window, or devices on the
/// network were turned off.
@MainActor
final class DeviceQuestion {
    /// The question that shows, while one does.
    private(set) static weak var shown: DeviceQuestion?
    let alert: Widget
    let nameRow: Widget
    /// "N more devices are waiting.", hidden while none is.
    let moreLabel: Widget
    let device: AppModel.WaitingDevice
    private weak var window: MainWindow?
    private var allows = false
    /// Whether the device was let in, once the question has been answered.
    private(set) var answer: Bool?
    private var hasClosed = false
    private var hasAnswered = false
    private var hasFinished = false
    /// Whether it closed as its device no longer waits, so it answers nothing.
    private(set) var closedUnanswered = false
    private var observer: Int?

    /// Asks about `device` over `window`, the live window, unless a question shows already.
    static func ask(about device: AppModel.WaitingDevice, over window: MainWindow) {
        if let shown, shown.window === window, !shown.hasClosed {
            return
        }
        let question = DeviceQuestion(device: device, window: window)
        shown = question
        presentHeard(question.alert, over: window.window)
    }

    private init(device: AppModel.WaitingDevice, window: MainWindow) {
        self.device = device
        self.window = window
        alert = cast(
            adw_alert_dialog_new(DeviceQuestionWords.heading, DeviceQuestionWords.body(address: device.address)))
        let rows = gtk_list_box_new()!
        gtk_widget_add_css_class(rows, "boxed-list")
        gtk_list_box_set_selection_mode(cast(rows), GTK_SELECTION_NONE)
        nameRow = adw_entry_row_new()
        adw_preferences_row_set_title(cast(nameRow), DeviceQuestionWords.name)
        adw_entry_row_set_activates_default(cast(nameRow), 1)
        gtk_list_box_append(cast(rows), nameRow)
        let extra = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6)!
        gtk_box_append(cast(extra), rows)
        moreLabel = gtk_label_new(nil)
        for label in [gtk_label_new(DeviceQuestionWords.namePrompt)!, moreLabel] {
            gtk_label_set_wrap(cast(label), 1)
            gtk_widget_add_css_class(label, "dim-label")
            gtk_widget_add_css_class(label, "caption")
            gtk_box_append(cast(extra), label)
        }
        showMore(device.waiting)
        // Said with the field, as its prompt.
        setAccessibleDescription(nameRow, DeviceQuestionWords.namePrompt)
        adw_alert_dialog_set_extra_child(cast(alert), extra)
        adw_alert_dialog_add_response(cast(alert), "dont-allow", DeviceWords.dontAllow)
        adw_alert_dialog_add_response(cast(alert), "allow", DeviceWords.allow)
        adw_alert_dialog_set_response_appearance(cast(alert), "allow", ADW_RESPONSE_SUGGESTED)
        adw_alert_dialog_set_default_response(cast(alert), "allow")
        adw_alert_dialog_set_close_response(cast(alert), "dont-allow")
        nameAlert(alert)
        // The dialog keeps the question until it has closed and answered.
        let kept = Unmanaged.passRetained(self)
        connect(alert, "response") { [weak self] (arguments: Arguments) in
            guard let self else { return }
            allows = arguments.string(1) == "allow"
            hasAnswered = true
            finish(kept)
        }
        observer = window.appModel.observe { [weak self] in self?.follow() }
        // libadwaita 1.5 says "closed" just before "response", and later ones after it.
        connect(alert, "closed") { [weak self] in
            guard let self else { return }
            hasClosed = true
            if let observer {
                window.appModel.stopObserving(observer)
            }
            observer = nil
            idle {
                self.finish(kept)
                return false
            }
            window.keepFocusAfterDialog()
        }
    }

    /// "N more devices are waiting.", from how many wait in all, this one with them.
    private func showMore(_ waiting: Int) {
        let more = DeviceQuestionWords.moreWaiting(waiting)
        gtk_label_set_text(cast(moreLabel), more ?? "")
        gtk_widget_set_visible(moreLabel, cBool(more != nil))
    }

    /// As the app's model changes: how many more wait, or, once this device no longer waits, the
    /// question closes, answering nothing, as it was answered elsewhere. The latest event names one
    /// device, and the devices read last say all who wait: this one no longer waits once it's
    /// neither, and the device the model names now is one the devices read have, or there's none,
    /// so they were read after this one's event; a device that asked since isn't read yet.
    private func follow() {
        guard !hasClosed, let model = window?.appModel else { return }
        let read = model.devices?.waiting.map(\.id) ?? []
        guard let waiting = Self.waiting(device.id, named: model.waitingDevice, read: read) else {
            closeUnanswered()
            return
        }
        showMore(waiting)
    }

    /// Closes the question, answering nothing. libadwaita 1.5 keeps a dialog that's still coming
    /// into view as it's closed, so it's closed again every quarter second, for up to 10 s, until
    /// it has.
    private func closeUnanswered() {
        guard !closedUnanswered else { return }
        closedUnanswered = true
        adw_dialog_force_close(cast(alert))
        var tries = 0
        timeout(250) { [weak self] in
            guard let self, !hasClosed, tries < 40 else { return false }
            tries += 1
            adw_dialog_force_close(cast(alert))
            return true
        }
    }

    /// How many devices wait, the one with `id` with them, from the device the latest event
    /// `named` and the IDs of those the devices `read` last have; or nil once that one no longer
    /// waits.
    nonisolated static func waiting(_ id: String, named: AppModel.WaitingDevice?, read: [String]) -> Int? {
        if named?.id != id, !read.contains(id), named.map({ read.contains($0.id) }) ?? true {
            return nil
        }
        let waiting = Set(read + [id] + (named.map { [$0.id] } ?? []))
        return max(waiting.count, named?.waiting ?? 0)
    }

    /// Once the question has closed and been answered: the device is let in, with its name, or
    /// turned away until Reqly quits, then the next device that waits is asked about. A question
    /// whose device no longer waits answers nothing, and the next is asked about.
    private func finish(_ kept: Unmanaged<DeviceQuestion>) {
        guard hasClosed, hasAnswered || closedUnanswered, !hasFinished else { return }
        hasFinished = true
        kept.release()
        guard let window else { return }
        if closedUnanswered {
            if let next = window.appModel.waitingDevice, next.id != device.id, !window.isClosed, window.isShowing {
                DeviceQuestion.ask(about: next, over: window)
            }
            return
        }
        answer = allows
        let name = string(gtk_editable_get_text(cast(nameRow))) ?? ""
        guard let session = window.appModel.session else { return }
        let device = device
        let allows = allows
        Task {
            let state = await session.decideDevice(device.id, allow: allows, name: allows ? name : nil)
            window.appModel.devicesChanged(state)
            if let next = window.appModel.waitingDevice, next.id != device.id, !window.isClosed, window.isShowing {
                DeviceQuestion.ask(about: next, over: window)
            }
        }
    }
}
