package import Foundation

/// How often one of the assistant's agents is asked, how long its turns may take, and how much it hears: the flash
/// agent a second apart, as it answers in about half of one; the careful one 20 seconds apart, as it rereads the call;
/// and, after a turn went wrong, each a while longer, twice as long each time it goes wrong again.
package struct AgentPacing: Sendable {
    package let tier: AssistantTier
    /// When its last turn started.
    package private(set) var lastAsked = Date.distantPast
    /// How many of its turns in a row went wrong.
    package private(set) var failures = 0

    /// The longest extra wait after turns that went wrong.
    private static let longestBackoff: TimeInterval = 30

    package init(tier: AssistantTier) {
        self.tier = tier
    }

    /// How long after a turn starts the next may: a second for the flash agent, 20 for the careful one, and after
    /// turns that went wrong, 1, 2, 4… seconds more, up to 30.
    package var gap: TimeInterval {
        let backoff = failures == 0 ? 0 : min(Self.longestBackoff, pow(2, Double(failures - 1)))
        return (tier == .flash ? 1 : 20) + backoff
    }

    /// How long a turn may take, starting the agent included.
    package var timeout: Duration { tier == .flash ? .seconds(30) : .seconds(120) }

    /// How much a session hears, in characters, before it is started afresh, given the latest of the call: the longer
    /// it is, the slower each turn.
    package var budget: Int { tier == .flash ? 60_000 : 300_000 }

    /// What it is told of the call: as much of the latest of it as a fresh turn gives, and, for the flash agent, the
    /// words still being said, if `pace` says to suggest replies as they come in.
    package func feed(pace: AssistantPace) -> AssistantFeed {
        AssistantFeed(window: tier == .flash ? 6_000 : 60_000, hearsLiveText: tier == .flash && pace == .words)
    }

    /// How long from `now` until it may be asked again; none once it may.
    package func wait(at now: Date) -> TimeInterval {
        max(0, lastAsked.addingTimeInterval(gap).timeIntervalSince(now))
    }

    /// A turn started at `now`.
    package mutating func asked(at now: Date) {
        lastAsked = now
    }

    /// The last turn was answered.
    package mutating func answered() {
        failures = 0
    }

    /// The last turn went wrong.
    package mutating func failed() {
        failures += 1
    }
}
