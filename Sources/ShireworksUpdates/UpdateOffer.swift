import Foundation

/// Applications offering an app on a Mac its newest build, when the app's
/// "Update automatically" is on or a person asked for it (docs/Updates.md,
/// "Updating automatically"): one offer a bundle id, in the shared
/// database, which the app answers (`UpdateDecision`, or the update sheet's
/// answer) and Applications carries out.
public struct UpdateOffer: Sendable, Equatable {
    /// Where an offer is, from its making to its outcome.
    public enum State: String, Sendable, CaseIterable {
        /// Made by Applications; the app hasn't answered (it isn't running,
        /// or hasn't heard yet).
        case offered
        /// The app said go ahead: it asks Applications to install and quits.
        case goAhead
        /// The app will say when (`AppUpdates.readyToUpdate()`); or, after
        /// the update sheet's Later, it asks again in an hour. With a
        /// `note`, a go-ahead taken back (Applications couldn't be opened),
        /// which is asked for again in an hour, or at `readyToUpdate()`.
        case deferred
        /// The app won't take this version; the next newer one is offered.
        case declined
        /// The app installs it itself, once Applications has the bundle
        /// ready (`handedOver`).
        case installMyself
        /// The verified, unpacked app is at `bundle` for the app's install
        /// hook.
        case handedOver
        /// The app is installing it: its next launch says how that went.
        case installing
        /// The offered build is the one running.
        case installed
        /// It didn't install; `note` says why.
        case failed

        /// Done with: nothing more happens to this offer.
        public var isSettled: Bool { [.declined, .installed, .failed].contains(self) }
    }

    /// What an offer is: a newer build, or an older one to roll back to (Nimbus, 2026-12-17: a release that broke CI,
    /// rolled back from Shireworks).
    public enum Kind: String, Sendable, CaseIterable {
        /// A newer build than the one running.
        case update
        /// An older build, the app put back to it: offered only to an app that said it answers rollbacks
        /// (`AppGroupStore.recordAnswersRollbacks`). The app drains as for an update, and, with `restoreState`, puts back
        /// the state the older build left before saying go ahead (or declines, saying why it can't).
        case rollback
    }

    public var bundleID: String
    public var version: String
    public var build: String?
    public var state: State
    /// Why it was declined, why it failed, or why its go-ahead was taken back.
    public var note: String?
    /// What's handed over (`handedOver`), in the app group's container, for
    /// an app that installs itself: the verified, unpacked app; or, for an
    /// app that takes its build as its zip (`UpdateKitInfo.installsFromZipKey`),
    /// the build's zip, checked, which its installer service checks again.
    public var bundle: URL?
    /// A zip handed over's SHA-256, as its release lists it.
    public var bundleSHA256: String?
    /// A zip handed over's app's name (`<name>.app`).
    public var bundleName: String?
    /// The Applications that made the offer (its bundle id): the one that
    /// carries it out.
    public var offeredBy: String
    public var offeredAt: Date
    /// When it last moved: when the app answered Later, for a deferred one.
    public var updatedAt: Date
    /// Whether a person asked for it (Install or Update in Shireworks),
    /// rather than "Update automatically" making it.
    public var byPerson: Bool
    /// An update, or a rollback to an older build.
    public var kind: Kind
    /// A rollback's: the app puts back the state its older build left before it says go ahead (its state's format
    /// differs between the two builds). Never for an update.
    public var restoreState: Bool
    /// Only if the app is idle: it goes ahead now, or declines, saying what it is doing; it never waits for its work to
    /// end. Offered only to an app that said it honors this (`AppUpdates.register(autoUpdate:honorsOnlyIfIdle:)`).
    public var onlyIfIdle: Bool
    /// How many seconds after the app's go-ahead (its install request's time) Applications may still replace it; after
    /// that it doesn't. An app that opens itself again when an install doesn't come waits this long and a little more.
    /// Nil: not said (an Applications from before 0.8.0 of this package). Less than `shortestReplaceWithin` counts as not said.
    public let replaceWithin: Int?

    /// The least `replaceWithin` that says anything: a shorter one leaves no time to install.
    public static let shortestReplaceWithin = 60

