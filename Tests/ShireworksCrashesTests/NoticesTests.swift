import Foundation
import Testing

/// The notices an app carries for KSCrash are those of the version it's built with.
struct NoticesTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private static func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func theNoticesAreOfThePinnedKSCrash() throws {
        let pin = try #require(try Self.text("Sources/KSCrash/README.md").firstMatch(of: /# KSCrash ([0-9.]+)\n/)?.1)
        let notices = try Self.text("Sources/ShireworksCrashesNotices/Resources/ShireworksCrashesThirdPartyNotices.txt")
        #expect(notices.contains("KSCrash \(pin)\n"), "read the notices again from KSCrash \(pin)'s sources")
    }

    @Test func thePrivacyManifestIsKSCrashs() throws {
        #expect(try Self.text("Sources/ShireworksCrashesNotices/Resources/PrivacyInfo.xcprivacy")
            == Self.text("Sources/KSCrash/KSCrashRecording/Resources/PrivacyInfo.xcprivacy"))
    }

    @Test(arguments: ["Karl Stenerud", "YANDEX LLC", "Facebook, Inc.", "Apple Computer, Inc.", "2011 Apple Inc.", "LLVM Exceptions to the Apache 2.0 License",
                      "TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION"])
    func everyPartIsNamed(_ name: String) throws {
        #expect(try Self.text("Sources/ShireworksCrashesNotices/Resources/ShireworksCrashesThirdPartyNotices.txt").contains(name))
    }
}
