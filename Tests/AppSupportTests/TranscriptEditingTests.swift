import Foundation
import Testing

@testable import AppSupport

/// Changing who said a transcript's lines: its lines written back as they were read, when each was said, the names to
/// pick from, and the recording and meeting a transcript's folder is of.
struct TranscriptEditingTests {
    private static let utc = TimeZone(identifier: "UTC")!

    @Test(arguments: [
        "[00:01:23] Them 2: Sounds good: let's ship it.", "[01:00:00] Hello everyone.", "not a transcript line",
        "[00:00:07] You: ",
    ])
    func writesALineAsItWasRead(line: String) {
        #expect(TranscriptLine(parsing: line).written == line)
    }

    @Test func tellsWhenALineWasSaid() {
        #expect(TranscriptLine(parsing: "[01:02:03] Ada: Hi.").seconds == 3723)
        #expect(TranscriptLine(parsing: "no time").seconds == nil)
    }

    @Test func changesWhoSaidALineKeepingItsSide() {
        let line = TranscriptLine(parsing: "[00:00:05] Them 20: In the room.", heardOn: .you)

        let changed = line.said(by: "Ada")

        #expect(changed.written == "[00:00:05] Ada: In the room.")
        #expect(changed.side == .you)
    }

    @Test func saysRoughlyWhenEachLineIsSaidUntilTheNextOnItsSide() {
        let lines = [
            TranscriptLine(parsing: "[00:00:10] Ada: one two three four five six seven eight nine ten"),
            TranscriptLine(parsing: "[00:00:12] You: Sure."),
            TranscriptLine(parsing: "[00:00:13] Grace: Right."),
            TranscriptLine(parsing: "[00:00:30] Ada: Yes"),
            TranscriptLine(parsing: "no time"),
        ]

        let stretches = TranscriptLine.stretches(of: lines)

        #expect(stretches[0].map { [$0.start, $0.end] } == [10.5, 13])
        #expect(stretches[1].map { [$0.start, $0.end] } == [12.5, 14])
        #expect(stretches[2].map { [$0.start, $0.end] } == [13.5, 15])
        #expect(stretches[3].map { [$0.start, $0.end] } == [30.5, 32])
        #expect(stretches[4] == nil)
    }

