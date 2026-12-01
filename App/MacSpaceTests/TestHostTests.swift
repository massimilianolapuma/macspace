import Testing
@testable import MacSpace

/// The app, launched to host these tests, must know it: it has the app's bundle ID, so a normal
/// launch would read and write the owner's defaults and snapshots.
struct TestHostTests {
    @Test func detectsTheTestHost() {
        #expect(TestHost.isActive(environment: ["XCTestConfigurationFilePath": "/x"]))
    }

    @Test func aNormalLaunchIsNotTheTestHost() {
        #expect(!TestHost.isActive(environment: [:]))
    }

    @Test func thisRunIsTheTestHost() {
        #expect(TestHost.isRunning)
    }
}
