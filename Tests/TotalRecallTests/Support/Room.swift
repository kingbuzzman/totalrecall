import Accelerate
import Testing

@testable import TotalRecall

/// A room the call plays into, as the microphone hears it: the speakers `lateSeconds` late and `level` dB down, then a
/// reflection every millisecond, fading by 60 dB over `reverbSeconds`, as a small dry room or a large bare one does.
struct Room: CustomTestStringConvertible, Sendable {
    let lateSeconds: Double
    let reverbSeconds: Double
    let level: Float

    var testDescription: String {
        "speakers \(lateSeconds) s late, \(reverbSeconds) s of reverb, \(level) dB"
    }

    /// What the microphone hears of `call` in the room.
    func echo(of call: [Float]) -> [Float] {
        var heard = [Float](repeating: 0, count: call.count)
        var noise = Noise(seed: 11)
        let gain = pow(10, level / 20)
        let late = Int(lateSeconds * sampleRate)
        let spacing = Int(sampleRate / 1_000)
        add(call, late: late, weight: gain, into: &heard)
        for reflection in 1...max(Int(reverbSeconds * 1_000), 1) {
            let fading = pow(10, -3 * Float(reflection) / Float(reverbSeconds * 1_000))
            let sign: Float = noise.samples(1, amplitude: 1)[0] < 0 ? -1 : 1
            add(call, late: late + reflection * spacing, weight: sign * gain * 0.5 * fading, into: &heard)
        }
        return heard
    }

    private func add(_ call: [Float], late: Int, weight: Float, into heard: inout [Float]) {
        guard late < call.count else { return }
        var weight = weight
        heard.withUnsafeMutableBufferPointer { heard in
            call.withUnsafeBufferPointer { call in
                vDSP_vsma(
                    call.baseAddress!,
                    1,
                    &weight,
                    heard.baseAddress! + late,
                    1,
                    heard.baseAddress! + late,
                    1,
                    vDSP_Length(call.count - late)
                )
            }
        }
    }
}
