import Foundation
import Testing

@testable import AppSupport

struct AssistantNoteAndToDoTests {
    private let lines = [
        TranscriptLine(parsing: "[00:00:01] Them: Shall we start?", heardOn: .them),
        TranscriptLine(parsing: "[00:00:03] Ada: Yes, go ahead.", heardOn: .you),
    ]

    @Test func readsTheNoteForYouAndWhatYouPromised() {
        let advice = AssistantAdvice(
            parsing: """
                RECAP: The recording outage
                **Note:** Earlier you said nothing goes to AWS.
                REPLY: Let me confirm with William today.
                TODO: Confirm with William where new shows are stored
                - To-do 2: Send James the regions
                """
        )

        #expect(advice.note == "Earlier you said nothing goes to AWS.")
        #expect(advice.todos == ["Confirm with William where new shows are stored", "Send James the regions"])
        #expect(advice.replies == ["Let me confirm with William today."])
    }

    @Test func aNoteAloneIsAnAnswer() {
        let advice = AssistantAdvice(parsing: "NOTE: Let him finish.", by: .flash)

        #expect(!advice.isEmpty)
        #expect(advice.replies.isEmpty)
    }

    @Test func takesWhatYouPromisedOnlyFromTheCarefulAgent() {
        let answer = "RECAP: Budget\nNOTE: Wait.\nTODO: Send the numbers"

        #expect(AssistantAdvice(parsing: answer, by: .flash) == AssistantAdvice(note: "Wait."))
        #expect(AssistantAdvice(parsing: answer, by: .careful).todos == ["Send the numbers"])
    }

    @Test func aWholeAnswerReplacesTheNoteEvenWithNoneButKeepsTheToDos() {
        let shown = AssistantAdvice(recap: "Old", replies: ["a"], note: "Let her finish.", todos: ["Send it"])

        #expect(
            shown.completed(by: AssistantAdvice(replies: ["x"]))
                == AssistantAdvice(recap: "Old", replies: ["x"], todos: ["Send it"])
        )
        #expect(shown.completed(by: AssistantAdvice(todos: ["Call Ada"])).todos == ["Call Ada"])
        #expect(shown.updated(by: AssistantAdvice(replies: ["x"])).note == "Let her finish.")
    }

    @Test func writesItsNoteAndToDosAsTheAgentsDo() {
        let advice = AssistantAdvice(
            recap: "The plan",
            replies: ["Yes."],
            note: "You promised Friday.",
            todos: ["Ship it"]
        )

        #expect(advice.text == "RECAP: The plan\nNOTE: You promised Friday.\nREPLY: Yes.\nTODO: Ship it")
        #expect(AssistantAdvice(parsing: advice.text) == advice)
    }

    @Test func tellsWhatToKnowBeforeTheCallOnlyWhenToldAfresh() {
        var feed = AssistantFeed(window: 1_000, hearsLiveText: false)
        let context = AssistantContext(
            aboutYou: "Javier, staff engineer.",
            earlierCalls: [EarlierCalls.Call(name: "12-15 12h00-tag-up", transcript: "[00:00:01] You: Hi.")]
        )

        let first = feed.next(lines: lines, live: [], careful: nil, context: context, fresh: true)
        let more = lines + [TranscriptLine(parsing: "[00:00:07] Them: Next.", heardOn: .them)]
        let then = feed.next(lines: more, live: [], careful: nil, context: context, fresh: false)

        #expect(
            first?.hasPrefix(
                """
                What You says about themself:
                Javier, staff engineer.

                Earlier calls of this meeting, the latest first:
                --- 12-15 12h00-tag-up ---
                [00:00:01] You: Hi.

                The call so far:
                """
            ) == true
        )
        #expect(then == "Since then:\n[00:00:07] Them: Next.")
    }
}

struct EarlierCallsTests {
    private let utc = TimeZone(identifier: "UTC")!
    /// 2026-12-15 13:10 UTC, a Tuesday.
    private let start = Date(timeIntervalSince1970: 1_797_340_200)
    private let root = FileManager.default.temporaryDirectory.appending(path: "EarlierCallsTests-\(UUID().uuidString)")

    /// The folder of the meeting `name` on calendar "work" at `minutes` from `start`, as the app files it.
    private func folder(_ name: String, at minutes: Double) -> URL {
        RecordingFolder.directory(
            root: root,
            calendar: "work",
            name: name,
            start: start.addingTimeInterval(minutes * 60),
            timeZone: utc
        )
    }

