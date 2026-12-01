import Foundation

/// One turn of an agent's answer, read from its `--output-format stream-json` output a line at a time: the text so far,
/// and how the turn ended.
package struct AgentTurnReader: Sendable {
    package enum Ending: Equatable, Sendable {
        case answered(String)
        case failed(String)
    }

    package private(set) var text = ""
    package private(set) var ending: Ending?
    /// The model it runs, by its full name, as it says once it starts, such as claude-haiku-5-5 for haiku.
    package private(set) var model: String?
    /// The last lines that were not JSON, such as an error the agent printed instead, for saying what went wrong.
    package private(set) var otherOutput: [String] = []

    package init() {}

    /// Reads a line of output; returns whether the text changed.
    @discardableResult
    package mutating func read(_ line: some StringProtocol) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let event = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any] else {
            otherOutput = Array((otherOutput + [trimmed]).suffix(5))
            return false
        }
        let before = text
        if let model = Self.model(in: event) { self.model = model }
        switch event["type"] as? String {
        case "stream_event":
            // Claude Code's partial messages: each piece of text as it comes; a new message starts the text over.
            let streamed = event["event"] as? [String: Any]
            let delta = streamed?["delta"] as? [String: Any]
            if streamed?["type"] as? String == "message_start" {
                text = ""
            } else if delta?["type"] as? String == "text_delta", let piece = delta?["text"] as? String {
                text += piece
            }
        case "assistant":
            // Claude Code's whole message, once written; Cursor's pieces, as they come, and perhaps the whole again.
            add(Self.text(of: event["message"]))
        case "result":
            let result = event["result"] as? String
            if event["is_error"] as? Bool == true || (event["subtype"] as? String)?.hasPrefix("error") == true {
                let errors = (event["errors"] as? [String])?.joined(separator: "; ")
                ending = .failed(result?.nonEmptyText ?? errors?.nonEmptyText ?? "the agent failed")
            } else {
                text = result ?? text
                ending = .answered(text)
            }
        default:
            break
        }
        return text != before
    }

    /// The model an event names: as the agent starts, or on a message, unless it is one the agent made up itself, such as
    /// to say the model it was given is unknown.
    private static func model(in event: [String: Any]) -> String? {
        let named: String? =
            switch event["type"] as? String {
            case "system": event["subtype"] as? String == "init" ? event["model"] as? String : nil
            case "assistant": (event["message"] as? [String: Any])?["model"] as? String
            default: nil
            }
        guard let named, !named.isEmpty, !named.hasPrefix("<") else { return nil }
        return named
    }

    /// A piece of a message, or the whole of it so far, which starts with all that came before.
    private mutating func add(_ piece: String) {
        if piece.hasPrefix(text) { text = piece } else { text += piece }
    }

    /// The text of a message: `{"content": [{"type": "text", "text": "…"}, …]}`.
    private static func text(of message: Any?) -> String {
        let content = (message as? [String: Any])?["content"] as? [[String: Any]] ?? []
        return content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
    }
}

extension String {
    fileprivate var nonEmptyText: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
