import Foundation
import Testing

@testable import AppSupport

/// A meeting underway is recorded by itself only if the Mac was awake for its user when it started; opening the Mac
/// in the middle of one asks instead.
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

    @Test func missesTheStartOfAMeetingWhileTheDisplaysSlept() {
        var wakefulness = Wakefulness()
        wakefulness.note(.displaysSlept, at: at(1))
        wakefulness.note(.displaysWoke, at: at(600))

        #expect(!wakefulness.sawStart(of: meeting(at: 300)))
    }

    /// A wake the Mac makes to check mail and the like turns no display on: it is still asleep for its user.
    @Test func isNotAwakeWhileItsDisplaysStayAsleep() {
        var wakefulness = Wakefulness()
        wakefulness.note(.displaysSlept, at: at(0))
        wakefulness.note(.macSlept, at: at(1))
        wakefulness.note(.macWoke, at: at(600))

        #expect(!wakefulness.isAwake)
        #expect(!wakefulness.sawStart(of: meeting(at: 600)))
    }

    @Test func isAwakeOnceBothAreWhicheverWakesFirst() {
        var wakefulness = Wakefulness()
        wakefulness.note(.macSlept, at: at(0))
        wakefulness.note(.displaysSlept, at: at(0))
        wakefulness.note(.displaysWoke, at: at(600))
        #expect(!wakefulness.isAwake)
        wakefulness.note(.macWoke, at: at(601))

        #expect(wakefulness.awakeSince == at(601))
    }

    @Test func staysAwakeSinceItWokeThroughTheSameNewsAgain() {
        var wakefulness = Wakefulness()
        wakefulness.note(.displaysSlept, at: at(0))
        wakefulness.note(.displaysWoke, at: at(60))
        wakefulness.note(.displaysWoke, at: at(120))
        wakefulness.note(.macWoke, at: at(180))

        #expect(wakefulness.awakeSince == at(60))
    }

    private func at(_ seconds: TimeInterval) -> Date {
        origin.addingTimeInterval(seconds)
    }

    private func meeting(at seconds: TimeInterval) -> ScheduledMeeting {
        ScheduledMeeting(title: "Standup", start: at(seconds), end: at(seconds + 3_600), calendar: "work")
    }
}
