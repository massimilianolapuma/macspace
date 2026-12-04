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
