import SwiftUI

/// Whether this process hosts the app's test bundle (#90). The host has the app's bundle ID, so a
/// normal launch there would open a window on `ContentView`: read and write the owner's defaults,
/// load the saved snapshots, show onboarding, start a scan.
enum TestHost {
    /// Xcode sets this variable in the process it launches to load a test bundle.
    static func isActive(environment: [String: String]) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil
    }

    static let isRunning = isActive(environment: ProcessInfo.processInfo.environment)
}

/// The entry point: the app, or the empty one when hosting the tests.
@main
enum MacSpaceMain {
    @MainActor static func main() {
        if TestHost.isRunning {
            TestHostApp.main()
        } else {
            MacSpaceApp.main()
        }
    }
}

/// What the test host runs instead of `MacSpaceApp`: no window, nothing that starts work or
/// touches the defaults. A `Settings` scene opens nothing until asked to.
struct TestHostApp: App {
    var body: some Scene {
        Settings { EmptyView() }
    }
}
