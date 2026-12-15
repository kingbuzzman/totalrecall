/// When the quick agent suggests replies: each time someone finishes a sentence, or over and over as the words come in,
/// as Settings › Assistant says.
package enum AssistantPace: String, CaseIterable, Sendable {
    case sentences
    case words

    package var title: String {
        switch self {
        case .sentences: "When a sentence ends"
        case .words: "As the words come in"
        }
    }
}

/// What one of the assistant's agents has been told of the call, so that the next turn tells it only what is new; or,
/// for an agent that remembers nothing, the latest of the call, as much as `window` holds.
package struct AssistantFeed: Sendable {
    /// How much of the call, in characters, a turn that starts afresh gives: the latest lines, as many as fit.
    package let window: Int
    /// Whether it is told the words still being said, or only lines once they settle.
    package let hearsLiveText: Bool
    /// How many of the call's lines it has been told, and the words still being said, last it was.
    private var heardLines = 0
    private var heardLive: [TranscriptLine] = []

    package init(window: Int, hearsLiveText: Bool) {
        self.window = window
        self.hearsLiveText = hearsLiveText
    }

    /// Whether the call has something it has not been told: new lines, or other words being said.
    package func hasNews(lines: [TranscriptLine], live: [TranscriptLine]) -> Bool {
        let live = hearsLiveText ? live : []
        return lines.count != heardLines || (!live.isEmpty && live != heardLive)
    }

    /// The next turn, counted as told; nil when there is nothing new. `fresh` when the agent remembers no turn before,
    /// as it is told the latest of the call; otherwise, only what came since. A call with fewer lines than it was told
    /// started over, and is told afresh. `careful` is the careful reading, for the quick agent; `topic`, the topic it
    /// gave last, for the careful one to keep; `context`, what it is to know before the call, which a turn told afresh
    /// starts with.
    package mutating func next(
        lines: [TranscriptLine],
        live: [TranscriptLine],
        careful: AssistantAdvice?,
        topic: String? = nil,
        context: AssistantContext = AssistantContext(),
        fresh: Bool
    ) -> String? {
        guard hasNews(lines: lines, live: live) || fresh else { return nil }
        let live = hearsLiveText ? live : []
        let fresh = fresh || lines.count < heardLines
        let told = fresh ? latest(of: lines) : lines[min(heardLines, lines.count)...]
        guard !told.isEmpty || !live.isEmpty else { return nil }
        heardLines = lines.count
        heardLive = live
        return AssistantPrompt.turn(
            fresh: fresh,
            lines: told,
            live: live,
            careful: careful,
            topic: topic,
            context: context
        )
    }

    /// Forgets what it was told, so the next turn tells it afresh.
    package mutating func forget() {
        heardLines = 0
        heardLive = []
    }

    /// The last of `lines`, as many as `window` holds, and at least the last one.
    private func latest(of lines: [TranscriptLine]) -> ArraySlice<TranscriptLine> {
        var start = lines.endIndex
        var size = 0
        while start > lines.startIndex {
            size += AssistantPrompt.describe(lines[start - 1]).count + 1
            if size > window && start < lines.endIndex { break }
            start -= 1
        }
        return lines[start...]
    }
}
