import Foundation

/// What the assistant's agents are told: how to answer, and the call, a turn at a time.
package enum AssistantPrompt {
    /// What the topic is to say, unless changed in Settings › Assistant.
    package static let defaultTopic = """
        What the call is on: the subject, question or decision being worked through, and where it stands, in at most \
        20 words. The call's subject, not its last sentence: weigh the whole call.
        """

    /// What the replies are to say, unless changed in Settings › Assistant.
    package static let defaultReplies = """
        Things You could say next, out loud, at most 15 words each: plain, specific to what was just said, no filler. \
        When someone has just asked You something, the first one answers it. Otherwise, the most useful things to say: \
        an answer, a question that moves the call on, or a point the others missed.
        """

    /// How `tier` is to answer, always in the form `AssistantAdvice` reads, in the call's `language`, such as es-MX:
    /// `topic` and `replies` say what goes in each, as set in Settings. Only the careful agent says what the call is
    /// about, from all of it, and, if it `keepsTopic`, in the same words until the subject changes; the flash one only
    /// suggests replies, as the words come in.
    package static func system(
        for tier: AssistantTier,
        topic: String,
        replies: String,
        language: String,
        keepsTopic: Bool
    ) -> String {
        let name = Locale(identifier: "en_US").localizedString(forIdentifier: language) ?? language
        let form =
            switch tier {
            case .flash: "REPLY: a reply\nREPLY: another\nREPLY: another"
            case .careful: "RECAP: the topic\nREPLY: a reply\nREPLY: another\nREPLY: another"
            }
        let role =
            switch tier {
            case .flash:
                """
                Be quick. Words still being said come marked as not final. Now and then a careful reading of the \
                call comes too, with what it is about: build on it.
                """
            case .careful:
                """
                The topic: \(topic)\(keepsTopic ? "\n" + keepTopic : "")
                A quicker reading suggests replies as the words come in; yours replace them.
                """
            }
        return """
            You help "You", one of the people on a live call, keep up with it. Its transcript comes to you as it is \
            recognized, a line at a time, as "[time] Speaker: words". Speech recognition gets words wrong: read \
            through that.
            The call is in \(name). Write your answer in \(name), whatever the language of these instructions; if the \
            people on the call switch to another language, switch with them.
            Answer in exactly this form, and nothing else:
            \(form)
            The replies: \(replies)
            \(role)
            """
    }

    /// What the careful agent is told, to keep the topic from changing as it rereads the call.
    private static let keepTopic = """
        While the call's subject stays the same, give the topic again word for word, as it was last given; change it \
        only once the call has moved on to another.
        """

    /// The next turn: `lines` of the transcript, the whole of the call or what came since the last turn, as `fresh`
    /// says; the words still being said; the careful reading, for the quick one; and the topic it gave last, for the
    /// careful one to keep.
    package static func turn(
        fresh: Bool,
        lines: some Collection<TranscriptLine>,
        live: [TranscriptLine],
        careful: AssistantAdvice?,
        topic: String? = nil
    ) -> String {
        var parts: [String] = []
        if !lines.isEmpty {
            parts.append((fresh ? "The call so far:\n" : "Since then:\n") + lines.map(describe).joined(separator: "\n"))
        }
        if !live.isEmpty {
            parts.append("Being said now, not final:\n" + live.map(describe).joined(separator: "\n"))
        }
        if let careful, !careful.isEmpty {
            parts.append("A careful reading of the call just now:\n" + careful.text)
        }
        if let topic, !topic.isEmpty {
            parts.append("The topic as last given: \(topic)")
        }
        return parts.joined(separator: "\n\n")
    }

    /// "[00:01:23] You: Sounds good.": a line as the agents read it, yours as You's whatever your name in the
    /// transcript.
    package static func describe(_ line: TranscriptLine) -> String {
        let speaker = line.side == .you ? "You" : line.speaker
        let time = line.time.isEmpty ? "" : "[\(line.time)] "
        return speaker.isEmpty ? time + line.text : "\(time)\(speaker): \(line.text)"
    }
}
