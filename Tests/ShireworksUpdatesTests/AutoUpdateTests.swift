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
                           handler: AutoUpdateHandler? = nil, installHook: AutoUpdateInstaller? = nil,
                           now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_000) }) -> OfferResponder {
        let app = InstalledApp(bundleID: visor, version: version, build: "1")
        let installer = UpdateInstaller(store: store, system: system, platform: .macOS, handler: nil, requester: visor,
                                        now: { Date(timeIntervalSince1970: 50) })
        return OfferResponder(store: store, app: app, installer: installer, system: system, handler: handler, installHook: installHook,
                              installsFromZip: false, now: now)
    }

    // MARK: The database

    func testTheDatabaseMovesToItsSixthMigration() async throws {
        _ = try await store().records()
        let database = try Database(path: temporary.file.path)
        XCTAssertEqual(try database.query("PRAGMA user_version") { $0.int(0) }, [6])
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
}
