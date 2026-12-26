import Foundation

/// A machine as a card would show it.
///
/// One per *machine*, not per address: a host reachable over Wi-Fi and a VPN
/// advertises twice, and two cards for one tower is the bug this type exists
/// to prevent. `uniqueID` is Sunshine's own key and is what collapses them.
public struct Machine: Identifiable, Sendable, Equatable {
    /// Sunshine's `uniqueid` once the host has answered; until then the
    /// address, so a machine still has a stable identity while it is being
    /// probed for the first time.
    public var id: String { uniqueID ?? address }

    public let address: String
    public var uniqueID: String?
    /// What the machine calls itself, preferring what it said over what
    /// Bonjour advertised — Bonjour names are frequently stale.
    public var name: String
    public var reachability: Reachability
    public var pairing: Host.Pairing
    public var activity: Host.Activity
    public var details: Host.Details?
    /// Whether this device has paired with this machine before.
    ///
    /// Read from the stored list once the machine has said who it is, which
    /// is why it cannot precede the *first* probe: the key is Sunshine's
    /// `uniqueid` and that only arrives with an answer. What it saves is the
    /// TLS round trip — a plain probe reports pairing as `unknown`, and a
    /// grid that showed every machine as unpaired until the TLS probe landed
    /// would read as broken.
    ///
    /// Deliberately *not* folded into `pairing`. Only the host can say
    /// whether it still trusts this certificate, and it may have forgotten
    /// it; this is what the device remembers, which is a different claim.
    public var pairedBefore: Bool = false

    /// This machine's id on its own account, once it has been asked.
    ///
    /// The join between the account's machine list, which is keyed by id,
    /// and what is advertising on this network. A name will not join them: a
    /// Mac can be one thing on the account and another over Bonjour.
    public var machineID: String?
    /// On the owner's account, so it pairs with no PIN.
    ///
    /// Decided again from the list on every sweep rather than kept from the
    /// one answer: at launch a machine can say who it is before the list has
    /// been read, and a machine filed under "other" because of that timing
    /// would stay there until the app was relaunched.
    public var mine: Bool = false
    /// A pairing with no PIN is under way. Quiet by design — nobody has to
    /// do anything, and the card says so rather than offering a button.
    public var isPairing: Bool = false
    /// Why the last attempt to pair with it quietly did not work, in plain
    /// words and with nothing secret in them.
    ///
    /// Kept and shown on the card, quietly: without it the only symptom of
    /// a machine that will not pair is a PIN turning up, and the reason
    /// lives in a log nobody on a phone can read. A screenshot should be
    /// enough to tell a host that cannot find its own certificate from one
    /// that is not on the account.
    public var problem: String?

    /// Which entry on the account published this address, if it came from
    /// there rather than from discovery.
    ///
    /// A hint and nothing more: an address a machine published is a claim
    /// about where it answers, not proof of whose it is. ``mine`` still
    /// comes from the machine's own answer to "which one are you", because
    /// anything else would let a published address speak for a machine.
    public var publishedBy: String?

    /// Which Bonjour service this address was resolved from.
    ///
    /// One service resolves to as many addresses as the machine has
    /// interfaces, and the ones that do not answer from here are still the
    /// same machine. Without this they are cards of their own for ever: a
    /// card that never answers never gets a `uniqueID`, so nothing folds it
    /// away, and the grid shows a dead twin beside a live machine.
    public var foundBy: String?

    /// It answers a stream probe but its Dusk does not.
    ///
    /// Not a fault and not `mine`: a machine with Dusk closed, or too old
    /// for the question. What it means for a person is one sentence — open
    /// Dusk there — and nothing can be paired without a PIN until they do.
    public var duskSilent: Bool = false

    /// The host took this pairing and has not yet started answering as
    /// paired, which takes a restart.
    ///
    /// Kept as a time rather than a flag so it cannot be a card that says
    /// "Finishing pairing" for ever when a host never comes back.
    public var acceptedAt: Date?

    /// How long a host that accepted a pairing is given to start answering
    /// as paired.
    ///
    /// It has to restart its hosting to load the new certificate, and that
    /// is slow and occasionally does not happen at all. For that long the
    /// card says so and offers no button — pressing one would start a
    /// second pairing over the top of the one being loaded — and after it,
    /// Pair comes back rather than leaving someone with a card that says
    /// "Finishing" for ever.
    public static let finishingWindow: TimeInterval = 120

    /// Whether the host's acceptance is still worth waiting on.
    public func finishing(at now: Date = Date()) -> Bool {
        guard pairing != .paired, let acceptedAt else { return false }
        return now.timeIntervalSince(acceptedAt) < Machine.finishingWindow
    }

    public enum Reachability: Sendable, Equatable {
        case online(rttMs: UInt32)
        case offline(why: String)
        /// Found, not yet asked.
        case unknown
    }

    public var isOnline: Bool {
        if case .online = reachability { return true }
        return false
    }
}

