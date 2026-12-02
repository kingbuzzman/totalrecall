import AppSupport
import Foundation

/// Tries the agent and the models Settings › Assistant names, a turn each, as a call would, as each is set there:
/// whether each answers, in the form the window reads, how fast, and which model it really is, such as claude-opus-5-5
/// for opus; or what went wrong, such as a model the agent does not know.
@MainActor
enum AssistantCheck {
    struct Outcome: Identifiable {
        let tier: AssistantTier
        let result: Result<Answer, AgentSession.Failure>

        var id: AssistantTier { tier }
    }

    struct Answer {
        let model: String
        let seconds: TimeInterval
    }

    /// A line of a call, to be answered.
    private static let sample = "The call so far:\n[00:00:01] Them: Can you hear me all right? Shall we start?"

    /// The agents of `tiers`, side by side.
    static func run(_ tiers: Set<AssistantTier>) async -> [Outcome] {
        let configuration = Assistant.Configuration.current
        let agent = configuration.agent
        let found = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: AgentExecutable.find(agent.command))
            }
        }
        guard case .success(let executable) = found else {
            guard case .failure(let failure) = found else { return [] }
            return tiers.map { Outcome(tier: $0, result: .failure(failure)) }
        }
        return await withTaskGroup(of: Outcome.self) { group in
            for tier in tiers { group.addTask { await check(tier, configuration, executable) } }
            var outcomes: [Outcome] = []
            for await outcome in group { outcomes.append(outcome) }
            return outcomes
        }
    }

    private static func check(
        _ tier: AssistantTier,
        _ configuration: Assistant.Configuration,
        _ executable: AgentExecutable.Found
    ) async -> Outcome {
        let model = configuration.model(for: tier)
        let session = AgentSession(
            agent: configuration.agent,
            tier: tier,
            model: model,
            system: AssistantPrompt.system(
                for: tier,
                topic: configuration.topicPrompt,
                replies: configuration.repliesPrompt,
                language: AppSettings.language ?? "en-US",
                keepsTopic: configuration.keepsTopic
            ),
            executable: executable,
            budget: .max
        )
        let start = Date()
        let result = await withCheckedContinuation { continuation in
            session.ask(sample, fresh: true, timeout: .seconds(90)) { _ in
            } done: {
                continuation.resume(returning: $0)
            }
        }
        session.stop()
        switch result {
        case .success(let answer):
            guard !AssistantAdvice(parsing: answer).replies.isEmpty else {
                let start = answer.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)
                return Outcome(tier: tier, result: .failure(AgentSession.Failure("answered in another form: \(start)")))
            }
            let named = session.resolvedModel ?? model ?? "the agent's default"
            return Outcome(tier: tier, result: .success(Answer(model: named, seconds: Date().timeIntervalSince(start))))
        case .failure(let failure):
            return Outcome(tier: tier, result: .failure(failure))
        }
    }
}
