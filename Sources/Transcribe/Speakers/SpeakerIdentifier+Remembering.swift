import Accelerate
import Foundation

/// Who this call's speakers are in the database: recognized as someone heard before, as the call goes on and once it
/// is over, and, once it is over, remembered if they are new.
extension SpeakerIdentifier {
    /// Someone heard before sounds this alike from one call to the next; this call's speaker needs `settledPrints` to
    /// be sure enough of, and a stricter `sameVoiceFromFewPrints` until then. Benchmarked on real meetings, one person
    /// heard on two calls is at most 0.38 apart, and within 0.32 of their voice saved from several, while two different
    /// people came as close as 0.43: someone new taken for someone else is worse than one person taken for two, whom
    /// `transcribe speakers merge` makes one.
    static let sameVoice: Float = 0.38
    static let sameVoiceFromFewPrints: Float = 0.33
    static let settledPrints = 4
    /// The voice heard the most on your microphone is remembered as you once it has this many prints, about 50 s of
    /// speech, and at least twice as many as anyone else there.
    static let settledYou = Int(50 / secondsPerPrint)
    /// How many prints of someone's voice from earlier calls count against this call's, which may sound different.
    static let rememberedPrints = 100
    /// Someone is remembered only if at least this share of their talking was in lines of the transcript: most of
    /// someone talking is, and little of music, or a sound, that a word was said over now and then.
    static let spokenShare = 1.0 / 3
    /// Saved voices this alike may well be one person, heard as two: `transcribe speakers` says so.
    static let soundAlike: Float = 0.5
    /// A clip is kept for someone only if its print is clearly theirs: within `clipLimit` of their voice, and
    /// `clipMargin` further from everyone else's. Benchmarked on real meetings, one person's 5 s prints, as a clip is
    /// at least, are within 0.32 of their voice 95% of the time, and different people at least 0.73 apart.
    static let clipLimit: Float = 0.40
    static let clipMargin: Float = 0.20

    /// On your microphone, which speaker is you: whoever is recognized as you; if you have never been remembered,
    /// whoever has been heard the most.
    var you: Int? {
        guard isYours else { return nil }
        if let known = recognized.first(where: { $0.value.isYou })?.key { return known }
        guard !heardBefore.contains(where: \.isYou) else { return nil }
        return turns.printCounts.top
    }

    /// Who of those heard before each speaker is, as they sound so far: whoever they are nearest, within `sameVoice`,
    /// the closest first, each person one speaker at most. Someone with clips is recognized only if the speaker sounds
    /// like those too, as their voice drifts toward whoever a call takes for them, and would go on taking that someone
    /// else for them, call after call. Called under the lock.
    func recognize() {
        let counts = turns.printCounts
        var pairs: [(speaker: Int, voice: SpeakerDatabase.Voice, distance: Float)] = []
        for (speaker, center) in turns.centers {
            for voice in heardBefore {
                guard let distance = distance(of: center, prints: counts[speaker, default: 0], to: voice) else {
                    continue
                }
                pairs.append((speaker, voice, distance))
            }
        }
        recognized = [:]
        var people: Set<Int> = []
        for pair in pairs.sorted(by: { $0.distance < $1.distance })
        where recognized[pair.speaker] == nil && !people.contains(pair.voice.person) {
            recognized[pair.speaker] = pair.voice
            people.insert(pair.voice.person)
        }
    }

    /// How far a speaker, heard for `prints` prints that average to `center`, sounds from `voice`, if near enough to be
    /// taken for it: within `sameVoice` of it, or `sameVoiceFromFewPrints` while the speaker has fewer than
    /// `settledPrints`, and as near the clips of the person it is, if they have any. Called under the lock.
    private func distance(of center: [Float], prints: Int, to voice: SpeakerDatabase.Voice) -> Float? {
        let limit = prints >= Self.settledPrints ? Self.sameVoice : Self.sameVoiceFromFewPrints
        let distance = voiceDistance(voice.print, center)
        guard distance < limit, clipCenters[voice.person].map({ voiceDistance($0, center) < limit }) ?? true else {
            return nil
        }
        return distance
    }

