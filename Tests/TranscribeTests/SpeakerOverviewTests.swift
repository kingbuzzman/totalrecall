import Foundation
import Testing

@testable import Transcribe

/// What `transcribe speakers` lists and the app's People window shows.
struct SpeakerOverviewTests {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("transcribe-tests-\(UUID())/speakers.db")

    @Test func listsEveryoneWithHowLongTheyWereHeardAndTheirClips() throws {
        let database = try SpeakerDatabase(url: url)
        let ada = try database.addPerson(print: voice(0), prints: 40)
        let bob = try database.addPerson(print: voice(4), prints: 10)
        try database.addClip(Data([1]), seconds: 8, print: voice(0), to: ada.id)

        let overview = try SpeakerOverview(reading: database)

        #expect(overview.people.map(\.id) == [ada.person, bob.person])
        #expect(overview.person(ada.person)?.heardSeconds == 40 * SpeakerDatabase.secondsPerPrint)
        #expect(overview.person(ada.person)?.clips == 1)
        #expect(overview.person(bob.person)?.clips == 0)
    }

    @Test func flagsTheClipsThatSoundUnlikeTheRestOfTheirPersons() throws {
        let database = try SpeakerDatabase(url: url)
        let ada = try database.addPerson(print: voice(0), prints: 40)
        for turn: Float in [0, 0.3, 0.2] {
            try database.addClip(Data([1]), seconds: 8, print: voice(0, turnedBy: turn), to: ada.id)
        }
        try database.addClip(Data([2]), seconds: 6, print: voice(4), to: ada.id)
        let bob = try database.addPerson(print: voice(8), prints: 10)
        try database.addClip(Data([3]), seconds: 7, print: voice(8), to: bob.id)
        let stranger = try #require(try database.clips(of: ada.person).first { $0.audio == Data([2]) })

        let overview = try SpeakerOverview(reading: database)

        #expect(overview.person(ada.person).map { Set($0.oddClips.keys) } == [stranger.id])
        #expect(overview.person(bob.person)?.oddClips.isEmpty == true)
    }

    @Test func tellsWhoSoundsLikeWhom() throws {
        let database = try SpeakerDatabase(url: url)
        let ada = try database.addPerson(print: voice(0), prints: 40).person
        let adaAgain = try database.addPerson(print: voice(0, turnedBy: 0.2), prints: 10).person
        let bob = try database.addPerson(print: voice(4), prints: 10).person

        let overview = try SpeakerOverview(reading: database)

        #expect(overview.people(soundingLike: ada).map(\.id) == [adaAgain])
        #expect(overview.soundAlike(ada, adaAgain))
        #expect(!overview.soundAlike(ada, bob))
        #expect(overview.distance(ada, bob).map { $0 >= SpeakerDatabase.soundAlike } == true)
        #expect(overview.distance(ada, bob + 1) == nil, "nobody to compare with")
    }

    @Test func comparesAClipWithSomeonesClipsTogether() throws {
        let database = try SpeakerDatabase(url: url)
        let ada = try database.addPerson(print: voice(0), prints: 40)
        let bob = try database.addPerson(print: voice(4), prints: 10)
        try database.addClip(Data([1]), seconds: 8, print: voice(0), to: ada.id)
        try database.addClip(Data([2]), seconds: 8, print: voice(0, turnedBy: 0.1), to: ada.id)
        let clip = try #require(try database.clips(of: ada.person).first)

        let overview = try SpeakerOverview(reading: database)

        let toAda = try #require(overview.distance(ofClip: clip.id, to: ada.person))
        let toBob = try #require(overview.distance(ofClip: clip.id, to: bob.person), "with no clips, to their voice")
        #expect(toAda < toBob)
        #expect(overview.distance(ofClip: clip.id + 100, to: ada.person) == nil)
    }

    @Test func tellsHowAlikeInPercent() {
        #expect(SpeakerOverview.percent(0) == 100)
        #expect(SpeakerOverview.percent(0.25) == 75)
        #expect(SpeakerOverview.percent(1.4) == 0)
    }

    /// A print along `axis`, turned toward the next axis by `turn` radians: the further turned, the less alike.
    private func voice(_ axis: Int, turnedBy turn: Float = 0) -> [Float] {
        var print = [Float](repeating: 0, count: VoicePrinter.printLength)
        print[axis] = cos(turn)
        print[axis + 1] = sin(turn)
        return print
    }
}
