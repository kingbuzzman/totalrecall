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

    /// The arguments to run it with for `tier`: with `model`, or its own, told `system` (see `AssistantPrompt`);
    /// `workspace` is the folder it runs in. Neither has any tools: Claude Code is given none, and loads none of the
    /// user's settings, hooks or CLAUDE.md; Cursor Agent, which can't be given none, is denied all of them by
    /// `cursorPermissions` in `workspace`. Neither is given the call in its arguments, which any process can read:
    /// it goes to its standard input (`input(_:system:)`).
    package func arguments(
        for tier: AssistantTier,
        model: String?,
        system: String,
        workspace: String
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
            ] + (model.map { ["--model", $0] } ?? [])
        }
    }

    /// What its standard input is given for `turn`: a line of JSON for each turn of a session, or, for an agent that
    /// takes one turn a process, `system` and the turn, after which its input ends.
    package func input(_ turn: String, system: String) -> String {
        keepsSession ? Self.sessionInput(turn) : system + "\n\n" + turn
    }

    /// Cursor Agent's permissions, as `.cursor/cli.json` in the folder it runs in: every tool denied, so that what is
    /// said on a call can't have it read the user's files, run commands, fetch pages or call MCP servers.
    package static let cursorPermissions = """
        {"permissions":{"allow":[],"deny":["Read(**)","Write(**)","Shell(**)","Mcp(*:*)","WebFetch(*)"]}}

        """

    /// The environment to run it with: only what it needs to run and sign in, from the app's `environment`, with `path`
    /// as its PATH, so that it is handed none of the app's other variables, and Claude Code does not take itself for
    /// part of a session the app may have been started from.
    package static func environment(from environment: [String: String], path: String) -> [String: String] {
        let kept = [
            "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "ANTHROPIC_API_KEY", "CLAUDE_CONFIG_DIR", "CURSOR_API_KEY",
            "HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "NO_PROXY", "no_proxy", "SSL_CERT_FILE",
            "NODE_EXTRA_CA_CERTS",
        ]
        var result = environment.filter { kept.contains($0.key) || $0.key.hasPrefix("LC_") }
        result["PATH"] = path
        return result
    }

    /// A turn for an agent that keeps a session, as the line of JSON its standard input takes.
    package static func sessionInput(_ turn: String) -> String {
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": turn]]
        let data = (try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}
