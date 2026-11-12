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

    /// True when this app bundle carries a valid Developer ID Application
    /// signature, i.e. it is a distributed release Sparkle may update.
    static let isDistributedRelease: Bool = isDeveloperIDSigned(Bundle.main.bundleURL)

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
}