/// Everything the grid shows, kept current.
///
/// Browses for hosts, resolves each to an address, and probes it — over TLS
/// when there is an identity, which is the only way to know whether a host
/// is paired.
///
/// `@MainActor` because this is view state: SwiftUI observes `machines`, and
/// anything mutating it from elsewhere is a data race the compiler should
/// catch. The blocking work happens inside `Dusk`, which is its own actor.
@MainActor
@Observable
public final class HostRegistry {
    public private(set) var machines: [Machine] = []
    /// True while a browse is in flight and nothing has answered yet, so the
    /// view can say "looking" rather than "no machines".
    public private(set) var isSearching = false

    private let dusk: Dusk
    private let browser: HostBrowser
    private let identity: Identity?
    private let known: PairedHosts?
    private let account: Account?
    private var pollTask: Task<Void, Never>?
    /// The sweep in flight, so the next one queues behind it.
    private var sweepTask: Task<Void, Never>?

    /// Whether the grid is to leave the network alone entirely.
    ///
    /// Set while a stream screen is up — connecting and waking included.
    /// Two reasons, and the second is the one that cost something. A host
    /// busy with `/launch` stops answering its HTTPS port, so every probe
    /// underneath a stream comes back `.unknown` and every card goes to
    /// "Checking" for no reason. And the grid used to read that `.unknown`
    /// as a reason to pair again, which is how one certificate came to be
    /// listed five times on a host. ``due(_:attempts:at:)`` no longer does
    /// that — and there is still nothing for a grid nobody can see to be
    /// asking a machine that is mid-launch.
    public private(set) var isSuspended = false

    /// When each address was last asked which machine it is, so a host with
    /// no Dusk is not asked again every two seconds for an answer it does
    /// not have.
    private var askedWhoTheyAre: [String: Date] = [:]
    /// How a pairing with no PIN went, by machine, so one that will not
    /// happen is not attempted on every sweep. The whole point of pairing
    /// without a PIN is that nobody notices; a loop of refusals against a
    /// machine on someone else's account is the opposite.
    private var pairings: [String: PairingAttempt] = [:]
    /// Addresses folded into another card, by the machine they folded into.
    ///
    /// Without this the account's list puts them straight back on the next
    /// sweep, as a fresh card saying "Checking", and the grid flickers one
    /// in every two seconds for every machine reachable two ways.
    private var folded: [String: String] = [:]

    enum PairingAttempt: Equatable {
        case trying
        /// The host said it took it. Usually the end of it, and not always:
        /// a host can record a certificate and restart without it. One that
        /// still answers "not paired" once it has had time to restart is
        /// tried again, the second time by PIN.
        case done(at: Date, byPin: Bool)
        /// It would not pair without a PIN this time. The card offers the PIN,
        /// and it is asked again much later: the bridge says the same thing
        /// for a dropped connection, a host still reading the account's list
        /// and a host with no Dusk, and the first two pass on their own.
        case usePin(at: Date)
        /// Something went wrong that might not next time — the host went
        /// away mid-exchange. Tried again once it is this old.
        case failed(at: Date)
    }

    /// How long a pairing that failed for a reason that may pass is left
    /// alone. Long enough that a host rebooting is not hammered, short
    /// enough that someone watching the grid sees it pair.
    static let retryAfter: TimeInterval = 60
    /// How long one that asked for a PIN is left alone. Only machines on the
    /// owner's own account get here, so this is never a stranger's machine
    /// being pestered, and at this pace it is not a loop either.
    static let askForPinAgainAfter: TimeInterval = 5 * 60
    /// How long before a machine that would not say which one it is gets
    /// asked again.
    static let askAgainAfter: TimeInterval = 60


    /// `identity` nil means plain probes only: hosts will report their
    /// pairing as `.unknown`, because Sunshine tells everyone the same thing
    /// over plain HTTP.
    /// `account` nil means every pairing needs a PIN, which is what a
    /// device that is not signed in gets.
    public init(
        dusk: Dusk = Dusk(),
        browser: HostBrowser = HostBrowser(),
        identity: Identity?,
        known: PairedHosts? = nil,
        account: Account? = nil
    ) {
        self.dusk = dusk
        self.browser = browser
        self.identity = identity
        self.known = known
        self.account = account
    }

    /// The owner's machines, and then everything else on this network.
    ///
    /// Two lists rather than one flag, because that is how they are shown:
    /// yours first, and the rest under a heading of their own. Grouping only
    /// once something is known to be yours — signed out, or before the list
    /// has been read, Dusk cannot tell whose is whose, and a "Your machines"
    /// heading over an empty list with your machines below it would be a lie.
    public var mine: [Machine] { visible.filter(\.mine) }
    public var others: [Machine] { visible.filter { !$0.mine } }

    /// The cards worth showing, which is not every address Dusk knows.
    public var visible: [Machine] { Self.visible(machines) }

