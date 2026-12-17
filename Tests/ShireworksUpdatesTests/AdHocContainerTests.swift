#if os(macOS)
import Foundation
@testable import ShireworksUpdates
import Security
import XCTest

/// The folder an ad hoc build's shared database goes in (a test Mac's rollback check): honoured only when the running
/// code's signature, as SecCode reads it, has no team; a team-signed build ignores it.
final class AdHocContainerTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("adhoc-\(UUID().uuidString)")
    private var defaults: UserDefaults!
    private let suite = "AdHocContainerTests-\(UUID().uuidString)"
    private var savedCode: (@Sendable () -> AppGroupStore.RunningCode)!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        savedCode = AppGroupStore.runningCode
    }

    override func tearDown() {
        AppGroupStore.runningCode = savedCode
        unsetenv(AppGroupStore.containerVariable)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private var variable: [String: String] { [AppGroupStore.containerVariable: folder.path] }

    func testAnAdHocBuildHonoursTheVariable() {
        XCTAssertEqual(AppGroupStore.adHocContainer(environment: variable, defaults: defaults, code: { .adHoc })?.path,
                       folder.path)
    }

    func testAnAdHocBuildHonoursTheDefault() {
        defaults.set(folder.path, forKey: AppGroupStore.containerDefaultsKey)
        XCTAssertEqual(AppGroupStore.adHocContainer(environment: [:], defaults: defaults, code: { .adHoc })?.path,
                       folder.path)
    }

    /// 0.5.2: signed with a certificate not Apple's (a test Mac's own, made for one run), no team identifier.
    func testABuildSignedWithNoTeamIdentifierHonoursTheVariableAndTheDefault() {
        XCTAssertEqual(AppGroupStore.adHocContainer(environment: variable, defaults: defaults, code: { .noTeam })?.path,
                       folder.path)
        defaults.set(folder.path, forKey: AppGroupStore.containerDefaultsKey)
        XCTAssertEqual(AppGroupStore.adHocContainer(environment: [:], defaults: defaults, code: { .noTeam })?.path,
                       folder.path)
    }

    func testATeamSignedBuildIgnoresTheVariableAndTheDefault() {
        defaults.set(folder.path, forKey: AppGroupStore.containerDefaultsKey)
        XCTAssertNil(AppGroupStore.adHocContainer(environment: variable, defaults: defaults, code: { .team("ABCDE12345") }))
        XCTAssertNil(AppGroupStore.adHocContainer(environment: [:], defaults: defaults, code: { .team("ABCDE12345") }))
    }

    func testCodeWhoseSignatureCantBeReadIgnoresIt() {
        XCTAssertNil(AppGroupStore.adHocContainer(environment: variable, defaults: defaults, code: { .unreadable }))
        defaults.set(folder.path, forKey: AppGroupStore.containerDefaultsKey)
        XCTAssertNil(AppGroupStore.adHocContainer(environment: [:], defaults: defaults, code: { .unreadable }))
    }

    func testOnlyTheTwoTeamlessCasesMayNameTheFolder() {
        XCTAssertTrue(AppGroupStore.RunningCode.adHoc.mayNameFolder)
        XCTAssertTrue(AppGroupStore.RunningCode.noTeam.mayNameFolder)
        XCTAssertFalse(AppGroupStore.RunningCode.team("ABCDE12345").mayNameFolder)
        XCTAssertFalse(AppGroupStore.RunningCode.unreadable.mayNameFolder)
    }

    /// The loud line names which case let the folder be used.
    func testTheNoticeNamesTheCase() {
        let adHoc = AppGroupStore.notice(folder: "/Users/Shared/test", signer: .adHoc)
        XCTAssertTrue(adHoc.contains(".adHoc"), adHoc)
        XCTAssertFalse(adHoc.contains(".noTeam"), adHoc)
        let noTeam = AppGroupStore.notice(folder: "/Users/Shared/test", signer: .noTeam)
        XCTAssertTrue(noTeam.contains(".noTeam"), noTeam)
        XCTAssertFalse(noTeam.contains(".adHoc"), noTeam)
        for line in [adHoc, noTeam] {
            XCTAssertTrue(line.contains("/Users/Shared/test"), line)
            XCTAssertTrue(line.contains(AppGroupStore.containerVariable), line)
            XCTAssertTrue(line.contains("never a release's"), line)
        }
    }

    func testARelativePathOrNoneIsIgnored() {
        XCTAssertNil(AppGroupStore.adHocContainer(environment: [AppGroupStore.containerVariable: "relative/folder"],
                                                  defaults: defaults, code: { .adHoc }))
        XCTAssertNil(AppGroupStore.adHocContainer(environment: [AppGroupStore.containerVariable: ""],
                                                  defaults: defaults, code: { .adHoc }))
        XCTAssertNil(AppGroupStore.adHocContainer(environment: [:], defaults: defaults, code: { .adHoc }))
    }

    func testTheSignerIsAskedOnlyWhenAFolderIsNamed() {
        var asked = false
        _ = AppGroupStore.adHocContainer(environment: [:], defaults: defaults, code: { asked = true; return .adHoc })
        XCTAssertFalse(asked)
    }

    /// The whole path through `appGroup`: a stubbed team-signed or unreadable build never opens the variable's folder;
    /// an ad hoc one and one with no team identifier do.
    func testAppGroupOpensTheFolderOnlyForAnAdHocBuild() async throws {
        setenv(AppGroupStore.containerVariable, folder.path, 1)
        AppGroupStore.runningCode = { .team("ABCDE12345") }
        if let store = try? AppGroupStore.appGroup("group.example.none") {
            let file = await store.fileURL
            XCTAssertNotEqual(file.deletingLastPathComponent().path, folder.path)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

        AppGroupStore.runningCode = { .unreadable }
        if let store = try? AppGroupStore.appGroup("group.example.none") {
            let file = await store.fileURL
            XCTAssertNotEqual(file.deletingLastPathComponent().path, folder.path)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

        for signer in [AppGroupStore.RunningCode.adHoc, .noTeam] {
            AppGroupStore.runningCode = { signer }
            let store = try AppGroupStore.appGroup("group.example.none")
            let file = await store.fileURL
            XCTAssertEqual(file, folder.appendingPathComponent(AppGroupStore.fileName), "\(signer)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        }
    }

    func testSigningInformationIsClassifiedByItsTeam() {
        XCTAssertEqual(RunningSignature.classify([kSecCodeInfoTeamIdentifier as String: "ABCDE12345",
                                                  kSecCodeInfoIdentifier as String: "com.example.app"]),
                       .team("ABCDE12345"))
        XCTAssertEqual(RunningSignature.classify([kSecCodeInfoIdentifier as String: "com.example.app",
                                                  kSecCodeInfoFlags as String: NSNumber(value: SecCodeSignatureFlags.adhoc.rawValue)]),
                       .adHoc)
        XCTAssertEqual(RunningSignature.classify([:]), .adHoc)
        // Signed with a certificate not Apple's (a test Mac's own): no team, no ad hoc flag. Shireworks Kit 0.5.2: no team.
        XCTAssertEqual(RunningSignature.classify([kSecCodeInfoIdentifier as String: "com.example.app"]), .noTeam)
        XCTAssertEqual(RunningSignature.classify([kSecCodeInfoIdentifier as String: "com.example.app",
                                                  kSecCodeInfoTeamIdentifier as String: ""]), .noTeam)
    }

    /// The test runner's own signature is read without a crash (Apple's xctest has no team and no ad hoc flag: it reads as noTeam).
    func testTheRunningCodeIsRead() {
        print("running code: \(RunningSignature.current())")
    }
}
#endif
