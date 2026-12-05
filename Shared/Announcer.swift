import UIKit

/// Speaks through VoiceOver, in the user's own voice and speed.
@MainActor
enum Announcer {
    /// `queued` waits for VoiceOver to finish what it is saying instead of cutting it off.
    static func say(_ text: String, queued: Bool = true) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UIAccessibility.isVoiceOverRunning, !text.isEmpty else { return }
        let announcement = NSAttributedString(
            string: text,
            attributes: [.accessibilitySpeechQueueAnnouncement: NSNumber(value: queued)])
        UIAccessibility.post(notification: .announcement, argument: announcement)
    }
}
