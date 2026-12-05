import CryptoKit
import Foundation
import Testing
@testable import MacSpaceCore

private func version(_ text: String) throws -> AppVersion { try #require(AppVersion(text)) }

@Test func aVersionIsOneToFourNumbers() throws {
    #expect(try version("0.3.0").text == "0.3.0")
    #expect(try version("v0.3.0").text == "0.3.0")
    #expect(try version("V1").text == "1")
    #expect(try version("1.2.3.4").text == "1.2.3.4")
    for text in ["", "v", "latest", "0.3.0-beta", "0.3.0 ", " 0.3.0", "0..3", "0.3.", ".3", "1.2.3.4.5", "-1.0", "+1.0",
                 "0.3.0b", "vv1.0", "1,0", "0x10", "１.０", "1234567.0"] {
        #expect(AppVersion(text) == nil, "\(text) is no version")
    }
}

@Test func versionsCompareNumberByNumber() throws {
    #expect(try version("0.10.0") > version("0.9.2"))
    #expect(try version("0.3.1") > version("0.3.0"))
    #expect(try version("1.0") > version("0.99.99"))
    #expect(try version("0.3.0.1") > version("0.3.0"))
    #expect(try version("0.2.9") < version("0.3"))
    #expect(try !(version("0.3.0") < version("0.3.0")))
}

@Test func trailingZerosDoNotMakeAnotherVersion() throws {
    #expect(try version("0.3") == version("v0.3.0"))
    #expect(try version("0.3").hashValue == version("0.3.0.0").hashValue)
    #expect(try !(version("0.3") < version("0.3.0")))
    #expect(try version("0.3") != version("0.30"))
}

@Test func aLaunchChecksOnceADay() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(UpdateCheck.isDue(last: nil, now: now))
    #expect(!UpdateCheck.isDue(last: now.addingTimeInterval(-60), now: now))
    #expect(!UpdateCheck.isDue(last: now.addingTimeInterval(-UpdateCheck.interval + 1), now: now))
    #expect(UpdateCheck.isDue(last: now.addingTimeInterval(-UpdateCheck.interval), now: now))
    // The clock went back: the saved time is in the future and says nothing.
    #expect(UpdateCheck.isDue(last: now.addingTimeInterval(3600), now: now))
}

@Test func onlyALaterReleaseIsAvailable() throws {
    let current = try version("0.3.0")
    #expect(try UpdateCheck.finding(current: current, latest: version("0.4.0")) == .available(version("0.4.0")))
    #expect(try UpdateCheck.finding(current: current, latest: version("v0.3.0")) == .upToDate)
    // A build ahead of the last release.
    #expect(try UpdateCheck.finding(current: current, latest: version("0.2.0")) == .upToDate)
}

@Test func aSkippedVersionIsNotToldAgainALaterOneIs() throws {
    let found = try UpdateCheck.Finding.available(version("0.4.0"))
    #expect(UpdateCheck.notifies(found, skipped: nil))
    #expect(try !UpdateCheck.notifies(found, skipped: version("0.4.0")))
    #expect(try !UpdateCheck.notifies(found, skipped: version("v0.4")))
    #expect(try UpdateCheck.notifies(found, skipped: version("0.3.5")))
    #expect(!UpdateCheck.notifies(.upToDate, skipped: nil))
}

@Test func readsTheTagOfGitHubsLatestRelease() {
    let answer = Data(#"{"url":"https://api.github.com/x","tag_name":"v0.4.0","draft":false,"name":"MacSpace 0.4.0"}"#.utf8)
    #expect(UpdateCheck.tag(inLatestRelease: answer) == "v0.4.0")
    #expect(UpdateCheck.tag(inLatestRelease: Data(#"{"message":"Not Found"}"#.utf8)) == nil)
    #expect(UpdateCheck.tag(inLatestRelease: Data(#"{"tag_name":7}"#.utf8)) == nil)
    #expect(UpdateCheck.tag(inLatestRelease: Data("<html>".utf8)) == nil)
    #expect(UpdateCheck.tag(inLatestRelease: Data()) == nil)
}

@Test func aVersionKeepsItsTagForTheDownloadAddress() throws {
    #expect(try version("v0.4.0").tag == "v0.4.0")
    #expect(try version("0.4.0").tag == "0.4.0")
    let archive = try #require(UpdateArchive.address(of: version("v0.4.0"), repository: "owner/app"))
    #expect(archive.absoluteString == "https://github.com/owner/app/releases/download/v0.4.0/MacSpace.zip")
    let signature = try #require(UpdateArchive.signatureAddress(of: version("v0.4.0"), repository: "owner/app"))
    #expect(signature.absoluteString == "https://github.com/owner/app/releases/download/v0.4.0/MacSpace.zip.sig")
}

@Test func onlyAnArchiveSignedWithTheUpdateKeyPasses() throws {
    let key = Curve25519.Signing.PrivateKey()
    let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
    let archive = Data("the archive".utf8)
    let signature = try key.signature(for: archive).base64EncodedString()
    #expect(UpdateArchive.isSigned(archive, signature: signature, publicKey: publicKey))
    // As a file holds it: a line end after it.
    #expect(UpdateArchive.isSigned(archive, signature: signature + "\n", publicKey: publicKey))

    // One byte of the archive changed, or cut short.
    #expect(!UpdateArchive.isSigned(Data("the archivE".utf8), signature: signature, publicKey: publicKey))
    #expect(!UpdateArchive.isSigned(archive.dropLast(), signature: signature, publicKey: publicKey))
    // Signed with another key.
    let other = try Curve25519.Signing.PrivateKey().signature(for: archive).base64EncodedString()
    #expect(!UpdateArchive.isSigned(archive, signature: other, publicKey: publicKey))
    // Nothing that is not a signature or a key.
    for bad in ["", "not base64!", Data(count: 63).base64EncodedString(), Data(count: 64).base64EncodedString()] {
        #expect(!UpdateArchive.isSigned(archive, signature: bad, publicKey: publicKey), "\(bad)")
    }
    for bad in ["", "not base64!", Data(count: 31).base64EncodedString()] {
        #expect(!UpdateArchive.isSigned(archive, signature: signature, publicKey: bad), "\(bad)")
    }
}

@Test func theUnpackedAppMustBeThisAppInTheVersionAnnounced() throws {
    let running = try version("0.3.0")
    let announced = try version("v0.4.0")
    func holds(_ bundleID: String?, _ found: String?) -> Bool {
        UpdateArchive.holds(bundleID: bundleID, version: found, announced: announced, running: running, ownBundleID: "com.example.app")
    }
    #expect(holds("com.example.app", "0.4.0"))
    #expect(holds("com.example.app", "0.4"))
    // Another app, or none.
    #expect(!holds("com.example.other", "0.4.0"))
    #expect(!holds(nil, "0.4.0"))
    // A signed archive of an older release, offered under the new tag.
    #expect(!holds("com.example.app", "0.2.0"))
    #expect(!holds("com.example.app", "0.3.0"))
    // Not the version announced, though newer.
    #expect(!holds("com.example.app", "0.5.0"))
    #expect(!holds("com.example.app", nil))
    #expect(!holds("com.example.app", "latest"))
    // The same version announced again to an app that already runs it.
    #expect(!UpdateArchive.holds(bundleID: "com.example.app", version: "0.4.0", announced: announced, running: announced,
                                 ownBundleID: "com.example.app"))
}
