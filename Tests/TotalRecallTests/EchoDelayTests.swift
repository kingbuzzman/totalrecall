import Testing

@testable import TotalRecall

/// Finding how late the speakers reach the microphone, in frames of 10 ms.
struct EchoDelayTests {
    private static let frame = frameCount(milliseconds: 10)
    private static let length = Int(sampleRate * 20)

    @Test func findsHowLateTheMicrophoneHearsTheSpeakers() {
        var noise = Noise(seed: 4)
        let speaker = noise.speech(Self.length, amplitude: 0.3)
        let late = 91 * Self.frame
        let hiss = noise.samples(Self.length, amplitude: 0.001)
        let microphone = zip(silence(late) + speaker.dropLast(late), hiss).map { $0 / 8 + $1 }

        let found = Self.found(microphone: microphone, speaker: speaker)

        #expect(!found.isEmpty)
        #expect(Set(found) == [91])
    }

    @Test func findsNothingBetweenUnrelatedSounds() {
        var noise = Noise(seed: 5)
        let speaker = noise.speech(Self.length, amplitude: 0.3)
        let microphone = noise.speech(Self.length, amplitude: 0.3)

        #expect(Self.found(microphone: microphone, speaker: speaker).isEmpty)
    }

    @Test func findsNothingWhileTheMicrophoneIsSilent() {
        var noise = Noise(seed: 6)
        let speaker = noise.speech(Self.length, amplitude: 0.3)

        #expect(Self.found(microphone: silence(Self.length), speaker: speaker).isEmpty)
    }

    /// Every delay found, frame by frame.
    private static func found(microphone: [Float], speaker: [Float]) -> [Int] {
        var delay = EchoDelay(frameSeconds: 0.01)
        return stride(from: 0, to: microphone.count - frame + 1, by: frame).compactMap { start in
            delay.add(microphone: microphone[start..<(start + frame)], speaker: speaker[start..<(start + frame)])
        }
    }
}
