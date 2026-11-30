import Foundation
import Testing

@testable import AppSupport

/// A meeting underway is recorded by itself only if the Mac was awake for its user when it started; opening the Mac
/// in the middle of one asks instead.
struct WakefulnessTests {
    private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func seesTheStartOfAMeetingUnderwayWhenTheAppStarts() {
        var wakefulness = Wakefulness()
        wakefulness.look(now: at(600), uptime: 100, isAwake: true)

        #expect(wakefulness.sawStart(of: meeting(at: 0)))
    }

    @Test func seesTheStartOfAMeetingWhileAwake() {
        var wakefulness = Wakefulness()
        wakefulness.look(now: at(0), uptime: 100, isAwake: true)
        wakefulness.look(now: at(60), uptime: 160, isAwake: true)

        #expect(wakefulness.sawStart(of: meeting(at: 30)))
    }

    @Test func missesTheStartOfAMeetingWhileTheMacSlept() {
        var wakefulness = Wakefulness()
        wakefulness.look(now: at(0), uptime: 100, isAwake: true)
        // Two hours on the clock, one second of uptime: it slept in between.
        wakefulness.look(now: at(7_200), uptime: 101, isAwake: true)

        #expect(!wakefulness.sawStart(of: meeting(at: 3_600)))
        #expect(wakefulness.sawStart(of: meeting(at: 7_200)))
    }

    @Test func missesTheStartOfAMeetingWhileNoDisplayWasAwake() {
        var wakefulness = Wakefulness()
        wakefulness.look(now: at(0), uptime: 100, isAwake: true)
        wakefulness.look(now: at(1), uptime: 101, isAwake: false)
        #expect(!wakefulness.isAwake)
        wakefulness.look(now: at(600), uptime: 700, isAwake: true)

        #expect(!wakefulness.sawStart(of: meeting(at: 300)))
    }

    @Test func takesALookThatCameLateForNoSleep() {
        var wakefulness = Wakefulness()
        wakefulness.look(now: at(0), uptime: 100, isAwake: true)
        wakefulness.look(now: at(30), uptime: 130, isAwake: true)

        #expect(wakefulness.sawStart(of: meeting(at: 15)))
    }

    private func at(_ seconds: TimeInterval) -> Date {
        origin.addingTimeInterval(seconds)
    }

    private func meeting(at seconds: TimeInterval) -> ScheduledMeeting {
        ScheduledMeeting(title: "Standup", start: at(seconds), end: at(seconds + 3_600), calendar: "work")
    }
}
