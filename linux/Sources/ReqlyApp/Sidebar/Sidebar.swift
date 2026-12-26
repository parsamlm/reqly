import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

/// The sidebar: the scopes the list can show, from the session's sidebar events, each with its
/// count, as ``SidebarRows`` lays them out: All Traffic, Pinned while something is, the apps or
/// the devices, and the hosts. The window puts ``widget`` under the sidebar's header bar, shows the
/// chosen scope's title and count in the list's header bar, and hides the sidebar once you've
/// chosen one, when it shows over the list.
///
/// It's a GtkListView with the navigation-sidebar style, over a GtkFlattenListModel of one list of
/// keys for each section, so a section changes only its own rows. Each section starts with its
/// title, which a click, Enter, ← or → folds away and back, and your settings remember which are
/// folded. A device's apps and hosts fold away and back too, with its arrow, ← and →, or its menu,
/// and your settings remember which; folding away the row chosen chooses its device. ← on a
/// device's app or host goes up to the device. Tab goes in and out in one stop, and screen readers
/// hear each row's name, its count and its section. Pinned's menu, from the right button, the Menu
/// key or Shift+F10, unpins every request; a device's menu folds it, and in the live window,
/// renames it, with Rename….
///
/// Choosing a scope tells the session with ``SessionHost/setScope(_:)``, then the window, through
/// ``onScope``, once you're done choosing, with a click or Enter: the arrow keys show each scope
/// they go through, and leave a sidebar shown over the list where it is. A scope whose row goes, as
/// a host's does when Clear takes its traffic, stays chosen, and its row is chosen again once it's
/// back.
///
/// The session's own value for the sidebar's rows is `CoreInterface.Sidebar` here, since this
/// type has its name.
@MainActor
final class Sidebar {
    /// A scope the list can show: its key, as the session's sidebar events name it, and what the
    /// list's header bar calls it.
    struct Scope: Equatable, Sendable {
        var key: String
        var title: String

        static let all = Scope(key: "all", title: "All Traffic")
    }

    /// The rows, in their scroller, and Pinned's menu.
    let widget: Widget
    /// The rows' list, which takes the keyboard's focus.
    let view: Widget
    /// Pinned's menu, with Unpin All Requests.
    let menu: Widget
    /// A device's menu: Collapse or Expand, and Rename… in the live window, for the device in
    /// ``menuDevice``.
    let deviceMenu: Widget
    private let deviceEntries: OpaquePointer
    private let foldDeviceAction: OpaquePointer
    private let renameDeviceAction: OpaquePointer
    /// The key of the device whose menu is open, or was last.
    private(set) var menuDevice: String?
    /// The question Rename… asks, while it shows.
    private(set) var renameAlert: Widget?
    /// The scope the list shows.
    private(set) var scope = Scope.all
    /// How many requests the chosen scope has, before search and filters, once the session has
    /// said.
    private(set) var count: Int?
    /// How many requests the session has, as its sidebar events count them: they come after every
    /// change, even one that leaves the list as it was, as filtered traffic does.
    private(set) var total = 0
    /// The rows as they show now.
    private(set) var rows = SidebarRows.empty
    /// Runs once you've chosen a scope, and the session shows it.
    var onScope: ((Scope) -> Void)?
    /// Runs when the chosen scope's count changes, or its title, or the session's count, as when
    /// the arrow keys choose another scope.
    var onCount: (() -> Void)?
    private let model: SessionModel
    private let icons = AppIcons()
    /// Each section's row keys, as text, which the view shows, and what they hold.
    private let sections: [OpaquePointer]
    private var shownKeys: [[String]] = SidebarRows.Section.allCases.map { _ in [] }
    private let selection: OpaquePointer
    private let unpinAll: OpaquePointer
    /// The session's latest sidebar, and each row's count since, by key.
    private(set) var latest = CoreInterface.Sidebar(
        total: 0, pinned: 0, apps: [], hosts: [], devices: [], methods: [], sources: [])
    private var counts: [String: Int] = [:]
    /// The key of the row chosen last, which the session may not show yet.
    private var chosen = Scope.all.key
    private var folded: Set<SidebarRows.Section> = []
    /// The keys of the devices whose apps and hosts are folded away.
    private(set) var foldedDevices: Set<String> = []
    /// The rows GTK has bound, by list item, with the key each shows.
    private var bound: [UnsafeMutableRawPointer: String] = [:]
    /// What each bound row's label says, for its key and name, and the label the row with the
    /// keyboard's focus waits to have, as only its count changed, until the focus leaves it.
    private var spoken: [UnsafeMutableRawPointer: (key: String, name: String, label: String)] = [:]
    private var held: [UnsafeMutableRawPointer: String] = [:]
    /// Whether the rows are being shown, rather than chosen by you.
    private var isShowing = false
    /// The latest change of scope. The next one waits for it, so the session gets them in order.
    private var scopeChange: Task<Void, Never>?
    /// Whether you're done with the latest choice, as a click or Enter says, rather than going
    /// through the rows with the arrow keys, and whether the arrow keys are moving now.
    private var isDone = true
    private var isMoving = false
    /// Whether the sidebar's window has closed, though the sidebar may live on a moment, as a
    /// change of scope that waits on the session holds it: see ``windowClosed()``.
    private(set) var isGone = false
    /// The sidebar's listener of its session, which goes as its window closes.
    private var listener: Int?

