import Accelerate
import Shared
import os

/// Removes the call that the microphone picks up from the speakers, the captured system audio being the echo's
/// reference (`SpeexStage`), tuned as `tuning` asks, and reports to it what it does:
///
/// - Automatic: every `lookSeconds`, it measures how late the echo comes, and how much is heard and left once cleaned
///   (`EchoMeasure`). While an echo is heard, it tries other setups alongside, one at a time, on the same audio: the
///   call held back to just before the echo, a longer reach, for a room that echoes longer, or a shorter one. After
///   `trialSeconds` at most, it keeps the setup tried if, since it settled, its echo canceller left the microphone
///   noticeably quieter while the call talked, the voice kept, as soon as it has: the echo canceller alone, as the
///   suppressor after it also turns down whatever plays while the call does, echo or not. One that lost waits `retrySeconds` to be tried again, twice as long
///   each time it loses again. Nothing is set for a room: each setup is judged by what it does, there and then.
/// - Manual: the call is held back to just before the echo, as late as set, and nothing is tried.
final class EchoCanceller {
    static let frameSize = SpeexStage.frameSize
    static let frameSeconds = Double(frameSize) / sampleRate
    /// Ambient sound captured before the recording starts, which the noise suppressor learns the background from.
    static let baselineSeconds = 1.0
    private static let baselineFrames = Int(sampleRate * baselineSeconds) / frameSize * frameSize
    /// The reaches tried, the shortest first, which it starts with: how long after the echo starts it is removed.
    static let reaches = [0.12, 0.25, 0.5]
    /// How late an echo can be found.
    static let longestLateSeconds = EchoTuning.longestLateSeconds
    /// How many frames ahead of the echo the call is held back to, so its start is within reach however frames fall.
    static let leadFrames = 2
    static let lookSeconds = 2.0
    static let trialSeconds = 10.0
    /// How long a setup tried has to settle before it is judged.
    static let settleSeconds = 4.0
    static let retrySeconds = 30.0
    static let longestRetrySeconds = 600.0

    let tuning: EchoTuning
    private(set) var mode: EchoTuning.Mode
    var stage: SpeexStage
    /// The setup tried alongside, since which frame, for an echo how many frames late.
    var trial: (stage: SpeexStage, started: Int, late: Int)?
    var traces = EchoTraces(
        kept: Int((EchoTuning.Readings.seconds + longestLateSeconds) / frameSeconds)
    )
    /// The frame at which each setup tried last lost, and how many times running it has.
    var lost: [EchoSetup: (frame: Int, times: Int)] = [:]
    /// What the last look found: how many frames late the echo is, and how much is heard and left.
    var found: (late: Int, score: EchoScore?)?
    /// The delay that fit each look's stretch best, nil where none did, the newest last.
    var lates: [Int?] = []
    private var framesSinceLooking = 0
    /// The call's last `longestLateSeconds`, to hold it back by, the newest last.
    private var pastCall: [Float] = []
    private var trialFrame = [Float](repeating: 0, count: frameSize)

    init(tuning: EchoTuning = EchoTuning()) {
        self.tuning = tuning
        mode = tuning.mode
        stage = SpeexStage(Self.setup(for: mode, reachSeconds: Self.reaches[0]))
    }

    /// The setup for `mode`: in manual, the call held back to just before the echo as late as set; otherwise not.
    static func setup(for mode: EchoTuning.Mode, reachSeconds: Double) -> EchoSetup {
        guard case .manual(let lateSeconds) = mode else { return EchoSetup(heldBack: 0, reachSeconds: reachSeconds) }
        return EchoSetup(heldBack: heldBack(forEchoLate: Int(lateSeconds * sampleRate)), reachSeconds: reachSeconds)
    }

    /// How many samples to hold the call back for an echo `late` samples late.
    static func heldBack(forEchoLate late: Int) -> Int {
        max(late - leadFrames * frameSize, 0)
    }

    /// Adapts to the audio captured before the recording starts (the pre-roll), discarding the output, so the recording
    /// starts with both stages settled:
    ///
    /// 1. The noise suppressor learns the background from the last `baselineSeconds`, ambient sound captured while the
    ///    user waits to be told the recording started (so it should hold no speech).
    /// 2. Both stages then process the whole pre-roll once, in order, so the echo canceller has been adapting since the
    ///    captures started and the pre-roll flows straight into the recording.
    ///
    /// Both inputs must be the same length and aligned in time, and end where the recording starts.
    func warmUp(microphone: [Float], speaker: [Float]) {
        let wholeFrames = microphone.count / Self.frameSize * Self.frameSize
        let microphone = Array(microphone.suffix(wholeFrames))
        let speaker = Array(speaker.suffix(wholeFrames))
        stage.warmUpNoiseSuppressor(
            microphone: Array(microphone.suffix(Self.baselineFrames)),
            call: Array(speaker.suffix(Self.baselineFrames))
        )
        _ = cancel(microphone: microphone, speaker: speaker)
    }