    public init(bundleID: String, version: String, build: String?, state: State = .offered, note: String? = nil, bundle: URL? = nil,
                bundleSHA256: String? = nil, bundleName: String? = nil, offeredBy: String, offeredAt: Date, updatedAt: Date? = nil,
                byPerson: Bool = false, kind: Kind = .update, restoreState: Bool = false, onlyIfIdle: Bool = false,
                replaceWithin: Int? = nil) {
        self.bundleID = bundleID
        self.version = version
        self.build = build
        self.state = state
        self.note = note
        self.bundle = bundle
        self.bundleSHA256 = bundleSHA256
        self.bundleName = bundleName
        self.offeredBy = offeredBy
        self.offeredAt = offeredAt
        self.updatedAt = updatedAt ?? offeredAt
        self.byPerson = byPerson
        self.kind = kind
        self.restoreState = kind == .rollback && restoreState
        self.onlyIfIdle = onlyIfIdle
        self.replaceWithin = replaceWithin.flatMap { $0 < Self.shortestReplaceWithin ? nil : $0 }
    }

    public var appVersion: AppVersion { AppVersion(version, build: build) }

    /// Whether it's an offer to an app running `running`: a newer build for an update, an older one for a rollback.
    public func isOffered(to running: AppVersion) -> Bool {
        kind == .rollback ? appVersion < running : running < appVersion
    }

    /// Whether this offer gives way to one of `offered`, an update: what `AppGroupStore.makeOffer` goes by, for an Applications
    /// that readies a build before it offers it to know that it can.
    ///
    /// A settled offer of an older build does; any other of an older build too, unless it is under way (a deferred one is
    /// offered again as the newer build). One of this build or a newer one stands, but for a person's asking again for this
    /// build, and for one declined only because the app was busy.
    public func givesWay(to offered: AppVersion, byPerson: Bool = false, onlyIfIdle: Bool = false) -> Bool {
        if onlyIfIdle, isLostToOneOnlyIfIdle { return false }
        if appVersion < offered { return [.offered, .deferred, .declined, .installed, .failed].contains(state) }
        let wasBusy = self.onlyIfIdle && state == .declined && !onlyIfIdle
        return (byPerson || wasBusy) && appVersion == offered && [.offered, .deferred, .declined, .failed].contains(state)
    }

    /// Whether an `onlyIfIdle` offer would lose it: the app has yet to answer it or put it off, so it may be finishing its work
    /// for it already, and would only decline the new one.
    var isLostToOneOnlyIfIdle: Bool { !onlyIfIdle && [.offered, .deferred].contains(state) }

    /// Whether `running` is what it offered, once it's under way: an update's build or a newer one; a rollback's
    /// build exactly.
    public func isInstalled(by running: AppVersion) -> Bool {
        // Exactly (AppVersion's ==, in which a build that isn't known doesn't decide).
        kind == .rollback ? running == appVersion : appVersion <= running
    }
}

/// An app's answer to an offer, from its handler
/// (`AppUpdates.register(autoUpdate:)`); without one, the update sheet's.
public enum UpdateDecision: Sendable, Equatable {
    /// The app asks Applications to install it and quits; Applications
    /// puts the build in place and opens it again. The update sheet's
    /// Update Now.
    case goAhead
    /// Not now: nothing happens until the app calls
    /// `AppUpdates.readyToUpdate()` (when the user agrees, or work is done).
    /// The update sheet's Later, which asks again in an hour.
    case deferUntilReady
    /// Not this version, saying why if it likes; the next newer one is
    /// offered.
    case decline(reason: String?)
    /// The app installs it itself (Visor, which hosts agents a quit would
    /// end): Applications readies the verified bundle, then the app's
    /// install hook (`AppUpdates.register(install:)`) is called with it.
    /// Applications neither quits nor replaces the app.
    case installMyself

    /// The offer's state once the app has answered.
    var state: UpdateOffer.State {
        switch self {
        case .goAhead: .goAhead
        case .deferUntilReady: .deferred
        case .decline: .declined
        case .installMyself: .installMyself
        }
    }

    var note: String? {
        if case .decline(let reason) = self { return reason }
        return nil
    }
}

/// An app's handler of offers: asked once an offer, on the main actor (again an hour after a go-ahead was taken back, as
/// Applications couldn't be opened).
public typealias AutoUpdateHandler = @MainActor @Sendable (UpdateOffer) async -> UpdateDecision

/// An app's own install of an offer it said `installMyself` to: called with
/// the offer once its `bundle` is ready (or at the next launch, for an app
/// that was not running), to install when it suits.
public typealias AutoUpdateInstaller = @MainActor @Sendable (UpdateOffer) async -> Void

/// The update sheet's answer: what the app shows when an offer comes and it
/// registered no handler (`AppUpdates.register(autoUpdate:)`).
public enum UpdateSheetAnswer: Sendable, Equatable {
    /// Update Now: go ahead, the app quits as Quit in its menu would.
    case updateNow
    /// Later: deferred, and asked again in an hour, or at once for a newer
    /// build or a person's asking again.
    case later
}
