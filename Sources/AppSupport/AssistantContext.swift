/// What an agent of the assistant's is told before the call each time it starts afresh, as You would know it walking
/// in: what You says of themself in Settings › Assistant, and, for the careful agent, the earlier calls of the same
/// meeting (`EarlierCalls`).
package struct AssistantContext: Equatable, Sendable {
    package var aboutYou = ""
    package var earlierCalls: [EarlierCalls.Call] = []

    package init(aboutYou: String = "", earlierCalls: [EarlierCalls.Call] = []) {
        self.aboutYou = aboutYou
        self.earlierCalls = earlierCalls
    }

    package var isEmpty: Bool { aboutYou.isEmpty && earlierCalls.isEmpty }

    /// As the agents are told it, before the call: what You says of themself, then each earlier call under its name,
    /// the latest first.
    package var text: String {
        var parts: [String] = []
        if !aboutYou.isEmpty {
            parts.append("What You says about themself:\n" + aboutYou)
        }
        if !earlierCalls.isEmpty {
            parts.append(
                "Earlier calls of this meeting, the latest first:\n"
                    + earlierCalls.map { "--- \($0.name) ---\n\($0.transcript)" }.joined(separator: "\n\n")
            )
        }
        return parts.joined(separator: "\n\n")
    }
}
