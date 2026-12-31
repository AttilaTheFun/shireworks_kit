@testable import ShireworksUpdates
import Foundation
import SwiftSQL
import XCTest

/// Updating automatically on a Mac (docs/Updates.md): the toggle and the
/// offers in the shared database, and an app answering them.
@MainActor
final class AutoUpdateTests: XCTestCase {
    private let temporary = TemporaryDatabase()
    private let visor = "com.example.Visor"

    override func tearDown() {
        temporary.remove()
        super.tearDown()
    }

    private func store(at time: TimeInterval = 1_000) -> AppGroupStore {
        AppGroupStore(fileURL: temporary.file, now: { Date(timeIntervalSince1970: time) })
    }

    private func responder(_ store: AppGroupStore, running version: String = "0.39.2", system: FakeSystem,
                           handler: AutoUpdateHandler? = nil, installHook: AutoUpdateInstaller? = nil, honorsOnlyIfIdle: Bool = false,
                           now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_000) }) -> OfferResponder {
        let app = InstalledApp(bundleID: visor, version: version, build: "1")
        let installer = UpdateInstaller(store: store, system: system, platform: .macOS, handler: nil, requester: visor,
                                        now: { Date(timeIntervalSince1970: 50) })
        return OfferResponder(store: store, app: app, installer: installer, system: system, autoUpdate: { handler }, installHook: installHook,
                              installsFromZip: false, honorsOnlyIfIdle: { honorsOnlyIfIdle }, now: now)
    }

    // MARK: The database

    func testTheDatabaseMovesToItsEighthMigration() async throws {
        _ = try await store().records()
        let database = try Database(path: temporary.file.path)
        XCTAssertEqual(try database.query("PRAGMA user_version") { $0.int(0) }, [8])
    }

    func testAnAppSaysItTakesItsBuildAsItsZip() async throws {
        let store = store()
        try await store.recordAnswersOffers(bundleID: visor, installsFromZip: false)
        var fromZip = try await store.installsFromZip(bundleID: visor)
        XCTAssertFalse(fromZip, "an app that doesn't say so is handed nothing but what it always was")
        try await store.recordAnswersOffers(bundleID: visor, installsFromZip: true)
        fromZip = try await store.installsFromZip(bundleID: visor)
        XCTAssertTrue(fromZip)
        // A build without the key, launched again, says so too.
        try await store.recordAnswersOffers(bundleID: visor, installsFromZip: false)
        fromZip = try await store.installsFromZip(bundleID: visor)
        XCTAssertFalse(fromZip)
        // Its launch says it, as it says it answers offers.
        let system = FakeSystem()
        let app = InstalledApp(bundleID: visor, version: "0.67.0", build: "1")
        let installer = UpdateInstaller(store: store, system: system, platform: .macOS, handler: nil, requester: visor)
        try await OfferResponder(store: store, app: app, installer: installer, system: system, handler: nil, installHook: nil,
                                 installsFromZip: true).launched()
        fromZip = try await store.installsFromZip(bundleID: visor)
        XCTAssertTrue(fromZip)
    }

    func testADatabaseAtTheThirdMigrationKeepsItsOffersThroughTheLatest() async throws {
        // A database the third migration left, with an app and an offer in it.
        try FileManager.default.createDirectory(at: temporary.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try Database(path: temporary.file.path)
        try database.withConnection { connection in
            for migration in StoreSchema.migrations.prefix(3) { try connection.execute(migration) }
            try connection.execute("PRAGMA user_version = 3")
            try connection.run("INSERT INTO apps (bundle_id, answers_offers, updated_at) VALUES (?1, 1, 10)", visor)
            try connection.run("""
                INSERT INTO offers (bundle_id, version, build, state, bundle_path, offered_by, offered_at, updated_at)
                VALUES (?1, '0.66.2', '1', 'handedOver', '/tmp/Visor.app', 'com.example.Distributor', 20, 20)
                """, visor)
        }
        database.close()
        let store = store()
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .handedOver)
        XCTAssertEqual(offer?.bundle?.path, "/tmp/Visor.app")
        XCTAssertNil(offer?.bundleSHA256)
        let answers = try await store.answersOffers(bundleID: visor)
        XCTAssertTrue(answers)
        let fromZip = try await store.installsFromZip(bundleID: visor)
        XCTAssertFalse(fromZip)
        XCTAssertEqual(offer?.byPerson, false, "an offer from before migration 5 was no person's")
        XCTAssertNil(offer?.replaceWithin, "an offer from before migration 8 doesn't say")
        XCTAssertEqual(try Database(path: temporary.file.path).query("PRAGMA user_version") { $0.int(0) }, [StoreSchema.migrations.count])
    }

    func testAZipHandedOverCarriesItsSHA256AndName() async throws {
        let store = store()
        try await store.recordInstalled(bundleID: visor, version: "0.67.0", build: "1")
        _ = try await store.makeOffer(bundleID: visor, version: "0.67.1", build: "1", offeredBy: "com.example.Distributor")
        let zip = URL(fileURLWithPath: "/tmp/group/Offers/visor-0.67.1/app.zip")
        let sha = String(repeating: "ab", count: 32)
        try await store.moveOffer(bundleID: visor, version: "0.67.1", build: "1", from: [.offered], to: .handedOver, bundle: zip,
                                  bundleSHA256: sha, bundleName: "Visor")
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.bundle, zip)
        XCTAssertEqual(offer?.bundleSHA256, sha)
        XCTAssertEqual(offer?.bundleName, "Visor")
        // The app installing it keeps them, as it keeps the bundle.
        try await responder(store, running: "0.67.0", system: FakeSystem()).installing()
        let installing = try await store.offer(bundleID: visor)
        XCTAssertEqual(installing?.state, .installing)
        XCTAssertEqual(installing?.bundleSHA256, sha)
        XCTAssertEqual(installing?.bundleName, "Visor")
        try await store.moveOffer(bundleID: visor, version: "0.67.1", build: "1", from: [.installing], to: .handedOver, bundle: zip)
        // Moved on, the zip's figures go with it.
        try await store.moveOffer(bundleID: visor, version: "0.67.1", build: "1", from: [.handedOver], to: .failed, note: "refused")
        let failed = try await store.offer(bundleID: visor)
        XCTAssertNil(failed?.bundleSHA256)
    }

    func testTheInfoPlistKeySaysItTakesItsZip() {
        XCTAssertTrue(UpdateKitInfo.installsFromZip(in: [UpdateKitInfo.installsFromZipKey: true]))
        XCTAssertFalse(UpdateKitInfo.installsFromZip(in: [UpdateKitInfo.installsFromZipKey: false]))
        XCTAssertFalse(UpdateKitInfo.installsFromZip(in: [:]))
        XCTAssertFalse(UpdateKitInfo.installsFromZip(in: nil))
    }

    func testUpdateAutomaticallyIsOffUntilTurnedOn() async throws {
        let store = store()
        var on = try await store.autoUpdating()
        XCTAssertEqual(on, [])
        try await store.setAutoUpdate(true, bundleID: visor)
        try await store.setAutoUpdate(true, bundleID: "com.example.Issues")
        try await store.setAutoUpdate(false, bundleID: "com.example.Issues")
        on = try await store.autoUpdating()
        XCTAssertEqual(on, [visor])
    }

    func testAnAppSaysItAnswersOffers() async throws {
        let store = store()
        var answers = try await store.answersOffers(bundleID: visor)
        XCTAssertFalse(answers, "an app from before 0.13 never says so")
        try await store.recordInstalled(bundleID: visor, version: "0.39.2", build: "1")
        try await store.recordAnswersOffers(bundleID: visor, installsFromZip: false)
        answers = try await store.answersOffers(bundleID: visor)
        XCTAssertTrue(answers)
        let record = try await store.record(bundleID: visor)
        XCTAssertEqual(record?.installedVersion, "0.39.2", "its row is kept")
    }

    /// Of two Applications offering one build, one makes the offer; a newer
    /// build replaces an offer not under way, never one being installed.
    func testAnOfferIsMadeOnceAndReplacedOnlyByANewerBuild() async throws {
        let store = store()
        let first = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        let second = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks")
        XCTAssertEqual(first?.state, .offered)
        XCTAssertNil(second, "the same build: the first Applications carries it out")
        let older = try await store.makeOffer(bundleID: visor, version: "0.40.0", build: "1", offeredBy: "com.example.Shireworks")
        XCTAssertNil(older)
        let newer = try await store.makeOffer(bundleID: visor, version: "0.40.2", build: "1", offeredBy: "com.example.Shireworks")
        XCTAssertEqual(newer?.version, "0.40.2", "not yet answered: the newer build is offered instead")
        try await store.moveOffer(bundleID: visor, version: "0.40.2", build: "1", from: [.offered], to: .installMyself)
        let duringInstall = try await store.makeOffer(bundleID: visor, version: "0.40.3", build: "1", offeredBy: "com.example.Applications")
        XCTAssertNil(duringInstall, "one under way stands")
        try await store.moveOffer(bundleID: visor, version: "0.40.2", build: "1", from: [.installMyself], to: .failed, note: "no")
        let afterFailure = try await store.makeOffer(bundleID: visor, version: "0.40.3", build: "1", offeredBy: "com.example.Applications")
        XCTAssertEqual(afterFailure?.version, "0.40.3")
        let offers = try await store.offers()
        XCTAssertEqual(offers.map(\.offeredBy), ["com.example.Applications"])
    }

    func testAnOfferMovesOnlyFromTheStatesGivenAndOnlyForItsBuild() async throws {
        let store = store()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        let wrongBuild = try await store.moveOffer(bundleID: visor, version: "0.40.0", build: "1", from: [.offered], to: .goAhead)
        let wrongState = try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.deferred], to: .goAhead)
        XCTAssertFalse(wrongBuild)
        XCTAssertFalse(wrongState)
        let bundle = URL(fileURLWithPath: "/tmp/Offers/Visor.app")
        let handed = try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.offered], to: .handedOver,
                                               bundle: bundle)
        XCTAssertTrue(handed)
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .handedOver)
        XCTAssertEqual(offer?.bundle, bundle)
    }

    // MARK: The app's answer

    /// No handler: the update sheet asks; Update Now goes ahead:
    /// Applications asked through the database, and the app quits.
    func testWithoutAHandlerTheSheetAsksAndUpdateNowQuits() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        try await responder(store, system: system).launched()
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .goAhead)
        let requests = try await store.installRequests()
        XCTAssertEqual(requests.map(\.version), ["0.40.1"])
        let events = await system.events
        XCTAssertEqual(events, ["sheet 0.40.1", "changed", "changed", "open Applications", "terminate"])
        let answers = try await store.answersOffers(bundleID: visor)
        XCTAssertTrue(answers)
    }

    func testAHandlerDefersUntilReady() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        var asked: [String] = []
        let responder = responder(store, system: system, handler: { offer in
            asked.append(offer.version)
            return .deferUntilReady
        })
        try await responder.launched()
        try await responder.look()
        XCTAssertEqual(asked, ["0.40.1"], "asked once")
        var offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .deferred)
        var events = await system.events
        XCTAssertFalse(events.contains("terminate"))
        try await responder.readyToUpdate()
        offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .goAhead)
        events = await system.events
        XCTAssertEqual(events.suffix(2), ["open Applications", "terminate"])
    }

    // Nimbus 0.19.1 on a Mac (2026-11-27): the first go-ahead's install never happened, the offer stayed goAhead, and
    // every later readiness did nothing. A goAhead whose build still isn't running is given again; nothing done says why.
    func testAStaleGoAheadIsGivenAgainAndNothingDoneSaysWhy() async throws {
        let store = store(), system = FakeSystem()
        var why = try await responder(store, system: system, handler: { _ in .deferUntilReady }).readyToUpdate()
        XCTAssertEqual(why, "no offer for \(visor)")
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        let responder = responder(store, system: system, handler: { _ in .deferUntilReady })
        try await responder.launched()
        try await responder.look()
        why = try await responder.readyToUpdate()
        XCTAssertNil(why, "deferred, so it goes ahead")
        var offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .goAhead)
        // The request taken and dropped: the app is still the old build, the offer still goAhead.
        _ = try await store.takeInstallRequests()
        why = try await responder.readyToUpdate()
        XCTAssertNil(why, "a stale go-ahead is given again")
        let requests = try await store.installRequests()
        XCTAssertEqual(requests.map(\.bundleID), [visor], "asked again")
        let events = await system.events
        XCTAssertEqual(events.filter { $0 == "open Applications" }.count, 2)
        // Another state: nothing, saying which.
        _ = try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.goAhead], to: .declined)
        why = try await responder.readyToUpdate()
        XCTAssertEqual(why, "the offer of 0.40.1 is declined, not deferred")
        offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .declined)
    }

    func testAHandlerDeclinesSayingWhy() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        try await responder(store, system: system, handler: { _ in .decline(reason: "A session is mid-turn") }).launched()
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .declined)
        XCTAssertEqual(offer?.note, "A session is mid-turn")
        let again = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        XCTAssertNil(again, "that build isn't offered again")
        let requests = try await store.installRequests()
        XCTAssertEqual(requests, [])
    }

    /// Install myself: nothing until Applications hands the bundle over,
    /// then the install hook; the app marks it installing, and its next
    /// launch says how it went.
    func testAnAppInstallsItselfAndItsNextLaunchSaysHowItWent() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        var hooked: [URL?] = []
        let old = responder(store, system: system, handler: { _ in .installMyself }, installHook: { offer in hooked.append(offer.bundle) })
        try await old.launched()
        var offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .installMyself)
        XCTAssertEqual(hooked, [], "no bundle yet")
        let bundle = URL(fileURLWithPath: "/tmp/Offers/Visor.app")
        try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.installMyself], to: .handedOver, bundle: bundle)
        try await old.look()
        XCTAssertEqual(hooked, [bundle])
        try await old.installing()
        offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .installing)
        let events = await system.events
        XCTAssertFalse(events.contains("terminate"), "Applications neither quits nor swaps it")

        // The new build's launch: installed.
        try await responder(store, running: "0.40.1", system: system).launched()
        offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .installed)
        XCTAssertEqual(offer?.bundle, bundle, "kept for Applications to delete")
    }

    func testTheOldBuildLaunchingAfterItsOwnInstallIsAFailure() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.offered], to: .installing)
        let back = responder(store, system: system)
        try await back.launched()
        var offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .failed)
        XCTAssertEqual(offer?.note, "0.39.2 is still running after installing 0.40.1")
        try await back.installFailed("Visor Server 0.40.1 did not stay up, so 0.39.2 was put back")
        offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.note, "Visor Server 0.40.1 did not stay up, so 0.39.2 was put back", "the app's own words")
    }

    func testAnOfferOfABuildNoNewerThanTheOneRunningIsSettled() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        var asked = false
        try await responder(store, running: "0.40.1", system: system, handler: { _ in asked = true; return .goAhead }).launched()
        XCTAssertFalse(asked)
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .installed)
    }

    /// Visor's relauncher can put the old build back after the new one has
    /// started (and settled the offer as installed): the old one's launch
    /// makes it a failure, and its note can follow.
    func testTheOldBuildBackAfterTheNewOneStartedIsAFailure() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        let bundle = URL(fileURLWithPath: "/tmp/Offers/Visor.app")
        try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.offered], to: .installing, bundle: bundle)
        try await responder(store, running: "0.40.1", system: system).launched()
        var offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .installed)
        let back = responder(store, system: system)
        try await back.launched()
        offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .failed)
        XCTAssertEqual(offer?.note, "0.39.2 is running again after 0.40.1 was installed")
        try await back.installFailed("Visor Server 0.40.1 did not stay up, so 0.39.2 was put back")
        offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.note, "Visor Server 0.40.1 did not stay up, so 0.39.2 was put back")
        XCTAssertEqual(offer?.bundle, bundle, "kept for Applications to delete")
    }

    /// An app installed by Applications (no bundle handed over) running its
    /// older build later is not a failure of the offer.
    func testAnOlderBuildLaterIsNoFailureOfAnInstallByApplications() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.offered], to: .installed)
        try await responder(store, system: system).launched()
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .installed)
    }

    /// The install hook is called once an offer in a process, however long
    /// the app waits and however many signals come.
    func testTheInstallHookIsCalledOnceAnOffer() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.offered], to: .handedOver,
                                  bundle: URL(fileURLWithPath: "/tmp/Offers/Visor.app"))
        var calls = 0
        let responder = responder(store, system: system, installHook: { _ in calls += 1 })
        try await responder.launched()
        try await responder.look()
        try await responder.look()
        XCTAssertEqual(calls, 1)
    }

    /// An install that failed (the app refused the bundle) is done with: the
    /// same build handed over again calls the hook again in the same
    /// process, with no relaunch, and once.
    func testTheSameBuildHandedOverAgainAfterAFailureIsHookedAgain() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        let bundle = URL(fileURLWithPath: "/tmp/Offers/Visor.app")
        try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.offered], to: .handedOver, bundle: bundle)
        var calls = 0
        let responder = responder(store, system: system, installHook: { _ in calls += 1 })
        try await responder.launched()
        XCTAssertEqual(calls, 1)
        try await responder.installFailed("spctl: File created by an AppSandbox, exec/open not allowed")
        let failed = try await store.offer(bundleID: visor)
        XCTAssertEqual(failed?.state, .failed)
        try await responder.look()
        XCTAssertEqual(calls, 1, "a failed offer isn't hooked")

        // Handed over again: hooked again, once.
        try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.failed], to: .handedOver, bundle: bundle)
        try await responder.look()
        try await responder.look()
        XCTAssertEqual(calls, 2)
    }

    /// The same build offered anew (its own offered_at) is another offer:
    /// hooked again even though this process never heard its install fail
    /// (refused before saying so, or ended mid-install).
    func testTheSameBuildOfferedAnewIsHookedAgain() async throws {
        let store = store(at: 1_000), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        let bundle = URL(fileURLWithPath: "/tmp/Offers/Visor.app")
        try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.offered], to: .handedOver, bundle: bundle)
        var calls = 0
        let responder = responder(store, system: system, installHook: { _ in calls += 1 })
        try await responder.launched()
        XCTAssertEqual(calls, 1)
        // Failed, as another process said it.
        try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.handedOver], to: .failed)

        // Offered anew, later, and handed over.
        let later = self.store(at: 2_000)
        _ = try await later.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications", byPerson: true)
        try await later.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.offered], to: .handedOver, bundle: bundle)
        try await responder.look()
        try await responder.look()
        XCTAssertEqual(calls, 2)
    }

    // MARK: Rollbacks (0.5.0)

    /// The app as Shireworks finds it before a rollback: `running` installed, and that build said it answers rollbacks.
    private func installedAnswering(_ store: AppGroupStore, running: String) async throws {
        _ = try await store.recordInstalled(bundleID: visor, version: running, build: "1")
        try await store.recordAnswersRollbacks(bundleID: visor, version: AppVersion(running, build: "1"))
    }

    /// The store refuses a rollback the app couldn't answer (Manager's review of #16): none installed, an installed
    /// build that never said it answers rollbacks (a build rolled back to, with an older kit), or a build not older.
    func testARollbackIsRefusedUnlessTheInstalledBuildAnswersItAndItsOlder() async throws {
        let store = store()
        func refusal() async -> RollbackRefused.Reason? {
            do {
                _ = try await store.offerRollback(bundleID: visor, version: "0.39.1", build: "1", offeredBy: "com.example.Shireworks",
                                                  restoreState: false)
                return nil
            } catch let refused as RollbackRefused {
                return refused.reason
            } catch {
                return nil
            }
        }
        var reason = await refusal()
        XCTAssertEqual(reason, .notInstalled)
        _ = try await store.recordInstalled(bundleID: visor, version: "0.39.2", build: "1")
        reason = await refusal()
        XCTAssertEqual(reason, .doesNotAnswer(installed: AppVersion("0.39.2", build: "1")))
        // The newer build said so, but 0.39.2 is what's installed now.
        try await store.recordAnswersRollbacks(bundleID: visor, version: AppVersion("0.40.0", build: "1"))
        reason = await refusal()
        XCTAssertEqual(reason, .doesNotAnswer(installed: AppVersion("0.39.2", build: "1")))
        try await store.recordAnswersRollbacks(bundleID: visor, version: AppVersion("0.39.2", build: "1"))
        reason = await refusal()
        XCTAssertNil(reason)
        do {
            _ = try await store.offerRollback(bundleID: visor, version: "0.39.3", build: "1", offeredBy: "com.example.Shireworks",
                                              restoreState: false)
            XCTFail("a newer build is no rollback")
        } catch let refused as RollbackRefused {
            XCTAssertEqual(refused.reason, .notOlder(offered: AppVersion("0.39.3", build: "1"), installed: AppVersion("0.39.2", build: "1")))
            XCTAssertTrue(refused.localizedDescription.contains("isn't older"))
        }
    }

    /// An app says, with its version, that it answers rollbacks; a build rolled back to doesn't speak for itself
    /// until it says so: the newer build's word isn't taken for it.
    func testAnAppAnswersRollbacksOnlyForTheBuildThatSaidSo() async throws {
        let store = store(), system = FakeSystem()
        try await responder(store, running: "0.62.1", system: system).launched()
        var answers = try await store.answersRollbacks(bundleID: visor, installed: AppVersion("0.62.1", build: "1"))
        XCTAssertTrue(answers)
        answers = try await store.answersRollbacks(bundleID: visor, installed: AppVersion("0.61.1", build: "1"))
        XCTAssertFalse(answers, "0.61.1, rolled back to, never said it")
    }

    /// A rollback: an older build, offered to an app that answers rollbacks; its handler is asked (seeing the kind and
    /// whether to restore state), goes ahead, and the older build running settles it as installed.
    func testARollbackOfAnOlderBuildIsAnsweredAndSettledByThatBuild() async throws {
        let store = store(), system = FakeSystem()
        try await installedAnswering(store, running: "0.39.2")
        let made = try await store.offerRollback(bundleID: visor, version: "0.39.1", build: "1", offeredBy: "com.example.Shireworks",
                                                 restoreState: true)
        XCTAssertEqual(made?.kind, .rollback)
        var seen: [String] = []
        let responder = responder(store, running: "0.39.2", system: system, handler: { offer in
            seen.append("\(offer.kind.rawValue) \(offer.version) restore=\(offer.restoreState)")
            return .goAhead
        })
        try await responder.launched()
        XCTAssertEqual(seen, ["rollback 0.39.1 restore=true"])
        var offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .goAhead)
        XCTAssertEqual(offer?.kind, .rollback)
        let requests = try await store.installRequests()
        XCTAssertEqual(requests.map(\.version), ["0.39.1"])
        // The newer build still running hasn't installed it.
        try await self.responder(store, running: "0.39.2", system: system).launched()
        offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .goAhead)
        // The older one running has.
        try await self.responder(store, running: "0.39.1", system: system).launched()
        offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .installed)
    }

    /// The handler declines (no state to restore): the offer says why, and nothing is installed.
    func testARollbackDeclinedSaysWhy() async throws {
        let store = store(), system = FakeSystem()
        try await installedAnswering(store, running: "0.39.2")
        _ = try await store.offerRollback(bundleID: visor, version: "0.39.1", build: "1", offeredBy: "com.example.Shireworks",
                                          restoreState: true)
        try await responder(store, running: "0.39.2", system: system, handler: { _ in
            .decline(reason: "no State.before-0.39.2 to restore")
        }).launched()
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .declined)
        XCTAssertEqual(offer?.note, "no State.before-0.39.2 to restore")
        let requests = try await store.installRequests()
        XCTAssertTrue(requests.isEmpty)
    }

    /// An update of an older build is still no offer (as before); a rollback of a newer one isn't made at all (above).
    func testAnUpdateOfAnOlderBuildIsStillNoOffer() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.39.1", build: "1", offeredBy: "com.example.Shireworks")
        try await responder(store, running: "0.39.2", system: system).launched()
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .installed)
        XCTAssertEqual(offer?.kind, .update)
    }

    /// A rollback replaces a waiting or settled offer, never one under way.
    func testARollbackNeverReplacesAnOfferUnderWay() async throws {
        let store = store()
        try await installedAnswering(store, running: "0.40.1")
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Applications")
        _ = try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.offered], to: .goAhead)
        let refused = try await store.offerRollback(bundleID: visor, version: "0.39.1", build: "1", offeredBy: "com.example.Shireworks",
                                                    restoreState: false)
        XCTAssertNil(refused)
        _ = try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.goAhead], to: .installed)
        let made = try await store.offerRollback(bundleID: visor, version: "0.39.1", build: "1", offeredBy: "com.example.Shireworks",
                                                 restoreState: false)
        XCTAssertEqual(made?.kind, .rollback)
    }

    // MARK: Only if idle (0.7.0)

    /// The app as Shireworks finds it: `running` installed, and that build said it honors onlyIfIdle (and rollbacks).
    private func installedHonoring(_ store: AppGroupStore, running: String) async throws {
        try await installedAnswering(store, running: running)
        try await store.recordHonorsOnlyIfIdle(true, bundleID: visor, version: AppVersion(running, build: "1"))
    }

    private func offerIfIdle(_ store: AppGroupStore, _ version: String, byPerson: Bool = true) async throws -> UpdateOffer? {
        try await store.makeOffer(bundleID: visor, version: version, build: "1", offeredBy: "com.example.Shireworks", byPerson: byPerson,
                                  onlyIfIdle: true)
    }

    func testAnOrdinaryOfferIsNotOnlyIfIdle() async throws {
        let store = store()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks")
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.onlyIfIdle, false)
    }

    /// Refused for an app not installed, one that never said it honors it, and one whose other build said so.
    func testOnlyIfIdleIsRefusedUnlessTheInstalledBuildHonorsIt() async throws {
        let store = store()
        func refusal(rollback: Bool = false) async throws -> OnlyIfIdleRefused? {
            do {
                if rollback {
                    _ = try await store.offerRollback(bundleID: visor, version: "0.39.1", build: "1", offeredBy: "com.example.Shireworks",
                                                      restoreState: false, onlyIfIdle: true)
                } else {
                    _ = try await offerIfIdle(store, "0.40.1")
                }
                return nil
            } catch let refused as OnlyIfIdleRefused {
                return refused
            }
        }
        var refused = try await refusal()
        XCTAssertEqual(refused, OnlyIfIdleRefused(bundleID: visor, installed: nil))
        try await installedAnswering(store, running: "0.39.2")
        try await store.recordHonorsOnlyIfIdle(true, bundleID: visor, version: AppVersion("0.39.3", build: "1"))
        let installed = AppVersion("0.39.2", build: "1")
        refused = try await refusal()
        XCTAssertEqual(refused, OnlyIfIdleRefused(bundleID: visor, installed: installed))
        refused = try await refusal(rollback: true)
        XCTAssertEqual(refused, OnlyIfIdleRefused(bundleID: visor, installed: installed))
        let none = try await store.offer(bundleID: visor)
        XCTAssertNil(none, "nothing offered when refused")
        try await store.recordHonorsOnlyIfIdle(true, bundleID: visor, version: installed)
        refused = try await refusal()
        XCTAssertNil(refused)
        refused = try await refusal(rollback: true)
        XCTAssertNil(refused)
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.kind, .rollback)
        XCTAssertEqual(offer?.onlyIfIdle, true)
    }

    /// A launch says it only for an app with a handler that honors it, and takes back what the same version said.
    func testALaunchSaysWhetherTheHandlerHonorsOnlyIfIdle() async throws {
        let store = store(), system = FakeSystem()
        func said(handler: AutoUpdateHandler?, honors: Bool) async throws -> Bool {
            try await responder(store, system: system, handler: handler, honorsOnlyIfIdle: honors).launched()
            return try await store.honorsOnlyIfIdle(bundleID: visor, installed: AppVersion("0.39.2", build: "1"))
        }
        var honors = try await said(handler: { _ in .goAhead }, honors: true)
        XCTAssertTrue(honors)
        honors = try await said(handler: { _ in .goAhead }, honors: false)
        XCTAssertFalse(honors)
        honors = try await said(handler: nil, honors: true)
        XCTAssertFalse(honors, "the update sheet waits for a person")
    }

    /// Idle, the app goes ahead; busy, it declines with what it is doing; a deferral counts as declined.
    func testOnlyIfIdleGoesAheadOrDeclinesAndNeverWaits() async throws {
        let store = store(), system = FakeSystem()
        try await installedHonoring(store, running: "0.39.2")
        for (answer, state, note) in [(UpdateDecision.decline(reason: "2 jobs are running"), UpdateOffer.State.declined, "2 jobs are running"),
                                      (.deferUntilReady, .declined, "com.example.Visor isn't idle"), (.goAhead, .goAhead, nil as String?)] {
            let made = try await offerIfIdle(store, "0.40.1")
            XCTAssertEqual(made?.onlyIfIdle, true)
            var seen: [Bool] = []
            try await responder(store, system: system, handler: { offer in
                seen.append(offer.onlyIfIdle)
                return answer
            }, honorsOnlyIfIdle: true).launched()
            XCTAssertEqual(seen, [true])
            let offer = try await store.offer(bundleID: visor)
            XCTAssertEqual(offer?.state, state)
            XCTAssertEqual(offer?.note, note)
        }
        let requests = try await store.installRequests()
        XCTAssertEqual(requests.map(\.version), ["0.40.1"], "only the go-ahead installs")
    }

    /// It never takes the place of an ordinary offer the app may be finishing its work for, of that build or an older one.
    func testOnlyIfIdleNeverReplacesAnOrdinaryOfferStillWaiting() async throws {
        let store = store()
        try await installedHonoring(store, running: "0.39.2")
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks")
        for state in [UpdateOffer.State.offered, .deferred] {
            _ = try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.offered], to: state)
            for version in ["0.40.1", "0.41.0"] {
                let made = try await offerIfIdle(store, version)
                XCTAssertNil(made, "\(version) over one \(state.rawValue)")
            }
            let rollback = try await store.offerRollback(bundleID: visor, version: "0.39.1", build: "1", offeredBy: "com.example.Shireworks",
                                                         restoreState: false, onlyIfIdle: true)
            XCTAssertNil(rollback)
        }
        _ = try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.deferred], to: .failed)
        let made = try await offerIfIdle(store, "0.40.1")
        XCTAssertNotNil(made)
    }

    /// "Busy" then isn't "skip this build": updating automatically still offers it. A decline of an ordinary offer is.
    func testABuildDeclinedOnlyBecauseBusyIsStillOfferedAutomatically() async throws {
        let store = store()
        try await installedHonoring(store, running: "0.39.2")
        func decline() async throws {
            _ = try await store.moveOffer(bundleID: visor, version: "0.40.1", build: "1", from: [.offered], to: .declined, note: "busy")
        }
        _ = try await offerIfIdle(store, "0.40.1")
        try await decline()
        var made = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks")
        XCTAssertEqual(made?.onlyIfIdle, false)
        try await decline()
        made = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks")
        XCTAssertNil(made)
    }

    /// A person asks for the same build while the app answers "busy": that answer isn't the person's offer's, which the
    /// app is asked at once.
    func testBusyIsNotTheAnswerToAPersonsOfferMadeMeanwhile() async throws {
        let store = store(), later = self.store(at: 1_010), system = FakeSystem(), visor = visor
        try await installedHonoring(store, running: "0.39.2")
        _ = try await offerIfIdle(store, "0.40.1")
        var seen: [Bool] = []
        try await responder(store, system: system, handler: { offer in
            seen.append(offer.onlyIfIdle)
            guard offer.onlyIfIdle else { return .deferUntilReady }
            _ = try? await later.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks", byPerson: true)
            return .decline(reason: "busy")
        }, honorsOnlyIfIdle: true).launched()
        XCTAssertEqual(seen, [true, false])
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .deferred)
        XCTAssertNil(offer?.note)
    }

    // MARK: How long an install may still replace the app (0.8.0)

    func testAnOfferSaysHowLongItsInstallMayStillReplaceTheApp() async throws {
        let store = store()
        try await installedHonoring(store, running: "0.39.2")
        for (given, read) in [(240, 240), (60, 60), (59, nil), (0, nil), (-5, nil), (nil, nil)] as [(Int?, Int?)] {
            let made = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks",
                                                 byPerson: true, replaceWithin: given)
            XCTAssertEqual(made?.replaceWithin, read)
            let offer = try await store.offer(bundleID: visor)
            XCTAssertEqual(offer, made, "as it was made")
            let rollback = try await store.offerRollback(bundleID: visor, version: "0.39.1", build: "1", offeredBy: "com.example.Shireworks",
                                                         restoreState: false, replaceWithin: given)
            XCTAssertEqual(rollback?.replaceWithin, read)
            let offered = try await store.offer(bundleID: visor)
            XCTAssertEqual(offered, rollback)
            try await store.removeOffer(bundleID: visor)
        }
    }

    /// The handler reads it when it answers, and it stays with the offer as that moves.
    func testTheHandlerReadsHowLong() async throws {
        let store = store(), system = FakeSystem()
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks", replaceWithin: 240)
        var seen: [Int?] = []
        try await responder(store, system: system, handler: { offer in
            seen.append(offer.replaceWithin)
            return .goAhead
        }).look()
        XCTAssertEqual(seen, [240])
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .goAhead)
        XCTAssertEqual(offer?.replaceWithin, 240)
    }

    // MARK: Which offers give way (0.8.0)

    /// What an offer says beforehand is what makeOffer then does: every state, an older, the same and a newer build, asked by a
    /// person or not, only if idle or not, over an offer of either kind.
    func testAnOfferSaysBeforehandWhetherItGivesWay() async throws {
        let store = store()
        try await installedHonoring(store, running: "0.39.2")
        var gaveWay = 0
        for state in UpdateOffer.State.allCases {
            for version in ["0.40.0", "0.40.1", "0.40.2"] {
                for ways in 0..<8 {
                    let (byPerson, onlyIfIdle, wasOnlyIfIdle) = (ways & 1 != 0, ways & 2 != 0, ways & 4 != 0)
                    try await store.removeOffer(bundleID: visor)
                    _ = try await store.makeOffer(bundleID: visor, version: version, build: "1", offeredBy: "com.example.Shireworks", onlyIfIdle: wasOnlyIfIdle)
                    _ = try await store.moveOffer(bundleID: visor, version: version, build: "1", from: [.offered], to: state)
                    let existing = try await store.offer(bundleID: visor)
                    let said = existing?.givesWay(to: AppVersion("0.40.1", build: "1"), byPerson: byPerson, onlyIfIdle: onlyIfIdle)
                    let made = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks",
                                                         byPerson: byPerson, onlyIfIdle: onlyIfIdle)
                    XCTAssertEqual(said, made != nil, "\(state) \(version) \(ways)")
                    if made != nil { gaveWay += 1 }
                }
            }
        }
        XCTAssertGreaterThan(gaveWay, 0)
    }

    // MARK: A go-ahead taken back (0.8.0)

    /// Applications can't be opened: the app stays, and the handler is asked again an hour later, not before.
    func testAGoAheadIsTakenBackWhenApplicationsCantBeOpened() async throws {
        let store = store(), system = FakeSystem()
        await system.setHasApplications(false)
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks")
        var asked = 0
        let handler: AutoUpdateHandler = { _ in asked += 1; return .goAhead }
        let soon = responder(store, system: system, handler: handler)
        do {
            try await soon.look()
            XCTFail("the app learns that it wasn't asked for")
        } catch { XCTAssertEqual(error as? UpdateInstallError, .applicationsNotInstalled) }
        var offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .deferred)
        XCTAssertNotNil(offer?.note)
        let requests = try await store.installRequests()
        XCTAssertEqual(requests, [], "no request is left behind")
        var events = await system.events
        XCTAssertFalse(events.contains("terminate"))
        XCTAssertEqual(events.last, "changed", "Applications is told")
        try await soon.look()
        XCTAssertEqual(asked, 1, "not at once: the app hears its own signal")

        await system.setHasApplications(true)
        try await responder(store, system: system, handler: handler, now: { Date(timeIntervalSince1970: 4_600) }).look()
        XCTAssertEqual(asked, 2)
        offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .goAhead)
        XCTAssertNil(offer?.note)
        events = await system.events
        XCTAssertEqual(events.last, "terminate")
    }

    /// The app needn't wait the hour: its readiness goes ahead, and one that can't is taken back too.
    func testReadinessGoesAheadAfterOneTakenBack() async throws {
        let store = store(), system = FakeSystem()
        await system.setHasApplications(false)
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks")
        let responder = responder(store, system: system, handler: { _ in .deferUntilReady })
        try await responder.look()
        var threw = false
        do { try await responder.readyToUpdate() } catch { threw = true }
        XCTAssertTrue(threw)
        var offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .deferred)
        await system.setHasApplications(true)
        let why = try await responder.readyToUpdate()
        XCTAssertNil(why)
        offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .goAhead)
    }

    /// One to go ahead only if idle never waits: it ends, saying why.
    func testOnlyIfIdleFailsWhenApplicationsCantBeOpened() async throws {
        let store = store(), system = FakeSystem()
        await system.setHasApplications(false)
        try await installedHonoring(store, running: "0.39.2")
        _ = try await offerIfIdle(store, "0.40.1")
        try? await responder(store, system: system, handler: { _ in .goAhead }, honorsOnlyIfIdle: true).look()
        let offer = try await store.offer(bundleID: visor)
        XCTAssertEqual(offer?.state, .failed)
        XCTAssertNotNil(offer?.note)
    }

    /// The sheet asks again an hour later too.
    func testTheSheetAsksAgainAfterAGoAheadTakenBack() async throws {
        let store = store(), system = FakeSystem()
        await system.setHasApplications(false)
        _ = try await store.makeOffer(bundleID: visor, version: "0.40.1", build: "1", offeredBy: "com.example.Shireworks")
        try? await responder(store, system: system).look()
        try await responder(store, system: system).look()
        var sheets = await system.events.filter { $0.hasPrefix("sheet") }
        XCTAssertEqual(sheets.count, 1)
        await system.setHasApplications(true)
        try await responder(store, system: system, now: { Date(timeIntervalSince1970: 4_600) }).look()
        sheets = await system.events.filter { $0.hasPrefix("sheet") }
        XCTAssertEqual(sheets.count, 2)
    }
}
