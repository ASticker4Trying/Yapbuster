import UIKit

/// VoiceOver announcements for changes that happen
/// silently on screen — a verdict arriving, an episode
/// being ticked, a check finishing, a row being deleted.
/// Without these, a VoiceOver user can only discover the
/// change by re-swiping the whole screen. (Audit F11:
/// the shared helper every other 1.5 fix uses.)
enum Announce {
    static func post(_ message: String) {
        DispatchQueue.main.async {
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }

    /// Tell VoiceOver a new screen has taken over (2.6):
    /// the system-level "the screen changed" signal, so
    /// focus moves to the new page instead of lingering
    /// on the covered one. The argument is nil on
    /// purpose (2.7.2): for .screenChanged, UIKit expects
    /// an accessibility element or nil — a String is
    /// neither, so the old version's text argument was
    /// silently ignored and the notification did nothing
    /// at all. With nil, VoiceOver moves to the view the
    /// @AccessibilityFocusState names and speaks that
    /// element's own label.
    static func screenChanged(_ message: String) {
        DispatchQueue.main.async {
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }
}
