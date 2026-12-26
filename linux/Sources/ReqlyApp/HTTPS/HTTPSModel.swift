import CertificateAuthority
import CoreInterface
import Foundation
import LinuxDesktop
import LinuxSystem
import LinuxTrust
import ReqlyBuild
import ReqlyModel

/// HTTPS decryption, as the Mac app's HTTPS model keeps it: Reqly's certificate, and the hosts to
/// decrypt, which your settings keep. The session decrypts only while a place trusts the
/// certificate, and only the hosts on the list; everything else passes through untouched.
///
/// Linux has no one store that trusts the certificate, so the app adds it to each place itself,
/// with a LinuxRootStore made as the session's is, on the same files and keyring, then has the
/// session read it again. A test run's stand-in certificate counts as trusted, and no place on
/// the computer changes: the app never calls Linux's store then. A test run without a stand-in
/// has no certificate at all.
@MainActor
final class HTTPSModel {
    /// Where the certificate is kept.
    enum Store: Sendable {
        /// Linux's store, as the session's.
        case linux(LinuxRootStore)
        /// A test run's stand-in file.
        case standIn(FileRootStore)
        /// None, for a test run without a stand-in, so it never touches your certificate, its key
        /// or the places that trust it.
        case unavailable
    }

    /// How setting up went.
    struct SetupResult {
        /// What went wrong in each place that doesn't trust the certificate.
        var problems: [TrustPlace.Kind: TrustProblem] = [:]
        /// Why the certificate couldn't be made or kept, when it couldn't.
        var failure: String?
        /// Where Chromium's own list still trusts the old certificate, whose key had gone, which
        /// only you can delete, when it does.
        var leftInChromium: String?
    }

    /// The app's HTTPS model, once the app has made it, for ``terminalCertificates()``. Reqly has
    /// one, as it has one session.
    private(set) static weak var current: HTTPSModel?

    private unowned let app: AppModel
    let store: Store
    /// The certificate's public files, beside its key's file: `Reqly CA.pem`, and the computer's
    /// list with it added, for the terminal and the fixes under Not Covered.
    let pemFile: URL
    let bundleFile: URL
    /// Whether HTTPS is set up, and the hosts to decrypt, as the session last said.
    private(set) var state: HTTPSState?
    /// Why the session couldn't say.
    private(set) var problem: String?
    /// Each place and whether it trusts the certificate, as last read. A test run's stand-in has
    /// none.
    private(set) var places: [TrustPlace] = []
    /// Where the key is kept, as last read, or nil before there's a certificate.
    private(set) var keyPlace: KeyPlace?
    /// Whether the key has gone from your keyring, though the record says it's there, as last
    /// read: Reqly can't use its certificate, and setting up again makes a new one.
    private(set) var isKeyGone = false
    /// Whether the key isn't where the record says any more, as last read: gone from your
    /// keyring, or its file gone, as when you deleted it.
    private(set) var isKeyMissing = false
    /// What Chromium's own lists say of the certificate, or of the old one whose key has gone, as
    /// last read.
    private(set) var chromiumCopies = ChromiumCopies()
    /// Whether Reqly is setting up, trusting or removing the certificate.
    private(set) var isWorking = false
    /// The certificate, once read, so reading the places again asks the keyring nothing.
    private var root: RootIdentity?
    private var observers: [(id: Int, body: @MainActor () -> Void)] = []
    private var lastObserver = 0

    init(app: AppModel) {
        self.app = app
        // The session's own file and helper, so both see the same certificate. A test run uses
        // only its files' names, for the fixes under Not Covered: the stand-in takes its place.
        let linux = SystemParts.linuxRootStore(file: app.folders.rootFile, trustHelper: app.options.trustHelper)
        pemFile = linux.pemFile
        bundleFile = linux.bundleFile
        if let standIn = app.options.rootStandIn {
            store = .standIn(FileRootStore(file: URL(filePath: standIn)))
        } else {
            store = app.options.usesYourCertificates ? .linux(linux) : .unavailable
        }
        Self.current = self
    }

    /// What a test run without a stand-in says of HTTPS.
    static let unavailableReason =
        "This test run decrypts nothing, so it leaves your certificate alone. Give it --root-stand-in to decrypt."

    var isStandIn: Bool {
        if case .standIn = store { true } else { false }
    }

    /// Whether there's a certificate store at all, which a test run without a stand-in hasn't.
    var isAvailable: Bool {
        if case .unavailable = store { false } else { true }
    }

    var hasCertificate: Bool { state.map { $0.status != .notSetUp } ?? false }

