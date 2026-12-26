# KSCrash 2.6.1

The sources of [KSCrash](https://github.com/kstenerud/KSCrash)'s `Recording` library, which ShireworksCrashes records
crashes with on iOS and macOS: its targets KSCrashCore, KSCrashRecordingCore and KSCrashRecording, whole, from tag 2.6.1
(c3882b4db5e810a8ed4148b79cab29a173d4c5c5), and its LICENSE. Copied because SwiftPM fetches a package's whole history, and
KSCrash's is some 360 MB.

One change: each `.c`, `.m` and `.cpp` file is between `#if __APPLE__ // Shireworks Kit` and `#endif // Shireworks Kit`,
as `swift build` here builds every target, on Linux too. Nothing else is edited: a fix goes to KSCrash, then here with
its next version.

Its privacy manifests are left out of the targets (a C target with a resource doesn't build on Linux). The app carries
KSCrashRecording's, which declares all that the three do, in ShireworksCrashesNotices' bundle.

An app can't also depend on KSCrash itself: SwiftPM refuses two targets of one name.

## Moving to another version

1. Replace the three folders and LICENSE with the tag's.
2. Put each `.c`, `.m` and `.cpp` file between the two lines again.
3. Compare its Package.swift's three targets (headers, settings, language standard) with this package's.
4. Copy KSCrashRecording's PrivacyInfo.xcprivacy to `Sources/ShireworksCrashesNotices/Resources`.
5. Read the notices again from the sources (docs/crashes), with the version in them and above.