    /// Both inputs must be the same length, a multiple of `frameSize`, and aligned in time.
    func cancel(microphone: [Float], speaker: [Float]) -> [Float] {
        follow(tuning.mode)
        var cleaned = [Float](repeating: 0, count: microphone.count)
        for frameStart in stride(from: 0, to: microphone.count, by: Self.frameSize) {
            let frame = frameStart..<(frameStart + Self.frameSize)
            remember(speaker[frame])
            let echoLeft = stage.cancel(
                microphone[frame],
                call: heldBack(as: stage.setup),
                into: &cleaned,
                at: frameStart
            )
            let tried = trial.map { trial in
                trial.stage.cancel(microphone[frame], call: heldBack(as: trial.stage.setup), into: &trialFrame, at: 0)
            }
            traces.add(
                call: EchoMeasure.loudness(of: speaker[frame]),
                heard: EchoMeasure.loudness(of: microphone[frame]),
                cleaned: EchoMeasure.loudness(of: cleaned[frame]),
                echoLeft: (echoLeft, tried)
            )
            framesSinceLooking += 1
            if framesSinceLooking >= Int(Self.lookSeconds / Self.frameSeconds) {
                framesSinceLooking = 0
                look()
            }
        }
        report(frames: microphone.count / Self.frameSize)
        return cleaned
    }

    /// Goes by `newMode` when it changed: a lateness set by hand holds the call back at once, and ends any trial.
    private func follow(_ newMode: EchoTuning.Mode) {
        guard newMode != mode else { return }
        mode = newMode
        guard case .manual = newMode else { return }
        trial = nil
        let wanted = Self.setup(for: newMode, reachSeconds: stage.setup.reachSeconds)
        guard wanted != stage.setup else { return }
        stage.restart(as: wanted)
        Log.recording.info(
            "echo: holding the call back \(wanted.heldBackSeconds, format: .fixed(precision: 2)) s, as set"
        )
    }

    private func remember(_ call: ArraySlice<Float>) {
        pastCall.append(contentsOf: call)
        let kept = Int(sampleRate * Self.longestLateSeconds) + Self.frameSize
        // Dropped in batches, so each frame does not move the whole history.
        if pastCall.count > 2 * kept { pastCall.removeFirst(pastCall.count - kept) }
    }

    /// The call's last frame, held back as `setup` says: silence where there is none from that far back.
    private func heldBack(as setup: EchoSetup) -> ArraySlice<Float> {
        let end = pastCall.count - setup.heldBack
        guard end >= Self.frameSize else { return ArraySlice(repeating: 0, count: Self.frameSize) }
        return pastCall[(end - Self.frameSize)..<end]
    }

    /// Tells `tuning` how loud each was over the last `frames`, and how it is doing.
    private func report(frames: Int) {
        var news = EchoTuning.Readings(frameSeconds: Self.frameSeconds, setup: stage.setup, updated: .now)
        news.call = Array(traces.call.suffix(frames))
        news.heard = Array(traces.heard.suffix(frames))
        news.cleaned = Array(traces.cleaned.suffix(frames))
        news.trying = trial?.stage.setup
        news.score = found?.score
        if let found, found.score?.isHeard == true { news.echoLateSeconds = Double(found.late) * Self.frameSeconds }
        tuning.report(news)
    }
}

/// Each frame's loudness, in dB, the newest last: the call, the microphone as heard and as cleaned, and once the
/// echo canceller of the setup in use, and of the setup tried, NaN outside a trial, took out what it predicts from the
/// call (`SpeexStage.cancel`); at least the last `kept` frames of each.
struct EchoTraces {
    let kept: Int
    private(set) var call: [Float] = []
    private(set) var heard: [Float] = []
    private(set) var cleaned: [Float] = []
    private(set) var echoLeft: [Float] = []
    private(set) var tried: [Float] = []
    /// How many frames there have been in all.
    private(set) var frames = 0

    var count: Int { call.count }

    mutating func add(call: Float, heard: Float, cleaned: Float, echoLeft: (inUse: Float, tried: Float?)) {
        self.call.append(call)
        self.heard.append(heard)
        self.cleaned.append(cleaned)
        self.echoLeft.append(echoLeft.inUse)
        tried.append(echoLeft.tried ?? .nan)
        frames += 1
        // Dropped in batches, so each frame does not move the whole history.
        guard self.call.count > 2 * kept else { return }
        let extra = self.call.count - kept
        self.call.removeFirst(extra)
        self.heard.removeFirst(extra)
        self.cleaned.removeFirst(extra)
        self.echoLeft.removeFirst(extra)
        tried.removeFirst(extra)
    }
}
