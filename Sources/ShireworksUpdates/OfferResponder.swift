import Foundation

/// An app's side of updating automatically on a Mac (docs/Updates.md):
/// answers Applications' offer of its newest build with its handler, or,
/// when it has none, the update sheet's answer (Update Now or Later, asked
/// again an hour after Later); carries the answer out; and at each launch
/// settles what came of an offer it was installing. `AppUpdates` runs one;
/// tests run one with a fake system.
@MainActor
public final class OfferResponder {
    public let store: AppGroupStore
    /// The app running.
    public let app: InstalledApp
    /// Asks Applications to install and quits the app (go ahead).
    public let installer: UpdateInstaller
    public let system: any UpdateSystem
    /// The handler of offers as it is when one comes: none, the update sheet.
    let handler: @MainActor () -> AutoUpdateHandler?
    let installHook: AutoUpdateInstaller?
    /// Whether that handler honors an offer's `onlyIfIdle`.
    let honorsOnlyIfIdle: @MainActor () -> Bool
    /// When it is, for asking again after Later.
    let now: @Sendable () -> Date
    /// How long after Later the update sheet asks again.
    let askAgainAfter: TimeInterval
    /// Whether the app, installing itself, takes its build as its zip.
    let installsFromZip: Bool
    /// The offer being answered or installed, so a signal heard meanwhile
    /// doesn't ask the handler twice.
    private var busy: Set<String> = []
    /// The offers (version, build and when each was offered) whose install
    /// hook this process has called: once each, however long the app waits
    /// before installing. A new offer of the same build (makeOffer writes
    /// its own offered_at) is another, and so is one whose install failed
    /// (`installFailed` forgets it), so either is hooked again with no
    /// relaunch.
    private var hooked: Set<String> = []

    public convenience init(store: AppGroupStore, app: InstalledApp, installer: UpdateInstaller, system: any UpdateSystem,
                            handler: AutoUpdateHandler?, installHook: AutoUpdateInstaller?, installsFromZip: Bool,
                            now: @escaping @Sendable () -> Date = { Date() }, askAgainAfter: TimeInterval = 3_600) {
        self.init(store: store, app: app, installer: installer, system: system, autoUpdate: { handler }, installHook: installHook,
                  installsFromZip: installsFromZip, now: now, askAgainAfter: askAgainAfter)
    }

    /// One that looks its handler of offers up as each offer comes
    /// (`autoUpdate`): one registered after start is asked all the same.
    public init(store: AppGroupStore, app: InstalledApp, installer: UpdateInstaller, system: any UpdateSystem,
                autoUpdate: @escaping @MainActor () -> AutoUpdateHandler?, installHook: AutoUpdateInstaller?, installsFromZip: Bool,
                honorsOnlyIfIdle: @escaping @MainActor () -> Bool = { false },
                now: @escaping @Sendable () -> Date = { Date() }, askAgainAfter: TimeInterval = 3_600) {
        self.store = store
        self.app = app
        self.installer = installer
        self.system = system
        self.handler = autoUpdate
        self.installHook = installHook
        self.installsFromZip = installsFromZip
        self.honorsOnlyIfIdle = honorsOnlyIfIdle
        self.now = now
        self.askAgainAfter = askAgainAfter
    }

    /// What an offer asks of the app now.
    enum Action: Equatable {
        /// Nothing: answered already, under way, or Later less than
        /// `askAgainAfter` ago.
        case none
        /// The app's handler decides.
        case askHandler
        /// The update sheet asks.
        case showSheet
    }

    /// What an offer asks of the app now: a new one, its handler's answer,
    /// else the update sheet's; a deferred one, with no handler (the sheet's
    /// Later), the sheet again once `askAgainAfter` has passed since (either
    /// way, for a clock that moved). A handler's deferral waits for
    /// `readyToUpdate()`; a go-ahead taken back, as Applications couldn't be
    /// opened, is asked for again after `askAgainAfter`, by either. A newer build, or a person's asking again, is a new
    /// offer, so it asks at once.
    static func action(for offer: UpdateOffer, hasHandler: Bool, now: Date, askAgainAfter: TimeInterval) -> Action {
        switch offer.state {
        case .offered:
            return hasHandler ? .askHandler : .showSheet
        // The sheet's Later, or a go-ahead taken back (its note says why).
        case .deferred where !hasHandler || offer.note != nil:
            return abs(now.timeIntervalSince(offer.updatedAt)) >= askAgainAfter ? (hasHandler ? .askHandler : .showSheet) : .none
        default:
            return .none
        }
    }

