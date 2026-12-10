import AVFoundation
import Foundation
import Shared
import Testing

@testable import Transcribe

/// What the identifier saves once the call is over: into the voice as it is by then, a voice of its own for someone
/// named for a person they don't sound like, and who someone saved turns out to be once people are merged.
extension SpeakerIdentifierTests {
    @Test func blendsTheCallIntoTheVoiceAsItIsOnceTheCallIsOver() throws {
        let database = try SpeakerDatabase(url: temporaryDatabase())
        let known = try database.addPerson(print: StandInPrinter.print(of: 2), prints: 10)
        let identifier = try makeIdentifier(database: database)
        feed(voice(2, seconds: 12), to: identifier)
        #expect(label(from: 2, to: 6, by: identifier) == ["Them \(known.person)"])

        // Meanwhile, as from the People window: their voice changes, and has been heard for longer.
        try database.update(known.id, print: StandInPrinter.print(of: 2), prints: 50)
        identifier.finish()
        identifier.conclude()

        #expect(try database.voice(known.id)?.prints ?? 0 > 50)
    }

    @Test func givesSomeoneNamedForAPersonTheyDontSoundLikeAVoiceOfTheirOwn() throws {
        let database = try SpeakerDatabase(url: temporaryDatabase())
        let ada = try database.addPerson(print: StandInPrinter.print(of: 1), prints: 10)
        try database.addClip(Data([1]), seconds: 8, print: StandInPrinter.print(of: 1), to: ada.id)
        _ = try database.rename(ada.person, to: "Ada")
        let identifier = try makeIdentifier(database: database)
        feed(voice(2, seconds: 24), to: identifier)
        say(from: 0, to: 24, to: identifier)

        #expect(identifier.name("Them A", as: "Ada"))
        identifier.finish()
        identifier.conclude()

        #expect(label(from: 2, to: 10, by: identifier) == ["Ada"])
        #expect(try database.people().count == 1)
        #expect(try database.voice(ada.id)?.print == StandInPrinter.print(of: 1))
        #expect(try database.voice(ada.id)?.prints == 10)
        #expect(try database.voices(of: ada.person).map(\.print) == [1, 2].map(StandInPrinter.print(of:)))
    }

    @Test func blendsSomeoneNamedForAPersonTheySoundLikeIntoTheirVoice() throws {
        let database = try SpeakerDatabase(url: temporaryDatabase())
        // Two who sound alike: the call takes the speaker for Bea, and they are named Ada.
        let bea = try database.addPerson(print: StandInPrinter.print(of: 2), prints: 10)
        _ = try database.rename(bea.person, to: "Bea")
        let ada = try database.addPerson(print: StandInPrinter.print(of: 2), prints: 10)
        _ = try database.rename(ada.person, to: "Ada")
        let identifier = try makeIdentifier(database: database)
        feed(voice(2, seconds: 24), to: identifier)
        say(from: 0, to: 24, to: identifier)
        #expect(label(from: 2, to: 10, by: identifier) == ["Bea"])

        #expect(identifier.name("Bea", as: "Ada"))
        identifier.finish()
        identifier.conclude()

        #expect(label(from: 2, to: 10, by: identifier) == ["Ada"])
        #expect(try database.voices(of: ada.person).count == 1)
        #expect(try database.voice(ada.id)?.prints ?? 0 > 10)
        #expect(try database.voice(bea.id)?.prints == 10)
    }

    @Test func goesByWhoeverSomeoneSavedWasMergedInto() throws {
        let database = try SpeakerDatabase(url: temporaryDatabase())
        let identifier = try makeIdentifier(database: database)
        feed(voice(1, seconds: 24), to: identifier)
        say(from: 0, to: 24, to: identifier)
        identifier.finish()
        identifier.conclude()
        let saved = try #require(try database.people().first)
        let kept = SpeakerDatabase.Person(id: saved.id + 7, name: nil, isYou: false, createdAt: Date())
        let named = SpeakerDatabase.Person(id: saved.id + 9, name: "Ada", isYou: false, createdAt: Date())

        identifier.follow([
            (merged: SpeakerDatabase.Person(id: saved.id + 1, name: nil, isYou: false, createdAt: Date()), into: named)
        ])
        #expect(label(from: 2, to: 10, by: identifier) == ["Them \(saved.id)"])
        identifier.follow([(merged: saved, into: kept)])
        #expect(label(from: 2, to: 10, by: identifier) == ["Them \(kept.id)"])
        identifier.follow([(merged: kept, into: named)])
        #expect(label(from: 2, to: 10, by: identifier) == ["Ada"])
    }

    /// Not shown anywhere, but kept with the clip, to trace one that sounds wrong back to where it was cut from.
    @Test func tagsEachClipWithWhatMadeItAndWhereItWasCutFrom() async throws {
        let database = try SpeakerDatabase(url: temporaryDatabase())
        let origin = ClipOrigin(
            file: URL(filePath: "/meetings/15h00-sync/rec.m4a"),
            channel: "the system audio (right channel)"
        )
        let identifier = try makeIdentifier(database: database, origin: origin)
        feed(voice(1, seconds: 24), to: identifier)
        say(from: 0, to: 24, to: identifier)
        identifier.finish()
        await identifier.tagClips()
        identifier.conclude()

        let person = try #require(try database.people().first)
        let clip = try #require(try database.clips(of: person.id).first)
        let file = FileManager.default.temporaryDirectory.appending(path: "tagged-clip-\(UUID()).m4a")
        try clip.audio.write(to: file)
        let metadata = try await AVURLAsset(url: file).load(.metadata)
        func value(_ identifier: AVMetadataIdentifier) async throws -> String? {
            try await AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first?
                .load(.stringValue)
        }

        #expect(try await value(.iTunesMetadataEncodingTool) == "TotalRecall \(version)")
        let comment = try #require(try await value(.iTunesMetadataUserComment))
        #expect(
            comment.wholeMatch(
                of:
                    /Cut from \/meetings\/15h00-sync\/rec\.m4a, 00:00:\d\d\.\d\d to 00:00:\d\d\.\d\d, the system audio \(right channel\)/
            ) != nil,
            "\(comment)"
        )
    }

    @Test func saysWhereAClipWasCutFromToTheHundredth() {
        let rec = ClipOrigin(file: URL(filePath: "/m/rec.m4a"), channel: "your microphone (left channel)")
        let stream = ClipOrigin(file: nil, channel: "all channels mixed")

        #expect(
            rec.describe(from: 129.41, seconds: 14.98)
                == "Cut from /m/rec.m4a, 00:02:09.41 to 00:02:24.39, your microphone (left channel)"
        )
        #expect(stream.describe(from: 3_599.995, seconds: 5) == "Cut at 01:00:00.00 to 01:00:05.00, all channels mixed")
    }
}