    /// Why the session couldn't read the certificate, such as a keyring you didn't unlock, while
    /// that's so.
    var readProblem: String? { state?.readProblem }

    /// The status in a word or two, as a row's title shows it, or why it isn't known.
    var statusName: String {
        switch state?.status {
        case .trusted: "Decrypting"
        case .notTrusted: "Not Trusted"
        case .notSetUp where readProblem != nil: "Not Read"
        case .notSetUp: "Not Set Up"
        case nil: problem ?? "Checking…"
        }
    }

    /// The key, as Set Up HTTPS finds it, which says what keeping it involves.
    enum KeyStatus: Sendable, Equatable {
        /// There's none to use: none yet, or it isn't where the record says any more, gone from
        /// your keyring or its file. Setting up keeps a new one, which your keyring may ask about,
        /// as at the first setup.
        case new
        /// It's in your keyring, which Reqly couldn't read it from, as when you closed the question
        /// that unlocks it: setting up reads it, which asks to unlock it again.
        case unread
        /// It's where the record says, and Reqly read it, so setting up asks nothing about it.
        case kept

        /// The key's status, from where the record says it is, whether it's missing from there,
        /// and whether the session could read the certificate.
        init(place: KeyPlace?, isMissing: Bool, couldRead: Bool) {
            if place == nil || isMissing {
                self = .new
            } else {
                self = place == .keyring && !couldRead ? .unread : .kept
            }
        }

        /// Whether your keyring may ask something before setting up has the key, which Set Up
        /// HTTPS asks the keyring about first, to say so.
        var asksTheKeyring: Bool { self != .kept }
    }

    /// The key, as last read.
    var keyStatus: KeyStatus { KeyStatus(place: keyPlace, isMissing: isKeyMissing, couldRead: readProblem == nil) }

    /// Where the key is kept, as Set Up HTTPS and Settings › HTTPS say it, or nil before there's
    /// one.
    var keyDescription: String? {
        switch store {
        case .standIn(let standIn):
            return hasCertificate ? "In this test run's file: \(standIn.file.path)" : nil
        case .linux(let store):
            switch keyPlace {
            case .keyring? where isKeyMissing: return "Not in your keyring any more"
            case .keyring?: return "In your keyring"
            case .file? where isKeyMissing: return "Not in its file any more: \(HTTPSWidgets.shortPath(store.file))"
            case .file?: return "In a file only you can read: \(HTTPSWidgets.shortPath(store.file))"
            case nil: return nil
            }
        case .unavailable:
            return nil
        }
    }

    /// The commands that add the certificate to the computer's list by hand, for when Reqly can't
    /// ask for an administrator's password itself, since its helper or pkexec is missing. Nil
    /// otherwise, before there's a certificate, and for a test run.
    var commandsToTrustByHand: String? {
        guard case .linux(let store) = store, hasCertificate, let reason = store.helper.unavailableReason,
            places.first(where: { $0.kind == .computer })?.status == .unavailable(reason)
        else { return nil }
        return ComputerList.commandsToAdd(pemFile: store.pemFile, uid: store.helper.uid)
    }

    /// The commands that take the certificate out of the computer's list by hand, for when it's
    /// there and Reqly can't ask for an administrator's password, since its helper or pkexec is
    /// missing, as when you added it with ``commandsToTrustByHand``. Nil otherwise.
    var commandsToRemoveByHand: String? {
        guard case .linux(let store) = store, hasCertificate || isKeyGone, store.helper.unavailableReason != nil,
            let computer = places.first(where: { $0.kind == .computer }),
            computer.status == .trusted || computer.status == .trustsOldCertificate
        else { return nil }
        return ComputerList.commandsToRemove(uid: store.helper.uid)
    }

    /// Whether the Chromium snap is installed and can't read the trust Reqly adds, so Settings ›
    /// HTTPS lists it under Not Covered. Never for a test run.
    var isChromiumSnapOutOfReach: Bool {
        guard case .linux(let store) = store else { return false }
        return store.locations.isChromiumSnapOutOfReach
    }

    /// The Chromium snap's status under Not Covered, once you imported the certificate there:
    /// "Trusted", or "Old Certificate" for one whose key has gone. Nil while its own list doesn't
    /// trust it, as far as Reqly could read.
    var chromiumSnapStatus: String? {
        guard chromiumCopies.trusting.contains(where: { $0.browser == .chromiumSnap }) else { return nil }
        // A keyring that's only locked still has the key.
        return hasCertificate || (readProblem != nil && !isKeyGone) ? "Trusted" : "Old Certificate"
    }

