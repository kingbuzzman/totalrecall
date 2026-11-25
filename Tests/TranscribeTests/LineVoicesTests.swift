import AVFoundation
import Foundation
import Testing

@testable import Transcribe

/// Sorting a finished transcript's lines by voice, with made-up voices: audio at a steady level of its own on each
/// channel, printed by the stand-in for the speaker model.
struct LineVoicesTests {
    @Test func printsEachLinesStretchOfItsChannel() throws {
        let rate = 48_000.0
        // Your channel is voice 1 throughout; the other, voice 2 for 6 s, then voice 3.
        let left = [Float](repeating: StandInSegmenter.level(1), count: Int(rate * 12))
        let right =
            [Float](repeating: StandInSegmenter.level(2), count: Int(rate * 6))
            + [Float](repeating: StandInSegmenter.level(3), count: Int(rate * 6))
        let url = try recording([left, right], rate: rate)
        let spans = [
            LineVoices.Span(channel: 1, start: 1, end: 4), LineVoices.Span(channel: 1, start: 7, end: 11),
            LineVoices.Span(channel: 0, start: 2, end: 5), LineVoices.Span(channel: 1, start: 5, end: 5.5),
            LineVoices.Span(channel: 1, start: 30, end: 33),
        ]

        let prints = try LineVoices.prints(of: spans, in: url, by: StandInPrinter())

        #expect(prints[0] == StandInPrinter.print(of: 2))
        #expect(prints[1] == StandInPrinter.print(of: 3))
        #expect(prints[2] == StandInPrinter.print(of: 1))
        // Too short to tell a voice by; past the end of the recording.
        #expect(prints[3] == nil)
        #expect(prints[4] == nil)
    }

    @Test func sortsALabelsLinesByWhichOfTwoTheySoundLike() {
        let (ada, grace) = ([direction(0), direction(1)].map(near), [direction(8), direction(9)].map(near))
        let lines: [[Float]?] = [ada[0], grace[1], nil, grace[0], ada[1], nil, ada[0], grace[1]]

        let split = LineVoices.split(theirs: ada, others: grace, candidates: lines)

        // A line too short to print goes with the lines around it when they agree, and stays when they don't.
        #expect(split == [true, false, false, false, true, true, true, false])
    }

    @Test func sortsNothingWithoutEnoughLinesOfEach() {
        let lines: [[Float]?] = [near(direction(0)), near(direction(8))]

        #expect(
            LineVoices.split(theirs: [direction(0)], others: [direction(8), direction(9)], candidates: lines)
                == [false, false]
        )
        #expect(
            LineVoices.split(theirs: [direction(0), direction(1)], others: [], candidates: lines) == [false, false]
        )
    }

    /// A print mostly along `print`, a little toward the last dimension, as every line sounds a little off.
    private func near(_ print: [Float]) -> [Float] {
        var off = print
        off[VoicePrinter.printLength - 1] = 0.3
        return off
    }

    /// A recording of `channels` at `rate`, as a CAF file.
    private func recording(_ channels: [[Float]], rate: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "line-voices-\(UUID()).caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels.count))!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(channels[0].count))!
        buffer.frameLength = buffer.frameCapacity
        for (index, samples) in channels.enumerated() {
            buffer.floatChannelData![index].update(from: samples, count: samples.count)
        }
        try file.write(from: buffer)
        return url
    }
}
