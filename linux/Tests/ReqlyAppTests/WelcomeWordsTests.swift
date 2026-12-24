import CoreInterface
import Foundation
import Testing

@testable import ReqlyApp

@Suite struct WelcomeWordsTests {
    /// The first step that isn't done is next, and the others wait, so any order works; once all
    /// are done, Get Started takes Skip for Now's place.
    @Test func pointsAtTheFirstStepNotDone() {
        var facts = WelcomeFacts(https: .notSetUp)
        #expect(WelcomeWords.next(facts) == .capture)
        #expect(WelcomeWords.steps(facts).map(\.progress) == [.next, .later, .later])
        #expect(WelcomeWords.finish(facts) == "Skip for Now")
        // HTTPS set up before capturing: capturing is still next.
        facts.https = .trusted
        #expect(WelcomeWords.steps(facts).map(\.progress) == [.next, .done, .later])
        facts.capture = .capturing
        #expect(WelcomeWords.steps(facts).map(\.progress) == [.done, .done, .next])
        facts.hostsOn = 1
        #expect(WelcomeWords.next(facts) == nil)
        #expect(WelcomeWords.steps(facts).map(\.progress) == [.done, .done, .done])
        #expect(WelcomeWords.finish(facts) == "Get Started")
    }

    /// Capturing's step: its line, as this copy sets your proxy or not, and its button, spinner,
    /// failure or word.
    @Test func wordsCapturing() {
        var facts = WelcomeFacts(port: 9191, https: .notSetUp)
        var step = WelcomeWords.step(.capture, facts)
        #expect(step.title == "Capture your computer's traffic")
        #expect(
            step.detail
                == "While capturing, Reqly is your computer's proxy. Your proxy settings come back when you stop.")
        #expect(step.action == .button("Start Capturing"))
        #expect(
            step.spoken
                == "Step 1, next: Capture your computer's traffic. While capturing, Reqly is your computer's proxy. "
                + "Your proxy settings come back when you stop.")
        facts.changesDesktopProxy = false
        #expect(
            WelcomeWords.step(.capture, facts).detail
                == "This copy of Reqly captures the apps you point at 127.0.0.1, port 9191.")
        facts.capture = .starting
        #expect(WelcomeWords.step(.capture, facts).action == .working("Starting"))
        facts.capture = .stopping
        #expect(WelcomeWords.step(.capture, facts).action == .working("Stopping"))
        facts.capture = .stopped
        facts.isSessionOpen = false
        facts.isOpening = true
        #expect(WelcomeWords.step(.capture, facts).action == .working("Starting"))
        facts.isOpening = false
        facts.isSessionOpen = true
        facts.captureProblem = "Reqly couldn't start capturing. Another app already uses port 9191."
        step = WelcomeWords.step(.capture, facts)
        #expect(step.action == .button("Try Again"))
        #expect(step.spoken.hasSuffix("port 9191. Reqly couldn't start capturing. Another app already uses port 9191."))
        facts.capture = .capturing
        step = WelcomeWords.step(.capture, facts)
        #expect(step.action == .tag("Capturing") && step.progress == .done)
        #expect(step.spoken.hasPrefix("Step 1, done: Capture your computer's traffic."))
    }

    /// HTTPS's step: Set Up HTTPS… until a place trusts the certificate, a spinner while it's
    /// read or set up, and why it couldn't be read.
    @Test func wordsHTTPS() {
        var facts = WelcomeFacts(capture: .capturing)
        #expect(WelcomeWords.step(.https, facts).action == .working("Checking"))
        facts.https = .notTrusted
        var step = WelcomeWords.step(.https, facts)
        #expect(step.title == "Set up HTTPS" && step.action == .button("Set Up HTTPS…") && step.progress == .next)
        #expect(
            step.detail
                == "To read HTTPS traffic, your computer needs to trust a certificate that Reqly creates just for "
                + "you. It never leaves this computer.")
        facts.isHTTPSWorking = true
        #expect(WelcomeWords.step(.https, facts).action == .working("Checking"))
        facts.isHTTPSWorking = false
        facts.https = .notSetUp
        facts.httpsProblem = "You didn't unlock your keyring."
        step = WelcomeWords.step(.https, facts)
        #expect(step.problem == "You didn't unlock your keyring." && step.action == .button("Set Up HTTPS…"))
        facts.https = .trusted
        step = WelcomeWords.step(.https, facts)
        #expect(step.action == .tag("Installed") && step.problem == nil && step.progress == .done)
    }

    /// The hosts' step waits for HTTPS, then offers Choose Hosts…, then says how many.
    @Test func wordsTheHosts() {
        var facts = WelcomeFacts(capture: .capturing, https: .notTrusted)
        var step = WelcomeWords.step(.hosts, facts)
        #expect(step.title == "Choose hosts to decrypt" && step.action == .none && step.progress == .later)
        #expect(step.detail == "Decrypt only the hosts you care about. Everything else stays encrypted.")
        facts.https = .trusted
        step = WelcomeWords.step(.hosts, facts)
        #expect(step.action == .button("Choose Hosts…") && step.progress == .next)
        #expect(step.spoken.hasPrefix("Step 3, next: Choose hosts to decrypt."))
        facts.hostsOn = 1
        #expect(WelcomeWords.step(.hosts, facts).action == .link("1 host"))
        facts.hostsOn = 1_200
        #expect(WelcomeWords.hostCount(facts, locale: Locale(identifier: "en_US")) == "1,200 hosts")
        facts.decryptsEveryHost = true
        #expect(WelcomeWords.step(.hosts, facts).action == .link("All hosts"))
    }

    /// A live session that couldn't open: step 1 says why, with no button and no spinner, and
    /// step 2 offers nothing, as both need the session; Skip for Now closes Welcome.
    @Test func wordsASessionThatCouldNotOpen() {
        let problem = "Reqly couldn't make the folder for its sessions, /tmp/blocker/Sessions."
        let facts = WelcomeFacts(captureProblem: problem, isSessionOpen: false, isOpening: false)
        let capture = WelcomeWords.step(.capture, facts)
        #expect(capture.action == .none && capture.problem == problem && capture.progress == .next)
        #expect(capture.spoken.hasSuffix(" " + problem))
        let https = WelcomeWords.step(.https, facts)
        #expect(https.action == .none && https.problem == nil && https.progress == .later)
        #expect(WelcomeWords.step(.hosts, facts).action == .none)
        #expect(WelcomeWords.finish(facts) == "Skip for Now")
    }

    /// Up and Down go to the step before or after, and Home, End, Page Up and Page Down to the
    /// first or last, but no further than the first or last step, where GtkListBox stays.
    @Test func movesAmongTheSteps() {
        #expect(WelcomeKeys.step(.next, from: 0, of: 3) == 1)
        #expect(WelcomeKeys.step(.next, from: 1, of: 3) == 2)
        #expect(WelcomeKeys.step(.previous, from: 2, of: 3) == 1)
        #expect(WelcomeKeys.step(.previous, from: 0, of: 3) == 0)
        #expect(WelcomeKeys.step(.next, from: 2, of: 3) == 2)
        #expect(WelcomeKeys.step(.first, from: 2, of: 3) == 0)
        #expect(WelcomeKeys.step(.last, from: 0, of: 3) == 2)
        #expect(WelcomeKeys.step(.first, from: 0, of: 3) == 0)
        #expect(WelcomeKeys.step(.last, from: 2, of: 3) == 2)
    }
}