    /// At launch: says this app answers offers, settles one it was
    /// installing (by the version running now, as the process that started
    /// an install may not be the one that finds out how it went), then
    /// looks at the offer as it stands.
    public func launched() async throws {
        try await store.recordAnswersOffers(bundleID: app.bundleID, installsFromZip: installsFromZip)
        // Rollback offers too (0.5.0), said with this build's version: a build rolled back to says for itself.
        try await store.recordAnswersRollbacks(bundleID: app.bundleID, version: app.appVersion)
        // And whether its handler honors onlyIfIdle (0.7.0): the update sheet doesn't, a person answers it when they like.
        try await store.recordHonorsOnlyIfIdle(handler() != nil && honorsOnlyIfIdle(), bundleID: app.bundleID, version: app.appVersion)
        if let offer = try await store.offer(bundleID: app.bundleID) {
            try await settle(offer)
        }
        try await look()
    }

    /// Looks at the app's offer and acts on it: answers a new one (or one
    /// deferred by the update sheet's Later, an hour on), calls the install
    /// hook with one handed over. At launch, on each signal, every few
    /// minutes and at each activation (`UpdateSession.answerOffers`).
    public func look() async throws {
        while try await lookOnce() {}
    }

    /// One look; whether another offer took the place of the one it answered, to look at now.
    private func lookOnce() async throws -> Bool {
        guard let offer = try await store.offer(bundleID: app.bundleID), !busy.contains(Self.key(offer)) else { return false }
        busy.insert(Self.key(offer))
        defer { busy.remove(Self.key(offer)) }
        switch offer.state {
        case .offered, .deferred:
            // One of a build that isn't newer than this one is no offer; a rollback's, one that isn't older.
            guard offer.isOffered(to: app.appVersion) else {
                try await store.moveOffer(bundleID: offer.bundleID, version: offer.version, build: offer.build, from: [offer.state],
                                          to: .installed)
                await system.databaseChanged()
                return false
            }
            let handler = handler()
            let decision: UpdateDecision
            switch Self.action(for: offer, hasHandler: handler != nil, now: now(), askAgainAfter: askAgainAfter) {
            case .none:
                return false
            case .askHandler:
                guard let handler else { return false }
                let answer = await handler(offer)
                // Never put off: that would be the waiting onlyIfIdle rules out.
                decision = offer.onlyIfIdle && answer == .deferUntilReady ? .decline(reason: "\(app.bundleID) isn't idle") : answer
            case .showSheet:
                // Not shown now (the app isn't in front): the next look asks.
                guard let answer = await system.showUpdateSheet(offer) else { return false }
                decision = answer == .updateNow ? .goAhead : .deferUntilReady
            }
            guard try await store.moveOffer(bundleID: offer.bundleID, version: offer.version, build: offer.build, from: [offer.state],
                                            to: decision.state, note: decision.note,
                                            // "Busy" answers this offer only, not a person's of the same build made meanwhile.
                                            offeredAt: offer.onlyIfIdle ? offer.offeredAt : nil) else { return offer.onlyIfIdle }
            await system.databaseChanged()
            if decision == .goAhead { try await goAhead(offer) }
        case .handedOver:
            guard let installHook, hooked.insert(Self.hookKey(offer)).inserted else { return false }
            await installHook(offer)
        default:
            return false
        }
        return false
    }

    /// After deferring: the app is ready, so it goes ahead now. A go-ahead
    /// already given whose build still isn't the one running (its install
    /// request taken and dropped, or never carried out) is given again, so a
    /// stale one can't leave every later readiness doing nothing (Nimbus
    /// 0.19.1 on a Mac, 2026-11-27: a restart every 15 minutes, each a no-op).
    /// Why nothing was done, or nil when it went ahead: for the app to log.
    @discardableResult
    public func readyToUpdate() async throws -> String? {
        guard let offer = try await store.offer(bundleID: app.bundleID) else { return "no offer for \(app.bundleID)" }
        guard offer.isOffered(to: app.appVersion) else {
            return "the offer of \(offer.version) is \(offer.state.rawValue), and \(app.appVersion) runs, which isn't "
                + (offer.kind == .rollback ? "newer" : "older")
        }
        switch offer.state {
        case .deferred:
            guard try await store.moveOffer(bundleID: offer.bundleID, version: offer.version, build: offer.build, from: [.deferred],
                                            to: .goAhead) else { return "the offer of \(offer.version) changed meanwhile" }
            await system.databaseChanged()
        case .goAhead:
            break
        default:
            return "the offer of \(offer.version) is \(offer.state.rawValue), not deferred"
        }
        try await goAhead(offer)
        return nil
    }

