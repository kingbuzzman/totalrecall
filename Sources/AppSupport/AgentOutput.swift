package import Foundation

/// What an agent's process writes, as it comes, made sense of: its standard output, split into lines and read a turn at
/// a time (`AgentTurnReader`), and the end of its standard error, to say why it stopped. One for each process.
package struct AgentOutput: Sendable {
    /// How the turn under way goes.
    package enum Event: Equatable, Sendable {
        /// The answer so far.
        case text(String)
        /// The model the process runs, by its full name, as it first says, or says another.
        case model(String)
        case answered(String)
        case failed(String)
    }

    /// The most output, in bytes, without a line break: past it, the agent is taken to have gone wrong.
    package static let longestLine = 4 << 20
    /// How much of the end of its standard error is kept.
    private static let errorsKept = 2000

    /// The agent's command, to say what went wrong.
    private let command: String
    /// The output not yet read, up to the end of a line.
    private var pending = Data()
    private var reader = AgentTurnReader()
    private var reportedModel: String?
    private var errors = ""

    package init(command: String) {
        self.command = command
    }

    /// Starts reading the answer to another turn.
    package mutating func startTurn() {
        reader = AgentTurnReader()
    }

    /// Reads `data` from the standard output: how the turn under way goes, if `inTurn`, up to its end. Lines written
    /// outside a turn, or after its end, are passed over.
    package mutating func read(_ data: Data, inTurn: Bool) -> [Event] {
        var inTurn = inTurn
        var events: [Event] = []
        pending.append(data)
        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
            let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
            pending.removeSubrange(pending.startIndex...newline)
            guard inTurn else { continue }
            if reader.read(line) { events.append(.text(reader.text)) }
            if let model = reader.model, model != reportedModel {
                reportedModel = model
                events.append(.model(model))
            }
            switch reader.ending {
            case .answered(let answer):
                events.append(.answered(answer))
                inTurn = false
            case .failed(let reason):
                // It may be at fault, as when its session is over-long: the next turn starts it afresh.
                events.append(.failed(reason))
                inTurn = false
            case nil:
                break
            }
        }
        if pending.count > Self.longestLine, inTurn {
            events.append(.failed("\(command) wrote more than \(Self.longestLine >> 20) MB without a line break"))
        }
        return events
    }

    /// Reads `data` from the standard error, keeping only its end.
    package mutating func readErrors(_ data: Data) {
        errors = String((errors + String(decoding: data, as: UTF8.self)).suffix(Self.errorsKept))
    }

    /// Why the process ended a turn unfinished, exiting with `status`: the last line it wrote on its standard error, or
    /// else the last of its output that was not JSON.
    package func stopped(status: Int32) -> String {
        let said = errors.split(whereSeparator: \.isNewline).last.map(String.init) ?? reader.otherOutput.last
        let reason = said?.trimmingCharacters(in: .whitespaces) ?? "it gave no answer"
        return "\(command) stopped (exit status \(status)): \(reason)"
    }
}
