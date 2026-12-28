import CGtk
import CoreInterface
import Foundation
import GtkBinding
import ReqlyModel

/// What the breakpoints, rules and slow-network parts share: finding widgets and their words, and
/// pictures in both styles.
@MainActor
enum RulesCheckKit {
    /// The widgets under `root`, depth first.
    static func descendants(of root: Widget) -> [Widget] {
        var found: [Widget] = []
        var child = gtk_widget_get_first_child(root)
        while let widget = child {
            found.append(widget)
            found += descendants(of: widget)
            child = gtk_widget_get_next_sibling(widget)
        }
        return found
    }

    /// The words the labels under `root` show, in order, those that show.
    static func words(in root: Widget) -> [String] {
        descendants(of: root).filter { typeName(raw($0)) == "GtkLabel" && gtk_widget_is_visible($0) != 0 }
            .compactMap { string(gtk_label_get_text(cast($0))) }.filter { !$0.isEmpty }
    }

    /// The button under `root` whose words or tooltip are `label`.
    static func button(_ label: String, in root: Widget) -> Widget? {
        descendants(of: root).first {
            let type = typeName(raw($0))
            guard type == "GtkButton" || type == "GtkToggleButton" else { return false }
            return string(gtk_button_get_label(cast($0))) == label || string(gtk_widget_get_tooltip_text($0)) == label
                || words(in: $0) == [label]
        }
    }

    /// The text an editable shows, such as an entry row's.
    static func text(_ editable: Widget) -> String {
        string(gtk_editable_get_text(cast(editable))) ?? ""
    }

    /// Sets an editable's text, as typing it would.
    static func type(_ text: String, in editable: Widget) {
        gtk_editable_set_text(cast(editable), text)
    }

    /// The words of the toasts that show in `window`, and the Undo or Show button of the one that
    /// says `words`.
    static func toastButton(_ label: String, in window: Widget) -> Widget? {
        descendants(of: window).filter { typeName(raw($0)) == "AdwToastWidget" }.compactMap { button(label, in: $0) }
            .first
    }

    /// The windows that show now, Reqly's and GTK's own, such as a file dialog.
    static func toplevels() -> [Widget] {
        guard let list = gtk_window_get_toplevels() else { return [] }
        return (0..<g_list_model_get_n_items(list)).compactMap { index in
            guard let window = g_list_model_get_item(list, index) else { return nil }
            g_object_unref(window)
            return cast(window)
        }
    }

    static func toastWords(in window: Widget) -> [String] {
        descendants(of: window).filter { typeName(raw($0)) == "AdwToastWidget" }.flatMap { words(in: $0) }
    }
}

extension SelfCheck {
    /// Pictures of `widget`, in light and dark, as `name`-light.png and `name`-dark.png, and notes
    /// them.
    func picturesInBothStyles(_ name: String, of widget: Widget, settling window: Widget) async throws {
        let manager = adw_style_manager_get_default()
        let scheme = adw_style_manager_get_color_scheme(manager)
        defer { adw_style_manager_set_color_scheme(manager, scheme) }
        var taken: [String] = []
        for (style, forced) in [("light", ADW_COLOR_SCHEME_FORCE_LIGHT), ("dark", ADW_COLOR_SCHEME_FORCE_DARK)] {
            adw_style_manager_set_color_scheme(manager, forced)
            await settle(window)
            let file = try picture("\(name)-\(style).png")
            let size = try await ownPicture(widget, to: file)
            taken.append("\(file.lastPathComponent) (\(size))")
        }
        note("pictures: \(taken.joined(separator: ", "))")
    }

    /// Runs `step`, and fails, naming it, if GTK, libadwaita or GLib warned meanwhile, apart from
    /// GTK's as Settings, which Reqly keeps, opened again after a screen reader read Reqly's windows
    /// while it was closed (``settingsOpenedAgain``), while `settingsOpened` gives once `step` is
    /// done, by the times GLib's messages give, which it notes.
    func withoutGTKWarnings(
        _ name: String, settingsOpened: () -> ClosedRange<String>? = { nil }, _ step: () async throws -> Void
    ) async throws {
        let (_, lines) = try await standardError { try await step() }
        let complaints = lines.filter { $0.contains("-WARNING **") || $0.contains("-CRITICAL **") }
        let opening = settingsOpened()
        func asSettingsOpened(_ line: String) -> Bool {
            guard let opening, line.contains(Self.settingsOpenedAgain) else { return false }
            return Self.time(of: line).map(opening.contains) ?? false
        }
        let reopened = complaints.filter(asSettingsOpened)
        if !reopened.isEmpty {
            note(
                "with \(name), GTK said \(reopened.count) times as Settings opened again: "
                    + "“\(Self.settingsOpenedAgain)”")
        }
        let others = complaints.filter { !asSettingsOpened($0) }
        try require(others.isEmpty, "with \(name), GTK said \(others.prefix(3).joined(separator: " | "))")
    }

    /// The live session's rules emptied, every kind off, and the network as it starts.
    func startWithNoRules() async throws {
        let session = try await session()
        try await until("the live session's rules") { model.rules != nil }
        await session.setRules(RuleSet())
        model.rules = await session.rules()
    }

    /// The Rules window, opened with Show Rules if it isn't, on `kind`.
    func openRules(on kind: RuleKind) async throws -> RulesWindow {
        if app.rulesWindow == nil {
            activate("show-rules")
            try await until("the Rules window to open") { self.app.rulesWindow != nil }
        }
        let rules = try present(app.rulesWindow, "there's no Rules window")
        rules.choose(kind, showingPage: true)
        try await until("the Rules window to show") { gtk_widget_get_mapped(rules.window) != 0 }
        await settle(rules.window)
        return rules
    }

    /// The newest request `matches` takes, in the live session, once there is one.
    func newestRequest(_ session: SessionHost, seconds: Int = 10, _ matches: (ExchangeSummary) -> Bool) async throws
        -> ExchangeSummary
    {
        let deadline = monotonicMicroseconds() + seconds * 1_000_000
        repeat {
            let ids = await session.rowIDs().ids.suffix(60)
            if let summary = await session.rows(Array(ids)).last(where: matches) {
                return summary
            }
            try await Task.sleep(for: .milliseconds(50))
        } while monotonicMicroseconds() < deadline
        throw Failure("the request's row didn't come")
    }
}