    /// Names the speaker the transcript calls `label`, as whoever is listening tells who they are while the call goes
    /// on: their lines go by `name` from then on, and once it is over, they are whoever goes by it (see `conclude`).
    /// Not "You", who is remembered as you. False if nobody goes by `label`, or the call is over.
    func name(_ label: String, as name: String) -> Bool {
        guard label != Speaker.you.rawValue, !name.isEmpty else { return false }
        return lock.withLock {
            guard !turns.isConcluded else { return false }
            let speakers = Set(turns.printCounts.keys).union(recognized.keys).filter { self.label($0) == label }
            for speaker in speakers { givenNames[speaker] = name }
            return !speakers.isEmpty
        }
    }

    /// Once the call is over, and every line has said who spoke it: sorts every print again (`SpeakerTurns.conclude`),
    /// recognizes each speaker as someone heard before, or, if they said words and a clip of them was kept, remembers
    /// them as someone new; keeps their clips, and you as you once that is clear. A speaker named while it went on is
    /// whoever goes by that name, rather than whoever they were taken for, and whoever they are is named it, new or
    /// not. From then on, `parts(of:)` goes by it.
    func conclude() {
        lock.withLock {
            let named = turns.conclude(naming: givenNames)
            givenNames = [:]
            recognize()
            goByNames(named)
            finalNames = named
            guard database != nil else { return }
            let saidWords = speakersWhoSaidWords()
            let centers = turns.centers
            let counts = turns.printCounts
            let clipsOf = Dictionary(grouping: clips.clips) { owner(of: $0.print, among: centers) }
            var saved: [Int: SpeakerDatabase.Voice] = [:]
            for (speaker, center) in centers.sorted(by: { $0.key < $1.key }) {
                remember {
                    saved[speaker] = try save(
                        speaker,
                        center: center,
                        prints: counts[speaker] ?? 0,
                        clips: clipsOf[speaker] ?? [],
                        saidWords: saidWords.contains(speaker)
                    )
                    if let given = named[speaker], let voice = saved[speaker], voice.name != given {
                        try database?.rename(voice.person, to: given)
                        saved[speaker] = try database?.voice(voice.id) ?? voice
                    }
                }
            }
            rememberYou(among: &saved, counts: counts)
            let you = self.you
            for speaker in centers.keys {
                let voice = saved[speaker]
                finalNames[speaker] =
                    if let given = named[speaker] ?? voice?.name {
                        given
                    } else if speaker == you || voice?.isYou == true {
                        Speaker.you.rawValue
                    } else if let voice {
                        "\(name) \(voice.person)"
                    } else {
                        "\(letteredName) \(Self.letter(speaker))"
                    }
            }
        }
    }

    /// Once people heard as two turn out to be one (`SpeakerDatabase.unify`): a speaker saved as someone merged into
    /// someone else goes by who they were merged into, in turn, as that is who the number they went by is now, and the
    /// next person added may be given it.
    func follow(_ merges: [(merged: SpeakerDatabase.Person, into: SpeakerDatabase.Person)]) {
        lock.withLock {
            for (merged, kept) in merges {
                for (speaker, label) in finalNames where label == "\(name) \(merged.id)" {
                    finalNames[speaker] = kept.name ?? "\(name) \(kept.id)"
                }
            }
        }
    }

