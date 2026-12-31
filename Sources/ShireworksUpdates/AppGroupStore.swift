import Foundation
import SwiftSQL
#if canImport(Darwin)
import os
#endif

/// The database Applications and the apps it distributes share, in their
/// app group's container: each app's newest build, which Applications
/// writes, and the build installed, which each app writes of itself
/// (`AppRecord`); and, on a Mac, the apps' install requests to
/// Applications (`InstallRequest`).
///
/// Several processes use it at once: SQLite in write-ahead-log mode, a busy
/// timeout for another's write, and a connection opened for each call and
/// closed after it. None is held open, so no lock on a file in the shared
/// container is held while an iPhone app is suspended, which iOS ends the
/// app for (0xdead10cc); opening one costs less than the launch it serves.
public actor AppGroupStore {
    /// The database's name in the group's container.
    /// Its name from before the library was UpdateKit, kept: Applications
    /// and every app share this one file.
    public static let fileName = "ApplicationUpdates.sqlite"

    public nonisolated let fileURL: URL
    private let now: @Sendable () -> Date
    /// The tables made in this process already.
    private var prepared = false

    /// The database at `fileURL`, made on first use. `now` is when a write
    /// happens (tests fix it).
    public init(fileURL: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.now = now
    }

    /// The variable naming the folder that stands for the app group's
    /// container where there are no app groups (Linux, Windows): a test or a
    /// headless build sets it. On a Mac only ad hoc code honours it (`appGroup`).
    public static let containerVariable = "UPDATEKIT_APP_GROUP_CONTAINER"

    #if canImport(Darwin)
    /// The database in an app group's container: the one given, else the
    /// one the app's Info.plist names (`UpdateKitInfo`). Throws when there
    /// is none, or the app has no such container: its entitlements and
    /// profile don't grant the group.
    ///
    /// An ad hoc build (its running code signed with no team: SecCode's
    /// signing information, never anything the bundle says) can't hold an
    /// app group, so a test of two apps' offers on a throwaway test Mac (a
    /// rollback's, 2026-12-17) gives the database a folder instead:
    /// `UPDATEKIT_APP_GROUP_CONTAINER` (or `-UpdateKitAppGroupContainer`), an
    /// absolute path, used only by ad hoc code and logged loudly whenever it
    /// is, on a Mac alone (SecCode is macOS's). A team-signed build never honours it.
    public static func appGroup(_ given: String? = nil) throws -> AppGroupStore {
        #if os(macOS)
        if let folder = adHocContainer(environment: ProcessInfo.processInfo.environment, defaults: .standard, code: runningCode) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                throw AppGroupStoreError.noContainer(appGroup: folder.path)
            }
            return AppGroupStore(fileURL: folder.appendingPathComponent(fileName))
        }
        #endif
        guard let identifier = given ?? UpdateKitInfo.mainAppGroup else { throw AppGroupStoreError.noAppGroup }
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else {
            throw AppGroupStoreError.noContainer(appGroup: identifier)
        }
        return AppGroupStore(fileURL: container.appendingPathComponent(fileName))
    }

    #if os(macOS)
    /// What signed the running code, as SecCode says: a team; no team, ad hoc (or not signed at all); no team, signed
    /// with a certificate not Apple's (a test Mac's own, 0.5.2); or unreadable.
    enum RunningCode: Equatable, Sendable {
        case team(String)
        case adHoc
        case noTeam
        case unreadable

        /// Whether it may name the shared database's folder: a build with no team, ad hoc or not; never a team's or
        /// one whose signature can't be read.
        var mayNameFolder: Bool { self == .adHoc || self == .noTeam }
    }

    /// The running code's signer (tests replace it).
    nonisolated(unsafe) static var runningCode: @Sendable () -> RunningCode = { RunningSignature.current() }

    /// The defaults key (a launch argument, `-UpdateKitAppGroupContainer <path>`) beside the variable.
    public static let containerDefaultsKey = "UpdateKitAppGroupContainer"

    /// The folder a build with no team (ad hoc, or a test certificate's) has its database in: the variable's, else the default's, an absolute path; nil for
    /// any other code (a team's, or one whose signature can't be read) or none given. Logged loudly when used.
    static func adHocContainer(environment: [String: String], defaults: UserDefaults, code: () -> RunningCode) -> URL? {
        let named = environment[containerVariable].flatMap { $0.isEmpty ? nil : $0 }
            ?? defaults.string(forKey: containerDefaultsKey).flatMap { $0.isEmpty ? nil : $0 }
        guard let named else { return nil }
        let signer = code()
        guard signer.mayNameFolder else {
            Logger(subsystem: "UpdateKit", category: "store").error(
                "\(containerVariable, privacy: .public) ignored: this build's signature is \(String(describing: signer), privacy: .public), not one with no team")
            return nil
        }
        guard named.hasPrefix("/") else {
            Logger(subsystem: "UpdateKit", category: "store").error(
                "\(containerVariable, privacy: .public) ignored: not an absolute path")
            return nil
        }
        let words = notice(folder: named, signer: signer)
        Logger(subsystem: "UpdateKit", category: "store").fault("\(words, privacy: .public)")
        FileHandle.standardError.write(Data((words + "\n").utf8))
        return URL(fileURLWithPath: named, isDirectory: true)
    }

    /// The loud line when the folder is used, naming which case let it: `.adHoc` or `.noTeam`.
    static func notice(folder: String, signer: RunningCode) -> String {
        let which = signer == .adHoc ? ".adHoc (ad hoc, no team)" : ".noTeam (signed with no team identifier)"
        return "UpdateKit: this build's signature is \(which): its shared database is in \(folder), not an app group "
            + "(\(containerVariable)): a test's, never a release's."
    }
    #endif
    #else
    /// The database in a folder standing for an app group's container: the
    /// one `UPDATEKIT_APP_GROUP_CONTAINER` names, else the user's data folder's
    /// (`$XDG_DATA_HOME`, or ~/.local/share) folder of the group's name, made
    /// if missing. Throws when no group is given or named (`UpdateKitInfo`).
    public static func appGroup(_ given: String? = nil) throws -> AppGroupStore {
        guard let identifier = given ?? UpdateKitInfo.mainAppGroup else { throw AppGroupStoreError.noAppGroup }
        let environment = ProcessInfo.processInfo.environment
        let container: URL
        if let named = environment[containerVariable], !named.isEmpty {
            container = URL(fileURLWithPath: named, isDirectory: true)
        } else {
            let data = environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share", isDirectory: true)
            container = data.appendingPathComponent(identifier, isDirectory: true)
        }
        do {
            try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        } catch {
            throw AppGroupStoreError.noContainer(appGroup: identifier)
        }
        return AppGroupStore(fileURL: container.appendingPathComponent(fileName))
    }
    #endif

    // MARK: Apps

    /// The app's installed build, its version and its variant, written when
    /// it differs from what the row says (another variant of the same
    /// version too: the last launched is the one installed): whether it did.
    @discardableResult
    public func recordInstalled(bundleID: String, version: String, build: String?, variant: String? = nil) throws -> Bool {
        try withConnection { connection in
            try connection.run("""
                INSERT INTO apps (bundle_id, installed_version, installed_build, installed_variant, updated_at) VALUES (?1, ?2, ?3, ?4, ?5)
                ON CONFLICT (bundle_id) DO UPDATE SET installed_version = excluded.installed_version,
                    installed_build = excluded.installed_build, installed_variant = excluded.installed_variant,
                    updated_at = excluded.updated_at
                WHERE installed_version IS NOT excluded.installed_version OR installed_build IS NOT excluded.installed_build
                    OR installed_variant IS NOT excluded.installed_variant
                """, bundleID, version, build, variant, now().timeIntervalSince1970) > 0
        }
    }

    /// The newest builds, as Applications synced them, each written where it
    /// differs, in one transaction: whether any did.
    @discardableResult
    public func setLatest(_ builds: [LatestBuild]) throws -> Bool {
        let time = now().timeIntervalSince1970
        return try withConnection { connection in
            try connection.transaction(.immediate) { connection in
                var changed = false
                for build in builds {
                    let rows = try connection.run("""
                        INSERT INTO apps (bundle_id, latest_version, latest_build, install_url, updated_at) VALUES (?1, ?2, ?3, ?4, ?5)
                        ON CONFLICT (bundle_id) DO UPDATE SET latest_version = excluded.latest_version,
                            latest_build = excluded.latest_build, install_url = excluded.install_url, updated_at = excluded.updated_at
                        WHERE latest_version IS NOT excluded.latest_version OR latest_build IS NOT excluded.latest_build
                            OR install_url IS NOT excluded.install_url
                        """, build.bundleID, build.version, build.build, build.installURL?.absoluteString, time)
                    changed = changed || rows > 0
                }
                return changed
            }
        }
    }

    /// A newest build an app learned of itself, from its own releases
    /// (`ReleaseChecker`): written only where the row knows of none, or of
    /// an older one, in one transaction that takes the write lock first, so
    /// it never lowers what Applications wrote. Its install URL is written
    /// with it (none, from a direct check), so an older build's install link
    /// is never left beside a newer version. Whether it was written.
    /// (`setLatest`, Applications', writes what it is given.)
    @discardableResult
    public func offerLatest(_ build: LatestBuild) throws -> Bool {
        let time = now().timeIntervalSince1970
        let offered = AppVersion(build.version, build: build.build)
        return try withConnection { connection in
            try connection.transaction(.immediate) { connection in
                let known = try connection.query("SELECT latest_version, latest_build FROM apps WHERE bundle_id = ?1", build.bundleID) { row in
                    row.text(0).map { AppVersion($0, build: row.text(1)) }
                }.first.flatMap { $0 }
                if let known, !(known < offered) { return false }
                try connection.run("""
                    INSERT INTO apps (bundle_id, latest_version, latest_build, install_url, updated_at) VALUES (?1, ?2, ?3, ?4, ?5)
                    ON CONFLICT (bundle_id) DO UPDATE SET latest_version = excluded.latest_version,
                        latest_build = excluded.latest_build, install_url = excluded.install_url, updated_at = excluded.updated_at
                    """, build.bundleID, build.version, build.build, build.installURL?.absoluteString, time)
                return true
            }
        }
    }

    /// An app's row, or nil when neither it nor Applications has written one.
    public func record(bundleID: String) throws -> AppRecord? {
        try withConnection { connection in
            try connection.query("SELECT \(Self.columns) FROM apps WHERE bundle_id = ?1", bundleID, row: Self.record).first
        }
    }

    /// Every app's row, by bundle id.
    public func records() throws -> [AppRecord] {
        try withConnection { connection in
            try connection.query("SELECT \(Self.columns) FROM apps ORDER BY bundle_id", row: Self.record)
        }
    }

    // MARK: Install requests (the Mac)

    /// Asks Applications to install an app: replaces the app's earlier request.
    public func requestInstall(_ request: InstallRequest) throws {
        try withConnection { connection in
            try connection.run("""
                INSERT OR REPLACE INTO requests (bundle_id, version, build, requested_by, requested_at) VALUES (?1, ?2, ?3, ?4, ?5)
                """, request.bundleID, request.version, request.build, request.requestedBy, request.requestedAt.timeIntervalSince1970)
        }
    }

    /// Takes back an app's request (Applications could not be opened).
    public func cancelInstallRequest(bundleID: String) throws {
        try withConnection { connection in
            try connection.run("DELETE FROM requests WHERE bundle_id = ?1", bundleID)
        }
    }

    /// The requests waiting, oldest first, left in place.
    public func installRequests() throws -> [InstallRequest] {
        try withConnection { try Self.requests($0) }
    }

    /// The requests waiting, oldest first, taken: each goes to one taker,
    /// however many copies of Applications look at once.
    public func takeInstallRequests() throws -> [InstallRequest] {
        try withConnection { connection in
            try connection.transaction(.immediate) { connection in
                let taken = try Self.requests(connection)
                try connection.execute("DELETE FROM requests")
                return taken
            }
        }
    }

    // MARK: Updating automatically (the Mac)

    /// Turns an app's "Update automatically" on or off: shared by every
    /// Applications (the app, Shireworks' tab).
    public func setAutoUpdate(_ enabled: Bool, bundleID: String) throws {
        let time = now().timeIntervalSince1970
        try withConnection { connection in
            try connection.run("""
                INSERT INTO auto_update (bundle_id, enabled, updated_at) VALUES (?1, ?2, ?3)
                ON CONFLICT (bundle_id) DO UPDATE SET enabled = excluded.enabled, updated_at = excluded.updated_at
                """, bundleID, enabled ? 1 : 0, time)
        }
    }

    /// The apps whose "Update automatically" is on (off for any not here).
    public func autoUpdating() throws -> Set<String> {
        try withConnection { connection in
            Set(try connection.query("SELECT bundle_id FROM auto_update WHERE enabled = 1") { $0.text(0) ?? "" })
        }
    }

    /// Says that this app answers offers (UpdateKit 0.13 and later), at its
    /// launch: Applications then asks it, while it runs, rather than waiting
    /// for it to quit. And whether, installing itself, it takes its build as
    /// its zip (UpdateKit 0.18: `UpdateKitInfo.installsFromZipKey`).
    public func recordAnswersOffers(bundleID: String, installsFromZip: Bool) throws {
        let time = now().timeIntervalSince1970
        try withConnection { connection in
            try connection.run("""
                INSERT INTO apps (bundle_id, answers_offers, installs_from_zip, updated_at) VALUES (?1, 1, ?2, ?3)
                ON CONFLICT (bundle_id) DO UPDATE SET answers_offers = 1, installs_from_zip = ?2
                WHERE answers_offers IS NOT 1 OR installs_from_zip IS NOT ?2
                """, bundleID, installsFromZip ? 1 : 0, time)
        }
    }

    /// Whether an app that installs itself has said it takes its build as
    /// its zip: Applications then hands it the checked zip, for its own
    /// installer service, rather than installing the build for it.
    public func installsFromZip(bundleID: String) throws -> Bool {
        try withConnection { connection in
            try connection.query("SELECT installs_from_zip FROM apps WHERE bundle_id = ?1", bundleID) { $0.int(0) }.first == 1
        }
    }

    /// Says that this app, running `version`, answers rollback offers (shireworks_kit 0.5.0 and later), at its launch.
    public func recordAnswersRollbacks(bundleID: String, version: AppVersion) throws {
        let time = now().timeIntervalSince1970
        let said = version.description
        try withConnection { connection in
            try connection.run("""
                INSERT INTO apps (bundle_id, answers_rollbacks_version, updated_at) VALUES (?1, ?2, ?3)
                ON CONFLICT (bundle_id) DO UPDATE SET answers_rollbacks_version = ?2 WHERE answers_rollbacks_version IS NOT ?2
                """, bundleID, said, time)
        }
    }

    /// Whether an app running `installed` said, running that very build, that it answers rollbacks: a build rolled back
    /// to with an older kit never said so, whatever the newer one did.
    public func answersRollbacks(bundleID: String, installed: AppVersion) throws -> Bool {
        try withConnection { connection in
            try connection.query("SELECT answers_rollbacks_version FROM apps WHERE bundle_id = ?1", bundleID) { $0.text(0) }
                .first.flatMap { $0 } == installed.description
        }
    }

    /// Says whether this app, running `version`, honors an offer's `onlyIfIdle` (shireworks_kit 0.7.0 and later), at its
    /// launch: a build that doesn't takes back what the same version said before.
    public func recordHonorsOnlyIfIdle(_ honors: Bool, bundleID: String, version: AppVersion) throws {
        let time = now().timeIntervalSince1970
        let said = honors ? version.description : nil
        try withConnection { connection in
            try connection.run("""
                INSERT INTO apps (bundle_id, honors_only_if_idle_version, updated_at) VALUES (?1, ?2, ?3)
                ON CONFLICT (bundle_id) DO UPDATE SET honors_only_if_idle_version = ?2 WHERE honors_only_if_idle_version IS NOT ?2
                """, bundleID, said, time)
        }
    }

    /// Whether an app running `installed` said, running that very build, that it honors an offer's `onlyIfIdle`.
    public func honorsOnlyIfIdle(bundleID: String, installed: AppVersion) throws -> Bool {
        try withConnection { try Self.honorsOnlyIfIdle(bundleID, installed: installed, $0) }
    }

    private static func honorsOnlyIfIdle(_ bundleID: String, installed: AppVersion, _ connection: Connection) throws -> Bool {
        try connection.query("SELECT honors_only_if_idle_version FROM apps WHERE bundle_id = ?1", bundleID) { $0.text(0) }
            .first.flatMap { $0 } == installed.description
    }

    /// Whether an `onlyIfIdle` offer would take the place of one the app has yet to answer or put off: that one may have
    /// the app finishing its work already, and declining the new one would lose it.
    private static func wouldLoseAWaitingOffer(_ existing: UpdateOffer) -> Bool {
        !existing.onlyIfIdle && [.offered, .deferred].contains(existing.state)
    }

    /// Offers an app an older build to roll back to (a person's asking, in Shireworks), replacing its offer unless one is
    /// under way (gone ahead, handed over, installing): the offer made, or nil. Refused (`RollbackRefused`) unless the
    /// build installed is one that said it answers rollbacks (`answersRollbacks`), and the build offered is older than
    /// it: an app that doesn't answer them takes an older build for no offer, and would never drain (Manager's review
    /// of #16: the store refuses, not each caller).
    ///
    /// `onlyIfIdle`: as for `makeOffer`, refused with `OnlyIfIdleRefused`. `replaceWithin`: as for `makeOffer`.
    public func offerRollback(bundleID: String, version: String, build: String?, offeredBy: String,
                              restoreState: Bool, onlyIfIdle: Bool = false, replaceWithin: Int? = nil) throws -> UpdateOffer? {
        let time = now()
        let offered = AppVersion(version, build: build)
        return try withConnection { connection in
            try connection.transaction(.immediate) { connection in
                let app = try connection.query("SELECT installed_version, installed_build, answers_rollbacks_version FROM apps WHERE bundle_id = ?1",
                                               bundleID) { row in (row.text(0), row.text(1), row.text(2)) }.first
                guard let installedVersion = app?.0 else { throw RollbackRefused(bundleID: bundleID, reason: .notInstalled) }
                let installed = AppVersion(installedVersion, build: app?.1)
                guard app?.2 == installed.description else {
                    throw RollbackRefused(bundleID: bundleID, reason: .doesNotAnswer(installed: installed))
                }
                guard offered < installed else {
                    throw RollbackRefused(bundleID: bundleID, reason: .notOlder(offered: offered, installed: installed))
                }
                if onlyIfIdle, try !Self.honorsOnlyIfIdle(bundleID, installed: installed, connection) {
                    throw OnlyIfIdleRefused(bundleID: bundleID, installed: installed)
                }
                if let existing = try Self.offer(bundleID, connection) {
                    guard [.offered, .deferred, .declined, .installed, .failed].contains(existing.state) else { return nil }
                    if onlyIfIdle, Self.wouldLoseAWaitingOffer(existing) { return nil }
                }
                let offer = UpdateOffer(bundleID: bundleID, version: version, build: build, offeredBy: offeredBy, offeredAt: time,
                                        byPerson: true, kind: .rollback, restoreState: restoreState, onlyIfIdle: onlyIfIdle,
                                        replaceWithin: replaceWithin)
                try connection.run("""
                    INSERT OR REPLACE INTO offers (bundle_id, version, build, state, note, bundle_path, offered_by, offered_at, updated_at,
                        requested_by_person, kind, restore_state, only_if_idle, replace_within)
                    VALUES (?1, ?2, ?3, ?4, NULL, NULL, ?5, ?6, ?6, 1, 'rollback', ?7, ?8, ?9)
                    """, bundleID, version, build, offer.state.rawValue, offeredBy, time.timeIntervalSince1970, restoreState ? 1 : 0,
                    onlyIfIdle ? 1 : 0, offer.replaceWithin)
                return offer
            }
        }
    }

    /// Whether an app has said it answers offers.
    public func answersOffers(bundleID: String) throws -> Bool {
        try withConnection { connection in
            try connection.query("SELECT answers_offers FROM apps WHERE bundle_id = ?1", bundleID) { $0.int(0) }.first == 1
        }
    }

    /// Makes an offer, unless there is one already of this build or a newer
    /// one, or the app declined this build: the offer made, or nil. In one
    /// transaction that takes the write lock first, so of two Applications
    /// offering at once one makes it, and carries it out.
    ///
    /// `byPerson`: a person asked for it (Install or Update in Shireworks),
    /// for an app whether or not its "Update automatically" is on (that
    /// setting is the distributor's to read, not this call's). A person's
    /// offer of the build already offered replaces that offer when it is
    /// waiting, deferred, declined or failed, so the app asks again at once;
    /// never one under way or installed.
    ///
    /// `onlyIfIdle`: the app goes ahead now or declines, never waiting for its work to end. Refused (`OnlyIfIdleRefused`)
    /// unless the build installed said it honors that (`honorsOnlyIfIdle`): any other would wait, unsaid. It never
    /// replaces an ordinary offer the app has yet to answer or put off (nil), and once declined it stands in the way of
    /// no ordinary offer of the same build.
    ///
    /// `replaceWithin`: how many seconds after the go-ahead the install may still replace the app
    /// (`UpdateOffer.replaceWithin`). Whoever says it must hold to it.
    public func makeOffer(bundleID: String, version: String, build: String?, offeredBy: String,
                          byPerson: Bool = false, onlyIfIdle: Bool = false, replaceWithin: Int? = nil) throws -> UpdateOffer? {
        let time = now()
        let offered = AppVersion(version, build: build)
        return try withConnection { connection in
            try connection.transaction(.immediate) { connection in
                if onlyIfIdle {
                    let installed = try connection.query("SELECT installed_version, installed_build FROM apps WHERE bundle_id = ?1", bundleID) { row in
                        row.text(0).map { AppVersion($0, build: row.text(1)) }
                    }.first.flatMap { $0 }
                    guard let installed, try Self.honorsOnlyIfIdle(bundleID, installed: installed, connection) else {
                        throw OnlyIfIdleRefused(bundleID: bundleID, installed: installed)
                    }
                }
                if let existing = try Self.offer(bundleID, connection) {
                    if onlyIfIdle, Self.wouldLoseAWaitingOffer(existing) { return nil }
                    // A settled offer of an older build is replaced; any other
                    // of an older build too, once that build is overtaken (a
                    // deferred one is offered again as the newer build).
                    // One of this build or newer stands, but for a person's
                    // asking again for this build, and for one declined only
                    // because the app was busy.
                    if existing.appVersion < offered {
                        guard [.offered, .deferred, .declined, .installed, .failed].contains(existing.state) else { return nil }
                    } else {
                        let wasBusy = existing.onlyIfIdle && existing.state == .declined && !onlyIfIdle
                        guard byPerson || wasBusy, existing.appVersion == offered,
                              [.offered, .deferred, .declined, .failed].contains(existing.state) else { return nil }
                    }
                }
                let offer = UpdateOffer(bundleID: bundleID, version: version, build: build, offeredBy: offeredBy, offeredAt: time,
                                        byPerson: byPerson, onlyIfIdle: onlyIfIdle, replaceWithin: replaceWithin)
                try connection.run("""
                    INSERT OR REPLACE INTO offers (bundle_id, version, build, state, note, bundle_path, offered_by, offered_at, updated_at,
                        requested_by_person, only_if_idle, replace_within)
                    VALUES (?1, ?2, ?3, ?4, NULL, NULL, ?5, ?6, ?6, ?7, ?8, ?9)
                    """, bundleID, version, build, offer.state.rawValue, offeredBy, time.timeIntervalSince1970, byPerson ? 1 : 0,
                    onlyIfIdle ? 1 : 0, offer.replaceWithin)
                return offer
            }
        }
    }

    /// An app's offer, or nil.
    public func offer(bundleID: String) throws -> UpdateOffer? {
        try withConnection { try Self.offer(bundleID, $0) }
    }

    /// Every offer, by bundle id.
    public func offers() throws -> [UpdateOffer] {
        try withConnection { connection in
            try connection.query("SELECT \(Self.offerColumns) FROM offers ORDER BY bundle_id", row: Self.offer)
        }
    }

    /// Moves an offer on, if it is still of this build and in one of the
    /// states given (another process may have moved it first): whether it
    /// did. `note`, `bundle` and the zip's SHA-256 and name are written as
    /// given (nil clears them). With `offeredAt`, only the offer made then:
    /// not one of the same build that replaced it.
    @discardableResult
    public func moveOffer(bundleID: String, version: String, build: String?, from states: Set<UpdateOffer.State>,
                          to state: UpdateOffer.State, note: String? = nil, bundle: URL? = nil, bundleSHA256: String? = nil,
                          bundleName: String? = nil, offeredAt: Date? = nil) throws -> Bool {
        let time = now().timeIntervalSince1970
        return try withConnection { connection in
            try connection.transaction(.immediate) { connection in
                guard let existing = try Self.offer(bundleID, connection), existing.version == version, existing.build == build,
                      states.contains(existing.state), offeredAt == nil || existing.offeredAt == offeredAt else { return false }
                try connection.run("""
                    UPDATE offers SET state = ?2, note = ?3, bundle_path = ?4, updated_at = ?5, bundle_sha256 = ?6, bundle_name = ?7
                    WHERE bundle_id = ?1
                    """, bundleID, state.rawValue, note, bundle?.path, time, bundleSHA256, bundleName)
                return true
            }
        }
    }

    /// Forgets an app's offer.
    public func removeOffer(bundleID: String) throws {
        try withConnection { connection in
            try connection.run("DELETE FROM offers WHERE bundle_id = ?1", bundleID)
        }
    }

    // MARK: The connection

    /// Opens the database for `body` and closes it after; the tables made
    /// first, the first time in this process.
    @discardableResult
    private func withConnection<T>(_ body: (Connection) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try Database(path: fileURL.path)
        defer { database.close() }
        return try database.withConnection { connection in
            if !prepared {
                try StoreSchema.prepare(connection)
                prepared = true
            }
            return try body(connection)
        }
    }

    private static let columns = "bundle_id, latest_version, latest_build, install_url, installed_version, installed_build, updated_at, installed_variant"

    private static func record(_ row: Row) -> AppRecord {
        AppRecord(bundleID: row.text(0) ?? "", latestVersion: row.text(1), latestBuild: row.text(2),
                  installURL: row.text(3).flatMap(URL.init(string:)), installedVersion: row.text(4), installedBuild: row.text(5),
                  installedVariant: row.text(7), updatedAt: Date(timeIntervalSince1970: row.double(6)))
    }

    private static let offerColumns =
        "bundle_id, version, build, state, note, bundle_path, offered_by, offered_at, updated_at, bundle_sha256, bundle_name, requested_by_person, kind, restore_state, only_if_idle, replace_within"

    private static func offer(_ bundleID: String, _ connection: Connection) throws -> UpdateOffer? {
        try connection.query("SELECT \(offerColumns) FROM offers WHERE bundle_id = ?1", bundleID, row: offer).first
    }

    private static func offer(_ row: Row) -> UpdateOffer {
        UpdateOffer(bundleID: row.text(0) ?? "", version: row.text(1) ?? "", build: row.text(2),
                    state: UpdateOffer.State(rawValue: row.text(3) ?? "") ?? .offered, note: row.text(4),
                    bundle: row.text(5).map { URL(fileURLWithPath: $0) }, bundleSHA256: row.text(9), bundleName: row.text(10),
                    offeredBy: row.text(6) ?? "",
                    offeredAt: Date(timeIntervalSince1970: row.double(7)), updatedAt: Date(timeIntervalSince1970: row.double(8)),
                    byPerson: row.int(11) == 1, kind: UpdateOffer.Kind(rawValue: row.text(12) ?? "") ?? .update,
                    restoreState: row.int(13) == 1, onlyIfIdle: row.int(14) == 1,
                    // Null reads as 0: not said, as anything under a minute.
                    replaceWithin: row.int(15))
    }

    private static func requests(_ connection: Connection) throws -> [InstallRequest] {
        try connection.query("SELECT bundle_id, version, build, requested_by, requested_at FROM requests ORDER BY requested_at, bundle_id") { row in
            InstallRequest(bundleID: row.text(0) ?? "", version: row.text(1) ?? "", build: row.text(2), requestedBy: row.text(3) ?? "",
                           requestedAt: Date(timeIntervalSince1970: row.double(4)))
        }
    }
}