    /// Writes `text` as `file` in `folder`, last written `minutes` from `start`.
    @discardableResult
    private func write(
        _ text: String,
        _ file: String = "transcript.txt",
        in folder: URL,
        at minutes: Double
    ) throws
        -> URL
    {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: file)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: start.addingTimeInterval(minutes * 60)],
            ofItemAtPath: url.path
        )
        return url
    }

    @Test func readsTheCallsOfTheSameMeetingBeforeThisOneTheLatestFirst() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let now = folder("James / Javier tag-up", at: 0)
        try write("[00:00:05] James: Earlier today.", in: folder("James / Javier tag-up", at: -70), at: -40)
        try write(
            "[00:00:05] James: Last week.",
            in: folder("James / Javier tag-up", at: -7 * 24 * 60),
            at: -7 * 24 * 60 + 30
        )
        try write(
            "[00:00:05] James: Too long ago.",
            in: folder("James / Javier tag-up", at: -21 * 24 * 60),
            at: -21 * 24 * 60
        )
        try write("[00:00:05] Ana: Another meeting.", in: folder("Standup", at: -60), at: -45)
        try write("[00:00:05] You: Being written.", in: now, at: 1)

        let calls = EarlierCalls.find(for: now, before: start, timeZone: utc)

        #expect(calls.map(\.transcript) == ["[00:00:05] James: Earlier today.", "[00:00:05] James: Last week."])
        #expect(calls.map(\.name) == ["12-15 12h00-james-javier-tag-up", "12-08 13h10-james-javier-tag-up"])
    }

    @Test func readsTheTranscriptsAlreadyInTheFolderOfAMeetingContinued() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let now = folder("Planning", at: 0)
        try write("[00:00:05] Ana: Before the break.", in: now, at: -20)
        try write("[00:00:05] Ana: After it.", "transcript-2.txt", in: now, at: 2)

        let calls = EarlierCalls.find(for: now, before: start, timeZone: utc)

        #expect(
            calls == [EarlierCalls.Call(name: "12-15 13h10-planning", transcript: "[00:00:05] Ana: Before the break.")]
        )
    }

    @Test func givesTheEndOfACallTooLongForWhatIsLeft() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let now = folder("Planning", at: 0)
        let long = String(repeating: "a", count: 3_000) + "THE END"
        try write(long, in: folder("Planning", at: -120), at: -60)

        let calls = EarlierCalls.find(for: now, before: start, budget: 1_500, timeZone: utc)

        #expect(calls.count == 1)
        #expect(calls.first?.transcript.count == 1_500)
        #expect(calls.first?.transcript.hasPrefix("…") == true)
        #expect(calls.first?.transcript.hasSuffix("THE END") == true)
    }

    @Test func readsOnlyItsOwnFolderForAMeetingWithNoName() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let now = folder("", at: 0)
        try write("[00:00:05] Ana: Some other call.", in: folder("", at: -60), at: -45)

        #expect(EarlierCalls.find(for: now, before: start, timeZone: utc).isEmpty)
    }

    @Test func readsOnlyItsOwnFolderForOneFiledElsewhere() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let now = root.appending(path: "somewhere")
        try write("[00:00:05] Ana: Before.", in: now, at: -5)

        #expect(
            EarlierCalls.find(for: now, before: start, timeZone: utc).map(\.name) == [
                "\(root.lastPathComponent) somewhere"
            ]
        )
    }
}

struct AssistantNotesTests {
    @Test func goNextToTheirTranscript() {
        let folder = URL(filePath: "/meetings/12-15/13h10-tag-up")

        #expect(
            AssistantNotes.url(forTranscript: folder.appending(path: "transcript.txt")).lastPathComponent
                == "assistant-notes.md"
        )
        #expect(
            AssistantNotes.url(forTranscript: folder.appending(path: "transcript-2.txt"))
                == folder.appending(path: "assistant-notes-2.md")
        )
    }

    @Test func sayWhatYouPromisedThenWhatTheCallWasAbout() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        var history = AssistantHistory()
        history.add("The recording outage", at: Date(timeIntervalSince1970: 1_797_340_320))
        history.add("Building a software factory", at: Date(timeIntervalSince1970: 1_797_341_820))

        let notes = AssistantNotes.markdown(
            title: "James / Javier tag-up",
            todos: ["Confirm with William where new shows go", "Send James the regions"],
            history: history,
            timeZone: utc
        )

        #expect(
            notes == """
                # James / Javier tag-up

                ## To do

                - Confirm with William where new shows go
                - Send James the regions

                ## What it was about

                - 13:12 The recording outage
                - 13:37 Building a software factory

                """
        )
        #expect(AssistantNotes.markdown(title: "Empty", todos: [], history: AssistantHistory()) == nil)
    }
}
