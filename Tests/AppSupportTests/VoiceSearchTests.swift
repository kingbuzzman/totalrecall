import Foundation
import Testing

@testable import AppSupport

/// Finding which of a speaker's lines are someone else's by voice: the lines it hears, in order, and how it sorts them.
struct VoiceSearchTests {
    /// Ada's lines at 0, 2, 4, 5 and 7; one of yours at 1, labelled Ada too; Bo's at 3 and 6.
    private let transcript = [
        TranscriptLine(time: "00:00:01", speaker: "Ada", text: "Hi.", heardOn: .them),
        TranscriptLine(time: "00:00:02", speaker: "Ada", text: "Me too.", heardOn: .you),
        TranscriptLine(time: "00:00:03", speaker: "Ada", text: "So.", heardOn: .them),
        TranscriptLine(time: "00:00:04", speaker: "Bo", text: "Yes.", heardOn: .them),
        TranscriptLine(time: "00:00:05", speaker: "Ada", text: "Right.", heardOn: .them),
        TranscriptLine(time: "00:00:06", speaker: "Ada", text: "Next.", heardOn: .them),
        TranscriptLine(time: "00:00:07", speaker: "Bo", text: "No.", heardOn: .them),
        TranscriptLine(time: "00:00:08", speaker: "Ada", text: "Done.", heardOn: .them),
    ]

    @Test func startsFromTheSpeakerOfTheFirstLineMarked() throws {
        let search = try #require(VoiceSearch(theirs: [2, 4], name: " Cy ", in: transcript))

        #expect((search.name, search.label, search.side, search.channel) == ("Cy", "Ada", .them, 1))
        #expect(search.stage == .needsOthers)
        #expect(VoiceSearch(theirs: [2], name: " ", in: transcript) == nil)
        #expect(VoiceSearch(theirs: [], name: "Cy", in: transcript) == nil)
        #expect(VoiceSearch(theirs: [99], name: "Cy", in: transcript) == nil)
    }

    @Test func takesAsTheSpeakersOwnOnlyEnoughOfTheirLinesNotMarkedAsTheOthers() throws {
        let search = try #require(VoiceSearch(theirs: [2, 4], name: "Cy", in: transcript))

        #expect(search.canBeOthers([0, 5], in: transcript, fewest: 2))
        #expect(!search.canBeOthers([0], in: transcript, fewest: 2))
        #expect(!search.canBeOthers([0, 4], in: transcript, fewest: 2))  // 4 is marked as Cy's
        #expect(!search.canBeOthers([0, 3], in: transcript, fewest: 2))  // 3 is Bo's
        #expect(!search.canBeOthers([0, 1], in: transcript, fewest: 2))  // 1 is on your side
        #expect(!search.canBeOthers([0, 99], in: transcript, fewest: 2))
    }

    @Test func hearsTheMarkedLinesFirstThenTheRestOfTheSpeakers() throws {
        var search = try #require(VoiceSearch(theirs: [2, 4], name: "Cy", in: transcript))

        search.listen(others: [0, 5], in: transcript)

        #expect(search.rest == [7])
        #expect(search.lines == [2, 4, 0, 5, 7])
        #expect(search.stage == .listening(done: 0, total: 5))
        search.heard(3)
        #expect(search.stage == .listening(done: 3, total: 5))
        #expect(!search.canBeOthers([0, 5], in: transcript, fewest: 2))
    }

    @Test func findsTheRestThatSoundLikeThemFromThePrintsOfTheLinesMarked() throws {
        var search = try #require(VoiceSearch(theirs: [2], name: "Cy", in: transcript))
        search.listen(others: [0], in: transcript)
        let prints: [[Float]?] = [[1], [2], [3], nil, [5]]
        var told: ([[Float]], [[Float]], [[Float]?])?

        let sorted = search.sort(by: prints, fewest: 1) { theirs, others, rest in
            told = (theirs, others, rest)
            return [true, false, true]
        }

        #expect(sorted)
        #expect(told?.0 == [[1]])
        #expect(told?.1 == [[2]])
        #expect(told?.2 == [[3], nil, [5]])
        #expect(search.rest == [4, 5, 7])
        #expect(search.stage == .found([4, 7]))
        #expect(search.linesToChange == [2, 4, 7])
    }

    @Test func givesUpWhenTooFewOfTheLinesMarkedCouldBeHeard() throws {
        var search = try #require(VoiceSearch(theirs: [2, 4], name: "Cy", in: transcript))
        search.listen(others: [0, 5], in: transcript)

        let sorted = search.sort(by: [[1], nil, [3], [4], [5]], fewest: 2) { _, _, rest in rest.map { _ in true } }

        #expect(!sorted)
        #expect(search.linesToChange == nil)
    }
}

/// Who may say the lines of the transcript shown, and when.
struct ShownTranscriptTests {
    private let file = URL(filePath: "/meetings/transcript.txt")

    @Test func namesPeopleOnlyWhileTheLatestRecordingGoesOnTellingThemApart() {
        let going = ShownTranscript(file: file, identifiesSpeakers: true)

        #expect(going.namesAsItGoes)
        #expect(going.canName("Them A"))
        #expect(!["", "You", "Them", "Speaker"].contains(where: going.canName))
        #expect(!ShownTranscript(file: file, identifiesSpeakers: false).namesAsItGoes)
        #expect(!ShownTranscript(file: nil, identifiesSpeakers: true).namesAsItGoes)
        #expect(!ShownTranscript(file: file, isFinished: true, identifiesSpeakers: true).namesAsItGoes)
        #expect(!ShownTranscript(file: file, opened: "15h00-sync", identifiesSpeakers: true).namesAsItGoes)
    }

    @Test func changesWhoSaidLinesOnceTheFileIsWrittenAndNoFoundLinesWait() throws {
        let finished = ShownTranscript(file: file, isFinished: true)
        let lines = [TranscriptLine(time: "00:00:01", speaker: "Ada", text: "Hi.", heardOn: .them)]
        var search = try #require(VoiceSearch(theirs: [0], name: "Cy", in: lines))

        #expect(finished.canChangeSpeakers(searching: nil))
        #expect(finished.canChangeSpeakers(searching: search))
        search.listen(others: [], in: lines)
        #expect(!finished.canChangeSpeakers(searching: search))
        #expect(!ShownTranscript(file: file).canChangeSpeakers(searching: nil))
        #expect(!ShownTranscript(isFinished: true).canChangeSpeakers(searching: nil))
    }
}

/// The transcripts recordings are still writing, which are not changed in their files.
struct TranscriptsBeingWrittenTests {
    @Test func holdsEachRecordingsTranscriptUntilItIsWrittenForGood() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "being-written-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appending(path: "transcript.txt")
        let second = folder.appending(path: "transcript-2.txt")
        var written = TranscriptsBeingWritten()

        written.started(first, by: 1)
        written.started(second, by: 2)
        #expect(written.contains(first))
        // However its path is spelled, as an open panel may give it.
        #expect(written.contains(folder.appending(path: "sub/../transcript.txt")))
        #expect(written.contains(first.resolvingSymlinksInPath()))
        #expect(!written.contains(folder.appending(path: "transcript-3.txt")))

        // The earlier recording's transcript finishing leaves the latest's held.
        written.finished(by: 1)
        #expect(!written.contains(first))
        #expect(written.contains(second))
        written.finished(by: 2)
        #expect(!written.contains(second))
    }
}