    /// The app is installing the bundle it was handed (just before it
    /// relaunches): its next launch says how that went.
    public func installing() async throws {
        guard let offer = try await store.offer(bundleID: app.bundleID),
              try await store.moveOffer(bundleID: offer.bundleID, version: offer.version, build: offer.build,
                                        from: [.handedOver], to: .installing, bundle: offer.bundle,
                                        bundleSHA256: offer.bundleSHA256, bundleName: offer.bundleName) else { return }
        await system.databaseChanged()
    }

    /// The app's own install failed (it refused the bundle, or its new build
    /// didn't stay up and the old one is back), saying why.
    public func installFailed(_ note: String) async throws {
        guard let offer = try await store.offer(bundleID: app.bundleID) else { return }
        // Done with: the same build handed over again (Applications
        // offering it once more) calls the hook again, in this process.
        hooked.remove(Self.hookKey(offer))
        guard try await store.moveOffer(bundleID: offer.bundleID, version: offer.version, build: offer.build,
                                        from: [.installMyself, .handedOver, .installing, .installed, .failed], to: .failed, note: note,
                                        bundle: offer.bundle, bundleSHA256: offer.bundleSHA256, bundleName: offer.bundleName) else { return }
        await system.databaseChanged()
    }

    // MARK: Inside

    /// An offer as `hooked` keeps it: its version, build and when it was
    /// offered.
    static func hookKey(_ offer: UpdateOffer) -> String {
        "\(offer.version) \(offer.build ?? "") \(offer.offeredAt.timeIntervalSince1970)"
    }

    /// What a launch says of an offer under way: the build running is the
    /// one offered (or newer), so it's installed; after the app's own
    /// install the older one is running, so it failed. That's so even once
    /// it was installed: an app that installs itself (its offer had a
    /// bundle) may put the old build back after the new one started (Visor's
    /// relauncher, within two minutes).
    func settle(_ offer: UpdateOffer) async throws {
        if offer.state == .installed, offer.bundle != nil, offer.kind == .update, app.appVersion < offer.appVersion {
            try await store.moveOffer(bundleID: offer.bundleID, version: offer.version, build: offer.build, from: [.installed],
                                      to: .failed, note: "\(app.appVersion) is running again after \(offer.appVersion) was installed",
                                      bundle: offer.bundle, bundleSHA256: offer.bundleSHA256, bundleName: offer.bundleName)
            await system.databaseChanged()
            return
        }
        let states: Set<UpdateOffer.State> = [.goAhead, .handedOver, .installing]
        guard states.contains(offer.state) else { return }
        if offer.isInstalled(by: app.appVersion) {
            try await store.moveOffer(bundleID: offer.bundleID, version: offer.version, build: offer.build, from: states, to: .installed,
                                      bundle: offer.bundle, bundleSHA256: offer.bundleSHA256, bundleName: offer.bundleName)
        } else if offer.state == .installing {
            try await store.moveOffer(bundleID: offer.bundleID, version: offer.version, build: offer.build, from: [.installing],
                                      to: .failed, note: "\(app.appVersion) is still running after installing \(offer.appVersion)",
                                      bundle: offer.bundle, bundleSHA256: offer.bundleSHA256, bundleName: offer.bundleName)
        } else {
            return
        }
        await system.databaseChanged()
    }

    /// Go ahead: Applications asked to install the build, and the app quits
    /// at once (`UpdateInstaller`, as the banner's Install).
    ///
    /// When that can't be done (Applications can't be opened), the app stays up and its go-ahead is taken back, so the
    /// offer doesn't stand as under way with nobody installing it: deferred, saying why, to be asked for again in an hour
    /// or at `readyToUpdate()`; one to go ahead only if idle, which never waits, failed.
    private func goAhead(_ offer: UpdateOffer) async throws {
        do {
            _ = try await installer.install(AvailableUpdate(bundleID: offer.bundleID, version: offer.version, build: offer.build,
                                                            installURL: nil, installedVersion: app.version, installedBuild: app.build))
        } catch {
            let why = (error as? any LocalizedError)?.errorDescription ?? String(describing: error)
            let takenBack = try? await store.moveOffer(bundleID: offer.bundleID, version: offer.version, build: offer.build, from: [.goAhead],
                                                       to: offer.onlyIfIdle ? .failed : .deferred,
                                                       note: "\(app.appVersion) stays: its install couldn't be asked for. \(why)",
                                                       offeredAt: offer.offeredAt)
            if takenBack == true { await system.databaseChanged() }
            throw error
        }
    }

    private static func key(_ offer: UpdateOffer) -> String { "\(offer.version) \(offer.build ?? "") \(offer.state.rawValue)" }
}
