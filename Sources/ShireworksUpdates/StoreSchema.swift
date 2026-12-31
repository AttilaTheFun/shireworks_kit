import Foundation
import SwiftSQL

/// The shared database's tables, made and moved on by numbered migrations:
/// SQLite's `user_version` says how many have run. Migrations only add
/// (tables, columns), so an app built before a migration reads and writes
/// a database that has it; one is never changed once released.
enum StoreSchema {
    static let migrations: [String] = [
        // 1: the apps, by bundle id (a beta's is a row of its own), and the
        // Mac's install requests, one a bundle id. Times are seconds since
        // 1970.
        """
        CREATE TABLE apps (
            bundle_id TEXT PRIMARY KEY NOT NULL,
            latest_version TEXT,
            latest_build TEXT,
            install_url TEXT,
            installed_version TEXT,
            installed_build TEXT,
            updated_at REAL NOT NULL
        );
        CREATE TABLE requests (
            bundle_id TEXT PRIMARY KEY NOT NULL,
            version TEXT NOT NULL,
            build TEXT,
            requested_by TEXT NOT NULL,
            requested_at REAL NOT NULL
        );
        """,
        // 2: the installed build's variant (its Info.plist's BuildVariant:
        // Alpha, Beta, AdHoc, Production), written with its version, as one
        // bundle id is one app installed at a time, whichever it is.
        """
        ALTER TABLE apps ADD COLUMN installed_variant TEXT;
        """,
        // 3: updating automatically on a Mac (docs/Updates.md): which apps
        // answer offers (UpdateKit 0.13 and later, written at launch), each
        // app's "Update automatically", and the offers, one a bundle id.
        """
        ALTER TABLE apps ADD COLUMN answers_offers INTEGER;
        CREATE TABLE auto_update (
            bundle_id TEXT PRIMARY KEY NOT NULL,
            enabled INTEGER NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE offers (
            bundle_id TEXT PRIMARY KEY NOT NULL,
            version TEXT NOT NULL,
            build TEXT,
            state TEXT NOT NULL,
            note TEXT,
            bundle_path TEXT,
            offered_by TEXT NOT NULL,
            offered_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        """,
        // 4: which apps that install themselves take their build as its zip
        // (UpdateKit 0.18, their Info.plist's UpdateKitInstallsFromZip),
        // which their own installer service unpacks outside the sandbox
        // (docs/Installing.md), written at launch with answers_offers; and
        // a zip handed over's SHA-256 and the app's name, which that
        // service is asked to install it by.
        """
        ALTER TABLE apps ADD COLUMN installs_from_zip INTEGER;
        ALTER TABLE offers ADD COLUMN bundle_sha256 TEXT;
        ALTER TABLE offers ADD COLUMN bundle_name TEXT;
        """,
        // 5: whether a person asked for the offer (Install or Update in
        // Shireworks) rather than "Update automatically" making it: an
        // offer from before says no.
        """
        ALTER TABLE offers ADD COLUMN requested_by_person INTEGER NOT NULL DEFAULT 0;
        """,
        // 6: rollbacks (shireworks_kit 0.5.0): an offer's kind (an offer from before is an update) and whether the app
        // restores its older build's state; and the version of an app that said it answers rollbacks, so a build
        // rolled back to (which may not) isn't taken at the newer one's word.
        """
        ALTER TABLE offers ADD COLUMN kind TEXT NOT NULL DEFAULT 'update';
        ALTER TABLE offers ADD COLUMN restore_state INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE apps ADD COLUMN answers_rollbacks_version TEXT;
        """,
        // 7: offers to go ahead only if the app is idle (shireworks_kit 0.7.0; an offer from before isn't one), and the
        // version of an app that said it honors them, as for rollbacks: an app that doesn't would wait, unsaid.
        """
        ALTER TABLE offers ADD COLUMN only_if_idle INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE apps ADD COLUMN honors_only_if_idle_version TEXT;
        """,
        // 8: how many seconds after an app's go-ahead its install may still replace it (shireworks_kit 0.8.0): null, not
        // said, for an offer from before.
        """
        ALTER TABLE offers ADD COLUMN replace_within INTEGER;
        """,
    ]

    /// Write-ahead logging, so one app reads while another writes (the mode
    /// stays with the file), then the migrations this database lacks, in
    /// one transaction that takes the write lock first: of two processes
    /// opening a new database at once, one makes the tables and the other
    /// finds them made.
    static func prepare(_ connection: Connection) throws {
        try writeAheadLog(connection)
        try connection.execute("PRAGMA synchronous = NORMAL")
        try connection.transaction(.immediate) { connection in
            let version = try connection.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
            guard version < migrations.count else { return }
            for migration in migrations[version...] { try connection.execute(migration) }
            try connection.execute("PRAGMA user_version = \(migrations.count)")
        }
    }

    /// Write-ahead logging, unless the file has it already. Switching takes
    /// the whole file, and SQLite answers busy at once there (the busy
    /// timeout is not asked, as Apple's SQLite shows when two processes
    /// open a new database together), so a busy switch is tried again for
    /// up to five seconds; the other process has usually switched it by then.
    static func writeAheadLog(_ connection: Connection) throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            do {
                if try mode(connection, "PRAGMA journal_mode") == "wal" { return }
                // Answers the mode it is in after: still the old one when
                // another connection held the file.
                if try mode(connection, "PRAGMA journal_mode = WAL") == "wal" { return }
                guard ContinuousClock.now < deadline else {
                    throw SQLiteError(extendedCode: 5 /* SQLITE_BUSY */, message: "the database could not be put in write-ahead-log mode")
                }
            } catch let error as SQLiteError where error.isBusy && ContinuousClock.now < deadline {
                // Busy: tried again below.
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    private static func mode(_ connection: Connection, _ sql: String) throws -> String? {
        try connection.query(sql) { $0.text(0) }.first??.lowercased()
    }
}
