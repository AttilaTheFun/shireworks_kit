// swift-tools-version: 6.0

// Shireworks Kit: what an app developed through Shireworks builds in, one
// capability a library (the owner, 2026-11-24: shake_kit and update_kit in one
// package, "a set of capabilities built into apps developed through shireworks
// and we may add other capabilities in the future"):
//
// - ShireworksShake: report a bug from inside the app (shake_kit's ShakeKit).
// - ShireworksUpdates: record the build the app is and hear of its updates
//   (update_kit's UpdateKit); ShireworksUpdatesInstall, the Mac installer
//   service's rules.
// - ShireworksCrashes: the app's crashes, filed as GitHub issues (KSCrash
//   records them on Apple's systems, on the device alone).
// - ShireworksReports: where Shake and Crashes leave their reports for
//   Shireworks on the same device, when it takes them.
// - GitHubAuth, GitHubIssues and IssueComposer: the shared sign-in, the
//   issues client and the composer the capabilities file with.
// - ShireworksKit: all of them, in one import.
//
// Other repositories depend on it by version (its tags), through SwiftPM or
// rules_swift_package_manager. Its history is update_kit's and shake_kit's,
// both kept (their tags stay in those repositories).
import PackageDescription

let package = Package(
    name: "shireworks_kit",
    // The apps' own minimums are higher.
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ShireworksKit", targets: ["ShireworksKit"]),
        .library(name: "ShireworksShake", targets: ["ShireworksShake"]),
        .library(name: "ShireworksUpdates", targets: ["ShireworksUpdates"]),
        .library(name: "ShireworksCrashes", targets: ["ShireworksCrashes"]),
        .library(name: "ShireworksReports", targets: ["ShireworksReports"]),
        // An installer service's rules and its Mac (docs/updates/Installing.md): for the unsandboxed service inside
        // a sandboxed app, which links nothing else of the package.
        .library(name: "ShireworksUpdatesInstall", targets: ["ShireworksUpdatesInstall"]),
        .library(name: "GitHubAuth", targets: ["GitHubAuth"]),
        .library(name: "GitHubIssues", targets: ["GitHubIssues"]),
        .library(name: "IssueComposer", targets: ["IssueComposer"]),
    ],
    dependencies: [
        // A range, not one version: the apps pin swift_sql themselves, and their pin is the one taken.
        .package(url: "https://github.com/AttilaTheFun/swift_sql.git", from: "0.35.0"),
    ],
    targets: [
        .target(name: "ShireworksKit", dependencies: ["ShireworksShake", "ShireworksUpdates", "ShireworksCrashes", "ShireworksReports", "GitHubAuth", "GitHubIssues",
                                                      "IssueComposer"]),
        .target(name: "GitHubAuth"),
        .target(name: "GitHubIssues", dependencies: ["GitHubAuth"]),
        .target(name: "IssueComposer"),
        .target(name: "ShireworksShake", dependencies: ["GitHubAuth", "GitHubIssues", "IssueComposer", "ShireworksReports"]),
        .target(name: "ShireworksReports", dependencies: ["ShireworksUpdates"]),
        .target(name: "ShireworksUpdates", dependencies: [.product(name: "SwiftSQL", package: "swift_sql")]),
        .target(name: "ShireworksUpdatesInstall"),
        .target(name: "ShireworksCrashes", dependencies: [
            "GitHubAuth", "GitHubIssues", "ShireworksReports",
            .target(name: "KSCrashRecording", condition: .when(platforms: [.iOS, .macOS])),
            .target(name: "ShireworksCrashesNotices", condition: .when(platforms: [.iOS, .macOS])),
        ]),
        // Crashes' crash recorder on Apple's systems: KSCrash's own sources, the three targets its Recording library is, at
        // one version (Sources/KSCrash/README.md), as its repository's history is some 360 MB, which SwiftPM would fetch
        // whole. An implementation detail, none of its types in the API (docs/crashes). Empty off Apple's systems.
        // Their privacy manifest is ShireworksCrashesNotices' resource: a C target with one doesn't build on Linux.
        .target(name: "KSCrashCore", path: "Sources/KSCrash/KSCrashCore", exclude: ["Resources"]),
        .target(name: "KSCrashRecordingCore", dependencies: ["KSCrashCore"], path: "Sources/KSCrash/KSCrashRecordingCore",
                exclude: ["Resources"]),
        .target(name: "KSCrashRecording", dependencies: ["KSCrashRecordingCore", "KSCrashCore"], path: "Sources/KSCrash/KSCrashRecording",
                exclude: ["Resources"],
                cSettings: [.headerSearchPath("."), .headerSearchPath("Monitors"), .headerSearchPath("../KSCrashRecordingCore/include")],
                cxxSettings: [.headerSearchPath("."), .headerSearchPath("Monitors"), .headerSearchPath("../KSCrashRecordingCore/include")]),
        // KSCrash's notices and privacy manifest, in every app that has it: read again from its sources when its version moves
        // (NoticesTests holds the two together).
        .target(name: "ShireworksCrashesNotices", resources: [.copy("Resources/ShireworksCrashesThirdPartyNotices.txt"),
                                                              .copy("Resources/PrivacyInfo.xcprivacy")]),
        .testTarget(name: "ShireworksKitTests", dependencies: ["ShireworksKit"]),
        .testTarget(name: "GitHubAuthTests", dependencies: ["GitHubAuth"]),
        .testTarget(name: "GitHubIssuesTests", dependencies: ["GitHubIssues"]),
        .testTarget(name: "IssueComposerTests", dependencies: ["IssueComposer"]),
        .testTarget(name: "ShireworksShakeTests", dependencies: ["ShireworksShake", "ShireworksReports", "GitHubAuth", "GitHubIssues", "IssueComposer"]),
        .testTarget(name: "ShireworksReportsTests", dependencies: ["ShireworksReports"]),
        .testTarget(name: "ShireworksUpdatesTests", dependencies: ["ShireworksUpdates", .product(name: "SwiftSQL", package: "swift_sql")]),
        .testTarget(name: "ShireworksUpdatesInstallTests", dependencies: ["ShireworksUpdatesInstall"]),
        .testTarget(name: "ShireworksCrashesTests", dependencies: ["ShireworksCrashes", "ShireworksReports", "GitHubAuth", "GitHubIssues"]),
    ],
    swiftLanguageModes: [.v6],
    // KSCrash's, the package's only C++.
    cxxLanguageStandard: .gnucxx11
)