    @Test func offersTheTranscriptsNamesThenTheInvitedThenThePeopleEachOnce() {
        let sections = SpeakerChoices.sections(
            used: ["You", "Them 3", "Them", "Ada"],
            invited: ["Grace Hopper", "ada", "Alan Turing"],
            remembered: ["Linus", "Grace Hopper"],
            query: ""
        )

        #expect(
            sections == [
                .init(title: "In this transcript", names: ["Them 3", "Ada"]),
                .init(title: "Invited", names: ["Grace Hopper", "Alan Turing"]),
                .init(title: "People", names: ["Linus"]),
            ]
        )
    }

    @Test func offersThoseTheQueryIsPartOfAndTheQueryAsANewName() {
        let names = { (query: String) in
            SpeakerChoices.sections(
                used: ["Ada"],
                invited: ["Grace Hopper", "Alan Turing"],
                remembered: [],
                query: query
            )
        }

        #expect(
            names("gra") == [.init(title: "New", names: ["gra"]), .init(title: "Invited", names: ["Grace Hopper"])]
        )
        #expect(names("ada") == [.init(title: "In this transcript", names: ["Ada"])])
        #expect(names("Bob") == [.init(title: "New", names: ["Bob"])])
    }

    @Test(
        arguments: [("Them 52", 52), ("Speaker 3", 3), ("Them A", nil), ("Ada", nil), ("Them 5x", nil)]
            as [(String, Int?)]
    )
    func tellsThePersonALabelNumbers(label: String, number: Int?) {
        #expect(SpeakerChoices.rememberedNumber(label) == number)
    }

    @Test(arguments: [
        ("[00:00:01] You: Hi.", TranscriptLine.Side.you), ("[00:00:02] Ada: Hi.", .you),
        ("[00:00:03] Mic A: Hi.", .you),
        ("[00:00:04] Them 3: Hi.", .them), ("[00:00:05] Bo: Hi.", .them), ("Notes", .unknown),
    ])
    func opensALineOnYourSideIfItIsYoursOrOnYourMicrophone(written: String, side: TranscriptLine.Side) {
        let line = TranscriptLine(opening: written, yours: ["Ada"])

        #expect(line.side == side)
        #expect(line.written == written)
    }

    @Test(arguments: [("a\nb\n", ["a", "b"]), ("a\nb", ["a", "b"]), ("a\n\nb\n", ["a", "", "b"]), ("", [])])
    func readsAFilesLinesWithoutTheirNewlines(text: String, lines: [String]) {
        #expect(TranscriptFile.lines(of: text) == lines)
    }

    @Test func rewritesAFileOnlyIfItStillSaysWhatWasRead() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "transcript-editing-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "transcript.txt")
        try Data("[00:00:01] Them 2: Hi.\n[00:00:02] You: Hello.\n".utf8).write(to: file)
        let read = TranscriptFile.lines(of: try String(contentsOf: file, encoding: .utf8)).map {
            TranscriptLine(parsing: $0)
        }
        let changed = [read[0].said(by: "Ada"), read[1]]

        #expect(try TranscriptFile.rewrite(file, from: read, to: changed))
        #expect(try String(contentsOf: file, encoding: .utf8) == "[00:00:01] Ada: Hi.\n[00:00:02] You: Hello.\n")
        // What was read no longer is what it says: another change, as from another app, is left alone.
        #expect(try !TranscriptFile.rewrite(file, from: read, to: [read[0].said(by: "Bo"), read[1]]))
        #expect(try String(contentsOf: file, encoding: .utf8) == "[00:00:01] Ada: Hi.\n[00:00:02] You: Hello.\n")
    }

    @Test func findsTheRecordingBesideATranscript() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "transcript-editing-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["rec.m4a", "rec-2.wav", "transcript.txt", "transcript-2.txt", "transcript-3.txt"] {
            try Data().write(to: folder.appending(path: name))
        }

        #expect(RecordingFolder.audio(of: folder.appending(path: "transcript.txt"))?.lastPathComponent == "rec.m4a")
        #expect(RecordingFolder.audio(of: folder.appending(path: "transcript-2.txt"))?.lastPathComponent == "rec-2.wav")
        #expect(RecordingFolder.audio(of: folder.appending(path: "transcript-3.txt")) == nil)
        #expect(RecordingFolder.audio(of: folder.appending(path: "notes.txt")) == nil)
    }

    @Test func tellsTheMeetingAFolderIsForAsTheFoldersAreNamed() throws {
        let start = try #require(
            Calendar.current.date(from: DateComponents(timeZone: Self.utc, year: 2026, month: 11, day: 20, hour: 15))
        )
        let folder = RecordingFolder.directory(
            root: URL(filePath: "/r"),
            calendar: "Work",
            name: "CB Engineering Meeting",
            start: start,
            timeZone: Self.utc
        )

        let meeting = try #require(RecordingFolder.meeting(in: folder, timeZone: Self.utc))

        #expect(meeting.start == start)
        #expect(meeting.shortName == "cb-engineering-meeting")
        #expect(RecordingFolder.meeting(in: URL(filePath: "/r/Work/notes"), timeZone: Self.utc) == nil)
    }

    @Test(arguments: [(2024, 12, 30), (2027, 1, 1), (2021, 1, 2)])
    func tellsTheYearOfAMeetingInAWeekOfTheNextOrLastYear(year: Int, month: Int, day: Int) throws {
        let start = try #require(
            Calendar.current.date(
                from: DateComponents(timeZone: Self.utc, year: year, month: month, day: day, hour: 9, minute: 30)
            )
        )
        let folder = RecordingFolder.directory(
            root: URL(filePath: "/r"),
            name: "Standup",
            start: start,
            timeZone: Self.utc
        )

        #expect(RecordingFolder.meeting(in: folder, timeZone: Self.utc)?.start == start)
    }
}
