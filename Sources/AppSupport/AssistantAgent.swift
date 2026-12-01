import Foundation

/// The two of the assistant's agents that read the call side by side: a quick one that answers as the words come in,
/// and a careful one that rereads the call every so often, slower, and sets it right.
package enum AssistantTier: Sendable, CaseIterable {
    case flash
    case careful
}

/// The command-line agents the assistant runs, signed in as the user: Claude Code's `claude`, or Cursor's
/// `cursor-agent`; and what each is run with.
package enum AssistantAgent: String, CaseIterable, Sendable {
    case claude
    case cursor

    /// Its name in Settings.
    package var title: String {
        switch self {
        case .claude: "Claude Code"
        case .cursor: "Cursor Agent"
        }
    }

    /// The command, as found on the PATH.
    package var command: String {
        switch self {
        case .claude: "claude"
        case .cursor: "cursor-agent"
        }
    }

    /// The model `tier` uses unless Settings names one, by its full name, so that it is plain which version it is;
    /// nil for the agent's own.
    package func defaultModel(for tier: AssistantTier) -> String? {
        switch (self, tier) {
        case (.claude, .flash): "claude-haiku-5-5"
        case (.claude, .careful): "claude-sonnet-5-5"
        case (.cursor, _): nil
        }
    }

    /// Models to pick from in Settings, besides typing one: each by the full name of a version, which stays that
    /// version; and each family by its name alone, which is always its latest version, whatever that is.
    package var versionedModels: [(name: String, title: String)] {
        switch self {
        case .claude:
            [
                ("claude-haiku-5-5", "Claude Haiku 5.5"), ("claude-sonnet-5-5", "Claude Sonnet 5.5"),
                ("claude-opus-5-5", "Claude Opus 5.5"), ("claude-fable-5-2", "Claude Fable 5.2"),
            ]
        case .cursor: []
        }
    }

    package var latestModels: [(name: String, title: String)] {
        switch self {
        case .claude: [("haiku", "Haiku"), ("sonnet", "Sonnet"), ("opus", "Opus"), ("fable", "Fable")]
        case .cursor: []
        }
    }

    /// Whether one process answers turn after turn, remembering the turns before, each fed to its standard input as a
    /// line of JSON; otherwise each turn is a process of its own, given everything in its arguments. Claude Code takes
    /// a second or more to start, and a turn of a session already going half a second.
    package var keepsSession: Bool { self == .claude }

    /// The arguments to run it with for `tier`: with `model`, or its own, told `system` (see `AssistantPrompt`); `turn`
    /// is the first and only turn of an agent that takes one a process, and `workspace` the folder it runs in. Neither
    /// has any tools, and Claude Code loads none of the user's settings, hooks or CLAUDE.md, which only slow it down.
    package func arguments(
        for tier: AssistantTier,
        model: String?,
        system: String,
        workspace: String,
        turn: String
    ) -> [String] {
        switch self {
        case .claude:
            return ["-p"] + (model.map { ["--model", $0] } ?? []) + (tier == .flash ? ["--effort", "low"] : [])
                + [
                    "--safe-mode", "--tools", "", "--strict-mcp-config", "--no-session-persistence",
                    "--system-prompt", system,
                    "--input-format", "stream-json", "--output-format", "stream-json", "--include-partial-messages",
                    "--verbose",
                ]
        case .cursor:
            return [
                "-p", "--output-format", "stream-json", "--stream-partial-output", "--mode", "ask", "--trust",
                "--workspace", workspace,
            ] + (model.map { ["--model", $0] } ?? []) + [system + "\n\n" + turn]
        }
    }

    /// A turn for an agent that keeps a session, as the line of JSON its standard input takes.
    package static func sessionInput(_ turn: String) -> String {
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": turn]]
        let data = (try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}
