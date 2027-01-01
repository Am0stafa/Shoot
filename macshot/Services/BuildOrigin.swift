import AppKit
import Foundation
import Security

/// Where this copy of macshot came from.
///
/// Releases are signed with a Developer ID certificate and update themselves
/// through Sparkle. A build made from source (ad hoc, Apple Development or a
/// self-signed identity) must not: the update feed ships the upstream
/// release, and installing it would silently replace the local build and
/// every change in it. Such builds are updated by pulling and rebuilding.
nonisolated enum BuildOrigin {

    /// True when this app bundle is a distributed release Sparkle may update.
    static let isDistributedRelease: Bool = isDistributedRelease(.main)

    /// A release carries a valid Developer ID Application signature and an
    /// update feed. scripts/build-local.sh removes the feed from what it
    /// builds, so a build made from source stays off Sparkle even when it is
    /// signed with the user's own Developer ID certificate.
    static func isDistributedRelease(_ bundle: Bundle,
                                     isDeveloperIDSigned: (URL) -> Bool = BuildOrigin.isDeveloperIDSigned) -> Bool {
        // The feed check is a dictionary lookup; the signature check reads
        // the code directory, so it runs only when there is a feed.
        hasUpdateFeed(bundle) && isDeveloperIDSigned(bundle.bundleURL)
    }

    /// Whether the bundle's Info.plist names a Sparkle update feed.
    static func hasUpdateFeed(_ bundle: Bundle) -> Bool {
        nonEmptyInfoValue("SUFeedURL", in: bundle) != nil
    }

    /// Info.plist key scripts/build-local.sh stamps into a build made from
    /// source: "<branch>@<commit>", with "-dirty" when the working tree had
    /// uncommitted changes or untracked files. Releases don't have it.
    static let sourceRevisionKey = "MacshotSourceRevision"

    /// The revision a copy was built from; nil for a release.
    static func sourceRevision(of bundle: Bundle) -> String? {
        nonEmptyInfoValue(sourceRevisionKey, in: bundle)
    }

    /// The commit alone, "19fd309b2e" or "19fd309b2e-dirty". A branch can be named
    /// after anything, so what leaves this Mac or goes into a log uses this.
    static func sourceCommit(of bundle: Bundle) -> String? {
        sourceRevision(of: bundle)?.split(separator: "@").last.map(String.init)
    }

    /// "5.2.0 (1058)", or "5.2.0 (1058, 19fd309b2e)" for a build made from
    /// source: those share their version and build number.
    static func versionText(of bundle: Bundle) -> String {
        let numbers = [nonEmptyInfoValue("CFBundleVersion", in: bundle) ?? "?", sourceCommit(of: bundle)]
        return (nonEmptyInfoValue("CFBundleShortVersionString", in: bundle) ?? "?")
            + " (" + numbers.compactMap { $0 }.joined(separator: ", ") + ")"
    }

    /// The build number as About shows it, inside "Version %@ (%@)": "1058"
    /// for a release, "1058, production-ready@19fd309b2e" for a build made
    /// from source.
    static func buildDescription(of bundle: Bundle) -> String {
        let build = nonEmptyInfoValue("CFBundleVersion", in: bundle) ?? "?"
        guard let revision = sourceRevision(of: bundle) else { return build }
        return "\(build), \(revision)"
    }

    /// Options for the standard About panel, which shows "Version 4.5.0
    /// (1058)". The build description takes the build number's place, so a
    /// build made from source shows "Version 4.5.0 (1058, production-ready@
    /// 19fd309b2e)". Never set .applicationVersion: that is the marketing
    /// version, shown before the build, and setting it would hide
    /// CFBundleShortVersionString.
    static func aboutPanelOptions(of bundle: Bundle) -> [NSApplication.AboutPanelOptionKey: Any] {
        [.version: buildDescription(of: bundle)]
    }

    /// The shape of every Developer ID Application signature: an Apple-rooted
    /// chain whose intermediate is the Developer ID CA and whose leaf is a
    /// Developer ID Application certificate.
    static let developerIDRequirement =
        "anchor apple generic"
        + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
        + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    static func isDeveloperIDSigned(_ bundleURL: URL) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(developerIDRequirement as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        // Resources were already validated by the system at launch; checking
        // the code directory against the requirement is enough here and keeps
        // this cheap enough to run during startup.
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        return SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess
    }

    /// How a copy is signed, without naming anybody: a certificate and a team
    /// are called after their owner.
    enum Signing: Sendable {
        case developerID, apple, local, adHoc, unsigned

        var description: String {
            switch self {
            case .developerID: return "a Developer ID certificate"
            case .apple: return "another certificate from Apple"
            case .local: return "a certificate made on a Mac"
            case .adHoc: return "no certificate (ad hoc)"
            case .unsigned: return "nothing"
            }
        }
    }

    static func signing(of bundleURL: URL) -> Signing {
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any], info[kSecCodeInfoIdentifier as String] != nil else { return .unsigned }
        guard let chain = info[kSecCodeInfoCertificates as String] as? [SecCertificate], !chain.isEmpty else { return .adHoc }
        if isDeveloperIDSigned(bundleURL) { return .developerID }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess else { return .local }
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        return SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess ? .apple : .local
    }

    private static func nonEmptyInfoValue(_ key: String, in bundle: Bundle) -> String? {
        guard let value = bundle.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
