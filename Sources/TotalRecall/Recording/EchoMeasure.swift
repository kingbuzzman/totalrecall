import Accelerate

/// Measures the call's echo on the microphone from loudness alone, frame by frame in dB, with nothing set for a room,
/// a microphone or speakers: each measure compares one stretch of the audio with another of the same recording.
///
/// - How late the echo comes: the delay at which the microphone rises and falls most like the call.
/// - How much of it there is: how much louder the microphone is while the call, that much earlier, talks than while it
///   pauses; the same once cleaned is how much is left. A microphone with no echo is about as loud either way, or
///   louder while the call pauses, as people take turns.
/// - Which of two cancellers leaves less echo: how much quieter it leaves the microphone than the other while the call
///   talks, frame for frame, the same audio through both.
/// - Whether a canceller keeps your voice: how loud it leaves the microphone while the call pauses but the microphone
///   does not, someone talking into it.
enum EchoMeasure {
    /// A difference in loudness that is noticeable, in dB: an echo this much louder while the call talks is heard, and
    /// a canceller must leave the microphone this much quieter than another while the call talks, keeping the voice to
    /// within it, to be preferred.
    static let noticeable: Float = 3
    /// Loudness, in dB, below which a frame counts as silent.
    static let silence: Float = -90

    /// A frame's loudness, in dB.
    static func loudness(of frame: ArraySlice<Float>) -> Float {
        10 * log10(max(vDSP.meanSquare(frame), pow(10, silence / 10)))
    }

    /// The delay, in frames, at which `call` rises and falls most like `heard`, the newest frames last in both, and how
    /// alike they are then, as a correlation: `heard` is the last frames, `call` as many more, before them, as the
    /// longest delay to look at. Nil when either is flat throughout.
    static func latest(heard: ArraySlice<Float>, call: ArraySlice<Float>) -> (late: Int, alike: Float)? {
        let longest = call.count - heard.count
        guard longest >= 0, !heard.isEmpty else { return nil }
        let centeredHeard = centered(heard)
        let heardLength = vDSP.sumOfSquares(centeredHeard).squareRoot()
        guard heardLength > 0 else { return nil }
        var best: (late: Int, alike: Float)?
        for late in 0...longest {
            let end = call.endIndex - late
            let played = centered(call[(end - heard.count)..<end])
            let playedLength = vDSP.sumOfSquares(played).squareRoot()
            guard playedLength > 0 else { continue }
            let alike = vDSP.dot(centeredHeard, played) / (heardLength * playedLength)
            if alike > best?.alike ?? -.infinity { best = (late, alike) }
        }
        return best
    }

    /// How much louder `signal` is while `call`, frame for frame, talks than while it pauses, in dB: the medians of each.
    /// Nil when the call does not both talk and pause.
    static func rise(of signal: ArraySlice<Float>, whileCall call: ArraySlice<Float>) -> Float? {
        guard let talks = talking(call) else { return nil }
        let pairs = zip(signal, talks)
        return median(pairs.filter { $0.1 }.map(\.0)) - median(pairs.filter { !$0.1 }.map(\.0))
    }

    /// How much louder `candidate` leaves the microphone than `current` does while the call, frame for frame, talks, in
    /// dB, the median: below zero when it leaves less of the echo. Nil when the call does not both talk and pause.
    static func echoLeft(
        _ candidate: ArraySlice<Float>,
        over current: ArraySlice<Float>,
        whileCall call: ArraySlice<Float>
    ) -> Float? {
        guard let talks = talking(call) else { return nil }
        let differences = zip(zip(candidate, current), talks).compactMap { levels, talks in
            talks ? levels.0 - levels.1 : nil
        }
        return median(differences)
    }

    /// How much louder `candidate` leaves the microphone than `current` does while someone talks into it: while the
    /// microphone, `heard`, is louder than usual, though the call, frame for frame, has paused for `quietFrames`
    /// running, so long that neither canceller removes any echo of it. In dB, the median; nil when there is no such
    /// frame.
    static func voiceKept(
        _ candidate: ArraySlice<Float>,
        over current: ArraySlice<Float>,
        heard: ArraySlice<Float>,
        whileCall call: ArraySlice<Float>,
        quietFrames: Int
    ) -> Float? {
        guard let talks = talking(call) else { return nil }
        let usual = median(Array(heard))
        var quietFor = 0
        var differences: [Float] = []
        for (index, (levels, loudness)) in zip(zip(candidate, current), heard).enumerated() {
            quietFor = talks[index] ? 0 : quietFor + 1
            if quietFor > quietFrames && loudness > usual { differences.append(levels.0 - levels.1) }
        }
        return differences.isEmpty ? nil : median(differences)
    }

    /// For each frame, whether the call talks then: louder than halfway between its quiet and its loud, its 10th and
    /// 90th percentiles. Nil when those are less than `noticeable` apart, as the call neither talks nor pauses.
    private static func talking(_ call: ArraySlice<Float>) -> [Bool]? {
        guard !call.isEmpty else { return nil }
        let sorted = call.sorted()
        let (quiet, loud) = (sorted[sorted.count / 10], sorted[sorted.count * 9 / 10])
        guard loud - quiet >= noticeable else { return nil }
        let halfway = (quiet + loud) / 2
        let talks = call.map { $0 > halfway }
        guard talks.contains(true), talks.contains(false) else { return nil }
        return talks
    }

    private static func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private static func centered(_ values: ArraySlice<Float>) -> [Float] {
        vDSP.add(-vDSP.mean(values), values)
    }
}
