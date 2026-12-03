import Foundation
import Testing

@testable import AppSupport

/// An agent's output, read as it comes, in pieces that end anywhere, and why it stopped when it did.
struct AgentOutputTests {
    private let model = #"{"type":"system","subtype":"init","model":"claude-haiku-5-5"}"# + "\n"
    private let answer = #"{"type":"result","subtype":"success","is_error":false,"result":"REPLY: Sure."}"# + "\n"

    private func delta(_ text: String) -> String {
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"\#(text)"}}}"#
            + "\n"
    }

    @Test func readsATurnInPiecesThatEndAnywhere() {
        var output = AgentOutput(command: "claude")
        output.startTurn()
        let written = Data((model + delta("REPLY: Su") + delta("re.") + answer).utf8)
        var events: [AgentOutput.Event] = []

        for start in stride(from: 0, to: written.count, by: 7) {
            events += output.read(written[start..<min(start + 7, written.count)], inTurn: true)
        }

        #expect(
            events == [
                .model("claude-haiku-5-5"), .text("REPLY: Su"), .text("REPLY: Sure."), .answered("REPLY: Sure."),
            ]
        )
    }

    @Test func passesOverWhatComesOutsideATurnOrAfterItsEnd() {
        var output = AgentOutput(command: "claude")

        #expect(output.read(Data(delta("stray").utf8), inTurn: false).isEmpty)
        output.startTurn()
        let events = output.read(Data((answer + delta("REPLY: More")).utf8), inTurn: true)

        #expect(events == [.text("REPLY: Sure."), .answered("REPLY: Sure.")])
    }

    @Test func readsEachTurnAfreshButSaysTheModelOnce() {
        var output = AgentOutput(command: "claude")
        output.startTurn()
        _ = output.read(Data((model + answer).utf8), inTurn: true)
        output.startTurn()

        let events = output.read(Data((model + delta("REPLY: No.")).utf8), inTurn: true)

        #expect(events == [.text("REPLY: No.")])
    }

    @Test func endsATurnTheAgentSaysFailed() {
        var output = AgentOutput(command: "claude")
        output.startTurn()
        let failed = #"{"type":"result","subtype":"success","is_error":true,"result":"API Error: 529 Overloaded"}"#

        let events = output.read(Data((failed + "\n" + delta("REPLY: Late")).utf8), inTurn: true)

        #expect(events == [.failed("API Error: 529 Overloaded")])
    }

    @Test func failsATurnOnALineLongerThanItReads() {
        var output = AgentOutput(command: "claude")
        output.startTurn()
        let endless = Data(repeating: UInt8(ascii: "x"), count: AgentOutput.longestLine + 1)

        #expect(output.read(endless, inTurn: true) == [.failed("claude wrote more than 4 MB without a line break")])
    }

    @Test func saysWhyItStoppedByTheLastLineOfItsErrors() {
        var output = AgentOutput(command: "claude")
        output.readErrors(Data("Warning: old config\n".utf8))
        output.readErrors(Data("Error: not logged in\n".utf8))

        #expect(output.stopped(status: 1) == "claude stopped (exit status 1): Error: not logged in")
    }

    @Test func saysWhyItStoppedByWhatItWroteThatWasNotJSON() {
        var output = AgentOutput(command: "cursor-agent")
        output.startTurn()
        _ = output.read(Data("Error: Authentication required. Run 'agent login'.\n".utf8), inTurn: true)

        #expect(
            output.stopped(status: 1)
                == "cursor-agent stopped (exit status 1): Error: Authentication required. Run 'agent login'."
        )
        #expect(
            AgentOutput(command: "claude").stopped(status: 9) == "claude stopped (exit status 9): it gave no answer"
        )
    }

    @Test func keepsOnlyTheEndOfItsErrors() {
        var output = AgentOutput(command: "claude")
        output.readErrors(Data((String(repeating: "noise ", count: 1_000) + "\nthe reason").utf8))

        #expect(output.stopped(status: 2) == "claude stopped (exit status 2): the reason")
    }
}

/// When each agent may be asked again, and how long it waits after turns that went wrong.
struct AgentPacingTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func asksTheFlashAgentEverySecondAndTheCarefulOneEvery20() {
        var flash = AgentPacing(tier: .flash)
        var careful = AgentPacing(tier: .careful)
        #expect(flash.wait(at: start) == 0)

        flash.asked(at: start)
        careful.asked(at: start)

