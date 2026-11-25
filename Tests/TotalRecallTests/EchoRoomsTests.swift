import Testing

@testable import TotalRecall

/// The echo canceller tuning itself to rooms it was not told about, from a small dry one to a large bare one, with
/// speakers on the desk or far down a chain: every one ends up with its echo gone and your voice kept.
struct EchoRoomsTests {
    static let rooms = [
        Room(lateSeconds: 0.02, reverbSeconds: 0.15, level: -20),
        Room(lateSeconds: 0.03, reverbSeconds: 0.5, level: -20),
        Room(lateSeconds: 0.25, reverbSeconds: 0.2, level: -25),
        Room(lateSeconds: 0.9, reverbSeconds: 0.2, level: -30),
        Room(lateSeconds: 2.0, reverbSeconds: 0.15, level: -25),
        Room(lateSeconds: 0.4, reverbSeconds: 0.4, level: -40),
    ]
    private static let length = Int(sampleRate * 60) / EchoCanceller.frameSize * EchoCanceller.frameSize
    /// The last seconds, by when it has tuned itself.
    private static let tuned = length - Int(sampleRate * 8)

    @Test(arguments: rooms)
    func removesTheEcho(in room: Room) {
        var noise = Noise(seed: 21)
        let call = noise.speech(Self.length, amplitude: 0.3)
        let microphone = zip(room.echo(of: call), noise.samples(Self.length, amplitude: 0.0003)).map { $0 + $1 }

        let cleaned = Self.cancel(microphone: microphone, call: call).cleaned

        #expect(rmsDecibels(microphone[Self.tuned...]) - rmsDecibels(cleaned[Self.tuned...]) > 30)
    }

    @Test(arguments: rooms)
    func keepsYourVoice(in room: Room) {
        var noise = Noise(seed: 21)
        let call = noise.speech(Self.length, amplitude: 0.3)
        let voice = noise.speech(Self.length, amplitude: 0.05)
        let echo = room.echo(of: call)
        let microphone = (0..<Self.length).map { echo[$0] + voice[$0] }

        let cleaned = Self.cancel(microphone: microphone, call: call).cleaned

        let frame = Int(sampleRate * 0.05)
        let kept = stride(from: Self.tuned, to: Self.length - frame, by: frame).compactMap { start in
            let range = start..<(start + frame)
            let alone = rmsDecibels(voice[range]) > -45 && rmsDecibels(echo[range]) < rmsDecibels(voice[range]) - 10
            return alone ? rmsDecibels(cleaned[range]) - rmsDecibels(voice[range]) : nil
        }
        #expect(kept.count > 10)
        #expect(kept.sorted()[kept.count / 2] > -1)
    }

    @Test func followsSpeakersThatChangeDuringTheCall() {
        let length = Int(sampleRate * 90) / EchoCanceller.frameSize * EchoCanceller.frameSize
        var noise = Noise(seed: 22)
        let call = noise.speech(length, amplitude: 0.3)
        let desk = Room(lateSeconds: 0.06, reverbSeconds: 0.15, level: -20).echo(of: call)
        let farAway = Room(lateSeconds: 0.9, reverbSeconds: 0.2, level: -25).echo(of: call)
        let microphone = (0..<length).map { $0 < length / 2 ? desk[$0] : farAway[$0] }

        let (cleaned, canceller) = Self.cancel(microphone: microphone, call: call)

        let last = length - Int(sampleRate * 8)
        #expect(rmsDecibels(microphone[last...]) - rmsDecibels(cleaned[last...]) > 30)
        #expect(abs(canceller.stage.setup.heldBackSeconds - 0.9) < 0.1)
    }

    @Test func leavesAMicrophoneWithoutEchoAsItIs() {
        var noise = Noise(seed: 23)
        let call = noise.speech(Self.length, amplitude: 0.3)
        let voice = noise.speech(Self.length, amplitude: 0.05)

        let (cleaned, canceller) = Self.cancel(microphone: voice, call: call)

        #expect(canceller.stage.setup == EchoCanceller.setup(for: .automatic, reachSeconds: EchoCanceller.reaches[0]))
        #expect(abs(rmsDecibels(voice[Self.tuned...]) - rmsDecibels(cleaned[Self.tuned...])) < 1)
        #expect(canceller.found?.score?.isHeard == false)
    }

    @Test func holdsTheCallBackAsSetByHandAndTriesNothingElse() {
        var noise = Noise(seed: 24)
        let call = noise.speech(Self.length, amplitude: 0.3)
        let microphone = Room(lateSeconds: 0.9, reverbSeconds: 0.2, level: -30).echo(of: call)
        let tuning = EchoTuning(mode: .manual(lateSeconds: 0))

        let (wrong, canceller) = Self.cancel(microphone: microphone, call: call, tuning: tuning)
        tuning.mode = .manual(lateSeconds: 0.9)
        let (right, _) = Self.cancel(microphone: microphone, call: call, with: canceller)

        let quarter = Self.length / 4
        #expect(rmsDecibels(microphone[Self.tuned...]) - rmsDecibels(wrong[Self.tuned...]) < 10)
        #expect(rmsDecibels(microphone[quarter...]) - rmsDecibels(right[quarter...]) > 30)
        #expect(canceller.stage.setup.heldBack == EchoCanceller.heldBack(forEchoLate: Int(0.9 * sampleRate)))
        #expect(canceller.trial == nil)
    }

    @Test func reportsWhatItHearsAndDoes() {
        var noise = Noise(seed: 25)
        let call = noise.speech(Self.length, amplitude: 0.3)
        let microphone = Room(lateSeconds: 0.9, reverbSeconds: 0.2, level: -30).echo(of: call)
        let tuning = EchoTuning()
        let canceller = EchoCanceller(tuning: tuning)

        _ = Self.cancel(microphone: microphone, call: call, with: canceller)

        let readings = tuning.readings
        let frames = Int(EchoTuning.Readings.seconds / EchoCanceller.frameSeconds)
        #expect(readings?.call.count == frames)
        #expect(readings?.heard.count == frames)
        #expect(readings?.cleaned.count == frames)
        #expect(readings?.setup == canceller.stage.setup)
        #expect(abs((readings?.echoLateSeconds ?? 0) - 0.9) < 0.05)
        #expect((readings?.score?.removed ?? 0) > 20)
    }

    private static func cancel(
        microphone: [Float],
        call: [Float],
        tuning: EchoTuning = EchoTuning()
    ) -> (cleaned: [Float], canceller: EchoCanceller) {
        cancel(microphone: microphone, call: call, with: EchoCanceller(tuning: tuning))
    }

    /// Cancels in chunks of a quarter second, as a recording does.
    private static func cancel(
        microphone: [Float],
        call: [Float],
        with canceller: EchoCanceller
    ) -> (cleaned: [Float], canceller: EchoCanceller) {
        var cleaned: [Float] = []
        let chunk = EchoCanceller.frameSize * 12
        for start in stride(from: 0, to: microphone.count, by: chunk) {
            let end = min(start + chunk, microphone.count)
            cleaned += canceller.cancel(microphone: Array(microphone[start..<end]), speaker: Array(call[start..<end]))
        }
        return (cleaned, canceller)
    }
}
