import Foundation
import MacSpaceCore

extension ReadGap {
    /// The mark in words, as the list, the tooltip and VoiceOver say it beside the lock.
    var title: LocalizedStringResource {
        switch self {
        case .unreadable: "Non leggibile"
        case .partlyRead: "Letta in parte"
        }
    }
}
