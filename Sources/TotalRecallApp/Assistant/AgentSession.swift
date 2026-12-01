import AppSupport
import Foundation
import Shared
import os

/// One of the assistant's agents at work, a turn at a time, its answer heard as it comes. An agent that keeps a session
/// (`AssistantAgent.keepsSession`) is one process for turn after turn, started afresh once it has heard `budget`
/// characters, so that its turns stay quick; any other is a process a turn. A turn that goes wrong, or takes longer than
/// it may, ends in a `Failure`, its process with it; the next turn starts another.
///
/// The agent is a process of its own, run by an `AgentWorker` on threads of their own: whatever it does, crashing,
/// hanging, writing without end, the app's main thread, and the recording, never wait for it. They only hear how its
/// turns go.
@MainActor
final class AgentSession {
    struct Failure: Error, Sendable {
        let message: String

        init(_ message: String) {
            self.message = message
        }
    }

    let agent: AssistantAgent
    let tier: AssistantTier
    private let model: String?
    /// What it is told first: how to answer (see `AssistantPrompt`).
    private let system: String
    private let executable: AgentExecutable.Found
    /// How many characters a session hears, asked and answered, before the next turn starts another.
    private let budget: Int
    private let log = Log.app
    private lazy var worker = AgentWorker(
        agent: agent,
        tier: tier,
        model: model,
        system: system,
        executable: executable
    ) {
        [weak self] report in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.hear(report) } }
    }

    /// The model it runs, by its full name, once it has said: claude-haiku-5-5 for haiku.
    private(set) var resolvedModel: String?
    /// Whether its process is running, as last heard, and how much it has heard since it started.
    private var isAlive = false
    private var heard = 0
    /// Counts the turns, so that news of one that ended is not taken for the next one's.
    private var turnNumber = 0
    private var turn: Turn?

    private struct Turn {
        let number: Int
        let onText: @MainActor (String) -> Void
        let done: @MainActor (Result<String, Failure>) -> Void
        let deadline: Task<Void, Never>
    }

    init(
        agent: AssistantAgent,
        tier: AssistantTier,
        model: String?,
        system: String,
        executable: AgentExecutable.Found,
        budget: Int
    ) {
        self.agent = agent
        self.tier = tier
        self.model = model
        self.system = system
        self.executable = executable
        self.budget = budget
    }

    /// Whether it remembers the turns before, so that the next needs only what is new.
    var remembers: Bool { agent.keepsSession && isAlive && heard < budget }

    /// Whether a turn is under way.
    var isBusy: Bool { turn != nil }

    /// Asks `message`: `onText` hears the answer so far as it comes, and `done` the whole of it, or why there is none,
    /// once the turn is over, or once `timeout` has gone by. A turn that is `fresh` starts a session afresh.
    func ask(
        _ message: String,
        fresh: Bool,
        timeout: Duration,
        onText: @escaping @MainActor (String) -> Void,
        done: @escaping @MainActor (Result<String, Failure>) -> Void
    ) {
        guard turn == nil else { return done(.failure(Failure("a turn is already under way"))) }
        let continues = agent.keepsSession && !fresh && isAlive
        heard = (continues ? heard : 0) + message.count
        isAlive = true
        turnNumber += 1
        let number = turnNumber
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.timedOut(number, after: timeout)
        }
        turn = Turn(number: number, onText: onText, done: done, deadline: deadline)
        worker.ask(message, turn: number, continuing: continues)
    }

    /// Stops it, and any turn under way, which hears nothing more.
    func stop() {
        turn?.deadline.cancel()
        turn = nil
        isAlive = false
        worker.stop()
    }

    private func hear(_ report: AgentWorker.Report) {
        switch report {
        case .text(let number, let text):
            if let turn, turn.number == number { turn.onText(text) }
        case .answered(let number, let answer):
            heard += answer.count
            end(number, .success(answer))
        case .failed(let number, let reason):
            isAlive = false
            end(number, .failure(Failure(reason)))
        case .model(let model):
            resolvedModel = model
        case .exited:
            isAlive = false
        }
    }

    private func timedOut(_ number: Int, after timeout: Duration) {
        guard turn?.number == number else { return }
        isAlive = false
        worker.stop()
        end(number, .failure(Failure("\(agent.command) took longer than \(timeout.components.seconds) seconds")))
    }

    private func end(_ number: Int, _ result: Result<String, Failure>) {
        guard let turn, turn.number == number else { return }
        self.turn = nil
        turn.deadline.cancel()
        if case .failure(let failure) = result {
            log.error(
                "assistant: \(String(describing: self.tier), privacy: .public) turn failed: \(failure.message, privacy: .public)"
            )
        }
        turn.done(result)
    }
}
