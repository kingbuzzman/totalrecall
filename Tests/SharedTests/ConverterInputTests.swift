import AVFAudio
import Testing

@testable import Shared

/// Audio converted a chunk at a time, through a buffer the caller reuses, as the transcriber and the voice identifier
/// do, comes out as the whole of it converted at once would: resampling down holds back the end of each chunk, which
/// was read from the caller's buffer after the next chunk was written over it.
struct ConverterInputTests {
    private static let source = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!

    @Test(arguments: [
        AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!,
        AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!,
        AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!,
    ])
    func convertsChunksThroughAReusedBufferAsTheWholeAtOnce(to target: AVAudioFormat) throws {
        let audio = voice(seconds: 3)

        let whole = try convert(audio, to: target, chunk: audio.count)
        let chunked = try convert(audio, to: target, chunk: 4_800)

        #expect(chunked.count > whole.count * 9 / 10)
        #expect(zip(chunked, whole).allSatisfy { $0 == $1 })
    }

    /// Converts `audio` `chunk` frames at a time, writing each into the same buffer, as the callers do; the samples out.
    private func convert(_ audio: [Float], to target: AVAudioFormat, chunk: Int) throws -> [Float] {
        let converter = try #require(AVAudioConverter(from: Self.source, to: target))
        let input = ConverterInput()
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: Self.source, frameCapacity: AVAudioFrameCount(chunk)))
        var out: [Float] = []
        for start in stride(from: 0, to: audio.count, by: chunk) {
            let count = min(chunk, audio.count - start)
            buffer.frameLength = AVAudioFrameCount(count)
            audio.withUnsafeBufferPointer {
                buffer.floatChannelData![0].update(from: $0.baseAddress! + start, count: count)
            }
            let capacity = AVAudioFrameCount(Double(count) * target.sampleRate / Self.source.sampleRate) + 64
            let output = try #require(AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity))
            #expect(input.convert(buffer, with: converter, into: output) == nil)
            if let floats = output.floatChannelData {
                out += UnsafeBufferPointer(start: floats[0], count: Int(output.frameLength))
            } else if let integers = output.int16ChannelData {
                out += UnsafeBufferPointer(start: integers[0], count: Int(output.frameLength)).map {
                    Float($0) / 32_768
                }
            }
        }
        return out
    }

    /// A voice-like buzz, its pitch and loudness wandering, at 48 kHz.
    private func voice(seconds: Double) -> [Float] {
        var phase = 0.0
        return (0..<Int(48_000 * seconds)).map { index in
            let time = Double(index) / 48_000
            phase += 2 * .pi * (150 + 30 * sin(2 * .pi * 0.7 * time)) / 48_000
            let level = 0.3 * (0.6 + 0.4 * sin(2 * .pi * 2.3 * time))
            return Float(level * (sin(phase) + 0.5 * sin(2 * phase) + 0.3 * sin(3 * phase)))
        }
    }
}