        #expect(flash.wait(at: start + 0.25) == 0.75)
        #expect(flash.wait(at: start + 1) == 0)
        #expect(careful.wait(at: start + 5) == 15)
        #expect(careful.wait(at: start + 20) == 0)
    }

    @Test func waitsTwiceAsLongAfterEachTurnThatWentWrongUpTo30SecondsMore() {
        var pacing = AgentPacing(tier: .flash)
        var gaps: [TimeInterval] = [pacing.gap]

        for _ in 0..<7 {
            pacing.failed()
            gaps.append(pacing.gap)
        }

        #expect(gaps == [1, 2, 3, 5, 9, 17, 31, 31])
        pacing.answered()
        #expect(pacing.gap == 1)
    }

    @Test func givesTheCarefulAgentLongerTurnsAndMoreOfTheCall() {
        let flash = AgentPacing(tier: .flash)
        let careful = AgentPacing(tier: .careful)

        #expect((flash.timeout, careful.timeout) == (.seconds(30), .seconds(120)))
        #expect((flash.budget, careful.budget) == (60_000, 300_000))
        #expect((flash.feed(pace: .words).window, careful.feed(pace: .words).window) == (6_000, 60_000))
    }

    @Test func letsOnlyTheFlashAgentHearTheWordsStillBeingSaidAndOnlyAtThatPace() {
        #expect(AgentPacing(tier: .flash).feed(pace: .words).hearsLiveText)
        #expect(!AgentPacing(tier: .flash).feed(pace: .sentences).hearsLiveText)
        #expect(!AgentPacing(tier: .careful).feed(pace: .words).hearsLiveText)
    }
}

/// Whether an agent's next turn goes on in the session it has, or starts another.
struct AgentMemoryTests {
    @Test func goesOnInTheSessionAfterItsFirstTurn() {
        var memory = AgentMemory(keepsSession: true, budget: 100)
        #expect(!memory.remembers)

        let first = memory.ask("The call so far", fresh: true)
        let remembers = memory.remembers
        let second = memory.ask("Since then", fresh: false)

        #expect((first, remembers, second) == (false, true, true))
    }

    @Test func startsAfreshOnceItHasHeardItsBudgetAskedAndAnswered() {
        var memory = AgentMemory(keepsSession: true, budget: 100)
        _ = memory.ask(String(repeating: "a", count: 60), fresh: true)
        #expect(memory.remembers)

        memory.heard(answer: String(repeating: "b", count: 40))
        #expect(!memory.remembers)
        let continues = memory.ask("The call so far", fresh: true)

        #expect(!continues)
        #expect(memory.remembers)
    }

    @Test func startsAfreshOnceItsProcessEnded() {
        var memory = AgentMemory(keepsSession: true, budget: 100)
        _ = memory.ask("The call so far", fresh: true)

        memory.ended()
        #expect(!memory.remembers)
        let continues = memory.ask("Since then", fresh: false)

        #expect(!continues)
    }

    @Test func anAgentWithoutSessionsRemembersNothing() {
        var memory = AgentMemory(keepsSession: false, budget: 100)

        let first = memory.ask("The call so far", fresh: true)
        let remembers = memory.remembers
        let second = memory.ask("Since then", fresh: false)

        #expect((first, remembers, second) == (false, false, false))
    }
}

/// What the assistant makes of each agent's answer.
struct AssistantAdviceByTierTests {
    @Test func takesWhatTheCallIsAboutOnlyFromTheCarefulAgent() {
        let answer = "RECAP: Hiring\nREPLY: Yes."

        #expect(AssistantAdvice(parsing: answer, by: .careful) == AssistantAdvice(recap: "Hiring", replies: ["Yes."]))
        #expect(AssistantAdvice(parsing: answer, by: .flash) == AssistantAdvice(replies: ["Yes."]))
    }

    @Test func saysHowAnAnswerInAnotherFormStartsInItsFirst80Characters() {
        let answer = "\n  Sure! " + String(repeating: "x", count: 100)

        #expect(
            AssistantAdvice.inAnotherForm(answer) == "answered in another form: Sure! "
                + String(repeating: "x", count: 74)
        )
    }
}

/// Where an agent's command is looked for: the login shell's PATH first, then the usual folders.
struct AgentSearchPathTests {
    @Test func readsThePathTheLoginShellPrintedAfterWhatItsStartupFilesDid() {
        let output = "Welcome back!\n__path__/not/this\n\n__path__/opt/homebrew/bin:/usr/bin::/bin\n"

        #expect(
            AgentSearchPath.folders(inShellOutput: output, after: "__path__") == [
                "/opt/homebrew/bin", "/usr/bin", "/bin",
            ]
        )
        #expect(AgentSearchPath.folders(inShellOutput: "Welcome back!\n", after: "__path__") == nil)
    }

    @Test func looksInTheShellsFoldersThenTheUsualOnesEachOnce() {
        let folders = AgentSearchPath.folders(shell: ["/a", "", "/b", "/a"], usual: ["/b", "/c"])

        #expect(folders == ["/a", "/b", "/c"])
        #expect(AgentSearchPath.folders(shell: nil, usual: ["/c", "/c"]) == ["/c"])
    }
}
