/// What one of the assistant's agents remembers of the turns before: an agent that keeps a session
/// (`AssistantAgent.keepsSession`) remembers them while its process goes on, until it has heard `budget` characters,
/// asked and answered, when the next turn starts it afresh, so that its turns stay quick; any other remembers nothing.
package struct AgentMemory: Sendable {
    package let keepsSession: Bool
    package let budget: Int
    /// Whether its process is running, as last heard, and how much it has heard since it started.
    private var isAlive = false
    private var heard = 0

    package init(keepsSession: Bool, budget: Int) {
        self.keepsSession = keepsSession
        self.budget = budget
    }

    /// Whether it remembers the turns before, so that the next needs only what is new.
    package var remembers: Bool { keepsSession && isAlive && heard < budget }

    /// A turn asks `message`, starting the session afresh if `fresh`: returns whether it goes on in the session going
    /// on, rather than in a process started for it.
    package mutating func ask(_ message: String, fresh: Bool) -> Bool {
        let continues = keepsSession && !fresh && isAlive
        heard = (continues ? heard : 0) + message.count
        isAlive = true
        return continues
    }

    /// The turn was answered with `answer`.
    package mutating func heard(answer: String) {
        heard += answer.count
    }

    /// Its process ended, or was stopped: the next turn starts another.
    package mutating func ended() {
        isAlive = false
    }
}
