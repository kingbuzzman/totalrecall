package import Foundation

/// Since when the Mac has been awake for its user without a break, as macOS says each time it, or its displays, sleep
/// or wake. Only the Mac's sleep is a break: displays that only went dark while the Mac stayed awake, as they do while
/// someone listens to a call, are no break, and the Mac is back for its user once a display wakes after it slept, not
/// in the wakes it makes while asleep to check mail and the like, which wake no display. A meeting underway that started
/// more than `lateStart` before then started while nobody was at the Mac, so opening it in the middle of one asks
/// whether to record it rather than recording it. From the app's start on, the Mac counts as awake all along: a meeting
/// underway when the app starts is recorded, as ever.
package struct Wakefulness: Sendable {
    /// What macOS says changed: the Mac went to sleep or woke (`NSWorkspace.willSleepNotification`,
    /// `didWakeNotification`), or its displays did (`screensDidSleepNotification`, `screensDidWakeNotification`).
    package enum Change: Sendable {
        case macSlept
        case macWoke
        case displaysSlept
        case displaysWoke
    }

    /// How long after a meeting started the Mac may be opened for it to be recorded by itself, as when joining late.
    package static let lateStart: TimeInterval = 5 * 60

    /// Since when the Mac has been awake for its user; nil while it isn't.
    package private(set) var awakeSince: Date? = .distantPast
    private var macIsAwake = true
    private var displaysAreAwake = true

    package init() {}

    package var isAwake: Bool { awakeSince != nil }

    /// Notes what changed, at `now`.
    package mutating func note(_ change: Change, at now: Date) {
        switch change {
        case .macSlept:
            macIsAwake = false
            displaysAreAwake = false
            awakeSince = nil
        case .macWoke: macIsAwake = true
        case .displaysSlept: displaysAreAwake = false
        case .displaysWoke: displaysAreAwake = true
        }
        if awakeSince == nil, macIsAwake, displaysAreAwake { awakeSince = now }
    }

    /// Whether `meeting` started while the Mac was awake for its user, or at most `lateStart` before it was opened,
    /// which then records it by itself, rather than ask whether to.
    package func sawStart(of meeting: ScheduledMeeting) -> Bool {
        guard let awakeSince else { return false }
        return meeting.start >= awakeSince.addingTimeInterval(-Self.lateStart)
    }
}
