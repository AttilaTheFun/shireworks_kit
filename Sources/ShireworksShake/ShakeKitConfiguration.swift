import Foundation
import GitHubAuth

/// How ShakeKit reports, from the host's Info.plist (stamped by its CI) or
/// given in code. Whether it reports at all is the shared sign-in's to say
/// (`GitHubSharedSignIn`): ShakeKit has no sign-in of its own.
public struct ShakeKitConfiguration: Sendable, Equatable {
    /// What the shared sign-in's token must reach for ShakeKit to file with
    /// it: `public_repo` for a public repository, `repo` for a private one.
    public static let defaultScope = "public_repo"

    public static let scopeKey = "ShakeKitScope"

    public var scope: String
    /// How far back the logs go.
    public var logWindow: TimeInterval
    /// The most log text put in the issue, newest kept. GitHub takes 65,536
    /// characters in a body.
    public var logLimit: Int
    /// The log subsystems included; empty for the app's bundle id alone.
    public var logSubsystems: [String]
    /// The labels the issue gets.
    public var labels: [String]
    /// Extra patterns (regular expressions) blanked out of the logs.
    public var redactions: [String]
    /// Where the report's draft is kept (`ShakeKit/Drafts/` under it); nil for the app's own Application Support.
    /// An unsandboxed app gives its app group's container (KitStorage).
    public var draftsDirectory: URL?

    public init(
        scope: String = Self.defaultScope,
        logWindow: TimeInterval = 15 * 60,
        logLimit: Int = 40_000,
        logSubsystems: [String] = [],
        labels: [String] = ["shake-report"],
        redactions: [String] = [],
        draftsDirectory: URL? = nil
    ) {
        self.scope = scope
        self.logWindow = logWindow
        self.logLimit = logLimit
        self.logSubsystems = logSubsystems
        self.labels = labels
        self.redactions = redactions
        self.draftsDirectory = draftsDirectory
    }

    /// The configuration an Info.plist gives: its `ShakeKitScope` where set
    /// (a value a build didn't fill in, `$(…)`, counts as none), and
    /// `ShireworksStorageAppGroup`'s container as `draftsDirectory`
    /// (KitStorage); the defaults otherwise.
    public static func from(info: [String: Any]?) -> ShakeKitConfiguration {
        var configuration = ShakeKitConfiguration()
        if let text = (info?[scopeKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty, !text.hasPrefix("$(") {
            configuration.scope = text
        }
        configuration.draftsDirectory = KitStorage.directory(info: info)
        return configuration
    }

    /// The main bundle's.
    /// The main bundle's, its draft where `ShireworksKit.start(storageDirectory:)` said, if it did.
    public static var main: ShakeKitConfiguration {
        var configuration = from(info: Bundle.main.infoDictionary)
        configuration.draftsDirectory = KitStorage.directory(main: Bundle.main.infoDictionary)
        return configuration
    }
}