    /// Which cards to show, given everything known.
    ///
    /// A machine turns up at as many addresses as it has ways in: two
    /// interfaces on one network, an IPv6 address beside an IPv4 one, and
    /// whatever it published to the account. Each of those is a row in
    /// `machines`, and only one of them is a machine.
    ///
    /// Three rules, in order:
    ///
    /// 1. **Fold what is provably one machine.** Two cards with the same
    ///    `uniqueID` are one host saying so itself. Folded here rather than
    ///    only in ``collapseDuplicates`` because the page reads this every
    ///    two seconds, including in the middle of a sweep — and a sweep
    ///    applies each answer as it arrives, so for a moment two addresses
    ///    for one machine are both freshly online. Folding only after the
    ///    sweep let that moment reach the screen.
    /// 2. **Hide a dead twin.** A card that is not answering, whose machine
    ///    plainly is answering somewhere else, is an address that does not
    ///    reach it from here. "Somewhere else" is judged by anything that
    ///    ties the two together: the Bonjour service they were both
    ///    resolved from, the machine id each said, or the account entry
    ///    that published them.
    /// 3. **One card for a machine that is off.** If nothing of it answers
    ///    anywhere, it is one switched-off machine rather than four.
    ///
    /// Pure, so all of that can be tested without a network and without a
    /// machine that is deliberately unreachable.
    static func visible(_ machines: [Machine]) -> [Machine] {
        let folded = foldByMachine(machines)
        // What is answering, by every name the rest of the list might know
        // it under.
        var answering = Set<String>()
        for machine in folded where machine.isOnline {
            answering.formUnion(names(of: machine))
        }
        var shown = Set<String>()
        return folded.filter { machine in
            if machine.isOnline { return true }
            // Every name this card goes by. If the machine behind any of
            // them is up, this address is simply not the way to it.
            let keys = names(of: machine)
            if keys.contains(where: answering.contains) { return false }
            // Nothing of it answers anywhere, so it gets one card. Keyed on
            // whatever ties its addresses together; an address with nothing
            // in common with anything is its own machine as far as anyone
            // here can tell.
            guard let key = keys.first else { return true }
            return shown.insert(key).inserted
        }
    }

    /// Every name a card might be recognised by elsewhere in the list.
    ///
    /// `machineID` and `publishedBy` share a namespace deliberately: both
    /// are the machine's id on the account, one as the machine said it and
    /// one as the account's list said it, and a card that answers under the
    /// first is exactly the machine the second is about.
    private static func names(of machine: Machine) -> [String] {
        var keys: [String] = []
        if let id = machine.uniqueID { keys.append("u:" + id) }
        if let id = machine.machineID ?? machine.publishedBy { keys.append("m:" + id) }
        if let service = machine.foundBy { keys.append("s:" + service) }
        return keys
    }

    /// Fold cards that carry the same `uniqueID`, keeping the fastest.
    ///
    /// The order of the rest is left alone: a grid that reshuffles itself
    /// every two seconds is harder to use than one with a stale row.
    private static func foldByMachine(_ machines: [Machine]) -> [Machine] {
        var best: [String: Machine] = [:]
        var order: [String?] = []
        var loose: [Machine] = []
        for machine in machines {
            guard let key = machine.uniqueID else {
                loose.append(machine)
                order.append(nil)
                continue
            }
            if let existing = best[key] {
                let kept = faster(existing, machine)
                let dropped = kept.address == existing.address ? machine : existing
                best[key] = carrying(dropped, into: kept)
            } else {
                best[key] = machine
                order.append(key)
            }
        }
        var next = 0
        return order.compactMap { key in
            guard let key else {
                defer { next += 1 }
                return loose[next]
            }
            return best[key]
        }
    }

    /// Which addresses to ask on this sweep.
    ///
    /// Not the same as which cards to show. A probe that goes nowhere costs
    /// a second and a half, so an address that does not reach a machine from
    /// here is left alone while that machine answers at another. But while it
    /// answers *nowhere*, every address it published has to be tried: away
    /// from home the first may be a LAN address that is dead here and the
    /// second the VPN one that works, and asking only the one on the card
    /// would never find it.
    ///
    /// Only the machine's own word counts as answering. Some other machine
    /// at a published address, on some other network, must not stop the
    /// rest from being tried.
    static func worthProbing(_ machines: [Machine]) -> [Machine] {
        let answering = Set(machines.filter(\.isOnline).compactMap(\.machineID))
        return machines.filter { machine in
            guard let claim = machine.publishedBy, !machine.isOnline else { return true }
            return !answering.contains(claim)
        }
    }

