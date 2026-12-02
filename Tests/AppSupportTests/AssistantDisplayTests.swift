import Foundation
import Testing

@testable import AppSupport

struct AssistantDisplayTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)
    private let first = AssistantAdvice(replies: ["Yes."])
    private let second = AssistantAdvice(replies: ["No."])

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test func showsTheFirstAnswerAtOnceThenHoldsItAsLongAsSettingsSay() {
        var display = AssistantDisplay()

        display.hear(answer: first, from: .flash, at: at(0))
        let afterFirst = display.refresh(at: at(0), isBeingRead: false, hold: 10)
        #expect(afterFirst == nil)
        #expect(display.shown.advice == first)
        #expect(display.shown.tier == .flash)

        display.hear(answer: second, from: .flash, at: at(3))
        let held = display.refresh(at: at(3), isBeingRead: false, hold: 10)
        #expect(held == at(10))
        #expect(display.shown.advice == first)
        #expect(display.hasNewer)

        let ended = display.refresh(at: at(10), isBeingRead: false, hold: 10)
        #expect(ended == nil)
        #expect(display.shown.advice == second)
        #expect(!display.hasNewer)
        #expect(display.heldUntil == at(20))
    }

    @Test func holdsNothingForNoTime() {
        var display = AssistantDisplay()

        display.hear(answer: first, from: .flash, at: at(0))
        _ = display.refresh(at: at(0), isBeingRead: false, hold: 0)
        display.hear(answer: second, from: .careful, at: at(1))
        let next = display.refresh(at: at(1), isBeingRead: false, hold: 0)

        #expect(next == nil)
        #expect(display.shown.advice == second)
        #expect(display.shown.tier == .careful)
    }

    @Test func staysStillWhileBeingReadWhateverTheTime() {
        var display = AssistantDisplay()
        display.hear(answer: first, from: .flash, at: at(0))
        _ = display.refresh(at: at(0), isBeingRead: false, hold: 10)

        display.hear(answer: second, from: .flash, at: at(30))
        let whileRead = display.refresh(at: at(30), isBeingRead: true, hold: 10)
        #expect(whileRead == nil)
        #expect(display.shown.advice == first)

        _ = display.refresh(at: at(31), isBeingRead: false, hold: 10)
        #expect(display.shown.advice == second)
    }

    @Test func showsTheLatestOfWhatWaitedWithTheCarefulTopicAndItsHistory() {
        var display = AssistantDisplay()
        display.hear(answer: first, from: .flash, at: at(0))
        _ = display.refresh(at: at(0), isBeingRead: false, hold: 10)

        display.hear(answer: AssistantAdvice(recap: "Budget", replies: ["Cut it."]), from: .careful, at: at(2))
        display.hear(answer: AssistantAdvice(replies: ["Cut it by half."]), from: .flash, at: at(4))
        #expect(display.shown.history.entries.isEmpty)

        _ = display.refresh(at: at(10), isBeingRead: false, hold: 10)
        #expect(display.shown.advice == AssistantAdvice(recap: "Budget", replies: ["Cut it by half."]))
        #expect(display.shown.tier == .flash)
        #expect(display.shown.history.entries.map(\.recap) == ["Budget"])
        #expect(display.shown.history.entries.first?.time == at(2))
    }

    @Test func holdsOnlyOnceAnAnswerIsDone() {
        var display = AssistantDisplay()

        display.hear(partial: AssistantAdvice(replies: ["Ye"]), from: .flash)
        _ = display.refresh(at: at(0), isBeingRead: false, hold: 10)
        #expect(display.shown.advice.replies == ["Ye"])
        display.hear(partial: AssistantAdvice(replies: ["Yes, sure"]), from: .flash)
        _ = display.refresh(at: at(0.5), isBeingRead: false, hold: 10)
        #expect(display.shown.advice.replies == ["Yes, sure"])

        display.hear(answer: AssistantAdvice(replies: ["Yes, sure."]), from: .flash, at: at(1))
        _ = display.refresh(at: at(1), isBeingRead: false, hold: 10)
        display.hear(partial: AssistantAdvice(replies: ["N"]), from: .flash)
        let held = display.refresh(at: at(2), isBeingRead: false, hold: 10)
        #expect(held == at(11))
        #expect(display.shown.advice.replies == ["Yes, sure."])
    }

    @Test func forgetsTheHistoryShownOrNot() {
        var display = AssistantDisplay()
        display.hear(answer: AssistantAdvice(recap: "Budget", replies: ["Yes."]), from: .careful, at: at(0))
        _ = display.refresh(at: at(0), isBeingRead: false, hold: 10)
        display.hear(answer: AssistantAdvice(recap: "Hiring", replies: ["No."]), from: .careful, at: at(2))

        display.forgetHistory()

        #expect(display.shown.history.entries.isEmpty)
        #expect(display.latest.history.entries.isEmpty)
    }
}
