package import Foundation

/// What the assistant leaves of a call once its recording stops, next to its transcript, for You to go back to: what
/// You promised to do, and what the call was about as it went, in Markdown.
package enum AssistantNotes {
    /// assistant-notes.md next to transcript.txt, assistant-notes-2.md next to transcript-2.txt, and so on.
    package static func url(forTranscript transcript: URL) -> URL {
        let name = transcript.deletingPathExtension().lastPathComponent
        let suffix = name.hasPrefix("transcript") ? String(name.dropFirst("transcript".count)) : ""
        return transcript.deletingLastPathComponent().appending(path: "assistant-notes\(suffix).md")
    }

    /// The notes of the call named `title`: its to-dos, then each subject with the time it came up, in `timeZone`; nil
    /// when there is neither.
    package static func markdown(
        title: String,
        todos: [String],
        history: AssistantHistory,
        timeZone: TimeZone = .current
    ) -> String? {
        guard !todos.isEmpty || !history.entries.isEmpty else { return nil }
        var text = "# \(title.isEmpty ? "Call" : title)\n"
        if !todos.isEmpty {
            text += "\n## To do\n\n" + todos.map { "- \($0)\n" }.joined()
        }
        if !history.entries.isEmpty {
            let time = DateFormatter()
            time.locale = Locale(identifier: "en_US_POSIX")
            time.timeZone = timeZone
            time.dateFormat = "HH:mm"
            text +=
                "\n## What it was about\n\n"
                + history.entries.map { "- \(time.string(from: $0.time)) \($0.recap)\n" }.joined()
        }
        return text
    }
}