    /// The certificate's files for a terminal set up for Reqly, once HTTPS is set up and both are
    /// there. A test run's stand-in has none.
    var terminalCertificates: TerminalSetup.Certificates? {
        guard case .linux = store, hasCertificate,
            FileManager.default.fileExists(atPath: pemFile.path),
            FileManager.default.fileExists(atPath: bundleFile.path)
        else { return nil }
        return TerminalSetup.Certificates(bundle: bundleFile, root: pemFile)
    }

    /// Runs `body` after each change to HTTPS: its state, the places, or the work under way, until
    /// ``stopObserving(_:)`` with what it returns, as a pane that goes before Reqly does.
    @discardableResult
    func observe(_ body: @escaping @MainActor () -> Void) -> Int {
        lastObserver += 1
        observers.append((lastObserver, body))
        return lastObserver
    }

    func stopObserving(_ observer: Int) {
        observers.removeAll { $0.id == observer }
    }

    private func changed() {
        for observer in observers {
            observer.body()
        }
        app.changed()
    }

    // MARK: - The certificate

    /// Hands the session the hosts you saved, and reads whether HTTPS is set up, as the session
    /// opens, which waits while the session reads the certificate, maybe for your keyring. With a
    /// certificate, it writes the terminal's copy of the computer's list again, since the
    /// computer's list changes with updates.
    func load() async {
        guard let session = app.session else { return }
        guard isAvailable else {
            problem = Self.unavailableReason
            changed()
            return
        }
        do {
            state = try await session.setDecryptedHosts(app.settings.decryptedHosts)
            problem = nil
        } catch {
            problem = error.message
        }
        changed()
        guard case .linux(let store) = store, hasCertificate else { return }
        let (root, failure) = await onOwnThread { () -> (RootIdentity?, String?) in
            guard let root = try? store.load() else { return (nil, nil) }
            do {
                try store.writeBundle(for: root)
                return (root, nil)
            } catch {
                return (root, error.localizedDescription)
            }
        }
        self.root = root
        if let failure {
            AppLog.write("couldn't write the terminal's list of certificates: \(failure)")
        }
    }

    /// Reads each place again, and the certificate too when the session couldn't read it, as
    /// Set Up HTTPS and Settings › HTTPS do each time they open: Chrome may have made its
    /// database since, and your keyring may be open now.
    func readAgain() async {
        if readProblem != nil {
            await reload()
        } else {
            await readPlaces()
        }
    }

    /// Reads each place again, where the key is, whether it's gone from your keyring or its file,
    /// and what Chromium's own lists say of the certificate.
    func readPlaces() async {
        guard case .linux(let store) = store else { return }
        let known = root
        let hasCertificate = hasCertificate
        let read = await onOwnThread { () -> (RootIdentity?, [TrustPlace], KeyPlace?, Bool, ChromiumCopies) in
            // The session read the certificate as it opened, so the keyring is open by now.
            let root = known ?? (hasCertificate ? try? store.load() : nil)
            let isKeyMissing = root == nil && store.isKeyMissing()
            // Without the certificate, the one the record is about, as when its key has gone.
            let der = (try? root?.certificateDER) ?? store.recordedCertificate?.der
            let copies = der.map { store.chromiumCopies(of: $0) } ?? ChromiumCopies()
            return (root, store.places(for: root), store.keyPlace, isKeyMissing, copies)
        }
        (root, places, keyPlace, isKeyMissing, chromiumCopies) = read
        isKeyGone = isKeyMissing && keyPlace == .keyring
        changed()
    }

    /// What keeping the key in your keyring involves, for Set Up HTTPS to say before Linux asks,
    /// or nil when nothing will ask: for a key that's kept and read already, or a test run's
    /// stand-in. A key gone from your keyring or its file is kept again, as at the first setup,
    /// and one your keyring has, locked, is read, which asks to unlock it.
    func keyringState() async -> KeyringState? {
        guard case .linux(let store) = store, keyStatus.asksTheKeyring else { return nil }
        return await onOwnThread { store.keyringState() }
    }