    /// Browse, and keep probing whatever is found until cancelled.
    public func start(every interval: Duration = .seconds(5)) {
        guard pollTask == nil else { return }
        isSearching = true

        pollTask = Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.watchForHosts() }
                group.addTask { await self.pollForever(every: interval) }
            }
        }
    }

    /// Stop probing and pairing until ``resume()``.
    ///
    /// Not ``stop()``: the browser keeps running, so a machine that appears
    /// while a stream is up is still on the grid when it comes back.
    public func suspend() {
        isSuspended = true
    }

    /// Start again, and ask every machine once straight away.
    ///
    /// The sweep now rather than in five seconds: coming back from a stream
    /// to a grid of cards saying "Checking" — because every one of them was
    /// probed while the host was busy — is a grid that reads as broken.
    public func resume() async {
        guard isSuspended else { return }
        isSuspended = false
        await sweep()
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
        sweepTask?.cancel()
        sweepTask = nil
        Task { await browser.stop() }
    }

    /// Add a machine by address, for a host mDNS cannot reach.
    ///
    /// Multicast rarely survives a VPN hop, so this is a peer of discovery
    /// rather than a fallback — the same conclusion the desktop reached.
    public func add(
        address: String, name: String? = nil, publishedBy: String? = nil,
        foundBy: String? = nil
    ) {
        guard !machines.contains(where: { $0.address == address }) else { return }
        var machine = Machine(
            address: address, uniqueID: nil, name: name ?? address,
            reachability: .unknown, pairing: .unknown, activity: .unknown, details: nil)
        machine.publishedBy = publishedBy
        machine.foundBy = foundBy
        machines.append(machine)
    }

    // ------------------------------------------------------------ browsing

    private func watchForHosts() async {
        for await found in await browser.hosts() {
            for host in found {
                guard let address = await browser.resolve(host) else { continue }
                // Resolve gives an address; the probe gives the real name, so
                // Bonjour's is only a placeholder until the host answers.
                //
                // The service is remembered because one of them resolves to
                // every interface a machine has, and the addresses that do
                // not answer from here are the same machine, not new ones.
                add(address: address, name: host.name, foundBy: host.name)
            }
            if !found.isEmpty { isSearching = false }
        }
    }

    // ------------------------------------------------------------- probing

    private func pollForever(every interval: Duration) async {
        while !Task.isCancelled {
            await sweep()
            try? await Task.sleep(for: interval)
        }
    }

    /// One pass over everything, and never two at once.
    ///
    /// Queued behind whatever is already running rather than skipped: a
    /// pull to refresh has to be a sweep that really happened, or the
    /// spinner stops on the strength of somebody else's work. Two at once
    /// would probe every address twice and race over the same cards.
    private func sweep(force: Bool = false) async {
        let previous = sweepTask
        let task = Task { [weak self] in
            await previous?.value
            await self?.runSweep(force: force)
        }
        sweepTask = task
        await task.value
    }

    /// Probing and the account, which is what a refresh is waiting for.
    ///
    /// Pairing is deliberately not in here. One attempt can take a minute
    /// and a half against a host that has gone quiet mid-handshake, and
    /// inside the sweep that is a minute and a half in which no machine is
    /// probed, no card changes and a pull's spinner sits there. It is
    /// started from here and left to run on its own.
    private func runSweep(force: Bool) async {
        guard !Task.isCancelled, !isSuspended else { return }
        await probeAll()
        isSearching = false
        await followTheAccount(force: force)
        await askWhoTheyAre()
        startPairings()
    }

    /// Everything a pull to refresh should do, and then one real sweep.
    ///
    /// The account's list is read again whatever its age — the usual rate
    /// limit is right for a timer and wrong for someone who has just asked.
    /// Every machine is asked who it is again, and anything that failed or
    /// asked for a PIN is tried again now rather than in five minutes. A
    /// pairing already under way is left alone: starting a second one
    /// against the same host is how both end up failing.
    public func refreshNow() async {
        askedWhoTheyAre.removeAll()
        pairings = pairings.filter { _, attempt in
            switch attempt {
            case .trying, .done: return true
            case .failed, .usePin: return false
            }
        }
        for i in machines.indices { machines[i].problem = nil }
        await sweep(force: true)
    }

    // ------------------------------------------------------------ the account

    /// Take the account's machine list into the grid.
    ///
    /// Two things come of it: the addresses a machine published, which is
    /// how one reached over a VPN is found at all, and which cards are
    /// yours. The read itself is rate-limited inside ``Account``, so this
    /// can be called on every sweep.
    private func followTheAccount(force: Bool = false) async {
        guard let account else { return }
        let state = await account.refresh(force: force)
        guard state.isSignedIn else {
            // Signed out, nothing is claimed as yours. Not the same as a
            // list that has not been read yet, which leaves them as they are.
            for i in machines.indices { machines[i].mine = false }
            return
        }
        let ids = Set(state.machines.map(\.id))
        guard !ids.isEmpty else { return }
        claim(onAccount: ids)
        takeAddresses(from: state.machines)
    }

    /// Where your machines said they answer.
    ///
    /// Discovery is preferred — the LAN path is the faster one when both
    /// work — so these are only ever added, never put in front.
    ///
    /// Internal so a test can drive it: the rule that matters here is about
    /// what happens on the *second* sweep, and getting it wrong is not a
    /// crash but a flicker, which no test of a single pass would catch.
    func takeAddresses(from entries: [AccountMachine]) {
        let answering = Set(machines.filter(\.isOnline).compactMap(\.uniqueID))
        for entry in entries where !entry.client && !entry.thisMachine {
            for address in entry.addresses {
                // Folded into a card that is answering: putting it back
                // would add a "Checking" card that is folded away again two
                // seconds later, over and over. Once that machine stops
                // answering there, the address is worth trying again.
                if let into = folded[address] {
                    if answering.contains(into) { continue }
                    folded[address] = nil
                }
                add(address: address, name: entry.name, publishedBy: entry.id)
            }
        }
    }

    /// Mark the cards whose machine is on the account.
    ///
    /// Internal so a test can drive it with a list: the alternative is a
    /// fake GitHub for what is a set lookup per card.
    ///
    /// Only machines that have actually answered are touched. No id is
    /// "never said", which is not the same as "said it is not yours" — a
    /// card is left where it is until the machine can be asked.
    func claim(onAccount ids: Set<String>) {
        for i in machines.indices {
            if let machine = machines[i].machineID {
                machines[i].mine = ids.contains(machine)
            }
        }
    }

    /// Record what a machine answered when asked which one it is.
    ///
    /// Kept even when it says it has no account: "asked and has none" is a
    /// different state from "never answered", and only the first is a
    /// settled answer about whether the machine is yours.
    func said(machine: String?, at address: String, onAccount ids: Set<String> = []) {
        guard let i = index(of: address) else { return }
        machines[i].machineID = machine
        machines[i].mine = machine.map(ids.contains) ?? false
    }

    private func index(of address: String) -> Int? {
        machines.firstIndex { $0.address == address }
    }

    /// Whether a pairing with no PIN should be attempted, given how the last
    /// one went.
    ///
    /// A static rule rather than an inline condition because it is the rule
    /// that keeps a refusal from becoming a loop, and that is worth a test
    /// of its own rather than one that needs a host to refuse something.
    static func shouldTry(_ attempt: PairingAttempt?, at now: Date) -> Bool {
        switch attempt {
        case .none: return true
        case .failed(let at): return now.timeIntervalSince(at) >= retryAfter
        case .usePin(let at): return now.timeIntervalSince(at) >= askForPinAgainAfter
        case .done(let at, let byPin):
            // The other quiet way gets one go as soon as the first has had
            // its chance. After that it is no different from a refusal.
            return now.timeIntervalSince(at)
                >= (byPin ? askForPinAgainAfter : Machine.finishingWindow)
        case .trying: return false
        }
    }

    /// Whether to go straight to the PIN this time: the host took the
    /// certificate and it did not stick, so sending it again would only be
    /// taken, and lost, again.
    static func skipsCertificate(after attempt: PairingAttempt?) -> Bool {
        if case .done = attempt { return true }
        return false
    }

    /// Ask each machine which one it is, so the account's list can be
    /// matched against it.
    ///
    /// Only machines that answered a probe, only those with no id yet, and
    /// not more often than ``askAgainAfter`` — a host with no Dusk never
    /// answers this, and asking it every two seconds would spend the whole
    /// sweep waiting for a timeout.
    private func askWhoTheyAre() async {
        let due = machines.filter { machine in
            guard machine.isOnline, machine.machineID == nil else { return false }
            guard let asked = askedWhoTheyAre[machine.address] else { return true }
            return Date().timeIntervalSince(asked) >= Self.askAgainAfter
        }
        guard !due.isEmpty else { return }
        let ids = await account?.machineIDs() ?? []

        await withTaskGroup(of: (String, MachineIdentity?).self) { group in
            for machine in due {
                askedWhoTheyAre[machine.address] = Date()
                group.addTask { [dusk, address = machine.address] in
                    (address, try? await dusk.identify(address))
                }
            }
            for await (address, identity) in group {
                guard let identity else {
                    // It streams, and its Dusk said nothing: closed, or too
                    // old for the question. Not a fault and not an error on
                    // the card — one sentence about what to do about it.
                    if let i = index(of: address) { machines[i].duskSilent = true }
                    continue
                }
                if let i = index(of: address) { machines[i].duskSilent = false }
                said(machine: identity.machine, at: address, onAccount: ids)
                // What it calls itself beats what Bonjour advertised, which
                // is frequently stale.
                if !identity.name.isEmpty, let i = index(of: address) {
                    machines[i].name = identity.name
                }
            }
        }
    }

    /// Which of these machines should be paired with now.
    ///
    /// # What this got wrong, and what it cost
    ///
    /// A Windows host ended up listing this phone's one certificate **five
    /// times**, and Sunshine answers 401 to a certificate that matches more
    /// than one entry — so the phone was locked out of a machine it had
    /// paired with perfectly well.
    ///
    /// This function is where that came from. It treated every pairing
    /// state other than `.paired` as a reason to pair, and that includes
    /// `.unknown`. While a host is busy with `/launch` its HTTPS port
    /// answers nobody, so the merged probe reports `.unknown` — and the
    /// grid, still polling underneath the stream, quietly paired again. A
    /// PIN pairing always *appends* an entry, so every round added one.
    ///
    /// Two rules now, and both are about not guessing:
    ///
    /// - **Only the host's own `.notPaired`.** `.unknown` is "it did not
    ///   say", which is what a busy host, a dropped probe and a machine
    ///   halfway through a restart all look like. None of them is an
    ///   invitation to pair.
    /// - **Never automatically with a machine this device has paired with
    ///   before.** A 401 from one of those may *be* the duplicate problem,
    ///   and pairing again is the thing that makes it worse. Those wait for
    ///   somebody to press the button.
    ///
    /// The one exception is a certificate the host took and lost, which is
    /// a real thing hosts do — see ``allowedAutomatically(_:pairedBefore:)``.
    static func due(
        _ machines: [Machine], attempts: [String: PairingAttempt], at now: Date
    ) -> [Machine] {
        machines.filter { machine in
            guard machine.mine, machine.isOnline,
                let id = machine.uniqueID, !id.isEmpty
            else { return false }
            // The host's own word, and nothing else.
            guard machine.pairing == .notPaired else { return false }
            guard allowedAutomatically(attempts[id], pairedBefore: machine.pairedBefore)
            else { return false }
            return shouldTry(attempts[id], at: now)
        }
    }

    /// Whether an automatic pairing may happen with this machine at all.
    ///
    /// Separate from ``shouldTry(_:at:)``, which is about *timing*. This is
    /// about permission, and the two answer different questions: one says
    /// "not yet", this one says "not without being asked".
    ///
    /// The exception is narrow on purpose. A host can take a certificate,
    /// say it took it, and come back without it — `pairings` records that as
    /// `.done(byPin: false)` — and the way through is one attempt with a
    /// PIN. That is allowed exactly once, and only in the run that watched
    /// the certificate go in: `pairings` lives in memory, so after a
    /// relaunch there is no such record and the machine waits for the
    /// button like any other.
    static func allowedAutomatically(_ attempt: PairingAttempt?, pairedBefore: Bool) -> Bool {
        if case .done(_, let byPin) = attempt {
            // One follow-up, by PIN. After that, never again on its own:
            // each PIN pairing appends an entry, and entries are what the
            // host chokes on.
            return !byPin
        }
        return !pairedBefore
    }

    /// Start pairing with the owner's own machines, without anyone pressing
    /// anything.
    ///
    /// One task per machine, running alongside each other and alongside the
    /// sweeps. One at a time *per machine*, because two handshakes with one
    /// host end with both failing; any number at once across machines,
    /// because a host that has gone quiet must not hold up the others.
    private func startPairings() {
        guard !isSuspended else { return }
        for machine in Self.due(machines, attempts: pairings, at: Date()) {
            guard let uniqueID = machine.uniqueID else { continue }
            startPairing(with: machine, uniqueID: uniqueID)
        }
    }

    /// The pairing in flight for each machine, so a second press joins the
    /// first attempt rather than starting another.
    private var pairingTasks: [String: Task<Bool, Never>] = [:]

    @discardableResult
    private func startPairing(with machine: Machine, uniqueID: String) -> Task<Bool, Never> {
        if let running = pairingTasks[uniqueID] { return running }
        let byPin = Self.skipsCertificate(after: pairings[uniqueID])
        pairings[uniqueID] = .trying
        setPairing(true, on: uniqueID)
        let task = Task { [weak self] in
            guard let self else { return false }
            let paired = await self.pair(machine, uniqueID: uniqueID, byPin: byPin)
            self.pairingTasks[uniqueID] = nil
            self.setPairing(false, on: uniqueID)
            // Straight back to the host rather than waiting for the next
            // sweep: it has just changed its mind about this device, and
            // the card should say so now and not in five seconds.
            await self.probeOne(machine.address)
            return paired
        }
        pairingTasks[uniqueID] = task
        return task
    }

    /// One attempt, with the bookkeeping that follows it either way.
    private func pair(_ machine: Machine, uniqueID: String, byPin: Bool) async -> Bool {
        guard let account, let identity else { return false }
        do {
            let paired = try await account.pairQuietly(
                address: machine.address, hostUniqueID: uniqueID, identity: identity,
                skipCertificate: byPin)
            // Recorded under the id the host filed it under, which is the
            // one it answers TLS probes about.
            try? known?.remember(
                uniqueID: paired.uniqueID, certPem: paired.serverCertPem, name: machine.name)
            pairings[uniqueID] = .done(at: Date(), byPin: byPin)
            if let i = machines.firstIndex(where: { $0.uniqueID == uniqueID }) {
                machines[i].pairedBefore = true
                machines[i].problem = nil
                // The host has taken it and has to restart its hosting
                // before it will answer as paired. Noted so the card can
                // say "Finishing pairing" rather than offer a button that
                // would start a second pairing over the top of this one.
                machines[i].acceptedAt = Date()
            }
            return true
        } catch DuskError.usePin(let why) {
            pairings[uniqueID] = .usePin(at: Date())
            note(why, on: uniqueID)
            return false
        } catch {
            pairings[uniqueID] = .failed(at: Date())
            note(Account.describe(error), on: uniqueID)
            return false
        }
    }

    /// Probe one address and fold, for when one card's state has changed
    /// and the others have not.
    private func probeOne(_ address: String) async {
        guard machines.contains(where: { $0.address == address }) else { return }
        let result: Result<Host, Error>
        do {
            if let identity {
                result = .success(try await dusk.probe(address, as: identity))
            } else {
                result = .success(try await dusk.probe(address))
            }
        } catch {
            result = .failure(error)
        }
        apply(result, to: address)
        collapseDuplicates()
    }

    /// Say on the card why it is still not paired.
    ///
    /// Quietly, and in whatever words the host used: "this machine couldn't
    /// find its own certificate" is the difference between a bug to fix and
    /// a machine to sign in on, and it cannot be told from a screenshot
    /// unless the card says it.
    private func note(_ problem: String, on uniqueID: String) {
        guard let i = machines.firstIndex(where: { $0.uniqueID == uniqueID }) else { return }
        machines[i].problem = problem
    }

    private func setPairing(_ pairing: Bool, on uniqueID: String) {
        guard let i = machines.firstIndex(where: { $0.uniqueID == uniqueID }) else { return }
        machines[i].isPairing = pairing
    }

    /// Try to pair with one of your own machines now, quietly.
    ///
    /// What the Pair button does on a card that is yours: the automatic way
    /// deserves one honest attempt before anyone is shown a PIN, and the
    /// grid's own timer may be minutes away from trying again. `false` means
    /// the PIN is the way in after all.
    @discardableResult
    public func pairNow(_ machine: Machine) async -> Bool {
        guard account != nil, identity != nil, machine.mine,
            let uniqueID = machine.uniqueID, !uniqueID.isEmpty
        else { return false }

        // A press while one is already running joins it rather than being
        // ignored: pressing a button and having nothing at all happen is
        // worse than waiting, and starting a second handshake with the same
        // host ends with both failing.
        if let running = pairingTasks[uniqueID] { return await running.value }

        // Ask the host before pairing with it, always. The card may be
        // seconds old — the page polls every two — and a pairing started
        // against a stale card is how one certificate came to be listed
        // five times on a Windows host.
        await probeOne(machine.address)
        guard let fresh = machines.first(where: { $0.uniqueID == uniqueID }) else { return false }

        switch fresh.pairing {
        case .paired:
            // Nothing to do, and doing it anyway would append an entry.
            return true
        case .unknown:
            // It did not say. A host mid-launch, mid-restart, or simply not
            // answering right now looks exactly like this, and pairing on a
            // guess is the whole of the bug this guards.
            note(Self.notAnswering, on: uniqueID)
            return false
        case .notPaired:
            break
        }

        // A certificate already taken and not yet loaded: the host is
        // restarting, and the attempt below would be a second one over the
        // top of it.
        if case .done = pairings[uniqueID], fresh.finishing() { return true }

        return await startPairing(with: fresh, uniqueID: uniqueID).value
    }

    /// What to say about a machine that would not answer when asked.
    static let notAnswering =
        "This machine is not answering right now. It may be busy starting a stream. "
        + "Try again in a moment."

    // --------------------------------------------- a pairing with a PIN

    /// Claim a machine for a pairing somebody is doing with a PIN.
    ///
    /// Every PIN pairing **appends** an entry to the host's list, and a
    /// host with the same certificate listed twice answers 401 to it. So
    /// the one that a person starts has to take the same lock the automatic
    /// one does, even though it happens outside this type: the card hides
    /// its button while a pairing runs, but the page polls every two
    /// seconds and two seconds is long enough to press it.
    ///
    /// `false` means one is already in flight and nothing should be sent.
    public func claimForPinPairing(uniqueID: String?) -> Bool {
        guard let uniqueID, !uniqueID.isEmpty else { return true }
        if pairingTasks[uniqueID] != nil { return false }
        if case .trying = pairings[uniqueID] { return false }
        pairings[uniqueID] = .trying
        setPairing(true, on: uniqueID)
        return true
    }

    /// Give it back, and record how it went so nothing tries again on its
    /// own straight afterwards.
    public func releasePinPairing(uniqueID: String?, paired: Bool) {
        guard let uniqueID, !uniqueID.isEmpty else { return }
        pairings[uniqueID] = paired ? .done(at: Date(), byPin: true) : .failed(at: Date())
        setPairing(false, on: uniqueID)
        if paired, let i = machines.firstIndex(where: { $0.uniqueID == uniqueID }) {
            machines[i].pairedBefore = true
            machines[i].acceptedAt = Date()
        }
    }

    /// Forget what was tried, so a sign-in makes the grid try again.
    ///
    /// Signing in is exactly the change that makes a machine which needed a
    /// PIN a moment ago pair without one.
    public func forgetPairingAttempts() {
        pairings.removeAll()
    }

    private func probeAll() async {
        // Snapshot the addresses: probing is slow and `machines` may gain
        // entries from the browser while this runs.
        //
        let addresses = Self.worthProbing(machines).map(\.address)
        await withTaskGroup(of: (String, Result<Host, Error>).self) { group in
            for address in addresses {
                group.addTask { [dusk, identity] in
                    do {
                        let host =
                            if let identity {
                                try await dusk.probe(address, as: identity)
                            } else {
                                try await dusk.probe(address)
                            }
                        return (address, .success(host))
                    } catch {
                        return (address, .failure(error))
                    }
                }
            }
            for await (address, result) in group {
                apply(result, to: address)
            }
        }
        collapseDuplicates()
    }

    /// Internal rather than private so the tests can drive it with a
    /// scripted reply: the alternative is a fake host over real TCP for what
    /// is a pure state transition.
    func apply(_ result: Result<Host, Error>, to address: String) {
        guard let i = machines.firstIndex(where: { $0.address == address }) else { return }
        switch result {
        case .success(let host):
            machines[i].uniqueID = host.uniqueID
            machines[i].name = host.hostname ?? machines[i].name
            machines[i].reachability = .online(rttMs: host.rttMs)
            machines[i].pairing = host.pairing
            machines[i].activity = host.activity
            machines[i].details = host.details
            // Once it has said who it is, the stored list can answer whether
            // this device has paired with it before.
            if let uniqueID = host.uniqueID, let known {
                machines[i].pairedBefore = (try? known.isPaired(uniqueID)) ?? false
            }
        case .failure(let error):
            let why =
                if case DuskError.failed(let text) = error { text } else { "\(error)" }
            machines[i].reachability = .offline(why: why)
            // Pairing and activity are now stale rather than known. Saying a
            // machine is still "paired and idle" while it is unreachable is
            // the kind of lie a grid should not tell.
            machines[i].pairing = .unknown
            machines[i].activity = .unknown
            // `pairedBefore` is left as it was: what this device remembers
            // does not stop being true because the machine went away.
        }
    }

    /// Fold two addresses for one machine into one card.
    ///
    /// Keeps the fastest, because that is the one worth streaming over: a
    /// tower on both Wi-Fi and a VPN should not be reached over the VPN.
    func collapseDuplicates() {
        var best: [String: Machine] = [:]
        var order: [String] = []
        var droppedFor: [String: [String]] = [:]
        for machine in machines {
            guard let key = machine.uniqueID else { continue }
            if let existing = best[key] {
                let kept = Self.faster(existing, machine)
                let dropped = kept.address == existing.address ? machine : existing
                droppedFor[key, default: []].append(dropped.address)
                best[key] = Self.carrying(dropped, into: kept)
            } else {
                best[key] = machine
                order.append(key)
            }
        }
        // Anything without a uniqueID yet has not answered and cannot be
        // folded, so it stays as it is.
        let unidentified = machines.filter { $0.uniqueID == nil }
        machines = order.compactMap { best[$0] } + unidentified
        for (key, addresses) in droppedFor {
            for address in addresses { folded[address] = key }
        }
    }

    /// Keep what the card being dropped knew.
    ///
    /// The fold takes whichever address is faster and threw the other
    /// struct away whole — along with the answer to "which machine is
    /// this", whether it is yours, and whether a pairing is under way. A
    /// card could fall out of "your machines" that way and stay out, since
    /// a machine with an id is never asked who it is again.
    static func carrying(_ dropped: Machine, into kept: Machine) -> Machine {
        var kept = kept
        kept.machineID = kept.machineID ?? dropped.machineID
        kept.mine = kept.mine || dropped.mine
        kept.isPairing = kept.isPairing || dropped.isPairing
        kept.pairedBefore = kept.pairedBefore || dropped.pairedBefore
        kept.problem = kept.problem ?? dropped.problem
        kept.acceptedAt = kept.acceptedAt ?? dropped.acceptedAt
        kept.foundBy = kept.foundBy ?? dropped.foundBy
        // Silence is about the machine, not the address: one card answering
        // `identify` is enough to know its Dusk is running.
        kept.duskSilent = kept.duskSilent && dropped.duskSilent
        // Where the surviving address came from stays its own; what is
        // carried is the claim, so a card folded onto a discovered address
        // is still known to be the one the account named.
        kept.publishedBy = kept.publishedBy ?? dropped.publishedBy
        if kept.details == nil { kept.details = dropped.details }
        return kept
    }

    private static func faster(_ a: Machine, _ b: Machine) -> Machine {
        switch (a.reachability, b.reachability) {
        case (.online(let ra), .online(let rb)):
            return ra <= rb ? a : b
        case (.online, _):
            return a
        case (_, .online):
            return b
        default:
            return a
        }
    }
}