    init(model: SessionModel) {
        self.model = model
        let settings = model.settings
        let shown: [(SidebarRows.Section, Bool)] = [
            (.apps, settings.sidebarShowsApps), (.devices, settings.sidebarShowsDevices),
            (.hosts, settings.sidebarShowsHosts),
        ]
        folded = Set(shown.filter { !$0.1 }.map(\.0))
        foldedDevices = Set(settings.sidebarFoldedDevices)
        sections = SidebarRows.Section.allCases.map { _ in gtk_string_list_new(nil) }
        let store = g_list_store_new(g_list_model_get_type())!
        for section in sections {
            g_list_store_append(store, raw(section))
        }
        selection = gtk_single_selection_new(cast(gtk_flatten_list_model_new(cast(store))))
        gtk_single_selection_set_autoselect(selection, 0)
        let factory = gtk_signal_list_item_factory_new()
        view = gtk_list_view_new(cast(selection), factory)
        // The view takes the selection's reference, and the store holds the sections' lists of
        // its own, and they go with the window: the sidebar keeps its own references, the
        // sections' from gtk_string_list_new, until it goes, as a task may keep it a moment after
        // its window.
        g_object_ref(raw(selection))
        gtk_widget_add_css_class(view, "navigation-sidebar")
        // Tab leaves the list, rather than going through every row.
        gtk_list_view_set_tab_behavior(cast(view), GTK_LIST_TAB_ITEM)
        setAccessibleLabel(view, "Sidebar")
        let scroller = namedScroller("Sidebar")
        gtk_scrolled_window_set_policy(cast(scroller), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(cast(scroller), view)
        gtk_widget_set_vexpand(scroller, 1)
        // A box, whose layout places the menu as it opens, as a scroller's doesn't.
        widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)
        gtk_box_append(cast(widget), scroller)

        let actions = g_simple_action_group_new()!
        unpinAll = g_simple_action_new("unpin-all", nil)
        g_action_map_add_action(cast(actions), cast(unpinAll))
        foldDeviceAction = g_simple_action_new("fold-device", nil)
        g_action_map_add_action(cast(actions), cast(foldDeviceAction))
        renameDeviceAction = g_simple_action_new("rename-device", nil)
        g_action_map_add_action(cast(actions), cast(renameDeviceAction))
        gtk_widget_insert_action_group(widget, "sidebar", cast(actions))
        g_object_unref(raw(actions))
        let entries = g_menu_new()!
        g_menu_append(entries, "Unpin All Requests", "sidebar.unpin-all")
        menu = gtk_popover_menu_new_from_model(cast(entries))
        g_object_unref(raw(entries))
        gtk_popover_set_position(cast(menu), GTK_POS_BOTTOM)
        gtk_widget_set_parent(menu, widget)
        // Filled in as it opens, for the device it opens for.
        deviceEntries = g_menu_new()
        deviceMenu = gtk_popover_menu_new_from_model(cast(deviceEntries))
        gtk_popover_set_position(cast(deviceMenu), GTK_POS_BOTTOM)
        gtk_widget_set_parent(deviceMenu, widget)

        connect(factory, "setup") { [weak self] (arguments: Arguments) in
            self?.setUp(arguments.object(1)!)
        }
        connect(factory, "bind") { [weak self] (arguments: Arguments) in
            self?.bind(arguments.object(1)!)
        }
        connect(factory, "unbind") { [weak self] (arguments: Arguments) in
            let item = arguments.object(1)!
            self?.bound[item] = nil
            self?.spoken[item] = nil
            self?.held[item] = nil
        }
        connect(selection, "notify::selected") { [weak self] in self?.selectionChanged() }
        // Enter or a double click: a section's title folds, and another row is chosen for good.
        connect(view, "activate") { [weak self] (arguments: Arguments) in
            self?.activated(at: Int(arguments.uint(1)))
        }
        connect(unpinAll, "activate") { [weak self] in self?.unpinEveryRequest() }
        connect(foldDeviceAction, "activate") { [weak self] in
            guard let self, let key = menuDevice, let row = rows.row(key) else { return }
            foldDevice(key, !row.isFolded)
        }
        connect(renameDeviceAction, "activate") { [weak self] in
            guard let self, let key = menuDevice else { return }
            rename(key)
        }
        let keys = gtk_event_controller_key_new()!
        gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
        connect(keys, "key-pressed") { [weak self] (arguments: Arguments) in
            arguments.returns(self?.pressed(arguments.uint(1), modifiers: arguments.flags(3)) ?? false)
        }
        gtk_widget_add_controller(view, keys)
        icons.onFound = { [weak self] key in self?.iconFound(key) }
        listener = model.listen { [weak self] event in
            switch event {
            case .sidebar(let sidebar): self?.received(sidebar)
            case .counts(let total, let pinned, let counts): self?.counted(total: total, pinned: pinned, counts)
            default: break
            }
        }
        show()
    }

