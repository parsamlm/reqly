import CGtk
import Foundation
import GtkBinding

/// Links Reqly opens in your browser, and files it shows in your file manager: Help, Report a
/// Problem…, Report on GitHub… and Show in Files. A test run only notes them in its log, and
/// keeps them in ``opened`` for the self-check, so no check ever opens a browser or a site.
@MainActor
enum Links {
    /// Reqly's help, on its website, which the menu's Help and F1 open.
    static let help = "https://reqly.net/docs/"

    /// Whether links are only noted, as in a test run: App sets it as Reqly starts.
    static var onlyNotes = false
    /// What a test run would have opened, in order: links, and files it would have shown.
    private(set) static var opened: [String] = []

    /// Opens `uri` in your browser, from `window`, or notes it in a test run.
    static func open(_ uri: String, from window: Widget?) {
        guard !onlyNotes else {
            opened.append(uri)
            AppLog.write("a test run doesn't open links, so this one is only noted: \(uri)")
            return
        }
        let launcher = gtk_uri_launcher_new(uri)!
        let (callback, context) = whenReady { source, result in
            var error: UnsafeMutablePointer<GError>?
            if gtk_uri_launcher_launch_finish(cast(source), result, &error) == 0, let error {
                // message() frees the error.
                AppLog.write("couldn't open \(uri): \(message(error))")
            }
            g_object_unref(raw(source))
        }
        gtk_uri_launcher_launch(launcher, window.map { cast($0) }, nil, callback, context)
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
