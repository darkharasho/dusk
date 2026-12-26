import Foundation
import Testing

@testable import DuskKit

/// When the grid may pair with a machine on its own, and when it may not.
///
/// # The failure these are about
///
/// A Windows host ended up listing this phone's one certificate **five
/// times**, and Sunshine answers 401 to a certificate that matches more
/// than one entry — so the phone was locked out of a machine it had paired
/// with perfectly well, and `/cancel` was refused with the same 401, which
/// is how a session came to be left open.
///
/// The path was: open a stream; while the host is busy with `/launch` its
/// HTTPS port answers nobody; the merged probe reports `.unknown`; the
/// grid, still polling under the stream, reads "not paired" into that and
/// pairs again. A PIN pairing appends an entry. Round and round.
///
/// Every test below is one link in that chain.
@Suite("Pairing without being asked")
@MainActor
struct AutomaticPairingTests {

    private func mine(
        pairing: DuskKit.Host.Pairing = .notPaired, pairedBefore: Bool = false,
        online: Bool = true
    ) -> Machine {
        var machine = Machine(
            address: "10.0.0.5", uniqueID: "AAAA", name: "Workshop PC",
            reachability: online ? .online(rttMs: 4) : .offline(why: "no route"),
            pairing: pairing, activity: .idle, details: nil)
        machine.machineID = "m-workshop"
        machine.mine = true
        machine.pairedBefore = pairedBefore
        return machine
    }

    // ------------------------------------------------- the host's own word

    @Test("A machine that says it is not paired is paired with")
    func notPairedIsDue() {
        #expect(HostRegistry.due([mine()], attempts: [:], at: Date()).count == 1)
    }

    @Test("A machine that did not say is left alone")
    func unknownIsNotAReasonToPair() {
        // The link in the chain: "unknown" is what a host busy with a
        // launch, a dropped probe and a machine mid-restart all look like.
        // None of them is an invitation.
        #expect(HostRegistry.due([mine(pairing: .unknown)], attempts: [:], at: Date()).isEmpty)
    }

    @Test("Paired, then unknown during a launch, gives no pairing at all")
    func theWholeChain() {
        // Exactly what happened. A machine that was paired, opened as a
        // stream, and whose HTTPS port then went quiet.
        var machine = mine(pairing: .paired, pairedBefore: true)
        var attempts: [String: HostRegistry.PairingAttempt] = [:]
        #expect(HostRegistry.due([machine], attempts: attempts, at: Date()).isEmpty)

        // /launch starts. The host stops answering TLS, so the merged probe
        // reports that it did not say.
        machine.pairing = DuskKit.Host.Pairing.unknown
        #expect(HostRegistry.due([machine], attempts: attempts, at: Date()).isEmpty)

        // And it stays empty however many sweeps go by, which is the part
        // that used to append an entry every time.
        for _ in 0..<5 {
            let due = HostRegistry.due([machine], attempts: attempts, at: Date())
            #expect(due.isEmpty)
            for m in due { attempts[m.uniqueID!] = .done(at: Date(), byPin: true) }
        }
        #expect(attempts.isEmpty)
    }

    // ------------------------------------------------- what we remember

