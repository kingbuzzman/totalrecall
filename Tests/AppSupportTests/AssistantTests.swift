import CoreGraphics
import Foundation
import Testing

@testable import AppSupport

struct AssistantAdviceTests {
    @Test func readsTheRecapAndTheReplies() {
        let advice = AssistantAdvice(
            parsing: "RECAP: Picking a date for the launch\nREPLY: Friday works for me.\nREPLY: What's left to test?"
        )

        #expect(advice.recap == "Picking a date for the launch")
        #expect(advice.replies == ["Friday works for me.", "What's left to test?"])
    }

    @Test func readsThemHoweverTheyAreDressedUp() {
        let advice = AssistantAdvice(
            parsing: """
                Here you go:
                **Recap:** The budget review
                - **Reply 1:** "Can we cut the travel line?"
                * reply 2 — “Let's revisit next week.”
                """
        )

        #expect(advice.recap == "The budget review")
        #expect(advice.replies == ["Can we cut the travel line?", "Let's revisit next week."])
    }

    @Test func readsAnAnswerStillBeingWrittenAsFarAsItGoes() {
        #expect(AssistantAdvice(parsing: "RECAP: The bud") == AssistantAdvice(recap: "The bud"))
        #expect(AssistantAdvice(parsing: "RECAP: The budget\nREP") == AssistantAdvice(recap: "The budget"))
        #expect(AssistantAdvice(parsing: "RECAP: The budget\nREPLY:").replies.isEmpty)
        #expect(AssistantAdvice(parsing: "RE").isEmpty)
    }

    @Test func keepsTheFirstRecapAndAtMostFourReplies() {
        let answer = "RECAP: One\nRECAP: Two\n" + (1...6).map { "REPLY: \($0)" }.joined(separator: "\n")

        #expect(AssistantAdvice(parsing: answer) == AssistantAdvice(recap: "One", replies: ["1", "2", "3", "4"]))
    }

    @Test func anAnswerComingInReplacesWhatItHasSoFar() {
        let shown = AssistantAdvice(recap: "Old", replies: ["a", "b", "c"])

        #expect(shown.updated(by: AssistantAdvice()) == shown)
        #expect(
            shown.updated(by: AssistantAdvice(recap: "New")) == AssistantAdvice(recap: "New", replies: ["a", "b", "c"])
        )
        #expect(
            shown.updated(by: AssistantAdvice(recap: "New", replies: ["x"]))
                == AssistantAdvice(recap: "New", replies: ["x", "b", "c"])
        )
    }

    @Test func aWholeAnswerReplacesAllItHas() {
        let shown = AssistantAdvice(recap: "Old", replies: ["a", "b", "c"])

        #expect(
            shown.completed(by: AssistantAdvice(recap: "New", replies: ["x"]))
                == AssistantAdvice(recap: "New", replies: ["x"])
        )
        #expect(shown.completed(by: AssistantAdvice(replies: ["x"])) == AssistantAdvice(recap: "Old", replies: ["x"]))
        #expect(
            shown.completed(by: AssistantAdvice(recap: "New"))
                == AssistantAdvice(recap: "New", replies: ["a", "b", "c"])
        )
    }

    @Test func writesItselfAsTheAgentsDo() {
        let advice = AssistantAdvice(recap: "The plan", replies: ["Yes.", "When?"])

        #expect(advice.text == "RECAP: The plan\nREPLY: Yes.\nREPLY: When?")
        #expect(AssistantAdvice(parsing: advice.text) == advice)
    }
}

struct AgentTurnReaderTests {
    private func delta(_ text: String) -> String {
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\#(text)"}}}"#
    }

