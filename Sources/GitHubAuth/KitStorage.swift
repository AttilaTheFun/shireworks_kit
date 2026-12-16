import Foundation

/// Where Shireworks Kit keeps its files (crashes, the shake report's draft): the app's own folders by default, or
/// a folder the app gives (Nimbus, 2026-12-16: its unsandboxed utilities must write nothing outside its containers, so
/// they give their app group's). An Info.plist's `ShireworksStorageAppGroup` names an app group whose container every
/// store uses (CrashesConfiguration.main, ShakeKitConfiguration.main), so an app that starts the kit through
/// `.shireworks()` needs no code; a configuration's own directory, given in code, wins over it.
public enum KitStorage {
    /// The Info.plist key naming the app group whose container the kit's stores go in.
    public static let appGroupKey = "ShireworksStorageAppGroup"

    /// The directory the app gave the kit in code (`ShireworksKit.start(storageDirectory:)`), before anything of the
    /// kit was made: the `.main` configurations take it before the Info.plist's app group. Nil: none given.
    nonisolated(unsafe) public static var appDirectory: URL?

    /// Where the `.main` configurations put the stores: the directory given in code, else the Info.plist's app group's
    /// container, else nil (the stores' own folders).
    public static func directory(main info: [String: Any]?) -> URL? {
        appDirectory ?? directory(info: info)
    }

    /// The directory an Info.plist gives: its `ShireworksStorageAppGroup`'s container, where it's set (a value a build
    /// didn't fill in, `$(…)`, counts as none) and the system gives that group's container; nil otherwise, for the
    /// stores' own folders.
    public static func directory(info: [String: Any]?) -> URL? {
        guard let group = (info?[appGroupKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !group.isEmpty, !group.contains("$(") else { return nil }
        return container(group)
    }

    /// An app group's container, where the system has one (Darwin); nil elsewhere.
    nonisolated(unsafe) static var container: (String) -> URL? = { group in
        #if canImport(Darwin)
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        #else
        return nil
        #endif
    }
}
