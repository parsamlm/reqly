import AppSetup
import Foundation
import LinuxTrust

/// Asks dpkg-query which version of Reqly dpkg has installed, or is installing, as Debian has
/// programs ask rather than read dpkg's files: from dpkg's own database, or a test's stand-in for
/// its folder. It runs through ``ToolRun``, so it inherits none of Reqly's descriptors, with an
/// environment of Reqly's own, so nothing in Reqly's, such as `DPKG_ADMINDIR` or `DPKG_ROOT`,
/// points it at another database.
struct DpkgQuery: Equatable, Sendable {
    /// Why there's no answer.
    enum Failure: Error, Hashable, Sendable, CustomStringConvertible {
        /// There's no dpkg-query in `path`.
        case missing(path: String)
        /// Linux couldn't start it, with this errno.
        case couldNotStart(Int32)
        /// It ended with this status, other than for a package it doesn't know, and said this.
        case failed(status: Int32, errors: String)
        /// It ran past its time limit, in seconds, so it was stopped.
        case timedOut(TimeInterval)

        var description: String {
            switch self {
            case .missing(let path): "there's no dpkg-query in \(path)"
            case .couldNotStart(let error): "it couldn't start: \(String(cString: strerror(error)))"
            case .failed(let status, let errors): "it ended with \(status): \(errors)"
            case .timedOut(let limit): "it took more than \(limit.formatted()) seconds, so it was stopped"
            }
        }
    }

    /// A test's stand-in for dpkg's database folder, which dpkg-query reads in place of dpkg's,
    /// or nil for dpkg's own, which dpkg-query knows, so Reqly never names it.
    var database: String?
    /// Where it looks for dpkg-query: the system's own folders, never Reqly's PATH. Tests give it
    /// other folders.
    var path = "/usr/bin:/bin"
    /// How long it may take, in seconds. It reads dpkg's database, of a few MB, in a moment.
    var timeLimit: TimeInterval = 5

    /// The environment dpkg-query runs with, all of it.
    var environment: [String: String] { ["PATH": path, "LC_ALL": "C.UTF-8"] }

    /// The newest version of Reqly dpkg has installed, or is installing, or nil when it has none:
    /// when it doesn't know Reqly, as for a development build, or Reqly has been removed. Or
    /// unsettled, while dpkg is partway through unpacking or removing it. It waits for dpkg-query,
    /// so call it off the main thread.
    func run() -> Result<InstalledVersion.Answer, Failure> {
        guard let program = ToolRun.find("dpkg-query", in: environment) else { return .failure(.missing(path: path)) }
        let ended: ToolRun.Ended
        do {
            ended = try ToolRun(
                path: program, arguments: InstalledVersion.query(database: database), environment: environment,
                timeLimit: timeLimit
            ).run()
        } catch .notFound {
            return .failure(.missing(path: path))
        } catch .failed(let error) {
            return .failure(.couldNotStart(error))
        } catch {
            // It ran too long, as nothing cancels it.
            return .failure(.timedOut(timeLimit))
        }
        // A package dpkg doesn't know, or a database folder that isn't there: it ends with 1 and
        // says so, in C's words, which LC_ALL gives it.
        if ended.status == 1, ended.errorText.contains("no packages found matching") {
            return .success(.settled(nil))
        }
        guard ended.status == 0 else { return .failure(.failed(status: ended.status, errors: ended.errorText)) }
        return .success(InstalledVersion.Answer(String(decoding: ended.output, as: UTF8.self)))
    }
}