    isolated deinit {
        g_object_unref(raw(selection))
        for section in sections {
            g_object_unref(raw(section))
        }
        g_object_unref(raw(unpinAll))
        g_object_unref(raw(foldDeviceAction))
        g_object_unref(raw(renameDeviceAction))
        g_object_unref(raw(deviceEntries))
    }

    /// Its window has closed, and the window's widgets, the sidebar's among them, go with it: the
    /// sidebar hears its session no more, and a change of scope still on its way to the session
    /// shows nothing once it gets there.
    func windowClosed() {
        guard !isGone else { return }
        isGone = true
        if let listener {
            model.stopListening(listener)
        }
    }

    /// Gives the keyboard's focus to the chosen row, or to the first while none is, and says
    /// whether it could.
    @discardableResult
    func focus() -> Bool {
        let position = rows.position(of: chosen) ?? 0
        // GTK 4.14 gives the list's focus to the row it scrolled to, and 4.18 and later to the
        // row that had it before, moving it as it scrolls only while the list has the focus: so it
        // scrolls before the list takes the focus, and again after.
        gtk_list_view_scroll_to(cast(view), UInt32(position), GTK_LIST_SCROLL_FOCUS, nil)
        let took = gtk_widget_grab_focus(view) != 0
        gtk_list_view_scroll_to(cast(view), UInt32(position), GTK_LIST_SCROLL_FOCUS, nil)
        return took
    }

    /// Narrows the list to the row with `key`, as choosing it does, while it shows. Once you're
    /// `done`, as with a click or Enter, the window hears of it through ``onScope``, and puts the
    /// sidebar away when it shows over the list; while the arrow keys go through the rows, it hears
    /// only of the new title and count, through ``onCount``, and the sidebar stays.
    func choose(_ key: String, done: Bool = true) {
        guard let row = rows.row(key), row.isScope, let session = model.session else { return }
        guard key != chosen else {
            // Enter or a click on the row chosen already, as the arrow keys chose it.
            if done {
                isDone = true
                if scope.key == key {
                    onScope?(scope)
                }
            }
            return
        }
        chosen = key
        isDone = done
        showChosen()
        let previous = scopeChange
        scopeChange = Task {
            await previous?.value
            await narrow(to: row, in: session)
        }
    }

    private func narrow(to row: SidebarRows.Row, in session: SessionHost) async {
        do {
            try await session.setScope(row.key)
        } catch {
            AppLog.write("couldn't narrow the list to \(row.heading): \(error.message)")
            if !isGone, chosen == row.key {
                chosen = scope.key
                show()
            }
            return
        }
        // Another was chosen meanwhile, and the session shows it next; or the window has gone.
        guard !isGone, chosen == row.key else { return }
        scope = Scope(key: row.key, title: row.heading)
        count = counts[row.key]
        // Pinned shows while it's chosen, and goes when it isn't, with nothing pinned.
        show()
        if isDone {
            onScope?(scope)
        } else {
            onCount?()
        }
    }

