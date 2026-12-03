import Foundation
import Testing

@testable import AppSupport

/// A meeting underway is recorded by itself only if the Mac was awake for its user when it started, or opened soon
/// after; opening the Mac in the middle of one asks instead.
struct WakefulnessTests {
    private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func seesTheStartOfAMeetingUnderwayWhenTheAppStarts() {
        let wakefulness = Wakefulness()

        #expect(wakefulness.isAwake)
        #expect(wakefulness.sawStart(of: meeting(at: 0)))
    }

    @Test func missesTheStartOfAMeetingWhileTheMacSlept() {
        var wakefulness = Wakefulness()
        wakefulness.note(.displaysSlept, at: at(0))
        wakefulness.note(.macSlept, at: at(1))
        #expect(!wakefulness.isAwake)
        wakefulness.note(.macWoke, at: at(7_200))
        wakefulness.note(.displaysWoke, at: at(7_201))

        #expect(wakefulness.awakeSince == at(7_201))
        #expect(!wakefulness.sawStart(of: meeting(at: 3_600)))
        #expect(wakefulness.sawStart(of: meeting(at: 7_300)))
    }

    /// As when listening to a call: the displays go dark, the Mac stays awake, and whoever is at it still is.
    @Test func staysAwakeWhileOnlyTheDisplaysSleep() {
        var wakefulness = Wakefulness()
        wakefulness.note(.displaysSlept, at: at(1))
        #expect(wakefulness.isAwake)
        wakefulness.note(.displaysWoke, at: at(600))

        #expect(wakefulness.awakeSince == .distantPast)
        #expect(wakefulness.sawStart(of: meeting(at: 300)))
    }

    /// A wake the Mac makes to check mail and the like wakes no display: it is still asleep for its user.
    @Test func isNotAwakeInAWakeThatWakesNoDisplay() {
        var wakefulness = Wakefulness()
        wakefulness.note(.macSlept, at: at(1))
        wakefulness.note(.macWoke, at: at(600))

        #expect(!wakefulness.isAwake)
        #expect(!wakefulness.sawStart(of: meeting(at: 600)))
    }

    /// The displays may say they slept only once the Mac has, or not at all: the Mac's sleep puts them out either way.
    @Test func isAwakeOnceTheMacAndADisplayAreWhicheverWakesFirst() {
        var wakefulness = Wakefulness()
        wakefulness.note(.macSlept, at: at(0))
        wakefulness.note(.displaysWoke, at: at(600))
        #expect(!wakefulness.isAwake)
        wakefulness.note(.macWoke, at: at(601))

        #expect(wakefulness.awakeSince == at(601))
    }

    @Test func staysAwakeSinceItWokeThroughTheSameNewsAgain() {
        var wakefulness = Wakefulness()
        wakefulness.note(.macSlept, at: at(0))
        wakefulness.note(.macWoke, at: at(59))
        wakefulness.note(.displaysWoke, at: at(60))
        wakefulness.note(.displaysWoke, at: at(120))
        wakefulness.note(.macWoke, at: at(180))

        #expect(wakefulness.awakeSince == at(60))
    }

    @Test func seesTheStartOfAMeetingJoinedLateWithinFiveMinutes() {
        var wakefulness = Wakefulness()
        wakefulness.note(.macSlept, at: at(0))
        wakefulness.note(.macWoke, at: at(3_600))
        wakefulness.note(.displaysWoke, at: at(3_600))

        #expect(wakefulness.sawStart(of: meeting(at: 3_600 - Wakefulness.lateStart)))
        #expect(!wakefulness.sawStart(of: meeting(at: 3_600 - Wakefulness.lateStart - 1)))
    }

    private func at(_ seconds: TimeInterval) -> Date {
        origin.addingTimeInterval(seconds)
    }

    private func meeting(at seconds: TimeInterval) -> ScheduledMeeting {
        ScheduledMeeting(title: "Standup", start: at(seconds), end: at(seconds + 3_600), calendar: "work")
    }
}
