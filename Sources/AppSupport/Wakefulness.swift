package import Foundation

/// Since when the Mac has been awake for its user without a break: awake, with its displays on, as macOS says each time
/// either changes. A meeting underway that started before then started while nobody was at the Mac, so opening it in the
/// middle of one asks whether to record it rather than recording it. From the app's start on, the Mac counts as awake
/// all along: a meeting underway when the app starts is recorded, as ever.
package struct Wakefulness: Sendable {
    /// What macOS says changed: the Mac went to sleep or woke (`NSWorkspace.willSleepNotification`,
    /// `didWakeNotification`), or its displays did (`screensDidSleepNotification`, `screensDidWakeNotification`).
    package enum Change: Sendable {
        case macSlept
        case macWoke
        case displaysSlept
        case displaysWoke
    }

    /// Since when the Mac has been awake for its user; nil while it isn't.
    package private(set) var awakeSince: Date? = .distantPast
    private var macIsAwake = true
    private var displaysAreAwake = true

    package init() {}

    package var isAwake: Bool { awakeSince != nil }

    /// Notes what changed, at `now`.
    package mutating func note(_ change: Change, at now: Date) {
        switch change {
        case .macSlept: macIsAwake = false
        case .macWoke: macIsAwake = true
        case .displaysSlept: displaysAreAwake = false
        case .displaysWoke: displaysAreAwake = true
        }
        if !(macIsAwake && displaysAreAwake) {
            awakeSince = nil
        } else if awakeSince == nil {
            awakeSince = now
        }
    }

    /// Whether `meeting` started while the Mac was awake for its user, which then records it by itself, rather than
    /// ask whether to.
    package func sawStart(of meeting: ScheduledMeeting) -> Bool {
        guard let awakeSince else { return false }
        return meeting.start >= awakeSince
    }
}
