package import Foundation

/// Since when the Mac has been awake for its user without a break, from what the app sees every second: whether it is
/// awake for its user, with a display on, and whether it slept since the last look, as the clock running on while the
/// uptime stood still shows. A meeting underway that started before then started while nobody was at the Mac, so
/// opening it in the middle of one asks whether to record it rather than recording it. From the app's start on, the Mac
/// counts as awake all along: a meeting underway when the app starts is recorded, as ever.
package struct Wakefulness: Sendable {
    /// How much more the clock may run on than the uptime between two looks before it counts as a sleep in between.
    /// Both run on through a look that comes late.
    private static let sleepSeconds: TimeInterval = 5

    /// Since when the Mac has been awake for its user; nil while it isn't.
    package private(set) var awakeSince: Date? = .distantPast
    private var lastLook: (date: Date, uptime: TimeInterval)?

    package init() {}

    package var isAwake: Bool { awakeSince != nil }

    /// Notes a look at `now`, with the system's `uptime`, which stands still while the Mac sleeps, and whether it is
    /// awake for its user.
    package mutating func look(now: Date, uptime: TimeInterval, isAwake: Bool) {
        let slept = lastLook.map { now.timeIntervalSince($0.date) - (uptime - $0.uptime) > Self.sleepSeconds } ?? false
        lastLook = (now, uptime)
        if !isAwake {
            awakeSince = nil
        } else if awakeSince == nil || slept {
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
