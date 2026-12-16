// Where the kit keeps its files (Nimbus, 2026-12-16: an unsandboxed utility writes nothing outside its containers):
// the app's own folders by default; a directory the configuration gives, or the container of the app group an
// Info.plist names (ShireworksStorageAppGroup), instead.

import Foundation
@testable import GitHubAuth
import Testing
@testable import ShireworksCrashes

@Suite(.serialized) struct KitStorageTests {
    private let group = URL(fileURLWithPath: "/tmp/group.com.LoganShire.Nimbus", isDirectory: true)

    private func withContainer<T>(_ body: () throws -> T) rethrows -> T {
        let before = KitStorage.container
        KitStorage.container = { $0 == "group.com.LoganShire.Nimbus" ? URL(fileURLWithPath: "/tmp/group.com.LoganShire.Nimbus", isDirectory: true) : nil }
        defer { KitStorage.container = before }
        return try body()
    }

    @Test func anInfoPlistsAppGroupIsTheKitsDirectory() {
        withContainer {
            #expect(KitStorage.directory(info: [KitStorage.appGroupKey: "group.com.LoganShire.Nimbus"]) == group)
            #expect(KitStorage.directory(info: [KitStorage.appGroupKey: "$(STORAGE_GROUP)"]) == nil)
            #expect(KitStorage.directory(info: [KitStorage.appGroupKey: "group.unknown"]) == nil)
            #expect(KitStorage.directory(info: [:]) == nil)
            #expect(CrashesConfiguration.from(info: [KitStorage.appGroupKey: "group.com.LoganShire.Nimbus"]).storeDirectory == group)
            #expect(CrashesConfiguration.from(info: [:]).storeDirectory == nil)
        }
    }

    @Test func crashesGoUnderTheGivenDirectory() {
        let store = CrashStore.standard(name: "com.LoganShire.Nimbus.DiskUtility", in: group)
        #expect(store.folder.path == "/tmp/group.com.LoganShire.Nimbus/ShireworksCrashes/com.LoganShire.Nimbus.DiskUtility")
        #expect(Platform.recorderFolder(name: "com.LoganShire.Nimbus.DiskUtility", in: group).path
                == "/tmp/group.com.LoganShire.Nimbus/ShireworksCrashes/recorder/com.LoganShire.Nimbus.DiskUtility")
        // Without one: the app's own folders, as before.
        #expect(!CrashStore.standard(name: "x").folder.path.hasPrefix("/tmp/group."))
        #expect(Platform.recorderFolder(name: "x").lastPathComponent == "x")
    }
}
