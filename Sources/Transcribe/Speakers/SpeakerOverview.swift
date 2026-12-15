/// Everyone the database remembers, as `transcribe speakers` lists them and the app's People window shows them: each
/// with their voices, how long they have been heard and their clips, those of their clips that sound unlike the rest,
/// and how alike any two people, or a clip and a person, sound.
package struct SpeakerOverview: Sendable {
    package struct Person: Sendable {
        package let person: SpeakerDatabase.Person
        package let voices: [SpeakerDatabase.Voice]
        package let clips: Int
        /// Their clips that sound unlike the rest of theirs, as someone else's merged in by mistake would, by clip: how
        /// alike each sounds to the rest, from 0 to 1 (see `SpeakerDatabase.oddClips`).
        package let oddClips: [Int: Float]

        package var id: Int { person.id }

        /// How long they have been heard, all their voices together.
        package var heardSeconds: Double {
            Double(voices.reduce(0) { $0 + $1.prints }) * SpeakerDatabase.secondsPerPrint
        }
    }

    /// In the order they were first heard.
    package let people: [Person]
    /// Each clip's print, by clip.
    private let clipPrints: [Int: [Float]]
    /// How each person's clips sound together, by person (see `SpeakerDatabase.clipCenters`).
    private let clipCenters: [Int: [Float]]

    package init(reading database: SpeakerDatabase) throws {
        let voices = Dictionary(grouping: try database.voices(), by: \.person)
        let clips = try database.clipCounts()
        let prints = try database.clipPrints()
        let personOf = Dictionary(uniqueKeysWithValues: prints.map { ($0.id, $0.person) })
        let odd = SpeakerDatabase.oddClips(prints)
        people = try database.people().map { person in
            Person(
                person: person,
                voices: voices[person.id] ?? [],
                clips: clips[person.id] ?? 0,
                oddClips: odd.filter { clip, _ in personOf[clip] == person.id }
            )
        }
        clipPrints = Dictionary(uniqueKeysWithValues: prints.map { ($0.id, $0.print) })
        clipCenters = SpeakerDatabase.clipCenters(prints)
    }

    package func person(_ id: Int) -> Person? {
        people.first { $0.id == id }
    }

    /// How alike two people sound: the distance between the most alike of their voices; nil when either has none.
    package func distance(_ person: Int, _ other: Int) -> Float? {
        SpeakerDatabase.distance(between: self.person(person)?.voices ?? [], and: self.person(other)?.voices ?? [])
    }

    /// Whether two people sound alike enough to be taken for one without asking: most likely one person heard as two.
    package func soundAlike(_ person: Int, _ other: Int) -> Bool {
        (distance(person, other) ?? .infinity) < SpeakerDatabase.soundAlike
    }

    /// The others who sound like `person` (see `soundAlike`).
    package func people(soundingLike person: Int) -> [Person] {
        people.filter { $0.id != person && soundAlike($0.id, person) }
    }

    /// How alike a clip sounds to `person`, as a distance: to their clips together, or, with none, to their voices; nil
    /// when the clip has no print, or they have nothing to compare it with.
    package func distance(ofClip clip: Int, to person: Int) -> Float? {
        guard let print = clipPrints[clip] else { return nil }
        if let center = clipCenters[person] { return voiceDistance(print, center) }
        return self.person(person)?.voices.map { voiceDistance(print, $0.print) }.min()
    }

    /// A distance between voices as how alike they sound, in percent: 100 for the same voice, 0 for none in common; the
    /// same person is mostly 70 to 80, different people 25 or less.
    package static func percent(_ distance: Float) -> Int {
        Int((max(0, min(1, 1 - distance)) * 100).rounded())
    }
}
