import Accelerate
import CSpeexDSP

/// One speexdsp acoustic echo canceller, with its residual echo and noise suppressor: given the call held back as its
/// `setup` says, it removes the call's echo from the microphone for the setup's reach after.
final class SpeexStage {
    /// Speex needs a power-of-two frame: with 480 (10 ms) its filter diverges and resets every few seconds, cancelling
    /// almost nothing; 1024 (21 ms) converges within about 3 s.
    static let frameSize = 1024
    /// Speex's noise suppressor needs about 2 s of a microphone's background hiss to learn it, and lets the hiss through
    /// until then; without a warm-up, every recording starts with hiss that fades out over those seconds.
    private static let warmUpFrames = Int(sampleRate * 2.0) / frameSize

    private(set) var setup: EchoSetup
    private var echoState: OpaquePointer
    private let preprocessState: OpaquePointer
    private var microphoneFrame = [Int16](repeating: 0, count: frameSize)
    private var speakerFrame = [Int16](repeating: 0, count: frameSize)
    private var cleanedFrame = [Int16](repeating: 0, count: frameSize)
    /// Scratch space for converting a frame to 16-bit.
    private var scaledFrame = [Float](repeating: 0, count: frameSize)
    private var hasHeardMicrophone: Bool

    /// With `hasHeardMicrophone`, for a microphone already heard, its frames all go through the noise suppressor.
    init(_ setup: EchoSetup, hasHeardMicrophone: Bool = false) {
        self.setup = setup
        self.hasHeardMicrophone = hasHeardMicrophone
        echoState = Self.makeEchoState(reachSeconds: setup.reachSeconds)
        preprocessState = speex_preprocess_state_init(Int32(Self.frameSize), Int32(sampleRate))
        attachEchoState(echoState)
    }

    deinit {
        speex_preprocess_state_destroy(preprocessState)
        speex_echo_state_destroy(echoState)
    }

    /// Takes the call as `setup` says from now on, starting the echo canceller over, as what it learned was for the
    /// old one; the noise suppressor goes on as it was.
    func restart(as setup: EchoSetup) {
        let old = echoState
        echoState = Self.makeEchoState(reachSeconds: setup.reachSeconds)
        attachEchoState(echoState)
        speex_echo_state_destroy(old)
        self.setup = setup
    }

    /// Cleans one frame of `microphone`, given the call held back as `setup` says, into `cleaned` at `offset`. Silence
    /// before the microphone's first sound (a microphone that started after the recording) skips the noise suppressor,
    /// which would learn that the background is silent and undo the warm-up; that frame of `cleaned` is left as it is.
    ///
    /// Returns how loud, in dB, the frame is once the echo canceller took out what it predicts from the call, before
    /// the suppressor: what tells how much of the echo it removes, as it can take out nothing else, where the
    /// suppressor also turns down whatever plays while the call does.
    @discardableResult
    func cancel(
        _ microphone: ArraySlice<Float>,
        call: ArraySlice<Float>,
        into cleaned: inout [Float],
        at offset: Int
    ) -> Float {
        cancelEcho(microphone, call, using: echoState)
        let linearLoudness = loudness(of: cleanedFrame)
        if !hasHeardMicrophone && vDSP.maximumMagnitude(microphone) == 0 { return linearLoudness }
        hasHeardMicrophone = true
        speex_preprocess_run(preprocessState, &cleanedFrame)
        // A plain loop rather than vDSP_vsdiv, which is not correctly rounded; the compiler vectorizes it.
        cleaned.withUnsafeMutableBufferPointer { cleaned in
            for index in 0..<Self.frameSize {
                cleaned[offset + index] = Float(cleanedFrame[index]) / Float(Int16.max)
            }
        }
        return linearLoudness
    }

    /// A 16-bit frame's loudness, in dB of full scale.
    private func loudness(of frame: [Int16]) -> Float {
        vDSP.convertElements(of: frame, to: &scaledFrame)
        return EchoMeasure.loudness(of: scaledFrame[...]) - 20 * log10(Float(Int16.max))
    }

    /// Teaches the noise suppressor the background from `microphone`'s audible frames, repeated as needed, through a
    /// throwaway echo canceller: the real one must see every frame exactly once and in order, as repeated or skipped
    /// frames can lock its filter onto the wrong delay. Both are whole frames, aligned in time.
    func warmUpNoiseSuppressor(microphone: [Float], call: [Float]) {
        let frameStarts = stride(from: 0, to: microphone.count - Self.frameSize + 1, by: Self.frameSize)
            .filter { vDSP.maximumMagnitude(microphone[$0..<($0 + Self.frameSize)]) != 0 }
        guard !frameStarts.isEmpty else { return }
        let warmUpEchoState = Self.makeEchoState(reachSeconds: setup.reachSeconds)
        attachEchoState(warmUpEchoState)
        defer {
            attachEchoState(echoState)
            speex_echo_state_destroy(warmUpEchoState)
        }
        for index in 0..<Self.warmUpFrames {
            let frame =
                frameStarts[index % frameStarts.count]..<(frameStarts[index % frameStarts.count] + Self.frameSize)
            cancelEcho(microphone[frame], call[frame], using: warmUpEchoState)
            speex_preprocess_run(preprocessState, &cleanedFrame)
        }
    }

    /// Removes the call's echo from one microphone frame, leaving the result in `cleanedFrame`.
    private func cancelEcho(_ microphone: ArraySlice<Float>, _ call: ArraySlice<Float>, using state: OpaquePointer) {
        pcm16(microphone, into: &microphoneFrame)
        pcm16(call, into: &speakerFrame)
        speex_echo_cancellation(state, microphoneFrame, speakerFrame, &cleanedFrame)
    }

    /// The noise suppressor also removes the residual echo that this echo canceller reports.
    private func attachEchoState(_ state: OpaquePointer) {
        speex_preprocess_ctl(preprocessState, SPEEX_PREPROCESS_SET_ECHO_STATE, UnsafeMutableRawPointer(state))
    }

    private static func makeEchoState(reachSeconds: Double) -> OpaquePointer {
        let state: OpaquePointer = speex_echo_state_init(Int32(frameSize), Int32(sampleRate * reachSeconds))
        var rate = Int32(sampleRate)
        speex_echo_ctl(state, SPEEX_ECHO_SET_SAMPLING_RATE, &rate)
        return state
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