    /// Makes the certificate if there isn't one, keeps it, adds it to the places of `kinds`, then
    /// has the session read it again. Each step may wait: for the keyring's question, certutil, or
    /// an administrator's password, which `cancellation` stops waiting for. `keyKept` runs once
    /// the key is kept, before the places.
    func setUp(
        trusting kinds: Set<TrustPlace.Kind>, cancellation: Cancellation,
        keyKept: @escaping @Sendable @MainActor () -> Void = {}
    ) async -> SetupResult {
        // Such as a setup still waiting for the keyring after you closed its dialog.
        guard !isWorking else { return SetupResult(failure: Self.busy) }
        isWorking = true
        changed()
        defer {
            isWorking = false
            changed()
        }
        var result = SetupResult()
        switch store {
        case .linux(let store):
            typealias Made = (root: RootIdentity, problems: [TrustPlace.Kind: TrustProblem], leftInChromium: String?)
            let made = await onOwnThread { () -> Result<Made, Failure> in
                do {
                    // With its key gone, the old certificate makes way for a new one, which saving
                    // takes it out of your browsers for, but not out of Chromium's own list.
                    let kept: RootIdentity?
                    do {
                        kept = try store.load()
                    } catch is LinuxRootStore.KeyGone {
                        kept = nil
                    }
                    // A record without the root is about the old certificate.
                    var leftInChromium: String?
                    if kept == nil, let old = store.recordedCertificate {
                        leftInChromium = store.chromiumCopies(of: old.der).note(certificate: old.name, old: true)
                    }
                    let root = try kept ?? RootIdentity.create()
                    try store.save(root)
                    Task { @MainActor in keyKept() }
                    // Cancelled while the keyring asked: the certificate is kept, and trusted nowhere.
                    guard !cancellation.isCancelled else { return .success((root, [:], leftInChromium)) }
                    return .success((root, store.trust(root, in: kinds, cancellation: cancellation), leftInChromium))
                } catch {
                    return .failure(Failure(error))
                }
            }
            switch made {
            case .success(let made):
                self.root = made.root
                result.problems = made.problems
                result.leftInChromium = made.leftInChromium
            case .failure(let failure):
                result.failure = "Reqly couldn't set up HTTPS. \(failure.reason)"
            }
        case .standIn(let standIn):
            let failure = await onOwnThread { () -> Failure? in
                do {
                    try standIn.save(try standIn.load() ?? RootIdentity.create())
                    return nil
                } catch {
                    return Failure(error)
                }
            }
            result.failure = failure.map { "Reqly couldn't set up HTTPS. \($0.reason)" }
        case .unavailable:
            result.failure = Self.unavailableReason
        }
        await reload()
        return result
    }

    /// What setting up, trusting or removing says while another of them is still under way.
    private static let busy = "Reqly is still busy with its certificate. Try again once it's done."

    /// The other build of Reqly, when it's open: the package's, for a development build, or a
    /// development build, for the package's. Each holds its app ID on the session bus, which
    /// `isRunning` asks about.
    nonisolated static func otherBuildOpen(
        isRunning: (String) -> Bool = { ProxyGuard.isRunning(appName: $0) }
    ) -> Build? {
        Build.all.first { $0 != .current && isRunning($0.appID) }
    }

    /// Why Remove Certificate… removed nothing while `build`, the other build of Reqly, is open.
    nonisolated static func openElsewhere(_ build: Build) -> String {
        "\(build.name) is open too, and decrypts with the same certificate. Quit it first, then remove the "
            + "certificate."
    }

    /// Why `reqly --remove-certificate` removed nothing while `build` is open: this program's build,
    /// or the other one, which decrypts with the same certificate. Each is named as its window is.
    nonisolated static func openWhileRemoving(_ build: Build) -> String {
        guard build == .current else {
            return "\(build.name) is open, and decrypts with the same certificate. Quit it first, then remove "
                + "the certificate."
        }
        return "\(build.name) is open. Quit it first, then remove its certificate."
    }

    /// Adds the certificate to one place, as Trust… does, then has the session read it again.
    /// Returns what went wrong, if anything did.
    func trust(_ kind: TrustPlace.Kind) async -> TrustProblem? {
        guard case .linux(let store) = store, let root else { return nil }
        guard !isWorking else { return .failed(Self.busy) }
        isWorking = true
        changed()
        defer {
            isWorking = false
            changed()
        }
        let problems = await onOwnThread { store.trust(root, in: [kind]) }
        await reload()
        return problems[kind]
    }

