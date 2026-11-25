import Accelerate

/// How late the speakers reach the microphone, from how alike their loudness rises and falls: speakers with a long
/// way to play, or a microphone that is late itself, can bring the call back most of a second after the system audio
/// had it, past what the echo canceller reaches, so it removes none of it.
///
/// Every `everySeconds`, it lines the microphone's last `windowSeconds` up with the system audio's at each delay up to
/// `longestSeconds`, frame by frame, as loudness in dB: the delay at which they rise and fall most alike is the echo's
/// when they are at least `alikeEnough` alike there, twice running, a frame apart at most.
struct EchoDelay {
    static let longestSeconds = 3.0
    static let windowSeconds = 10.0
    static let everySeconds = 2.0
    static let alikeEnough: Float = 0.8
    /// Loudness, in dB, below which a frame counts as silent.
    private static let silence: Float = -90

    private let window: Int
    private let longest: Int
    private let every: Int
    /// Each frame's loudness, the newest last: the microphone's last `window`, the system audio's `longest` more.
    private var microphone: [Float] = []
    private var speaker: [Float] = []
    private var framesSinceLooking = 0
    /// The delay last found, waiting to be found again.
    private var lastFound: Int?

    /// For frames `frameSeconds` long.
    init(frameSeconds: Double) {
        window = Int(Self.windowSeconds / frameSeconds)
        longest = Int(Self.longestSeconds / frameSeconds)
        every = Int(Self.everySeconds / frameSeconds)
    }

    /// Takes the next frame of each: the microphone as it came in, before echo cancelling. Says how many frames late the
    /// echo is each time it finds that.
    mutating func add(microphone microphoneFrame: ArraySlice<Float>, speaker speakerFrame: ArraySlice<Float>) -> Int? {
        microphone.append(Self.loudness(of: microphoneFrame))
        speaker.append(Self.loudness(of: speakerFrame))
        // Dropped in batches, so each frame does not move the whole history.
        if microphone.count > 2 * (window + longest) {
            microphone.removeFirst(microphone.count - window)
            speaker.removeFirst(speaker.count - window - longest)
        }
        framesSinceLooking += 1
        guard framesSinceLooking >= every, speaker.count >= window + longest else { return nil }
        framesSinceLooking = 0
        let found = bestDelay()
        defer { lastFound = found }
        guard let found, let lastFound, abs(found - lastFound) <= 1 else { return nil }
        return found
    }

    /// The delay, in frames, at which the system audio's loudness rises and falls most like the microphone's over the
    /// last `window`, when that is at least `alikeEnough`.
    private func bestDelay() -> Int? {
        let heard = Self.centered(microphone.suffix(window))
        let heardLength = vDSP.sumOfSquares(heard).squareRoot()
        guard heardLength > 0 else { return nil }
        var best: (alike: Float, delay: Int)?
        for delay in 0...longest {
            let end = speaker.count - delay
            let played = Self.centered(speaker[(end - window)..<end])
            let playedLength = vDSP.sumOfSquares(played).squareRoot()
            guard playedLength > 0 else { continue }
            let alike = vDSP.dot(heard, played) / (heardLength * playedLength)
            if alike > best?.alike ?? -1 { best = (alike, delay) }
        }
        guard let best, best.alike >= Self.alikeEnough else { return nil }
        return best.delay
    }

    private static func loudness(of frame: ArraySlice<Float>) -> Float {
        10 * log10(max(vDSP.meanSquare(frame), pow(10, silence / 10)))
    }

    private static func centered(_ values: ArraySlice<Float>) -> [Float] {
        vDSP.add(-vDSP.mean(values), values)
    }
}
