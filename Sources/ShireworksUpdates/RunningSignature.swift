#if os(macOS)
import Foundation
import Security

/// (SecCode is macOS's alone: an iPhone app keeps the plain app group.)
/// The running code's signer, read from its signature with SecCode (never from its Info.plist or anything else the
/// bundle could claim): a team's identifier, or no team (ad hoc, a certificate not Apple's, or no signature at all), or
/// unreadable.
enum RunningSignature {
    static func current() -> AppGroupStore.RunningCode {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return .unreadable }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return .unreadable }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
            == errSecSuccess, let info = information as? [String: Any] else { return .unreadable }
        return classify(info)
    }

    /// A team identifier makes it a team's. With none: ad hoc (the ad hoc flag, or no signature at all), else signed
    /// with a certificate not Apple's (a test Mac's own; only an Apple-issued one gives a team), `.noTeam`. A release
    /// (Developer ID, the App Store) always has its team.
    static func classify(_ info: [String: Any]) -> AppGroupStore.RunningCode {
        if let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty { return .team(team) }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let adHoc = flags & SecCodeSignatureFlags.adhoc.rawValue != 0
        let signed = info[kSecCodeInfoIdentifier as String] != nil
        return adHoc || !signed ? .adHoc : .noTeam
    }
}
#endif
