import Foundation

/// The rules of the check for a new version (#105): when a launch checks, what the latest
/// release means for the running version, and whether a notice is owed. The app asks GitHub and
/// shows the notice; nothing is downloaded or installed.
public enum UpdateCheck {
    /// A launch checks again only this long after the last check that got an answer.
    public static let interval: TimeInterval = 24 * 60 * 60

    /// Whether a launch at `now` checks, the last answered check being at `last`. Also when the
    /// clock went back past it: the saved time says nothing then.
    public static func isDue(last: Date?, now: Date, interval: TimeInterval = UpdateCheck.interval) -> Bool {
        guard let last else { return true }
        return now < last || now.timeIntervalSince(last) >= interval
    }

    public enum Finding: Sendable, Equatable {
        /// The running version is the latest release, or newer (a build not yet released).
        case upToDate
        case available(AppVersion)
    }

    public static func finding(current: AppVersion, latest: AppVersion) -> Finding {
        latest > current ? .available(latest) : .upToDate
    }

    /// Whether a launch that found `finding` shows the notice: not for the version the user chose
    /// to skip. A later version is told again.
    public static func notifies(_ finding: Finding, skipped: AppVersion?) -> Bool {
        guard case let .available(version) = finding else { return false }
        return version != skipped
    }

    /// The tag of the release in GitHub's answer to "latest release" (`tag_name`); nil when the
    /// answer is not that.
    public static func tag(inLatestRelease answer: Data) -> String? {
        struct Release: Decodable {
            let tagName: String

            enum CodingKeys: String, CodingKey {
                case tagName = "tag_name"
            }
        }
        return (try? JSONDecoder().decode(Release.self, from: answer))?.tagName
    }
}
