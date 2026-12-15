import Foundation

/// What the assistant shows: what the call is about right now, a word for You alone, what you could say next, and what
/// You has promised to do. Read from an agent's answer, whole or as far as it has come.
package struct AssistantAdvice: Equatable, Sendable {
    package var recap = ""
    package var replies: [String] = []
    /// A word for You, not to be said: that what You just said is not what the earlier calls say, to let someone
    /// finish, a promise just made. Only about now: each answer done replaces it, with nothing if it has none.
    package var note = ""
    /// What You promised on the call, or was asked, to do, as the careful agent last listed it.
    package var todos: [String] = []

    /// The most replies kept: an agent asked for three may give more.
    static let maximumReplies = 4
    /// The most to-dos kept.
    static let maximumTodos = 12

    package init(recap: String = "", replies: [String] = [], note: String = "", todos: [String] = []) {
        self.recap = recap
        self.replies = replies
        self.note = note
        self.todos = todos
    }

    /// Read from `answer`'s "RECAP: …", "NOTE: …", "REPLY: …" and "TODO: …" lines, however an agent dresses them up
    /// ("- **Reply 2:** …", "To-do: …"); a line it is still writing counts as far as it goes. Any other line is left out.
    package init(parsing answer: String) {
        for line in answer.split(whereSeparator: \.isNewline) {
            // "RECAP: …", "- **Reply 2:** …", "> note — …", "To-do 1: …": the label, and what follows.
            let labelled = /[\s\-*•#>]*\**\s*(?i:(recap|reply|note|to-?do))\s*\d*\s*\**\s*[:—–-]\s*(.*)/
            guard let match = line.wholeMatch(of: labelled) else { continue }
            let value = Self.unquoted(match.2)
            guard !value.isEmpty else { continue }
            switch match.1.lowercased().filter(\.isLetter) {
            case "recap": if recap.isEmpty { recap = value }
            case "note": if note.isEmpty { note = value }
            case "todo": if todos.count < Self.maximumTodos { todos.append(value) }
            default: if replies.count < Self.maximumReplies { replies.append(value) }
            }
        }
    }

    /// Read from `answer` (`init(parsing:)`), as `tier`'s agent says it: what the call is about, and what You has to
    /// do, only from the careful one, which reads all of it.
    package init(parsing answer: String, by tier: AssistantTier) {
        self.init(parsing: answer)
        if tier == .flash {
            recap = ""
            todos = []
        }
    }

    /// What went wrong with an answer that says none of it: "answered in another form: " and how it starts.
    package static func inAnotherForm(_ answer: String) -> String {
        "answered in another form: \(answer.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))"
    }

    package var isEmpty: Bool { recap.isEmpty && replies.isEmpty && note.isEmpty && todos.isEmpty }

    /// As the agents write it, for one to read the other's.
    package var text: String {
        (["RECAP: \(recap)"] + (note.isEmpty ? [] : ["NOTE: \(note)"]) + replies.map { "REPLY: \($0)" }
            + todos.map { "TODO: \($0)" }).joined(separator: "\n")
    }

    /// This, with what an answer still coming has so far in place of what it had: its recap and its note, if it got
    /// that far, and its first replies and to-dos; the rest stays until the answer gets to it.
    package func updated(by partial: AssistantAdvice) -> AssistantAdvice {
        AssistantAdvice(
            recap: partial.recap.isEmpty ? recap : partial.recap,
            replies: partial.replies + replies.dropFirst(partial.replies.count),
            note: partial.note.isEmpty ? note : partial.note,
            todos: partial.todos + todos.dropFirst(partial.todos.count)
        )
    }

    /// This, replaced by a whole answer: all of it but what the answer is missing, except the note, which is only
    /// about the moment it was written, and goes with an answer that has none.
    package func completed(by answer: AssistantAdvice) -> AssistantAdvice {
        AssistantAdvice(
            recap: answer.recap.isEmpty ? recap : answer.recap,
            replies: answer.replies.isEmpty ? replies : answer.replies,
            note: answer.note,
            todos: answer.todos.isEmpty ? todos : answer.todos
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
