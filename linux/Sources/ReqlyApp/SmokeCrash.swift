import AppSetup
import CGtk
import CoreInterface
import Foundation
import GtkBinding

/// `--smoke-crash <kind>`: a test run crashes on purpose, a moment after its live window first
/// shows, where the kind says, so the self-check's crash part sees that Swift's backtracer writes
/// a report naming the function, and that the next launch offers to report it, as Windows'
/// kinds do. Each kind crashes in a function of its own, never inlined, named `smokeCrash…`,
/// which the part looks for in the report's crashed thread.
@MainActor
enum SmokeCrash {
    /// Whether the app crashes as it takes in the core's next event.
    private static var crashesAtNextEvent = false

    /// Crashes Reqly where `kind` says, in a moment.
    static func start(_ kind: Options.SmokeCrash, app: App) {
        timeout(300) {
            crash(kind, app: app)
            return false
        }
    }

    private static func crash(_ kind: Options.SmokeCrash, app: App) {
        switch kind {
        case .core:
            Task.detached { smokeCrashInCore() }
        case .mainThread:
            Task { @MainActor in smokeCrashOnMainThread() }
        case .signal:
            // A button no window shows, whose clicked signal runs the handler.
            let button = gtk_button_new()!
            g_object_ref_sink(raw(button))
            connect(button, "clicked") { smokeCrashInSignal() }
            emit(button, "clicked")
        case .idle:
            idle { smokeCrashInIdle() }
        case .event:
            crashAtNextEvent(app)
        case .glib:
            smokeCrashInGLib()
        }
    }

    /// Once the live session is open, the next of its events crashes Reqly as the app takes it in,
    /// and a request Reqly sends itself makes one: nothing listens on port 9, so it fails at once,
    /// without leaving the computer.
    private static func crashAtNextEvent(_ app: App) {
        guard let session = app.model.session else {
            timeout(100) {
                crashAtNextEvent(app)
                return false
            }
            return
        }
        crashesAtNextEvent = true
        Task { _ = try? await session.send(RequestDraft(url: "http://127.0.0.1:9/smoke-crash")) }
    }

    /// The app takes in one of the core's events.
    static func takingEvent() {
        if crashesAtNextEvent {
            smokeCrashInEvent()
        }
    }
}

/// Notes, as the crash starts, when it does, so the self-check can tell how long Swift's report
/// of it took.
private func noteTheCrash(_ place: String) {
    let now = Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    AppLog.write("crashing on purpose, \(place), at \(now)")
}

@inline(never)
func smokeCrashInCore() -> Never {
    noteTheCrash("in the core, on its threads")
    fatalError("smokeCrashInCore: Reqly crashed on purpose, in the core, for the self-check")
}

@inline(never)
@MainActor
func smokeCrashOnMainThread() -> Never {
    noteTheCrash("on the main thread")
    fatalError("smokeCrashOnMainThread: Reqly crashed on purpose, on the main thread, for the self-check")
}

@inline(never)
@MainActor
func smokeCrashInSignal() -> Never {
    noteTheCrash("in a signal's handler")
    fatalError("smokeCrashInSignal: Reqly crashed on purpose, in a signal's handler, for the self-check")
}

@inline(never)
@MainActor
func smokeCrashInIdle() -> Never {
    noteTheCrash("in an idle callback")
    fatalError("smokeCrashInIdle: Reqly crashed on purpose, in an idle callback, for the self-check")
}

@inline(never)
@MainActor
func smokeCrashInEvent() -> Never {
    noteTheCrash("in an event of the core's")
    fatalError("smokeCrashInEvent: Reqly crashed on purpose, in an event of the core's, for the self-check")
}

/// GLib stops a program that can't get memory, with an error and an abort, as it does for any of
/// its errors. A GTK critical comes first, as one would before a crash that GTK's bug caused,
/// for the issue's log lines.
@inline(never)
@MainActor
func smokeCrashInGLib() -> Never {
    noteTheCrash("in GLib")
    _ = gtk_widget_get_parent(nil)
    askGLibForTooMuchMemory()
}

/// g_malloc keeps no frame record of its own, so Swift's backtracer, which follows them, misses
/// the function that calls it: this one, and not ``smokeCrashInGLib()``. Where GLib keeps no frame
/// pointers at all, on x86-64 as Debian 13 builds it, the report has GLib's frame alone.
@inline(never)
private func askGLibForTooMuchMemory() -> Never {
    _ = g_malloc(gsize.max)
    fatalError("smokeCrashInGLib: GLib didn't stop Reqly")
}