    /// Removes the certificate from every place, and its key, through the session, which stops
    /// decrypting; or, once its key has gone, by its record, which the session can't. Returns
    /// what's left and why, when something is: the places that still trust it after you closed
    /// the password dialog, what went wrong, or Chromium's own lists that still trust it, which
    /// only you can change. Nothing goes while the other build of Reqly is open, since both use
    /// the one certificate, as `reqly --remove-certificate` says too: it would go on decrypting
    /// with it, and could trust it again once its key had gone.
    func remove() async -> String? {
        guard let session = app.session else { return nil }
        guard !isWorking else { return Self.busy }
        if case .linux = store, let open = await onOwnThread({ Self.otherBuildOpen() }) {
            return Self.openElsewhere(open)
        }
        isWorking = true
        changed()
        defer {
            isWorking = false
            changed()
        }
        var left: String?
        let wasKeyGone = isKeyGone
        var recorded: (der: [UInt8], name: String?)?
        if case .linux(let store) = store {
            recorded = await onOwnThread { store.recordedCertificate }
        }
        let name = recorded?.name ?? state?.certificateName
        if case .linux(let store) = store, wasKeyGone {
            left = await onOwnThread { () -> String? in
                do {
                    try store.removeWithoutKey()
                    return nil
                } catch CertificateStoreError.cancelled {
                    return nil
                } catch CertificateStoreError.failed(let reasons) {
                    return "Reqly couldn't remove its certificate. \(reasons)"
                } catch {
                    return "Reqly couldn't remove its certificate. \(Failure(error).reason)"
                }
            }
            state = await session.reloadHTTPS()
        } else {
            do {
                state = try await session.removeHTTPS()
            } catch {
                left = error.message
            }
        }
        if !hasCertificate {
            root = nil
        }
        await readPlaces()
        let isLeft = hasCertificate || isKeyGone
        if left == nil, isLeft {
            let trusting = places.filter { $0.status == .trusted || $0.status == .trustsOldCertificate }.map(\.name)
            let certificate = wasKeyGone ? "Reqly's old certificate" : "Reqly's certificate"
            left =
                trusting.isEmpty
                ? "You closed the password dialog, so Reqly kept its certificate."
                : "You closed the password dialog, so these still trust \(certificate): "
                    + trusting.joined(separator: "; ") + "."
        }
        // Once the rest has gone, what you imported in Chromium is all that's left, yours to delete.
        if !isLeft, case .linux(let store) = store, let der = recorded?.der {
            let copies = await onOwnThread { store.chromiumCopies(of: der) }
            left = copies.note(certificate: name, old: wasKeyGone)
        }
        return left
    }

    /// Has the session read the certificate again, then reads the places.
    private func reload() async {
        if let session = app.session {
            state = await session.reloadHTTPS()
        }
        await readPlaces()
    }

    // MARK: - The hosts

    /// Adds a host or a wildcard to the list, switched on, or says why it can't, in the session's
    /// words.
    func addHost(_ text: String) async -> String? {
        guard let session = app.session else { return nil }
        do {
            apply(try await session.addDecryptedHost(text))
            return nil
        } catch {
            return error.message
        }
    }

    func removeHost(_ pattern: HostPattern) async {
        await change { session throws(Problem) in try await session.removeDecryptedHosts([pattern]) }
    }

    func setDecrypts(_ isOn: Bool, _ pattern: HostPattern) async {
        await change { session throws(Problem) in try await session.setHostDecrypted(pattern, isOn: isOn) }
    }

    /// Decrypts a host from now on, or stops, as a request's menu and the details ask: its own
    /// entry switched on or off, or added so.
    func setDecrypts(_ isOn: Bool, host: String) async {
        await change { session throws(Problem) in
            isOn ? try await session.decryptHost(host) : try await session.stopDecryptingHost(host)
        }
    }

    func setDecryptsEveryHost(_ isOn: Bool) async {
        await change { session throws(Problem) in try await session.setDecryptsEveryHost(isOn) }
    }

    /// Whether Reqly decrypts `host` now, as the list says, or `nil` when the session decrypts
    /// nothing, as a saved one doesn't.
    func decrypts(_ host: String) -> Bool? {
        state?.hosts.decrypts(host)
    }

    private func change(_ body: (SessionHost) async throws(Problem) -> HTTPSState) async {
        guard let session = app.session else { return }
        do {
            apply(try await body(session))
        } catch {
            AppLog.write("couldn't change the hosts to decrypt: \(error.message)")
        }
    }

    /// Shows the session's new list, and saves it in your settings, as Windows keeps it.
    private func apply(_ new: HTTPSState) {
        state = new
        changed()
        do {
            try app.changeSettings { $0.decryptedHosts = new.hosts }
        } catch {
            AppLog.write("couldn't save the hosts to decrypt: \(error.localizedDescription)")
        }
    }
}

/// Why the certificate couldn't be made, read or kept, in words.
private struct Failure: Error {
    var reason: String

    init(_ error: any Error) {
        reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