    /// Folds a section away, or back, and remembers it in your settings.
    func fold(_ section: SidebarRows.Section, _ isFolded: Bool) {
        guard section != .scopes, folded.contains(section) != isFolded else { return }
        if isFolded {
            folded.insert(section)
        } else {
            folded.remove(section)
        }
        show()
        do {
            try model.changeSettings { settings in
                switch section {
                case .apps: settings.sidebarShowsApps = !isFolded
                case .devices: settings.sidebarShowsDevices = !isFolded
                case .hosts: settings.sidebarShowsHosts = !isFolded
                case .scopes: break
                }
            }
        } catch {
            AppLog.write("couldn't save whether the sidebar's \(section.title ?? "") show: \(error)")
        }
    }

    /// Where the row chosen is, counted from the first, or `UInt32.max` while none is.
    var selectedPosition: UInt32 { gtk_single_selection_get_selected(selection) }

    /// Whether a section is folded away.
    func isFolded(_ section: SidebarRows.Section) -> Bool {
        folded.contains(section)
    }

    /// Folds a device's apps and hosts away, or back, and remembers it in your settings. A row
    /// folded away can't stay chosen: its device is chosen in its place.
    func foldDevice(_ key: String, _ isFolded: Bool) {
        guard foldedDevices.contains(key) != isFolded else { return }
        if isFolded {
            foldedDevices.insert(key)
        } else {
            foldedDevices.remove(key)
        }
        let hidesChosen = isFolded && chosen != key && rows.row(chosen)?.deviceKey == key
        show()
        if hidesChosen {
            choose(key)
        }
        do {
            try model.changeSettings { $0.sidebarFoldedDevices = foldedDevices.sorted() }
        } catch {
            AppLog.write("couldn't save which devices the sidebar folds away: \(error)")
        }
    }

    // MARK: - The session's rows

    private func received(_ sidebar: CoreInterface.Sidebar) {
        latest = sidebar
        counts = SidebarRows.counts(of: sidebar)
        show()
    }

    private func counted(total: Int, pinned: Int, _ changed: [String: Int]) {
        let pinnedComesOrGoes = ((counts["pinned"] ?? 0) > 0) != (pinned > 0)
        counts["all"] = total
        counts["pinned"] = pinned
        counts.merge(changed) { _, new in new }
        guard !pinnedComesOrGoes else {
            show()
            return
        }
        let before = rows
        rows = SidebarRows(latest, counts: counts, chosen: chosen, folded: folded, foldedDevices: foldedDevices)
        refill { before.row($0) != rows.row($0) }
        showCount()
    }

    /// Lays the rows out again, with the latest names and counts, changing only the keys that
    /// changed in each section, so the rows that stay keep their place and the chosen one stays
    /// chosen.
    private func show() {
        guard !isGone else { return }
        let before = rows
        rows = SidebarRows(latest, counts: counts, chosen: chosen, folded: folded, foldedDevices: foldedDevices)
        isShowing = true
        for (index, list) in sections.enumerated() {
            let old = shownKeys[index]
            let new = rows.sections[index].map(\.key)
            guard old != new else { continue }
            shownKeys[index] = new
            let start = zip(old, new).prefix { $0 == $1 }.count
            let end = zip(old.reversed(), new.reversed()).prefix { $0 == $1 }.count
            let kept = min(end, min(old.count, new.count) - start)
            withCStrings(Array(new[start..<(new.count - kept)])) {
                gtk_string_list_splice(list, UInt32(start), UInt32(old.count - kept - start), $0)
            }
        }
        isShowing = false
        refill { before.row($0) != rows.row($0) }
        showChosen()
        g_simple_action_set_enabled(unpinAll, cBool((counts["pinned"] ?? 0) > 0))
        showCount()
    }

    /// Chooses the chosen scope's row, while it shows, or none.
    private func showChosen() {
        guard !isGone else { return }
        let position = rows.position(of: chosen).map(UInt32.init) ?? UInt32.max
        guard gtk_single_selection_get_selected(selection) != position else { return }
        isShowing = true
        gtk_single_selection_set_selected(selection, position)
        isShowing = false
    }

    /// The chosen scope's count, and its title, which a device's new name changes, and the
    /// session's count.
    private func showCount() {
        let latest = counts[scope.key] ?? 0
        let title = rows.row(scope.key)?.heading ?? scope.title
        let total = counts["all"] ?? 0
        guard latest != count || title != scope.title || total != self.total else { return }
        count = latest
        scope.title = title
        self.total = total
        onCount?()
    }

    // MARK: - Choosing

    private func selectionChanged() {
        guard !isShowing, let item = gtk_single_selection_get_selected_item(selection),
            let key = string(gtk_string_object_get_string(cast(item)))
        else { return }
        choose(key, done: !isMoving)
    }

