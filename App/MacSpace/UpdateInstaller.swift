import AppKit
import Foundation
import MacSpaceCore
import Security

/// Why an update could not be made ready or installed.
enum UpdateFailure: Error, Equatable {
    /// The app is where it cannot be replaced: a read-only place, or a folder the user may not
    /// write.
    case location
    /// The archive or its signature could not be downloaded.
    case download
    /// The archive is not signed with the update key.
    case signature
    /// The archive does not hold this app, intact, in the version announced.
    case contents
    /// The new app could not be put in the old one's place.
    case replace
}

/// An update downloaded, checked and unpacked beside the app, waiting to take its place.
struct PreparedUpdate: Sendable {
    let version: AppVersion
    /// Puts the new app in the running one's place. The running app keeps going on what it has
    /// loaded: relaunch right after.
    let install: @Sendable () throws -> Void
    /// Throws away what was unpacked.
    let discard: @Sendable () -> Void
}

/// Downloads a release's archive, checks it and unpacks it beside the app (#104). The rules of
/// what may be installed are `UpdateArchive`; this side fetches, unpacks and swaps.
///
/// The order matters: the signature is checked on the bytes as downloaded, before they are
/// unpacked, so nothing unsigned is ever handed to the unpacker.
struct UpdateInstaller: Sendable {
    /// GitHub's owner/name of the project. The account and the repository must keep these names:
    /// whoever took them over would announce "their" releases to every installed copy. The
    /// signature would still refuse their archive, but the notice would lead to their page.
    static let repository = "massimilianolapuma/macspace"
    /// The public half of the project's update key (base64). The private half is the repository
    /// secret MACSPACE_UPDATE_KEY, which signs each release's archive (README › The update key).
    /// Empty: a build that installs nothing by itself and only tells where to download.
    static let publicKey = "XJSiXErcUeleqZwday9sbYYpXRgN/Ji0dZrllqBFFpc="

    /// The most an archive may weigh: several times a release (a few MB).
    static let archiveLimit = 200 << 20

    var repository = UpdateInstaller.repository
    var publicKey = UpdateInstaller.publicKey
    /// The app to replace, and its bundle identifier.
    var app: URL
    var bundleID: String
    var fetch: @Sendable (URL, _ limit: Int) async throws -> Data

    /// The running app, GitHub.
    static func live() -> UpdateInstaller {
        UpdateInstaller(app: Bundle.main.bundleURL, bundleID: Bundle.main.bundleIdentifier ?? "",
                        fetch: { try await UpdateNetwork.fetch($0, limit: $1) })
    }

    /// Whether this build can install updates at all.
    var canInstall: Bool { !publicKey.isEmpty && !bundleID.isEmpty }

    /// Downloads `version`, checks its signature, unpacks it and checks what it holds.
    func prepare(_ version: AppVersion, running: AppVersion) async throws(UpdateFailure) -> PreparedUpdate {
        guard canInstall, Self.canReplace(app) else { throw .location }
        guard let archiveAddress = UpdateArchive.address(of: version, repository: repository),
              let signatureAddress = UpdateArchive.signatureAddress(of: version, repository: repository),
              let signature = try? await fetch(signatureAddress, 4096),
              let archive = try? await fetch(archiveAddress, Self.archiveLimit) else { throw .download }
        guard UpdateArchive.isSigned(archive, signature: String(decoding: signature, as: UTF8.self), publicKey: publicKey)
        else { throw .signature }

        // Beside the app, on its volume: the swap is then a rename.
        guard let staging = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                         appropriateFor: app, create: true) else { throw .location }
        let discard: @Sendable () -> Void = { try? FileManager.default.removeItem(at: staging) }
        let unpacked = staging.appending(path: "unpacked", directoryHint: .isDirectory)
        let new = unpacked.appending(path: app.lastPathComponent, directoryHint: .isDirectory)
        do {
            let zip = staging.appending(path: "update.zip")
            try archive.write(to: zip)
            try Self.unpack(zip, into: unpacked)
            try? FileManager.default.removeItem(at: zip)
        } catch {
            discard()
            throw .contents
        }
        guard Self.isThisApp(new, in: unpacked, announced: version, running: running, bundleID: bundleID) else {
            discard()
            throw .contents
        }
        let app = app
        return PreparedUpdate(version: version, install: {
            do {
                _ = try FileManager.default.replaceItemAt(app, withItemAt: new)
            } catch {
                // It also throws when the new app is in place and only the old one could not be
                // cleared away (a locked file in it): what is there now decides.
                let there = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"]
                guard (there as? String).flatMap(AppVersion.init) == version else {
                    discard()
                    throw UpdateFailure.replace
                }
            }
            discard()
        }, discard: discard)
    }

    /// Whether the app at `url` can be replaced where it is: not run from a read-only copy macOS
    /// made of it (an app opened from the folder it was unzipped in), and in a folder the user
    /// can write.
    static func canReplace(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        guard !path.contains("/AppTranslocation/") else { return false }
        let folder = url.deletingLastPathComponent().path(percentEncoded: false)
        return FileManager.default.isWritableFile(atPath: folder) && FileManager.default.isWritableFile(atPath: path)
    }

    /// Unpacks `zip` with the system's `ditto`, as the release was packed.
    private static func unpack(_ zip: URL, into folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(filePath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path(percentEncoded: false), folder.path(percentEncoded: false)]
        ditto.standardOutput = FileHandle.nullDevice
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }

    /// Whether `folder` holds `new` and nothing else, and `new` is this app, in the version
    /// announced, with its code signature intact (every file as it was signed).
    private static func isThisApp(_ new: URL, in folder: URL, announced: AppVersion, running: AppVersion,
                                  bundleID: String) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        guard names == [new.lastPathComponent],
              let values = try? new.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true,
              let info = NSDictionary(contentsOf: new.appending(path: "Contents/Info.plist")) else { return false }
        guard UpdateArchive.holds(bundleID: info["CFBundleIdentifier"] as? String,
                                  version: info["CFBundleShortVersionString"] as? String,
                                  announced: announced, running: running, ownBundleID: bundleID) else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(new as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
    }
}

/// The app's requests to the network (#105): one kind, a plain GET that says nothing of the Mac.
/// No cookie, no cache, a fixed name and language in place of the system's own; an answer is
/// read up to a size and within a time, whatever the server does.
enum UpdateNetwork {
    static func fetch(_ url: URL, limit: Int, accept: String? = nil) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        // The whole answer: half a minute for a small one, ten for an archive.
        configuration.timeoutIntervalForResource = limit <= 1 << 20 ? 30 : 600
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("MacSpace", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }

        let (bytes, response) = try await session.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= Int64(limit)
        else { throw URLError(.badServerResponse) }
        var data = Data()
        // Room for what a release weighs, whatever length the server claims.
        if response.expectedContentLength > 0 { data.reserveCapacity(min(Int(response.expectedContentLength), 8 << 20)) }
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}
