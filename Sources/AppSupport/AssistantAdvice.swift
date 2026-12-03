import Foundation

/// What the assistant shows: what the call is about right now, and what you could say next. Read from an agent's answer,
/// whole or as far as it has come.
package struct AssistantAdvice: Equatable, Sendable {
    package var recap = ""
    package var replies: [String] = []

    /// The most replies kept: an agent asked for three may give more.
    static let maximumReplies = 4

    package init(recap: String = "", replies: [String] = []) {
        self.recap = recap
        self.replies = replies
    }

    /// Read from `answer`'s "RECAP: …" and "REPLY: …" lines, however an agent dresses them up ("- **Reply 2:** …"); a
    /// line it is still writing counts as far as it goes. Any other line is left out.
    package init(parsing answer: String) {
        for line in answer.split(whereSeparator: \.isNewline) {
            // "RECAP: …", "- **Reply 2:** …", "> recap — …": the label, and what follows.
            let labelled = /[\s\-*•#>]*\**\s*(?i:(recap|reply))\s*\d*\s*\**\s*[:—–-]\s*(.*)/
            guard let match = line.wholeMatch(of: labelled) else { continue }
            let value = Self.unquoted(match.2)
            guard !value.isEmpty else { continue }
            if match.1.lowercased() == "recap" {
                if recap.isEmpty { recap = value }
            } else if replies.count < Self.maximumReplies {
                replies.append(value)
            }
        }
    }

    /// Read from `answer` (`init(parsing:)`), as `tier`'s agent says it: what the call is about only from the careful
    /// one, which reads all of it.
    package init(parsing answer: String, by tier: AssistantTier) {
        self.init(parsing: answer)
        if tier == .flash { recap = "" }
    }

    /// What went wrong with an answer that says none of it: "answered in another form: " and how it starts.
    package static func inAnotherForm(_ answer: String) -> String {
        "answered in another form: \(answer.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))"
    }

    package var isEmpty: Bool { recap.isEmpty && replies.isEmpty }

    /// As the agents write it, for one to read the other's.
    package var text: String {
        (["RECAP: \(recap)"] + replies.map { "REPLY: \($0)" }).joined(separator: "\n")
    }

    /// This, with what an answer still coming has so far in place of what it had: its recap, if it got that far, and
    /// its first replies; the rest stays until the answer gets to it.
    package func updated(by partial: AssistantAdvice) -> AssistantAdvice {
        AssistantAdvice(
            recap: partial.recap.isEmpty ? recap : partial.recap,
            replies: partial.replies + replies.dropFirst(partial.replies.count)
        )
    }

    /// This, replaced by a whole answer: all of it but what the answer is missing.
    package func completed(by answer: AssistantAdvice) -> AssistantAdvice {
        AssistantAdvice(
            recap: answer.recap.isEmpty ? recap : answer.recap,
            replies: answer.replies.isEmpty ? replies : answer.replies
        )
    }

    /// `value` without the quotes or bold an agent may put around it.
    private static func unquoted(_ value: Substring) -> String {
        let marks: Set<Character> = ["\"", "“", "”", "*", " ", "\t"]
        var text = value
        while let first = text.first, marks.contains(first) { text = text.dropFirst() }
        while let last = text.last, marks.contains(last) { text = text.dropLast() }
        return String(text)
    }
}
