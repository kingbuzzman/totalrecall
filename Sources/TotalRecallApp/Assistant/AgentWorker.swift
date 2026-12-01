import AppSupport
import Foundation
import Shared
import os

/// The process side of an `AgentSession`: starts the agent, feeds it, reads and makes sense of what it writes, and
/// stops it, all on queues and threads of its own, never the main thread. All it has is used only on `queue`; each of
/// the agent's outputs is read by a thread of its own, and each write to its input is made on a queue of that
/// process's own, so that an agent that stops reading holds up nothing else.
final class AgentWorker: @unchecked Sendable {
    /// How a turn goes, for the session.
    enum Report: Sendable {
        case text(Int, String)
        case answered(Int, String)
        case failed(Int, String)
        /// The model the process runs, by its full name.
        case model(String)
        /// The process exited, between turns or during one.
        case exited
    }

    private let agent: AssistantAgent
    private let tier: AssistantTier
    private let model: String?
    private let system: String
    private let executable: AgentExecutable.Found
    private let report: @Sendable (Report) -> Void
    private let queue = DispatchQueue(label: "local.totalrecall.assistant.agent", qos: .utility)
    private let log = Log.app

    private var process: Process?
    private var input: FileHandle?
    private var writing: DispatchQueue?
    /// Counts the processes started, so that the news of one gone is not taken for the next one's.
    private var generation = 0
    /// The turn under way, and its answer so far; the output not yet read, up to the end of a line; the end of what
    /// it printed on its standard error; and whether its output, and the process, are over.
    private var turn: Int?
    private var reader = AgentTurnReader()
    private var reportedModel: String?
    private var pending = Data()
    private var errorOutput = ""
    private var outputEnded = false
    private var exitStatus: Int32?

    /// The most output, in bytes, without a line break: past it, the agent is taken to have gone wrong.
    private static let longestLine = 4 << 20