    /// Enter on a section's title folds it, or shows it again, and on another row, says you're
    /// done choosing it.
    private func activated(at position: Int) {
        let all = rows.all
        guard all.indices.contains(position) else { return }
        let row = all[position]
        if row.kind == .title {
            fold(row.section, !folded.contains(row.section))
        } else {
            choose(row.key)
        }
    }

    /// ← folds the section whose title has the focus, and → shows it again; the Menu key and
    /// Shift+F10 open Pinned's menu while Pinned has the focus. The arrow keys and the keys that
    /// go further, which choose the rows they go to, are noted, so the sidebar stays meanwhile.
    private func pressed(_ key: UInt32, modifiers: UInt32) -> Bool {
        let moves = [
            GDK_KEY_Up, GDK_KEY_Down, GDK_KEY_KP_Up, GDK_KEY_KP_Down, GDK_KEY_Home, GDK_KEY_End, GDK_KEY_Page_Up,
            GDK_KEY_Page_Down,
        ]
        if moves.contains(where: { key == UInt32($0) }) {
            isMoving = true
            idle { [weak self] in
                self?.isMoving = false
                return false
            }
            return false
        }
        guard let (item, row) = focusedRow() else { return false }
        let shift = modifiers & GDK_SHIFT_MASK.rawValue != 0
        let others = modifiers & (GDK_CONTROL_MASK.rawValue | GDK_ALT_MASK.rawValue) != 0
        if row.kind == .title, !others, key == UInt32(GDK_KEY_Left) || key == UInt32(GDK_KEY_Right) {
            fold(row.section, key == UInt32(GDK_KEY_Left))
            return true
        }
        if row.kind == .pinned, !others, key == UInt32(GDK_KEY_Menu) || (shift && key == UInt32(GDK_KEY_F10)) {
            openMenu(at: gtk_list_item_get_child(cast(item)))
            return true
        }
        if case .device = row.kind, !others, key == UInt32(GDK_KEY_Menu) || (shift && key == UInt32(GDK_KEY_F10)) {
            return openDeviceMenu(row.key, at: gtk_list_item_get_child(cast(item)))
        }
        guard !others, !shift else { return false }
        if row.folds, key == UInt32(GDK_KEY_Left) || key == UInt32(GDK_KEY_Right) {
            let folds = key == UInt32(GDK_KEY_Left)
            guard row.isFolded != folds else { return false }
            foldDevice(row.key, folds)
            return true
        }
        if row.isUnderDevice, key == UInt32(GDK_KEY_Left), let device = row.deviceKey {
            // Up to its device, as in Files' and the Mac's lists.
            choose(device)
            focus(device)
            return true
        }
        return false
    }

    /// Gives the keyboard's focus to the row with `key`.
    private func focus(_ key: String) {
        guard let position = rows.position(of: key) else { return }
        gtk_list_view_scroll_to(cast(view), UInt32(position), GTK_LIST_SCROLL_FOCUS, nil)
    }

    /// The row with the keyboard's focus, and its list item.
    private func focusedRow() -> (UnsafeMutableRawPointer, SidebarRows.Row)? {
        guard let root = gtk_widget_get_root(view), let focus = gtk_root_get_focus(root) else { return nil }
        for (item, key) in bound {
            if let child = gtk_list_item_get_child(cast(item)), gtk_widget_get_parent(child) == focus,
                let row = rows.row(key)
            {
                return (item, row)
            }
        }
        return nil
    }

    private func unpinEveryRequest() {
        guard let session = model.session else { return }
        Task { await session.unpinAll() }
    }

    /// Opens Pinned's menu, pointing at its row.
    func openMenu(at row: Widget?) {
        var bounds = graphene_rect_t()
        if let row, gtk_widget_compute_bounds(row, widget, &bounds) != 0 {
            var area = GdkRectangle(
                x: Int32(bounds.origin.x), y: Int32(bounds.origin.y), width: Int32(bounds.size.width),
                height: Int32(bounds.size.height))
            gtk_popover_set_pointing_to(cast(menu), &area)
        }
        gtk_popover_popup(cast(menu))
    }

