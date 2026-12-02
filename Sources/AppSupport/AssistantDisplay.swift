package import Foundation

/// What the assistant's window shows of what its agents say, so that it can be read: each answer shows once it may, and
/// then stays a while, as Settings › Assistant says, and for as long as it is being read; whatever came meanwhile
/// waits, and shows then, the latest of it only.
package struct AssistantDisplay: Sendable {
    package struct Content: Equatable, Sendable {
        package var advice = AssistantAdvice()
        /// The agent that wrote `advice`, the last to.
        package var tier: AssistantTier?
        /// What the call has been about: each recap of the careful agent's that said something new.
        package var history = AssistantHistory()

        package init() {}
    }

    /// What shows.
    package private(set) var shown = Content()
    /// What the agents said last, which shows once it may.
    package private(set) var latest = Content()
    /// Whether `latest` is an answer done, rather than one still being written.
    private var latestIsWhole = false
    /// Until when what shows stays as it is.
    package private(set) var heldUntil = Date.distantPast

    package init() {}

    /// Whether something newer than what shows waits to.
    package var hasNewer: Bool { shown != latest }

    /// An answer `tier` is still writing, as far as it has come, in place of what the last had.
    package mutating func hear(partial: AssistantAdvice, from tier: AssistantTier) {
        guard !partial.isEmpty else { return }
        latest.advice = latest.advice.updated(by: partial)
        latest.tier = tier
        latestIsWhole = false
    }

    /// `tier`'s answer, done at `time`; from the careful agent, its recap goes in the history too.
    package mutating func hear(answer: AssistantAdvice, from tier: AssistantTier, at time: Date) {
        latest.advice = latest.advice.completed(by: answer)
        latest.tier = tier
        if tier == .careful { latest.history.add(answer.recap, at: time) }
        latestIsWhole = true
    }

    /// Shows the latest, at `time`, unless what shows is held: until `heldUntil`, or while `isBeingRead`. An answer done
    /// that shows is then held `hold` seconds. Returns when to try again, if what is newer waits for a hold to end; nil
    /// when nothing waits, or it waits to be read, which says when it is.
    package mutating func refresh(at time: Date, isBeingRead: Bool, hold: TimeInterval) -> Date? {
        guard hasNewer, !isBeingRead else { return nil }
        guard time >= heldUntil else { return heldUntil }
        shown = latest
        if latestIsWhole { heldUntil = time.addingTimeInterval(hold) }
        return nil
    }

    /// Forgets the history, shown or not, as the transcript starts over in another language.
    package mutating func forgetHistory() {
        latest.history = AssistantHistory()
        shown.history = AssistantHistory()
    }
}