    /// Where the agents run: a folder of their own, with nothing in it.
    private static let workspace: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "TotalRecall Assistant")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    init(
        agent: AssistantAgent,
        tier: AssistantTier,
        model: String?,
        system: String,
        executable: AgentExecutable.Found,
        report: @escaping @Sendable (Report) -> Void
    ) {
        self.agent = agent
        self.tier = tier
        self.model = model
        self.system = system
        self.executable = executable
        self.report = report
    }

    /// A process still running once its session is gone would end once it reads the end of its input anyway.
    deinit {
        if let process, process.isRunning { process.terminate() }
    }

    /// Asks `message` as turn `turn`: of the process going on, if `continuing`, or else of a new one.
    func ask(_ message: String, turn: Int, continuing: Bool) {
        queue.async { [self] in
            if continuing, process?.isRunning != true {
                // It ended as the turn was asked: the session tells it again, afresh.
                return report(.failed(turn, "\(agent.command) had stopped"))
            }
            self.turn = turn
            reader = AgentTurnReader()
            if !continuing {
                stopProcess()
                do {
                    try start(with: message)
                } catch {
                    self.turn = nil
                    return report(.failed(turn, "Could not run \(agent.command): \(error.localizedDescription)"))
                }
            }
            if agent.keepsSession, let input, let writing {
                let data = Data(AssistantAgent.sessionInput(message).utf8)
                // A process gone meanwhile fails the turn as it ends; a write to it fails here, which says no more.
                writing.async { try? input.write(contentsOf: data) }
            }
        }
    }

    /// Stops the process, and the turn under way, which is not reported.
    func stop() {
        queue.async { [self] in
            turn = nil
            stopProcess()
        }
    }

    private func start(with message: String) throws {
        generation += 1
        reportedModel = nil
        pending = Data()
        errorOutput = ""
        outputEnded = false
        exitStatus = nil
        let generation = self.generation
        let process = Process()
        process.executableURL = executable.url
        process.arguments = agent.arguments(
            for: tier,
            model: model,
            system: system,
            workspace: Self.workspace.path,
            turn: message
        )
        process.currentDirectoryURL = Self.workspace
        process.environment = environment
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        if agent.keepsSession {
            let inputPipe = Pipe()
            process.standardInput = inputPipe
            input = inputPipe.fileHandleForWriting
            writing = DispatchQueue(label: "local.totalrecall.assistant.input", qos: .utility)
        } else {
            process.standardInput = FileHandle.nullDevice
            input = nil
            writing = nil
        }
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            self?.queue.async { self?.exited(status, generation: generation) }
        }
        try process.run()
        self.process = process
        drain(output.fileHandleForReading) { [weak self] in self?.read($0, generation: generation) }
        drain(errors.fileHandleForReading) { [weak self] in self?.readErrors($0, generation: generation) }
        log.info(
            "assistant: started \(self.agent.command, privacy: .public) for the \(String(describing: self.tier), privacy: .public) agent, pid \(process.processIdentifier, privacy: .public)"
        )
    }

    /// The app's environment, with the PATH the command was found on, and without what would make Claude Code act as
    /// part of a session the app may have been started from.
    private var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = executable.path
        for key in environment.keys where key == "CLAUDECODE" || key.hasPrefix("CLAUDE_CODE_") {
            environment[key] = nil
        }
        return environment
    }

    /// Reads `handle` to its end on a thread of its own, as `read(2)` gives it, handing each piece to `receive` on
    /// `queue`, then nothing once it ends. `read(2)` says what went wrong by its result, where `FileHandle` would raise
    /// an exception that would end the app.
    private func drain(_ handle: FileHandle, _ receive: @escaping @Sendable (Data) -> Void) {
        let queue = self.queue
        Thread.detachNewThread {
            let descriptor = handle.fileDescriptor
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            while true {
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                let data = count > 0 ? Data(buffer[0..<count]) : Data()
                queue.async { receive(data) }
                if count <= 0 { break }
            }
            // Kept open until here: its descriptor closes with it.
            withExtendedLifetime(handle) {}
        }
    }

    /// Stops the process: asked to, then, if it is still there 2 seconds later, made to.
    private func stopProcess() {
        generation += 1
        if let process, process.isRunning {
            process.terminate()
            queue.asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        process = nil
        try? input?.close()
        input = nil
        writing = nil
    }

    private func read(_ data: Data, generation: Int) {
        guard generation == self.generation else { return }
        guard !data.isEmpty else {
            outputEnded = true
            return endIfGone()
        }
        pending.append(data)
        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
            let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
            pending.removeSubrange(pending.startIndex...newline)
            guard let turn else { continue }
            if reader.read(line) { report(.text(turn, reader.text)) }
            if let model = reader.model, model != reportedModel {
                reportedModel = model
                report(.model(model))
            }
            switch reader.ending {
            case .answered(let answer):
                self.turn = nil
                report(.answered(turn, answer))
            case .failed(let reason):
                // It may be at fault, as when its session is over-long: the next turn starts it afresh.
                fail(turn, reason)
            case nil:
                break
            }
        }
        if pending.count > Self.longestLine, let turn {
            fail(turn, "\(agent.command) wrote more than \(Self.longestLine >> 20) MB without a line break")
        }
    }

    private func readErrors(_ data: Data, generation: Int) {
        guard generation == self.generation, !data.isEmpty else { return }
        errorOutput = String((errorOutput + String(decoding: data, as: UTF8.self)).suffix(2000))
    }

    private func exited(_ status: Int32, generation: Int) {
        guard generation == self.generation else { return }
        exitStatus = status
        endIfGone()
    }

    /// Once its process has exited and all it wrote has been read: the end of a turn it never finished.
    private func endIfGone() {
        guard outputEnded, let status = exitStatus else { return }
        process = nil
        input = nil
        writing = nil
        report(.exited)
        guard let turn else { return }
        self.turn = nil
        let said = errorOutput.split(whereSeparator: \.isNewline).last.map(String.init) ?? reader.otherOutput.last
        let reason = said?.trimmingCharacters(in: .whitespaces) ?? "it gave no answer"
        report(.failed(turn, "\(agent.command) stopped (exit status \(status)): \(reason)"))
    }

    private func fail(_ turn: Int, _ reason: String) {
        self.turn = nil
        stopProcess()
        report(.failed(turn, reason))
    }
}
