import Accelerate
import CSpeexDSP

/// Removes the system audio that the microphone picks up from the speakers, using the captured system audio as the
/// echo reference (speexdsp acoustic echo canceller plus residual echo and noise suppression).
///
/// The canceller reaches `echoTailSeconds` back. An echo later than that, as `EchoDelay` finds it, gets the system
/// audio held back until it is `leadFrames` frames ahead of the echo, which leaves the rest of the reach for the room.
final class EchoCanceller {
    // Speex needs a power-of-two frame: with 480 (10 ms) its filter diverges and resets every few seconds, cancelling
    // almost nothing; 1024 (21 ms) converges within about 3 s.
    static let frameSize = 1024
    private static let echoTailSeconds = 0.12
    /// How many frames ahead of the echo the system audio is held back to, and how many it may be, up to
    /// `furthestFrames`, before being held back again: the echo's loud start and some of the room after it are then
    /// within the canceller's reach.
    private static let leadFrames = 2
    private static let furthestFrames = 4
    /// Ambient sound captured before the recording starts, which the noise suppressor learns the background from.
    static let baselineSeconds = 1.0
    private static let baselineFrames = Int(sampleRate * baselineSeconds) / frameSize * frameSize
    /// Speex's noise suppressor needs about 2 s of a microphone's background hiss to learn it, and lets the hiss through
    /// until then; without a warm-up, every recording starts with hiss that fades out over those seconds.
    private static let warmUpFrames = Int(sampleRate * 2.0) / frameSize

    private let echoState: OpaquePointer
    private let preprocessState: OpaquePointer
    private var microphoneFrame = [Int16](repeating: 0, count: frameSize)
    private var speakerFrame = [Int16](repeating: 0, count: frameSize)
    private var cleanedFrame = [Int16](repeating: 0, count: frameSize)
    /// Scratch space for converting a frame to 16-bit.
    private var scaledFrame = [Float](repeating: 0, count: frameSize)
    private var hasHeardMicrophone = false
    private var echoDelay = EchoDelay(frameSeconds: Double(frameSize) / sampleRate)
    /// How many samples the system audio is held back before the canceller takes it, and its last
    /// `EchoDelay.longestSeconds` to hold it back by, the newest last.
    private var speakerDelay = 0
    private var pastSpeaker: [Float] = []

    init() {
        echoState = Self.makeEchoState()
        preprocessState = speex_preprocess_state_init(Int32(Self.frameSize), Int32(sampleRate))
        attachEchoState(echoState)
    }

    deinit {
        speex_preprocess_state_destroy(preprocessState)
        speex_echo_state_destroy(echoState)
    }

    /// Adapts to the audio captured before the recording starts (the pre-roll), discarding the output, so the recording
    /// starts with both stages settled:
    ///
    /// 1. The noise suppressor learns the background from the last `baselineSeconds`, ambient sound captured while the
    ///    user waits to be told the recording started (so it should hold no speech). It processes their audible frames,
    ///    repeated as needed, through a throwaway echo canceller: the real one must see every frame exactly once and in
    ///    order, as repeated or skipped frames can lock its filter onto the wrong delay.
    /// 2. Both stages then process the whole pre-roll once, in order, so the real echo canceller has been adapting
    ///    since the captures started and the pre-roll flows straight into the recording.
    ///
    /// Both inputs must be the same length and aligned in time, and end where the recording starts.
    func warmUp(microphone: [Float], speaker: [Float]) {
        let wholeFrames = microphone.count / Self.frameSize * Self.frameSize
        let microphone = Array(microphone.suffix(wholeFrames))
        let speaker = Array(speaker.suffix(wholeFrames))
        warmUpNoiseSuppressor(
            microphone: Array(microphone.suffix(Self.baselineFrames)),
            speaker: Array(speaker.suffix(Self.baselineFrames))
        )
        _ = cancel(microphone: microphone, speaker: speaker)
    }

    private func warmUpNoiseSuppressor(microphone: [Float], speaker: [Float]) {
        let frameStarts = stride(from: 0, to: microphone.count - Self.frameSize + 1, by: Self.frameSize)
            .filter { !isSilent(microphone, frameAt: $0) }
        guard !frameStarts.isEmpty else { return }
        let warmUpEchoState = Self.makeEchoState()
        attachEchoState(warmUpEchoState)
        defer {
            attachEchoState(echoState)
            speex_echo_state_destroy(warmUpEchoState)
        }
        for index in 0..<Self.warmUpFrames {
            let frameStart = frameStarts[index % frameStarts.count]
            let frame = speaker[frameStart..<(frameStart + Self.frameSize)]
            cancelEcho(microphone, frame, frameAt: frameStart, using: warmUpEchoState)
            speex_preprocess_run(preprocessState, &cleanedFrame)
        }
    }