    @Test("A machine this device has paired with before is never paired with on its own")
    func pairedBeforeNeedsTheButton() {
        // A 401 from one of these may *be* the duplicate problem, and
        // pairing again is what makes it worse. The person decides.
        let machine = mine(pairing: .notPaired, pairedBefore: true)
        #expect(HostRegistry.due([machine], attempts: [:], at: Date()).isEmpty)
        // Not even after the usual waits.
        let later = Date().addingTimeInterval(HostRegistry.askForPinAgainAfter + 60)
        #expect(
            HostRegistry.due([machine], attempts: ["AAAA": .failed(at: Date())], at: later)
                .isEmpty)
        #expect(
            HostRegistry.due([machine], attempts: ["AAAA": .usePin(at: Date())], at: later)
                .isEmpty)
    }

    @Test("A machine never paired with before still pairs quietly")
    func theQuietPathStillWorks() {
        // The whole point of signing in. Making this harder would be a
        // worse bug than the one being fixed.
        let machine = mine(pairing: .notPaired, pairedBefore: false)
        #expect(HostRegistry.due([machine], attempts: [:], at: Date()).count == 1)
        let later = Date().addingTimeInterval(HostRegistry.retryAfter + 1)
        #expect(
            HostRegistry.due([machine], attempts: ["AAAA": .failed(at: Date())], at: later)
                .count == 1)
    }

    // ------------------------------- a certificate taken and then lost

    @Test("A certificate the host took and lost gets one PIN attempt, once")
    func oneFollowUpAndNoMore() {
        // Real hosts do this: they record a certificate, say they did, and
        // come back without it. The way through is one attempt with a PIN.
        // `pairedBefore` is true by then — the pairing was remembered — so
        // this is the one case that is allowed past that rule.
        let machine = mine(pairing: .notPaired, pairedBefore: true)
        let taken = Date()
        let afterRestart = taken.addingTimeInterval(Machine.finishingWindow + 1)

        #expect(
            HostRegistry.due(
                [machine], attempts: ["AAAA": .done(at: taken, byPin: false)], at: taken
            ).isEmpty, "not while the host still has time to come back with it")
        #expect(
            HostRegistry.due(
                [machine], attempts: ["AAAA": .done(at: taken, byPin: false)], at: afterRestart
            ).count == 1, "once it has had its chance and still says no")

        // And that was the one. Each PIN pairing appends an entry, and
        // entries are what the host chokes on.
        let muchLater = taken.addingTimeInterval(HostRegistry.askForPinAgainAfter * 10)
        #expect(
            HostRegistry.due(
                [machine], attempts: ["AAAA": .done(at: taken, byPin: true)], at: muchLater
            ).isEmpty)
    }

    @Test("After a relaunch there is no follow-up to make")
    func noFollowUpAcrossARelaunch() {
        // `pairings` lives in memory. After a relaunch the record of a
        // certificate going in is gone, and all that is left is a machine
        // this device has paired with before — which waits for the button.
        let machine = mine(pairing: .notPaired, pairedBefore: true)
        #expect(HostRegistry.due([machine], attempts: [:], at: Date()).isEmpty)
    }

    @Test("Permission and timing are different questions")
    func permissionIsNotTiming() {
        // `shouldTry` says "not yet"; this says "not without being asked".
        #expect(HostRegistry.allowedAutomatically(nil, pairedBefore: false))
        #expect(!HostRegistry.allowedAutomatically(nil, pairedBefore: true))
        #expect(
            HostRegistry.allowedAutomatically(
                .done(at: Date(), byPin: false), pairedBefore: true))
        #expect(
            !HostRegistry.allowedAutomatically(
                .done(at: Date(), byPin: true), pairedBefore: true))
    }

    // --------------------------------------------- two rows, one machine

    @Test("Two addresses for one machine are one pairing, not two")
    func oneMachineOnePairing() {
        // Before the fold, a machine reachable two ways is two rows with
        // the same id. Both are due; the second has to join the first
        // rather than start a second handshake — which on a host means a
        // second entry.
        var first = mine()
        var second = Machine(
            address: "10.0.0.6", uniqueID: "AAAA", name: "Workshop PC",
            reachability: .online(rttMs: 9), pairing: .notPaired, activity: .idle,
            details: nil)
        second.mine = true
        let due = HostRegistry.due([first, second], attempts: [:], at: Date())
        #expect(due.count == 2, "both rows are due; the lock is what makes it one attempt")

        let registry = HostRegistry(identity: nil, known: nil, account: nil)
        #expect(registry.claimForPinPairing(uniqueID: "AAAA"))
        #expect(
            !registry.claimForPinPairing(uniqueID: "AAAA"),
            "a second claim on the same machine must not get through")
        registry.releasePinPairing(uniqueID: "AAAA", paired: false)
        #expect(registry.claimForPinPairing(uniqueID: "AAAA"))

        // A machine with no id yet cannot be locked and cannot be paired
        // with either — `due` skips it.
        first.uniqueID = nil
        #expect(HostRegistry.due([first], attempts: [:], at: Date()).isEmpty)
    }

    // ------------------------------------------------------- suspension

    @Test("A grid under a stream asks nothing and pairs with nothing")
    func suspended() async {
        let registry = HostRegistry(identity: nil, known: nil, account: nil)
        registry.add(address: "10.0.0.5")
        #expect(!registry.isSuspended)
        registry.suspend()
        #expect(registry.isSuspended)
        // Resuming sweeps once rather than waiting for the next tick: a
        // grid of cards saying "Checking", because every one was probed
        // while the host was mid-launch, reads as broken.
        await registry.resume()
        #expect(!registry.isSuspended)
        // And resuming one that was never suspended does nothing.
        await registry.resume()
        #expect(!registry.isSuspended)
    }

    @Test("A machine that will not answer is not paired with on a press")
    func pairNowRefusesAnUnknown() async {
        // `pairNow` probes first, and a host that does not say is a host
        // that does not get a certificate. With no identity there is
        // nothing to pair with at all, which is the same answer.
        let registry = HostRegistry(identity: nil, known: nil, account: nil)
        #expect(await registry.pairNow(mine(pairing: .unknown)) == false)
        // The words it would show say what to do, and name nothing secret.
        #expect(HostRegistry.notAnswering.contains("not answering"))
        #expect(HostRegistry.notAnswering.hasSuffix("."))
    }
}
