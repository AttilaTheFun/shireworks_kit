import Foundation
import ShireworksUpdates

/// Where apps leave their reports for Shireworks: a folder in the app group's container, beside the database Updates
/// shares. One file a report, each written whole and then named, so none is read half written and no lock is held
/// while an iPhone app is suspended.
///
/// Shireworks says there that it takes them, while it has somewhere to pass them on to, and says so again each time it
/// runs. An app whose Shireworks hasn't for `patience` (it was removed, say) files on GitHub as before.
public struct ReportOutbox: Sendable {
    /// How long Shireworks' word holds.
    public static let patience: TimeInterval = 14 * 24 * 60 * 60
    /// The most reports that wait. Past it an app keeps its report, or files it on GitHub.
    public static let limit = 100

    public struct Full: Error, LocalizedError, CustomStringConvertible, Equatable {
        /// What the composer shows.
        public var description: String { "Too many reports wait for Shireworks on this device. Open Shireworks, then try again." }
        public var errorDescription: String? { description }
    }

    public let folder: URL
    private let now: @Sendable () -> Date

    /// The outbox in `folder`, which is made on first use.
    public init(folder: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.folder = folder
        self.now = now
    }

    /// The one of the app group the app's Info.plist names (`UpdateKitAppGroup`); nil where there is none, or the app has no
    /// such container. Off Apple's systems there is none: apps there share no folder.
    public static let main: ReportOutbox? = {
        #if canImport(Darwin)
        return (try? AppGroupStore.appGroup()).map {
            ReportOutbox(folder: $0.fileURL.deletingLastPathComponent().appendingPathComponent("ShireworksReports", isDirectory: true))
        }
        #else
        return nil
        #endif
    }()

    private var word: URL { folder.appendingPathComponent("taken-since") }

    // MARK: An app's side

    /// Whether Shireworks on this device takes reports now.
    public var isTaking: Bool {
        guard let text = try? String(contentsOf: word, encoding: .utf8), let said = TimeInterval(text) else { return false }
        let age = now().timeIntervalSince1970 - said
        // A clock set back a little isn't a reason to doubt it.
        return age > -24 * 60 * 60 && age < Self.patience
    }

    /// Leaves `report` for Shireworks. Again, with the same id, it replaces the one before.
    public func add(_ report: HandedReport) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = file(report.id)
        guard FileManager.default.fileExists(atPath: file.path) || files().count < Self.limit else { throw Full() }
        try JSONEncoder().encode(report).write(to: file, options: .atomic)
    }

    // MARK: Shireworks' side

    /// Shireworks takes reports from here on (said again whenever it runs), or no longer does.
    public func setTaking(_ on: Bool) throws {
        guard on else {
            if FileManager.default.fileExists(atPath: word.path) { try FileManager.default.removeItem(at: word) }
            return
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(String(now().timeIntervalSince1970).utf8).write(to: word, options: .atomic)
    }

    /// The ids of those that wait, the oldest first.
    public func waiting() -> [String] {
        func age(_ name: String) -> Date {
            (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path))?[.modificationDate] as? Date ?? .distantPast
        }
        return files().map { ($0, age($0)) }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map { String($0.0.dropLast(Self.ending.count)) }
    }

    /// One that waits, by its id in `waiting()`; nil where it can't be read. It stays until it is removed.
    public func report(_ waiting: String) -> HandedReport? {
        (try? Data(contentsOf: file(waiting))).flatMap { try? JSONDecoder().decode(HandedReport.self, from: $0) }
    }

    public func remove(_ waiting: String) { try? FileManager.default.removeItem(at: file(waiting)) }

    // MARK: Files

    private func file(_ id: String) -> URL {
        // An id is a UUID; any other is kept from naming a file elsewhere.
        let name = String(id.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "_" }.prefix(100))
        return folder.appendingPathComponent(name + Self.ending)
    }

    private static let ending = ".json"

    /// Their files' names. (By path: Isomer's Foundation has no other listing.)
    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(Self.ending) }
    }
}
