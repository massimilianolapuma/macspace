import CryptoKit
import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// `UpdateInstaller` (#104) on stand-in apps in a throwaway folder: a real archive (packed with
/// `ditto`, as a release), a real signature by a key of the test's own, the real unpacking, the
/// real check of the code signature and the real swap. Nothing is downloaded: the archive and
/// its signature are what the test hands over. The running app is never touched.
@Suite(.serialized)
struct UpdateInstallerTests {
    private static let bundleID = "com.example.macspace-update-test"

    /// An installed app of version 0.3.0, an update key, and what a download of each address
    /// answers.
    private final class Fixture: @unchecked Sendable {
        let folder: ThrowawayFolder
        let installed: URL
        let key = Curve25519.Signing.PrivateKey()
        /// What the "server" answers, by the address's last component.
        var answers: [String: Data] = [:]
        var asked: [URL] = []

        init() throws {
            folder = try ThrowawayFolder()
            installed = folder.scanRoot.appending(path: "Applications/MacSpace.app", directoryHint: .isDirectory)
            try Fixture.makeApp(at: installed, bundleID: UpdateInstallerTests.bundleID, version: "0.3.0")
        }

        var installer: UpdateInstaller {
            UpdateInstaller(repository: "owner/app", publicKey: key.publicKey.rawRepresentation.base64EncodedString(),
                            app: installed, bundleID: UpdateInstallerTests.bundleID, fetch: { [self] url, limit in
                asked.append(url)
                guard let data = answers[url.lastPathComponent], data.count <= limit else { throw URLError(.fileDoesNotExist) }
                return data
            })
        }

        /// The version the installed app's Info.plist says.
        var installedVersion: String? {
            NSDictionary(contentsOf: installed.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
        }

        /// Publishes a release: an app built by `build` in a folder of its own, packed and signed
        /// with the update key (or `signer`).
        func publish(bundleID: String = UpdateInstallerTests.bundleID, version: String, name: String = "MacSpace.app",
                     signer: Curve25519.Signing.PrivateKey? = nil, afterSigning tamper: ((URL) throws -> Void)? = nil,
                     extra: ((URL) throws -> Void)? = nil) throws {
            let stage = folder.scanRoot.appending(path: "release-\(UUID().uuidString)", directoryHint: .isDirectory)
            let app = stage.appending(path: name, directoryHint: .isDirectory)
            try Fixture.makeApp(at: app, bundleID: bundleID, version: version)
            try tamper?(app)
            try extra?(stage)
            let zip = folder.scanRoot.appending(path: "\(UUID().uuidString).zip")
            // Like scripts/release.sh, or the whole folder when it holds more than the app.
            try Fixture.run("/usr/bin/ditto", extra == nil ? ["-c", "-k", "--keepParent", app.path, zip.path] : ["-c", "-k", stage.path, zip.path])
            let archive = try Data(contentsOf: zip)
            answers["MacSpace.zip"] = archive
            answers["MacSpace.zip.sig"] = Data(try (signer ?? key).signature(for: archive).base64EncodedString().utf8)
        }

        /// A minimal app bundle, signed ad hoc as a release is.
        static func makeApp(at app: URL, bundleID: String, version: String) throws {
            let macOS = app.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
            let resources = app.appending(path: "Contents/Resources", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: macOS.appending(path: "MacSpace"))
            try Data("version \(version)".utf8).write(to: resources.appending(path: "mark.txt"))
            let info: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleShortVersionString": version,
                                       "CFBundleExecutable": "MacSpace", "CFBundlePackageType": "APPL", "CFBundleName": "MacSpace"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: app.appending(path: "Contents/Info.plist"))
            try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        }

        static func run(_ tool: String, _ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(filePath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        }
    }

    private let running = AppVersion("0.3.0")!
    private let announced = AppVersion("v0.4.0")!

    /// The failure of a `prepare` that must not succeed.
    private func failure(_ fixture: Fixture, _ version: AppVersion? = nil) async -> UpdateFailure? {
        do throws(UpdateFailure) {
            let update = try await fixture.installer.prepare(version ?? announced, running: running)
            update.discard()
            return nil
        } catch {
            return error
        }
    }

