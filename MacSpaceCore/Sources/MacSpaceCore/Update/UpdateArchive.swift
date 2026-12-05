import CryptoKit
import Foundation

/// Where a release's update is, and what makes it safe to install (#104). The app installs only
/// an archive signed with the project's own update key, holding this app in the version that
/// was announced, newer than the one running.
///
/// The release is signed ad hoc: Apple vouches for nothing in it. What stands between a
/// download and the app replacing itself is this signature, checked before the archive is even
/// unpacked.
public enum UpdateArchive {
    /// The archive of the release tagged `version.tag`: an asset of that release, at a fixed
    /// name. Built here from the validated tag; nothing a server answered is used as an address.
    public static func address(of version: AppVersion, repository: String) -> URL? {
        URL(string: "https://github.com/\(repository)/releases/download/\(version.tag)/MacSpace.zip")
    }

    /// The archive's signature, beside it: base64 text.
    public static func signatureAddress(of version: AppVersion, repository: String) -> URL? {
        URL(string: "https://github.com/\(repository)/releases/download/\(version.tag)/MacSpace.zip.sig")
    }

    /// Whether `signature` (base64, as `scripts/update-key.swift sign` writes it, white space
    /// around it allowed) is the Ed25519 signature of `archive` under the public key `publicKey`
    /// (base64 of its 32 bytes). False for anything malformed.
    public static func isSigned(_ archive: Data, signature: String, publicKey: String) -> Bool {
        guard let keyBytes = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyBytes),
              let signatureBytes = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)),
              signatureBytes.count == 64 else { return false }
        return key.isValidSignature(signatureBytes, for: archive)
    }

    /// Whether the app unpacked from a signed archive is the one to install: this app
    /// (`bundleID`), in the version announced, and that one newer than the running. A signed
    /// archive of an older release offered again under a newer tag is refused here.
    public static func holds(bundleID: String?, version: String?, announced: AppVersion, running: AppVersion,
                             ownBundleID: String) -> Bool {
        guard bundleID == ownBundleID, let version, let found = AppVersion(version) else { return false }
        return found == announced && found > running
    }
}