    /// The speakers named while the call went on (`named`) are whoever goes by that name, if anyone does: not whoever
    /// their voice was taken for, if they go by another; nor is anyone else taken for them. A speaker who sounds like
    /// none of the voices of whoever goes by the name is saved as a voice of theirs of its own (`newVoiceOf`), rather than
    /// averaged into one: a wrong name, or two people of one name, must not make one person sound like another.
    private func goByNames(_ named: [Int: String]) {
        newVoiceOf = [:]
        guard !named.isEmpty else { return }
        var known: [SpeakerDatabase.Voice] = []
        remember { known = try database?.voices() ?? [] }
        let names = Set(named.values)
        for (speaker, voice) in recognized {
            let theirs = known.first { $0.id == voice.id }?.name ?? voice.name
            if let given = named[speaker] {
                if let theirs, theirs != given { recognized[speaker] = nil }
            } else if let theirs, names.contains(theirs) {
                recognized[speaker] = nil
            }
        }
        let (centers, counts) = (turns.centers, turns.printCounts)
        for (speaker, given) in named where recognized[speaker] == nil {
            let theirs = known.filter { $0.name == given }
            guard let center = centers[speaker] else { continue }
            let alike = theirs.compactMap { voice in
                distance(of: center, prints: counts[speaker, default: 0], to: voice).map { (voice, $0) }
            }
            if let nearest = alike.min(by: { $0.1 < $1.1 }) {
                recognized[speaker] = nearest.0
            } else if let nearest = theirs.min(by: {
                voiceDistance($0.print, center) < voiceDistance($1.print, center)
            }) {
                newVoiceOf[speaker] = nearest.person
            }
        }
    }

    /// Brings a speaker's voice in the database up to date with this call's prints, if they were recognized, as it is
    /// now; else remembers them, if they `saidWords` and have `clips`: as a voice of the person they were named for
    /// (`newVoiceOf`), or as someone new. Keeps their clips, and returns their voice.
    private func save(
        _ speaker: Int,
        center: [Float],
        prints: Int,
        clips: [ClipCollector.Clip],
        saidWords: Bool
    ) throws -> SpeakerDatabase.Voice? {
        guard let database else { return nil }
        var voice = recognized[speaker]
        // Merged or forgotten meanwhile: they are new again.
        if let known = voice,
            try !database.blend(known.id, with: center, prints: prints, weightAtMost: Self.rememberedPrints)
        {
            voice = nil
        }
        if voice == nil {
            guard !clips.isEmpty, saidWords else { return nil }
            voice =
                try newVoiceOf[speaker].flatMap { try database.addVoice(to: $0, print: center, prints: prints) }
                ?? database.addPerson(print: center, prints: prints)
        }
        guard let id = voice?.id else { return nil }
        for clip in clips { try database.addClip(tagged(clip), seconds: clip.seconds, print: clip.print, to: id) }
        return try database.voice(id)
    }

    /// The speakers of whose talking at least `spokenShare` was in lines of the transcript.
    private func speakersWhoSaidWords() -> Set<Int> {
        let end = Double(turns.windows.last.map { $0.start + Segmenter.windowLength } ?? 0) / VoicePrinter.sampleRate
        let talking = turns.talkTime(from: 0, to: end)
        var spoken: [Int: Double] = [:]
        for line in lines {
            for (speaker, time) in turns.talkTime(from: line.start, to: line.end) {
                spoken[speaker, default: 0] += time
            }
        }
        return Set(spoken.filter { $0.value > 0 && $0.value >= (talking[$0.key] ?? 0) * Self.spokenShare }.keys)
    }

    /// Whose a clip is, by its print: someone's whose voice it is clearly, if anyone's.
    private func owner(of print: [Float], among centers: [Int: [Float]]) -> Int? {
        let distances = centers.map { ($0.key, voiceDistance(print, $0.value)) }.sorted { $0.1 < $1.1 }
        guard let nearest = distances.first, nearest.1 <= Self.clipLimit,
            (distances.dropFirst().first?.1 ?? .infinity) - nearest.1 >= Self.clipMargin
        else { return nil }
        return nearest.0
    }

    /// On your microphone, remembers you as you once it is clear who you are, so someone else who happens to speak
    /// first is not.
    private func rememberYou(among saved: inout [Int: SpeakerDatabase.Voice], counts: [Int: Int]) {
        guard let you, let voice = saved[you], !voice.isYou, let yours = counts[you], yours >= Self.settledYou,
            counts.allSatisfy({ $0.key == you || 2 * $0.value <= yours })
        else { return }
        remember {
            _ = try database?.markAsYou(voice.id)
            saved[you] = try database?.voice(voice.id) ?? voice
        }
    }
}