    @Test func readsClaudeCodesAnswerAsItComes() {
        var reader = AgentTurnReader()
        var changes: [Bool] = []

        changes.append(reader.read(#"{"type":"system","subtype":"init","model":"claude-haiku"}"#))
        changes.append(reader.read(#"{"type":"stream_event","event":{"type":"message_start","message":{}}}"#))
        changes.append(reader.read(delta("RECAP: Pla")))
        changes.append(reader.read(delta("nning\\nREPLY: Sure.")))
        #expect(reader.text == "RECAP: Planning\nREPLY: Sure.")
        #expect(reader.ending == nil)
        changes.append(
            reader.read(
                #"{"type":"assistant","message":{"content":[{"type":"text","text":"RECAP: Planning\nREPLY: Sure."}]}}"#
            )
        )
        changes.append(reader.read(#"{"type":"rate_limit_event","rate_limit_info":{}}"#))
        reader.read(#"{"type":"result","subtype":"success","is_error":false,"result":"RECAP: Planning\nREPLY: Sure."}"#)

        #expect(changes == [false, false, true, true, false, false])
        #expect(reader.ending == .answered("RECAP: Planning\nREPLY: Sure."))
    }

    @Test func startsOverWithANewMessage() {
        var reader = AgentTurnReader()
        reader.read(delta("RECAP: Half"))
        reader.read(#"{"type":"stream_event","event":{"type":"message_start","message":{}}}"#)
        reader.read(delta("RECAP: Whole"))

        #expect(reader.text == "RECAP: Whole")
    }

    @Test func leavesOutThinking() {
        var reader = AgentTurnReader()
        let changed = reader.read(
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hmm"}}}"#
        )

        #expect(!changed)
        #expect(reader.text.isEmpty)
    }

    @Test func readsCursorsPiecesWithoutTakingTheWholeAgainForMore() {
        var reader = AgentTurnReader()
        let piece = { (text: String) in
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
        }

        reader.read(piece("RECAP: Hir"))
        reader.read(piece("ing\\nREPLY: Yes."))
        #expect(reader.text == "RECAP: Hiring\nREPLY: Yes.")
        reader.read(piece("RECAP: Hiring\\nREPLY: Yes."))
        #expect(reader.text == "RECAP: Hiring\nREPLY: Yes.")
        reader.read(#"{"type":"result","subtype":"success","is_error":false,"result":"RECAP: Hiring\nREPLY: Yes."}"#)
        #expect(reader.ending == .answered("RECAP: Hiring\nREPLY: Yes."))
    }

    @Test func saysWhyATurnFailed() {
        var reader = AgentTurnReader()
        reader.read(#"{"type":"result","subtype":"success","is_error":true,"result":"API Error: 529 Overloaded"}"#)
        #expect(reader.ending == .failed("API Error: 529 Overloaded"))

        var other = AgentTurnReader()
        other.read(#"{"type":"result","subtype":"error_during_execution","is_error":false,"errors":["boom"]}"#)
        #expect(other.ending == .failed("boom"))
    }

    @Test func keepsWhatIsNotJSONForSayingWhatWentWrong() {
        var reader = AgentTurnReader()
        reader.read("Error: Authentication required. Run 'agent login'.")
        reader.read("")

        #expect(reader.otherOutput == ["Error: Authentication required. Run 'agent login'."])
        #expect(reader.text.isEmpty)
        #expect(reader.ending == nil)
    }
}

struct AssistantFeedTests {
    private let lines = [
        TranscriptLine(parsing: "[00:00:01] Them: Shall we start?", heardOn: .them),
        TranscriptLine(parsing: "[00:00:03] Ada: Yes, go ahead.", heardOn: .you),
    ]

    @Test func tellsTheWholeCallFirstThenOnlyWhatIsNew() {
        var feed = AssistantFeed(window: 1_000, hearsLiveText: true)

        let first = feed.next(lines: lines, live: [], careful: nil, fresh: true)
        #expect(first == "The call so far:\n[00:00:01] Them: Shall we start?\n[00:00:03] You: Yes, go ahead.")
        #expect(!feed.hasNews(lines: lines, live: []))
        let told1 = feed.next(lines: lines, live: [], careful: nil, fresh: false)
        #expect(told1 == nil)

        let more = lines + [TranscriptLine(parsing: "[00:00:07] Them: The numbers are in.", heardOn: .them)]
        let told2 = feed.next(lines: more, live: [], careful: nil, fresh: false)
        #expect(told2 == "Since then:\n[00:00:07] Them: The numbers are in.")
    }

    @Test func givesTheCarefulAgentTheTopicItGaveLast() {
        var feed = AssistantFeed(window: 1_000, hearsLiveText: false)

        let told = feed.next(lines: lines, live: [], careful: nil, topic: "Kickoff", fresh: true)
        let more = lines + [TranscriptLine(parsing: "[00:00:07] Them: Next.", heardOn: .them)]
        let toldWithout = feed.next(lines: more, live: [], careful: nil, topic: "", fresh: false)

        #expect(told?.hasSuffix("\n\nThe topic as last given: Kickoff") == true)
        #expect(toldWithout == "Since then:\n[00:00:07] Them: Next.")
    }

    @Test func tellsTheWordsStillBeingSaidOnlyIfItHearsThem() {
        let live = TranscriptLine.parsing(liveText: "Them: And the next")
        var flash = AssistantFeed(window: 1_000, hearsLiveText: true)
        var careful = AssistantFeed(window: 1_000, hearsLiveText: false)
        _ = flash.next(lines: lines, live: [], careful: nil, fresh: true)
        _ = careful.next(lines: lines, live: [], careful: nil, fresh: true)

        #expect(flash.hasNews(lines: lines, live: live))
        let told3 = flash.next(lines: lines, live: live, careful: nil, fresh: false)
        #expect(told3 == "Being said now, not final:\nThem: And the next")
        #expect(!flash.hasNews(lines: lines, live: live))
        #expect(!flash.hasNews(lines: lines, live: []))
        #expect(!careful.hasNews(lines: lines, live: live))
    }

    @Test func givesTheQuickAgentTheCarefulReading() {
        var feed = AssistantFeed(window: 1_000, hearsLiveText: true)
        let careful = AssistantAdvice(recap: "Kickoff", replies: ["Let's go."])

        let told4 = feed.next(lines: lines, live: [], careful: careful, fresh: true)
        #expect(
            told4
                == """
                The call so far:
                [00:00:01] Them: Shall we start?
                [00:00:03] You: Yes, go ahead.

                A careful reading of the call just now:
                RECAP: Kickoff
                REPLY: Let's go.
                """
        )
    }

    @Test func aFreshStartTellsOnlyTheLatestLinesThatFit() {
        var feed = AssistantFeed(window: 40, hearsLiveText: false)

        let told5 = feed.next(lines: lines, live: [], careful: nil, fresh: true)
        #expect(told5 == "The call so far:\n[00:00:03] You: Yes, go ahead.")
    }

    @Test func aFreshStartTellsTheLastLineHoweverLong() {
        var feed = AssistantFeed(window: 5, hearsLiveText: false)

        let told6 = feed.next(lines: lines, live: [], careful: nil, fresh: true)
        #expect(told6 == "The call so far:\n[00:00:03] You: Yes, go ahead.")
    }

    @Test func aCallThatStartedOverIsToldAfresh() {
        var feed = AssistantFeed(window: 1_000, hearsLiveText: false)
        _ = feed.next(lines: lines, live: [], careful: nil, fresh: true)
        let restarted = [TranscriptLine(parsing: "[00:00:01] Them: ¿Empezamos?", heardOn: .them)]

        #expect(feed.hasNews(lines: restarted, live: []))
        let told7 = feed.next(lines: restarted, live: [], careful: nil, fresh: false)
        #expect(told7 == "The call so far:\n[00:00:01] Them: ¿Empezamos?")
    }

    @Test func forgettingTellsItAllAgain() {
        var feed = AssistantFeed(window: 1_000, hearsLiveText: false)
        _ = feed.next(lines: lines, live: [], careful: nil, fresh: true)
        feed.forget()

        #expect(feed.hasNews(lines: lines, live: []))
        let told8 = feed.next(lines: lines, live: [], careful: nil, fresh: true)
        #expect(told8 == "The call so far:\n[00:00:01] Them: Shall we start?\n[00:00:03] You: Yes, go ahead.")
        let told9 = feed.next(lines: [], live: [], careful: nil, fresh: true)
        #expect(told9 == nil)
    }
}

struct AssistantAgentTests {
    @Test func runsClaudeCodeAsASessionWithoutToolsOrTheUsersSetup() throws {
        let flash = AssistantAgent.claude.arguments(
            for: .flash,
            model: "haiku",
            system: "Be brief.",
            workspace: "/tmp/w"
        )

        #expect(AssistantAgent.claude.keepsSession)
        #expect(flash.starts(with: ["-p", "--model", "haiku", "--effort", "low", "--safe-mode", "--tools", ""]))
        #expect(flash.contains("--strict-mcp-config"))
        #expect(flash.contains("--no-session-persistence"))
        #expect(flash.firstIndex(of: "--system-prompt").map { flash[$0 + 1] } == "Be brief.")
        let line = AssistantAgent.claude.input("The call", system: "")
        let input = try JSONSerialization.jsonObject(with: Data(line.utf8))
        #expect(((input as? [String: Any])?["message"] as? [String: Any])?["content"] as? String == "The call")
        for flag in ["--input-format", "--output-format"] {
            #expect(flash.firstIndex(of: flag).map { flash[$0 + 1] } == "stream-json")
        }

        let careful = AssistantAgent.claude.arguments(
            for: .careful,
            model: nil,
            system: "",
            workspace: "/tmp/w"
        )
        #expect(!careful.contains("--model"))
        #expect(!careful.contains("--effort"))
    }

    @Test func runsCursorAgentATurnAProcessReadOnly() {
        let arguments = AssistantAgent.cursor.arguments(
            for: .flash,
            model: nil,
            system: "Be brief.",
            workspace: "/tmp/w"
        )

        #expect(!AssistantAgent.cursor.keepsSession)
        #expect(arguments.firstIndex(of: "--mode").map { arguments[$0 + 1] } == "ask")
        #expect(arguments.firstIndex(of: "--workspace").map { arguments[$0 + 1] } == "/tmp/w")
        #expect(!arguments.contains("--model"))
        #expect(!arguments.contains { $0.contains("Be brief.") })
        #expect(AssistantAgent.cursor.input("The call", system: "Be brief.") == "Be brief.\n\nThe call")
        #expect(
            AssistantAgent.cursor.arguments(for: .careful, model: "gpt-5", system: "", workspace: "/tmp/w")
                .contains(["--model", "gpt-5"])
        )
    }

    @Test func deniesCursorAgentEveryTool() throws {
        let json = try JSONSerialization.jsonObject(with: Data(AssistantAgent.cursorPermissions.utf8))
        let permissions = try #require((json as? [String: Any])?["permissions"] as? [String: [String]])
        #expect(permissions["allow"]?.isEmpty == true)
        #expect(
            Set(permissions["deny"] ?? []) == ["Read(**)", "Write(**)", "Shell(**)", "Mcp(*:*)", "WebFetch(*)"]
        )
    }

    @Test func runsTheAgentsWithOnlyWhatTheyNeedOfTheEnvironment() {
        let environment = AssistantAgent.environment(
            from: [
                "HOME": "/Users/me", "LANG": "en_US.UTF-8", "LC_ALL": "C", "CURSOR_API_KEY": "key",
                "PATH": "/usr/bin", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "GITHUB_TOKEN": "secret",
                "AWS_SECRET_ACCESS_KEY": "secret",
            ],
            path: "/opt/homebrew/bin:/usr/bin"
        )

        #expect(
            environment == [
                "HOME": "/Users/me", "LANG": "en_US.UTF-8", "LC_ALL": "C", "CURSOR_API_KEY": "key",
                "PATH": "/opt/homebrew/bin:/usr/bin",
            ]
        )
    }

    @Test func offersEachModelByVersionAndByFamily() {
        #expect(AssistantAgent.claude.versionedModels.map(\.name).contains("claude-sonnet-5-5"))
        #expect(AssistantAgent.claude.latestModels.map(\.name).contains("sonnet"))
        #expect(AssistantAgent.claude.versionedModels.allSatisfy { $0.name.hasPrefix("claude-") })
        #expect(AssistantAgent.claude.latestModels.allSatisfy { !$0.name.contains("-") })
        #expect(AssistantAgent.cursor.versionedModels.isEmpty && AssistantAgent.cursor.latestModels.isEmpty)
    }

    @Test func usesFastModelsUnlessToldOtherwise() {
        #expect(AssistantAgent.claude.defaultModel(for: .flash) == "claude-haiku-5-5")
        #expect(AssistantAgent.claude.defaultModel(for: .careful) == "claude-sonnet-5-5")
        #expect(AssistantAgent.cursor.defaultModel(for: .flash) == nil)
    }

    @Test func feedsASessionALineOfJSON() throws {
        let line = AssistantAgent.sessionInput("Say \"hi\"\nthen stop")

        #expect(line.hasSuffix("\n"))
        #expect(line.dropLast().contains("\n") == false)
        let json = try JSONSerialization.jsonObject(with: Data(line.utf8))
        let decoded = try #require(json as? [String: Any])
        #expect(decoded["type"] as? String == "user")
        let message = try #require(decoded["message"] as? [String: Any])
        #expect(message["role"] as? String == "user")
        #expect(message["content"] as? String == "Say \"hi\"\nthen stop")
    }
}

struct AssistantHistoryTests {
    @Test func keepsEachRecapThatSaysSomethingNewInOrder() {
        var history = AssistantHistory()
        let start = Date(timeIntervalSince1970: 0)

        history.add("Picking the launch date", at: start)
        history.add("picking the launch date.", at: start.addingTimeInterval(20))
        history.add("  ", at: start.addingTimeInterval(40))
        history.add("QA wants another week", at: start.addingTimeInterval(60))
        history.add("Picking the launch date", at: start.addingTimeInterval(80))

        #expect(
            history.entries.map(\.recap) == [
                "Picking the launch date", "QA wants another week", "Picking the launch date",
            ]
        )
        #expect(history.entries.map(\.time) == [start, start.addingTimeInterval(60), start.addingTimeInterval(80)])
        #expect(history.entries.map(\.id) == [0, 1, 2])
    }
}

struct AssistantPlacementTests {
    /// A display's visible area: 1440 by 875 from (0, 25), as below a menu bar and above a Dock.
    private let screen = CGRect(x: 0, y: 25, width: 1440, height: 875)
    private let size = CGSize(width: 340, height: 230)

    @Test(arguments: [
        (AssistantPlacement.Anchor.topRight, CGPoint(x: 1084, y: 654)),
        (.topLeft, CGPoint(x: 16, y: 654)),
        (.topCenter, CGPoint(x: 550, y: 654)),
        (.bottomRight, CGPoint(x: 1084, y: 41)),
        (.bottomLeft, CGPoint(x: 16, y: 41)),
        (.bottomCenter, CGPoint(x: 550, y: 41)),
    ])
    func opensBy(anchor: AssistantPlacement.Anchor, origin: CGPoint) {
        var placement = AssistantPlacement()
        placement.anchor = anchor

        #expect(placement.frame(of: size, in: screen) == CGRect(origin: origin, size: size))
    }

    @Test func opensOnTheDisplayHoweverBig() {
        #expect(
            AssistantPlacement().frame(of: CGSize(width: 2_000, height: 2_000), in: screen)
                == CGRect(x: 0, y: 25, width: 1440, height: 875)
        )
    }

    @Test func growsAwayFromTheEdgeItOpensAtWhereverItWasDragged() {
        let dragged = CGRect(x: 300, y: 400, width: 340, height: 230)
        var placement = AssistantPlacement()

        #expect(placement.resizing(dragged, by: 200, on: screen) == CGRect(x: 300, y: 200, width: 340, height: 430))
        #expect(placement.resizing(CGRect(x: 300, y: 200, width: 340, height: 430), by: -200, on: screen) == dragged)
        placement.anchor = .bottomLeft
        #expect(placement.resizing(dragged, by: 200, on: screen) == CGRect(x: 300, y: 400, width: 340, height: 430))
    }

    @Test func growingKeepsItOnTheDisplay() {
        let atTheTop = CGRect(x: 300, y: 650, width: 340, height: 230)
        var placement = AssistantPlacement()
        placement.anchor = .bottomRight

        #expect(placement.resizing(atTheTop, by: 200, on: screen) == CGRect(x: 300, y: 470, width: 340, height: 430))
    }

    @Test func savesItselfForTheSettingsFile() {
        var placement = AssistantPlacement()
        placement.anchor = .bottomCenter
        placement.display = "Studio Display"

        #expect(AssistantPlacement(plist: placement.plist) == placement)
        #expect(AssistantPlacement(plist: ["anchor": "topLeft", "width": 400]).anchor == .topLeft)
        #expect(AssistantPlacement(plist: ["anchor": "nowhere"]) == AssistantPlacement())
        #expect(AssistantPlacement(plist: nil) == AssistantPlacement())
    }
}

struct HeldHeightTests {
    private let start = Date(timeIntervalSince1970: 0)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test func growsAtOnceAndShrinksOnlyOnceShorterForTheWholeSpan() {
        var held = HeldHeight(span: 20)
        held.measure(100, at: at(0))
        held.measure(160, at: at(5))
        #expect(held.height(at: at(5)) == 160)

        held.measure(120, at: at(10))
        #expect(held.height(at: at(10)) == 160)
        #expect(held.height(at: at(29.9)) == 160)
        #expect(held.nextShrink(after: at(10)) == at(30))
        #expect(held.height(at: at(30)) == 120)
        #expect(held.nextShrink(after: at(30)) == nil)
    }

    @Test func shrinksStepByStepToTheTallestOfTheSpan() {
        var held = HeldHeight(span: 20)
        held.measure(200, at: at(0))
        held.measure(150, at: at(10))
        held.measure(100, at: at(15))

        #expect(held.height(at: at(29)) == 200)
        #expect(held.height(at: at(30)) == 150)
        #expect(held.nextShrink(after: at(30)) == at(35))
        #expect(held.height(at: at(35)) == 100)
    }

    @Test func aTallerHeightMeanwhileHoldsAfresh() {
        var held = HeldHeight(span: 20)
        held.measure(100, at: at(0))
        held.measure(80, at: at(10))
        held.measure(140, at: at(25))
        held.measure(90, at: at(26))

        #expect(held.height(at: at(45)) == 140)
        #expect(held.height(at: at(46)) == 90)
    }
}

struct AssistantPromptTests {
    @Test func tellsTheAgentsTheLanguageOfTheCallToAnswerIn() {
        let system = AssistantPrompt.system(
            for: .careful,
            topic: "T",
            replies: "R",
            language: "es-MX",
            keepsTopic: true
        )
        let unknown = AssistantPrompt.system(for: .flash, topic: "", replies: "", language: "xx-YY", keepsTopic: true)

        #expect(system.contains("The call is in Spanish (Mexico). Write your answer in Spanish (Mexico)"))
        #expect(unknown.contains("in xx-YY."))
    }

    @Test func asksOnlyTheCarefulAgentForTheTopic() {
        let careful = AssistantPrompt.system(
            for: .careful,
            topic: "The agenda item.",
            replies: "Short ones.",
            language: "en",
            keepsTopic: false
        )
        let flash = AssistantPrompt.system(
            for: .flash,
            topic: "The agenda item.",
            replies: "Short ones.",
            language: "en",
            keepsTopic: false
        )

        #expect(careful.contains("RECAP: the topic\nNOTE: a word for You, if any\nREPLY: a reply"))
        #expect(careful.contains("TODO: a promise"))
        #expect(flash.contains("NOTE: a word for You, if any\nREPLY: a reply"))
        #expect(!flash.contains("TODO"))
        #expect(flash.contains("let them finish"))
        #expect(careful.contains("The topic: The agenda item."))
        #expect(careful.contains("The replies: Short ones."))
        #expect(!flash.contains("RECAP"))
        #expect(!flash.contains("The agenda item."))
        #expect(flash.contains("The replies: Short ones."))
    }

    @Test func tellsTheCarefulAgentToKeepTheTopicOnlyIfSettingsSaySo() {
        let keeps = AssistantPrompt.system(for: .careful, topic: "T", replies: "R", language: "en", keepsTopic: true)
        let changes = AssistantPrompt.system(for: .careful, topic: "T", replies: "R", language: "en", keepsTopic: false)
        let flash = AssistantPrompt.system(for: .flash, topic: "T", replies: "R", language: "en", keepsTopic: true)

        #expect(keeps.contains("give the topic again word for word"))
        #expect(!changes.contains("word for word"))
        #expect(!flash.contains("word for word"))
        #expect(!AssistantPrompt.defaultTopic.contains("word for word"))
    }

    @Test func writesALineAsTheAgentsReadIt() {
        #expect(
            AssistantPrompt.describe(TranscriptLine(parsing: "[00:00:03] Ada: Hi.", heardOn: .you))
                == "[00:00:03] You: Hi."
        )
        #expect(
            AssistantPrompt.describe(TranscriptLine(parsing: "[00:00:04] Them 2: Hey.")) == "[00:00:04] Them 2: Hey."
        )
        #expect(AssistantPrompt.describe(TranscriptLine(parsing: "Them: Wait")) == "Them: Wait")
    }
}

struct AgentTurnReaderModelTests {
    @Test func saysWhichModelTheAgentRuns() {
        var reader = AgentTurnReader()
        reader.read(#"{"type":"system","subtype":"init","model":"claude-opus-5-5"}"#)
        #expect(reader.model == "claude-opus-5-5")

        var cursor = AgentTurnReader()
        cursor.read(#"{"type":"assistant","message":{"model":"gpt-5","content":[{"type":"text","text":"REPLY: Hi"}]}}"#)
        #expect(cursor.model == "gpt-5")
    }

    @Test func leavesOutTheModelTheAgentMakesUpToSayTheOneAskedForIsUnknown() {
        var reader = AgentTurnReader()
        reader.read(#"{"type":"system","subtype":"init","model":"opus-9"}"#)
        reader.read(
            #"{"type":"assistant","message":{"model":"<synthetic>","content":[{"type":"text","text":"There's an issue with the selected model (opus-9)."}]}}"#
        )
        reader.read(
            #"{"type":"result","subtype":"success","is_error":true,"result":"There's an issue with the selected model (opus-9)."}"#
        )

        #expect(reader.model == "opus-9")
        #expect(reader.ending == .failed("There's an issue with the selected model (opus-9)."))
    }
}