/// Why `AppGroupStore.offerRollback` made no offer: the app isn't recorded as installed, its installed build doesn't
/// answer rollbacks (built with a Shireworks Kit before 0.5.0), or the build offered isn't older than it.
public struct RollbackRefused: Error, LocalizedError, Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        case notInstalled
        case doesNotAnswer(installed: AppVersion)
        case notOlder(offered: AppVersion, installed: AppVersion)
    }

    public let bundleID: String
    public let reason: Reason

    public var errorDescription: String? {
        switch reason {
        case .notInstalled:
            "\(bundleID) isn't installed here, so there's nothing to roll back."
        case .doesNotAnswer(let installed):
            "\(bundleID) \(installed) can't be rolled back from here: it doesn't answer rollbacks (it needs Shireworks Kit 0.5.0 or later)."
        case .notOlder(let offered, let installed):
            "\(offered) isn't older than \(bundleID) \(installed), so it's no rollback."
        }
    }
}

/// Why `AppGroupStore.makeOffer` or `offerRollback` made no `onlyIfIdle` offer: the build installed never said it honors
/// that (or none is recorded as installed), so it could wait for its work to end instead of declining.
public struct OnlyIfIdleRefused: Error, LocalizedError, Equatable, Sendable {
    public let bundleID: String
    /// The build installed; nil when none is recorded.
    public let installed: AppVersion?

    public var errorDescription: String? {
        guard let installed else { return "\(bundleID) isn't installed here, so it can't be asked to update only if it's idle." }
        return "\(bundleID) \(installed) can't be asked to update only if it's idle: it hasn't said it honors that."
    }
}