    /// Both inputs must be the same length, a multiple of `frameSize`, and aligned in time.
    func cancel(microphone: [Float], speaker: [Float]) -> [Float] {
        var cleaned = [Float](repeating: 0, count: microphone.count)
        for frameStart in stride(from: 0, to: microphone.count, by: Self.frameSize) {
            let frame = frameStart..<(frameStart + Self.frameSize)
            if let late = echoDelay.add(microphone: microphone[frame], speaker: speaker[frame]) {
                follow(echoFramesLate: late)
            }
            cancelEcho(microphone, heldBack(speaker[frame]), frameAt: frameStart, using: echoState)
            // Silence before the microphone's first sound (a microphone that started after the recording) skips the
            // noise suppressor, which would learn that the background is silent and undo the warm-up. That frame of
            // `cleaned` stays silent.
            if !hasHeardMicrophone && isSilent(microphone, frameAt: frameStart) { continue }
            hasHeardMicrophone = true
            speex_preprocess_run(preprocessState, &cleanedFrame)
            // A plain loop rather than vDSP_vsdiv, which is not correctly rounded; the compiler vectorizes it.
            cleaned.withUnsafeMutableBufferPointer { cleaned in
                for offset in 0..<Self.frameSize {
                    cleaned[frameStart + offset] = Float(cleanedFrame[offset]) / Float(Int16.max)
                }
            }
        }
        return cleaned
    }

    /// Holds the system audio back further, or less, for an echo `late` frames after it, unless it is held back about
    /// right already. The canceller starts over: what it learned was for the old delay.
    private func follow(echoFramesLate late: Int) {
        let framesAhead = late - speakerDelay / Self.frameSize
        let wanted = max(late - Self.leadFrames, 0) * Self.frameSize
        guard wanted != speakerDelay, !(1...Self.furthestFrames).contains(framesAhead) else { return }
        speakerDelay = wanted
        speex_echo_state_reset(echoState)
    }

    /// The system audio `speakerDelay` samples before `frame`, silence where there is none from that far back.
    private func heldBack(_ frame: ArraySlice<Float>) -> ArraySlice<Float> {
        pastSpeaker.append(contentsOf: frame)
        let kept = Int(sampleRate * EchoDelay.longestSeconds) + Self.frameSize
        // Dropped in batches, so each frame does not move the whole history.
        if pastSpeaker.count > 2 * kept { pastSpeaker.removeFirst(pastSpeaker.count - kept) }
        let end = pastSpeaker.count - speakerDelay
        guard end >= Self.frameSize else { return ArraySlice(repeating: 0, count: Self.frameSize) }
        return pastSpeaker[(end - Self.frameSize)..<end]
    }

    /// Removes the speaker signal's echo from one microphone frame, leaving the result in `cleanedFrame`.
    private func cancelEcho(
        _ microphone: [Float],
        _ speaker: ArraySlice<Float>,
        frameAt frameStart: Int,
        using state: OpaquePointer
    ) {
        pcm16(microphone[frameStart..<(frameStart + Self.frameSize)], into: &microphoneFrame)
        pcm16(speaker, into: &speakerFrame)
        speex_echo_cancellation(state, microphoneFrame, speakerFrame, &cleanedFrame)
    }

    /// The noise suppressor also removes the residual echo that this echo canceller reports.
    private func attachEchoState(_ state: OpaquePointer) {
        speex_preprocess_ctl(preprocessState, SPEEX_PREPROCESS_SET_ECHO_STATE, UnsafeMutableRawPointer(state))
    }

    private static func makeEchoState() -> OpaquePointer {
        let state: OpaquePointer = speex_echo_state_init(Int32(frameSize), Int32(sampleRate * echoTailSeconds))
        var rate = Int32(sampleRate)
        speex_echo_ctl(state, SPEEX_ECHO_SET_SAMPLING_RATE, &rate)
        return state
    }

    private func isSilent(_ microphone: [Float], frameAt frameStart: Int) -> Bool {
        vDSP.maximumMagnitude(microphone[frameStart..<(frameStart + Self.frameSize)]) == 0
    }

    /// One frame, clipped and scaled to 16-bit, truncating toward zero.
    private func pcm16(_ samples: ArraySlice<Float>, into frame: inout [Int16]) {
        precondition(samples.count == Self.frameSize)
        var (low, high, fullScale): (Float, Float, Float) = (-1, 1, Float(Int16.max))
        let count = vDSP_Length(Self.frameSize)
        samples.withUnsafeBufferPointer { samples in
            vDSP_vclip(samples.baseAddress!, 1, &low, &high, &scaledFrame, 1, count)
        }
        vDSP_vsmul(scaledFrame, 1, &fullScale, &scaledFrame, 1, count)
        vDSP_vfix16(scaledFrame, 1, &frame, 1, count)
    }
}