    /// Opens a device's menu, pointing at its row: Collapse or Expand, while it has apps or hosts,
    /// and Rename… for a device's own name, in the live window. Says whether it had anything to
    /// offer.
    @discardableResult
    func openDeviceMenu(_ key: String, at row: Widget?) -> Bool {
        guard let device = rows.row(key) else { return false }
        g_menu_remove_all(deviceEntries)
        if device.folds {
            g_menu_append(deviceEntries, device.isFolded ? "Expand" : "Collapse", "sidebar.fold-device")
        }
        // Names belong to the devices of the traffic being captured.
        if device.deviceID != nil, model.isLive {
            g_menu_append(deviceEntries, "Rename…", "sidebar.rename-device")
        }
        guard g_menu_model_get_n_items(cast(deviceEntries)) > 0 else { return false }
        menuDevice = key
        var bounds = graphene_rect_t()
        if let row, gtk_widget_compute_bounds(row, widget, &bounds) != 0 {
            var area = GdkRectangle(
                x: Int32(bounds.origin.x), y: Int32(bounds.origin.y), width: Int32(bounds.size.width),
                height: Int32(bounds.size.height))
            gtk_popover_set_pointing_to(cast(deviceMenu), &area)
        }
        gtk_popover_popup(cast(deviceMenu))
        return true
    }

    /// Rename…: asks for the device's new name, "Rename Pixel 9", with its name as it is, then names
    /// its traffic so far and from now on with it. Rename waits for a name. Once the question has
    /// closed, the sidebar has the keyboard's focus, unless something has taken it meanwhile.
    func rename(_ key: String) {
        guard model.isLive, let device = rows.row(key), let id = device.deviceID, let session = model.session,
            renameAlert == nil
        else { return }
        let alert: Widget = cast(adw_alert_dialog_new(SidebarWords.renameHeading(device.name), SidebarWords.renameBody))
        let rows = gtk_list_box_new()!
        gtk_widget_add_css_class(rows, "boxed-list")
        gtk_list_box_set_selection_mode(cast(rows), GTK_SELECTION_NONE)
        let name = adw_entry_row_new()!
        adw_preferences_row_set_title(cast(name), "Name")
        gtk_editable_set_text(cast(name), device.name)
        adw_entry_row_set_activates_default(cast(name), 1)
        gtk_list_box_append(cast(rows), name)
        adw_alert_dialog_set_extra_child(cast(alert), rows)
        adw_alert_dialog_add_response(cast(alert), "cancel", "Cancel")
        adw_alert_dialog_add_response(cast(alert), "rename", "Rename")
        adw_alert_dialog_set_response_appearance(cast(alert), "rename", ADW_RESPONSE_SUGGESTED)
        adw_alert_dialog_set_default_response(cast(alert), "rename")
        adw_alert_dialog_set_close_response(cast(alert), "cancel")
        nameAlert(alert)
        connect(name, "changed") {
            let text = string(gtk_editable_get_text(cast(name))) ?? ""
            adw_alert_dialog_set_response_enabled(cast(alert), "rename", cBool(SidebarWords.isName(text)))
        }
        let app = model.app
        connect(alert, "response") { (arguments: Arguments) in
            let text = string(gtk_editable_get_text(cast(name))) ?? ""
            guard arguments.string(1) == "rename", SidebarWords.isName(text) else { return }
            Task {
                do {
                    // The devices with the new name, so Devices You Let In says it at once.
                    app.devicesChanged(try await session.renameDevice(id, to: text))
                } catch {
                    AppLog.write("couldn't rename the device: \((error as? Problem)?.message ?? "\(error)")")
                }
            }
        }
        connect(alert, "closed") { [weak self] in
            guard let self else { return }
            renameAlert = nil
            // What libadwaita gave the focus back to as the question closed, which may be in the
            // device's menu, closed.
            let restored = gtk_widget_get_root(widget).flatMap { gtk_root_get_focus($0) }.map(WeakWidget.init)
            idle { [weak self] in
                guard let self, !isGone, let root = gtk_widget_get_root(widget) else { return false }
                // The sidebar has it, unless something has taken it since, such as the paused
                // editor of a request a notification's click showed while the question was up.
                let current = gtk_root_get_focus(root)
                var isRestored = false
                restored?.with { isRestored = $0 == current }
                if current.map({ gtk_widget_get_mapped($0) == 0 }) ?? true || isRestored {
                    focus()
                }
                return false
            }
        }
        renameAlert = alert
        presentHeard(alert, over: widget)
    }

    // MARK: - Rows

