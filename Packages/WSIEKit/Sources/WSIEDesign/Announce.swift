import Accessibility

/// The one way the app speaks to VoiceOver without moving its focus: the
/// reveal's dish line, a saved meal, a reset (DesignDoc.md, section 9,
/// Announcements). Features call `WSIEAnnounce.post(_:)`; the design lint
/// refuses any other announcement call outside this file, so the wording
/// rules and any later queueing live in one place.
public nonisolated enum WSIEAnnounce {
    /// Posts `text` as a VoiceOver announcement. Silent when VoiceOver is off.
    @MainActor public static func post(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}