    @Test func aSignedReleaseIsDownloadedCheckedAndPutInTheAppsPlace() async throws {
        let fixture = try Fixture()
        try fixture.publish(version: "0.4.0")
        let update = try await fixture.installer.prepare(announced, running: running)
        #expect(fixture.asked.map(\.absoluteString).sorted() == [
            "https://github.com/owner/app/releases/download/v0.4.0/MacSpace.zip",
            "https://github.com/owner/app/releases/download/v0.4.0/MacSpace.zip.sig",
        ])
        // Ready, not installed: the app is as it was until the swap.
        #expect(fixture.installedVersion == "0.3.0")
        try update.install()
        #expect(fixture.installedVersion == "0.4.0")
        let mark = try String(contentsOf: fixture.installed.appending(path: "Contents/Resources/mark.txt"), encoding: .utf8)
        #expect(mark == "version 0.4.0")
        // The new app is whole where it now is.
        try Fixture.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", fixture.installed.path])
    }

    @Test func anArchiveSignedWithAnotherKeyIsRefusedBeforeItIsUnpacked() async throws {
        let fixture = try Fixture()
        try fixture.publish(version: "0.4.0", signer: Curve25519.Signing.PrivateKey())
        #expect(await failure(fixture) == .signature)
        #expect(fixture.installedVersion == "0.3.0")
    }

    @Test func anArchiveChangedAfterItWasSignedIsRefused() async throws {
        let fixture = try Fixture()
        try fixture.publish(version: "0.4.0")
        var archive = try #require(fixture.answers["MacSpace.zip"])
        archive[archive.count / 2] ^= 0xFF
        fixture.answers["MacSpace.zip"] = archive
        #expect(await failure(fixture) == .signature)
    }

    @Test func aMissingArchiveOrSignatureIsADownloadFailure() async throws {
        let fixture = try Fixture()
        #expect(await failure(fixture) == .download)
        try fixture.publish(version: "0.4.0")
        fixture.answers["MacSpace.zip.sig"] = nil
        #expect(await failure(fixture) == .download)
    }

    /// Signed with the update key, so only what it holds can refuse it.
    @Test func aSignedArchiveOfAnOlderReleaseUnderANewTagIsRefused() async throws {
        let fixture = try Fixture()
        try fixture.publish(version: "0.2.0")
        #expect(await failure(fixture) == .contents)
        try fixture.publish(version: "0.3.0")
        #expect(await failure(fixture) == .contents)
        #expect(fixture.installedVersion == "0.3.0")
    }

    @Test func aSignedArchiveOfAnotherAppIsRefused() async throws {
        let fixture = try Fixture()
        try fixture.publish(bundleID: "com.example.other", version: "0.4.0")
        #expect(await failure(fixture) == .contents)
    }

    @Test func anAppUnderAnotherNameOrWithCompanyIsRefused() async throws {
        let fixture = try Fixture()
        try fixture.publish(version: "0.4.0", name: "Other.app")
        #expect(await failure(fixture) == .contents)
        try fixture.publish(version: "0.4.0", extra: { stage in
            try Data("more".utf8).write(to: stage.appending(path: "extra.txt"))
        })
        #expect(await failure(fixture) == .contents)
    }

    /// The app's own code signature no longer covers its files: a file changed after signing.
    @Test func anAppWhoseCodeSignatureIsBrokenIsRefused() async throws {
        let fixture = try Fixture()
        try fixture.publish(version: "0.4.0", afterSigning: { app in
            try Data("changed".utf8).write(to: app.appending(path: "Contents/Resources/mark.txt"))
        })
        #expect(await failure(fixture) == .contents)
        #expect(fixture.installedVersion == "0.3.0")
    }

    @Test func anAppThatCannotBeReplacedWhereItIsDownloadsNothing() async throws {
        let fixture = try Fixture()
        try fixture.publish(version: "0.4.0")
        let folder = fixture.installed.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        #expect(await failure(fixture) == .location)
        #expect(fixture.asked.isEmpty)
    }

    @Test func aCopyMacOSRunsFromElsewhereCannotBeReplaced() {
        #expect(!UpdateInstaller.canReplace(URL(filePath: "/private/var/folders/ab/xyz/T/AppTranslocation/1234/d/MacSpace.app")))
    }

    @Test func aBuildWithoutTheUpdateKeyInstallsNothing() async throws {
        let fixture = try Fixture()
        try fixture.publish(version: "0.4.0")
        var installer = fixture.installer
        installer.publicKey = ""
        #expect(!installer.canInstall)
        do throws(UpdateFailure) {
            _ = try await installer.prepare(announced, running: running)
            Issue.record("prepared without a key")
        } catch {
            #expect(error == .location)
        }
        #expect(fixture.asked.isEmpty)
    }

    @Test func aDiscardedUpdateLeavesNothingBeside() async throws {
        let fixture = try Fixture()
        try fixture.publish(version: "0.4.0")
        let update = try await fixture.installer.prepare(announced, running: running)
        update.discard()
        #expect(fixture.installedVersion == "0.3.0")
        #expect(throws: (any Error).self) { try update.install() }
    }
}