    /// A row's widgets: its icon, its name, and its count, or for a section's title, an arrow that
    /// says whether it's folded. A click on a title folds it, and the right button on Pinned opens
    /// its menu.
    private func setUp(_ item: UnsafeMutableRawPointer) {
        let row = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        let icon = gtk_image_new()!
        let name = gtk_label_new(nil)!
        gtk_label_set_xalign(cast(name), 0)
        gtk_widget_set_hexpand(name, 1)
        let count = gtk_label_new(nil)!
        gtk_widget_add_css_class(count, "dim-label")
        gtk_widget_add_css_class(count, "numeric")
        let arrow = gtk_image_new()!
        gtk_widget_add_css_class(arrow, "dim-label")
        for child in [icon, name, count, arrow] {
            gtk_box_append(cast(row), child)
            // The row's own label says what they say.
            setAccessibleHidden(child, true)
        }
        let click = gtk_gesture_click_new()!
        gtk_gesture_single_set_button(cast(click), 0)
        connect(click, "pressed") { [weak self] in self?.clickPressed(item, click) }
        connect(click, "released") { [weak self] in self?.clickReleased(item, click) }
        gtk_widget_add_controller(row, cast(click))
        // A device's arrow folds its apps and hosts, rather than choosing the device.
        let arrowClick = gtk_gesture_click_new()!
        connect(arrowClick, "pressed") { [weak self] in
            guard let self, let row = bound[item].flatMap(rows.row), row.folds else { return }
            gtk_gesture_set_state(cast(arrowClick), GTK_EVENT_SEQUENCE_CLAIMED)
        }
        connect(arrowClick, "released") { [weak self] in
            guard let self, let row = bound[item].flatMap(rows.row), row.folds else { return }
            foldDevice(row.key, !row.isFolded)
        }
        gtk_widget_add_controller(arrow, cast(arrowClick))
        gtk_list_item_set_child(cast(item), row)
    }

    /// A press on a title, or the right button's on Pinned, is the row's own: the list neither
    /// chooses nor opens it.
    private func clickPressed(_ item: UnsafeMutableRawPointer, _ click: OpaquePointer) {
        guard let row = bound[item].flatMap(rows.row) else { return }
        let button = gtk_gesture_single_get_current_button(cast(click))
        if row.kind == .title, button == 1 {
            gtk_gesture_set_state(cast(click), GTK_EVENT_SEQUENCE_CLAIMED)
            if let child = gtk_list_item_get_child(cast(item)), let listRow = gtk_widget_get_parent(child) {
                gtk_widget_grab_focus(listRow)
            }
        } else if row.kind == .pinned || row.deviceKey == row.key, button == 3 {
            gtk_gesture_set_state(cast(click), GTK_EVENT_SEQUENCE_CLAIMED)
        }
    }

    /// A click on a title folds it, or shows it again. One on the row chosen already, which leaves
    /// the list's selection as it is, says you're done choosing it. The right button, pressed on
    /// Pinned, opens its menu as it's let go, as on a request's row: not while it's down.
    private func clickReleased(_ item: UnsafeMutableRawPointer, _ click: OpaquePointer) {
        guard let row = bound[item].flatMap(rows.row) else { return }
        let button = gtk_gesture_single_get_current_button(cast(click))
        if row.kind == .pinned, button == 3 {
            openMenu(at: gtk_list_item_get_child(cast(item)))
            return
        }
        if row.deviceKey == row.key, button == 3 {
            openDeviceMenu(row.key, at: gtk_list_item_get_child(cast(item)))
            return
        }
        guard button == 1 else { return }
        if row.kind == .title {
            fold(row.section, !folded.contains(row.section))
        } else if row.isScope, row.key == chosen {
            choose(row.key)
        }
    }

    private func bind(_ item: UnsafeMutableRawPointer) {
        guard let object = gtk_list_item_get_item(cast(item)),
            let key = string(gtk_string_object_get_string(cast(object)))
        else { return }
        bound[item] = key
        fill(item)
    }

    /// Fills in again the rows GTK has bound whose keys `changed` says changed.
    private func refill(_ changed: (String) -> Bool) {
        guard !isGone else { return }
        for (item, key) in bound where changed(key) {
            fill(item)
        }
    }

    /// Shows the icon of an app found since its row was filled in.
    private func iconFound(_ key: String) {
        refill { rows.row($0)?.source.map(AppIcons.key(of:)) == key }
    }

