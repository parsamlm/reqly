import CGtk
import Foundation
import GtkBinding

/// Links Reqly opens in your browser, files it shows in your file manager, and the programs it
/// starts for you: Help, Report a Problem…, Report on GitHub…, Show in Files, and Settings ›
/// General's Updates, with its release page, its install page and the system's software
/// updater. A test run only notes them in its log, and keeps them in ``opened`` for the
/// self-check, so no check ever opens a browser, a site or a program.
@MainActor
enum Links {
    /// Reqly's help, on its website, which the menu's Help and F1 open.
    static let help = "https://reqly.net/docs/"

    /// Whether links are only noted, as in a test run: App sets it as Reqly starts.
    static var onlyNotes = false
    /// What a test run would have opened, in order: links, files it would have shown, and the
    /// command lines of programs it would have started.
    private(set) static var opened: [String] = []
    /// The links and command lines a test run notes as if your desktop couldn't open them, so the
    /// self-check sees what Reqly says then.
    static var failing: Set<String> = []

    /// Opens `uri` in your browser, from `window`, or the window a widget such as a dialog is in, as
    /// GTK's launcher does: through the portal, or GIO. Or notes it in a test run. `failed` runs
    /// when it couldn't, such as to say so in a toast.
    static func open(_ uri: String, from window: Widget?, failed: (@MainActor () -> Void)? = nil) {
        guard !onlyNotes else {
            opened.append(uri)
            AppLog.write("a test run doesn't open links, so this one is only noted: \(uri)")
            if failing.contains(uri) { failed?() }
            return
        }
        guard let launcher = gtk_uri_launcher_new(uri) else {
            failed?()
            return
        }
        let (callback, context) = whenReady { source, result in
            var error: UnsafeMutablePointer<GError>?
            if gtk_uri_launcher_launch_finish(cast(source), result, &error) == 0 {
                // message() frees the error.
                AppLog.write("couldn't open \(uri): \(message(error))")
                failed?()
            }
            g_object_unref(raw(source))
        }
        let root: UnsafeMutablePointer<GtkWindow>? = window.flatMap { gtk_widget_get_root($0) }.map { cast($0) }
        gtk_uri_launcher_launch(launcher, root, nil, callback, context)
    }

    /// Starts `command`, a program and its arguments, called `name`, such as the system's software
    /// updater, telling your desktop it's starting, from `widget`'s display. Or notes its command
    /// line in a test run. `failed` runs when it couldn't.
    static func start(_ command: [String], named name: String, from widget: Widget?, failed: @MainActor () -> Void) {
        let line = command.joined(separator: " ")
        guard !onlyNotes else {
            opened.append(line)
            AppLog.write("a test run doesn't start programs, so this one is only noted: \(line)")
            if failing.contains(line) { failed() }
            return
        }
        var error: UnsafeMutablePointer<GError>?
        // G_APP_INFO_CREATE_SUPPORTS_STARTUP_NOTIFICATION, which Swift doesn't see by its name.
        let supportsStartupNotification = GAppInfoCreateFlags(rawValue: 1 << 2)
        guard let app = g_app_info_create_from_commandline(line, name, supportsStartupNotification, &error) else {
            AppLog.write("couldn't start \(line): \(message(error))")
            failed()
            return
        }
        defer { g_object_unref(raw(app)) }
        let display = widget.flatMap { gtk_widget_get_display($0) } ?? gdk_display_get_default()
        let context = display.flatMap { gdk_display_get_app_launch_context($0) }
        defer {
            if let context { g_object_unref(raw(context)) }
        }
        if g_app_info_launch(app, nil, context.map { cast($0) }, &error) == 0 {
            AppLog.write("couldn't start \(line): \(message(error))")
            failed()
        }
    }

    /// Shows `file` in your file manager, chosen in its folder, from `window`, or notes it in a
    /// test run.
    static func showInFiles(_ file: URL, from window: Widget?) {
        guard !onlyNotes else {
            opened.append(file.path)
            AppLog.write("a test run doesn't open your file manager, so this is only noted: \(file.path)")
            return
        }
        let gfile = g_file_new_for_path(file.path)
        let launcher = gtk_file_launcher_new(gfile)!
        g_object_unref(raw(gfile))
        let (callback, context) = whenReady { source, result in
            var error: UnsafeMutablePointer<GError>?
            if gtk_file_launcher_open_containing_folder_finish(cast(source), result, &error) == 0, let error {
                AppLog.write("couldn't show \(file.lastPathComponent) in your file manager: \(message(error))")
            }
            g_object_unref(raw(source))
        }
        gtk_file_launcher_open_containing_folder(launcher, window.map { cast($0) }, nil, callback, context)
    }
}
