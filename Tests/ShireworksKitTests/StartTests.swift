import Foundation
@testable import ShireworksKit
import Testing
#if canImport(SwiftUI) && (canImport(UIKit) || canImport(AppKit))
import SwiftUI
#endif

/// `start()` runs once a process, however many windows' `.shireworks()`
/// appear (its starters replaced: the real ones would install the crash
/// recorder in the test runner).
@MainActor
@Suite(.serialized)
struct StartTests {
    @Test func startRunsOnce() {
        let crashes = ShireworksKit.startCrashes, updates = ShireworksKit.startUpdates, started = ShireworksKit.isStarted
        defer {
            ShireworksKit.startCrashes = crashes
            ShireworksKit.startUpdates = updates
            ShireworksKit.isStarted = started
        }
        var calls: [String] = []
        ShireworksKit.startCrashes = { calls.append("crashes \($0.repository ?? "none")") }
        ShireworksKit.startUpdates = { calls.append("updates \($0 ?? "none")") }
        ShireworksKit.isStarted = false

        ShireworksKit.start(crashes: CrashesConfiguration(repository: "owner/app"), appGroup: "group.com.example")
        ShireworksKit.start()
        ShireworksKit.start(crashes: CrashesConfiguration(repository: "owner/other"))

        #expect(calls == ["crashes owner/app", "updates group.com.example"])
        #expect(ShireworksKit.isStarted)
    }

    /// A storage directory given at start holds for the crashes it starts and for every `.main` configuration made
    /// after (the shake report's): an unsandboxed app's app group container (Nimbus, 2026-12-16).
    @Test func aStorageDirectoryHoldsForEveryStore() {
        let crashes = ShireworksKit.startCrashes, updates = ShireworksKit.startUpdates, started = ShireworksKit.isStarted
        let directory = KitStorage.appDirectory
        defer {
            ShireworksKit.startCrashes = crashes
            ShireworksKit.startUpdates = updates
            ShireworksKit.isStarted = started
            KitStorage.appDirectory = directory
        }
        var stored: URL??
        ShireworksKit.startCrashes = { stored = $0.storeDirectory }
        ShireworksKit.startUpdates = { _ in }
        ShireworksKit.isStarted = false
        let group = URL(fileURLWithPath: "/tmp/group.com.LoganShire.Nimbus", isDirectory: true)

        ShireworksKit.start(storageDirectory: group)

        #expect(stored == .some(group))
        #expect(ShakeKitConfiguration.main.draftsDirectory == group)
        #expect(CrashesConfiguration.main.storeDirectory == group)
    }

    #if canImport(SwiftUI) && (canImport(UIKit) || canImport(AppKit))
    /// The one modifier an app adopts the kit by, with the repository from
    /// the Info.plist or given (made, not shown: showing it would start).
    @Test func theRootModifierIsThere() {
        _ = Text("App").shireworks()
        _ = Text("App").shireworks(repository: "owner/app")
    }
    #endif
}