    private func fill(_ item: UnsafeMutableRawPointer) {
        guard let key = bound[item], let row = rows.row(key), let cell = gtk_list_item_get_child(cast(item)),
            let icon = gtk_widget_get_first_child(cell), let name = gtk_widget_get_next_sibling(icon),
            let count = gtk_widget_get_next_sibling(name), let arrow = gtk_widget_get_next_sibling(count)
        else { return }
        let isTitle = row.kind == .title
        let isHint = row.kind == .hint
        gtk_list_item_set_selectable(cast(item), cBool(row.isScope))
        gtk_list_item_set_activatable(cast(item), cBool(!isHint))
        gtk_widget_set_margin_start(cell, row.isIndented ? 22 : 0)
        gtk_widget_set_margin_top(cell, isTitle ? 6 : 0)

        gtk_label_set_text(cast(name), row.name)
        gtk_label_set_wrap(cast(name), cBool(isHint))
        gtk_label_set_ellipsize(cast(name), isHint ? PANGO_ELLIPSIZE_NONE : PANGO_ELLIPSIZE_END)
        for (style, isOn) in [("heading", isTitle), ("dim-label", isTitle || isHint), ("caption", isHint)] {
            if isOn {
                gtk_widget_add_css_class(name, style)
            } else {
                gtk_widget_remove_css_class(name, style)
            }
        }
        gtk_label_set_text(cast(count), row.badge())
        gtk_widget_set_visible(count, cBool(row.isScope))
        gtk_image_set_from_icon_name(cast(arrow), row.isFolded ? "pan-end-symbolic" : "pan-down-symbolic")
        gtk_widget_set_visible(arrow, cBool(isTitle || row.folds))
        gtk_widget_set_tooltip_text(arrow, row.folds ? SidebarWords.foldTip(row.name, isFolded: row.isFolded) : nil)
        showIcon(of: row, in: icon)

        label(item, row, cell)
        gtk_list_item_set_accessible_description(cast(item), row.section.title ?? "")
        // A title says whether its section shows, and a device whether its apps and hosts do, as
        // an expander does.
        if let listRow = gtk_widget_get_parent(cell) {
            if isTitle || row.folds {
                // A state that may be undefined takes a number, rather than a yes or no.
                setAccessibleState(listRow, GTK_ACCESSIBLE_STATE_EXPANDED, .int(row.isFolded ? 0 : 1))
            } else {
                gtk_accessible_reset_state(cast(listRow), GTK_ACCESSIBLE_STATE_EXPANDED)
            }
        }
    }

    /// A row's label, its name and count. Orca says the row with the keyboard's focus again
    /// whenever its label changes, as All Traffic's count does with every request, so while it has
    /// the focus, a new count waits until the focus leaves it; a new name is said at once.
    private func label(_ item: UnsafeMutableRawPointer, _ row: SidebarRows.Row, _ cell: Widget) {
        let words = row.spoken()
        if let said = spoken[item], said.key == row.key, said.name == row.name, hasFocus(cell) {
            held[item] = said.label == words ? nil : words
            return
        }
        held[item] = nil
        spoken[item] = (row.key, row.name, words)
        gtk_list_item_set_accessible_label(cast(item), words)
    }

    /// Whether the row showing `cell` has the keyboard's focus: its list item's widget, the
    /// cell's parent.
    private func hasFocus(_ cell: Widget) -> Bool {
        guard let focus = gtk_widget_get_root(view).flatMap({ gtk_root_get_focus($0) }) else { return false }
        return gtk_widget_get_parent(cell) == focus
    }

    /// The keyboard's focus moved, as the window hears: a row it left has the count it waited
    /// for.
    func focusMoved() {
        for (item, words) in held {
            guard let cell = gtk_list_item_get_child(cast(item)), !hasFocus(cell), let said = spoken[item] else {
                continue
            }
            held[item] = nil
            spoken[item] = (said.key, said.name, words)
            gtk_list_item_set_accessible_label(cast(item), words)
        }
    }

    /// A row's icon: the app's own, or one for the kind of row.
    private func showIcon(of row: SidebarRows.Row, in icon: Widget) {
        let name: String? =
            switch row.kind {
            case .all: "network-transmit-receive-symbolic"
            case .pinned: Icons.pin
            case .host: "network-server-symbolic"
            case .device(nil): "computer-symbolic"
            case .device: "phone-symbolic"
            case .app, .title, .hint: nil
            }
        if let name {
            gtk_image_set_from_icon_name(cast(icon), name)
            gtk_widget_set_visible(icon, 1)
        } else if row.kind == .app {
            let found = icons.icon(for: row.source ?? Source(name: row.name))
            if let found {
                gtk_image_set_from_gicon(cast(icon), found)
            }
            gtk_widget_set_visible(icon, cBool(found != nil))
        } else {
            gtk_widget_set_visible(icon, 0)
        }
    }
}
