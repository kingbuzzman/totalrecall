import AVFoundation
import Accelerate
package import Foundation
import Shared

/// Whose voice the lines of a finished transcript are in, from the recording beside it: each line's stretch of its
/// channel printed (`prints`), and one label's lines sorted by whether they sound like some marked as someone else
/// (`split`), for a label the identifier gave two people, who then go by one name all through the transcript.
package enum LineVoices {
    /// A line's stretch of the recording: its channel, 0 for yours, and when it starts and ends, in seconds.
    package struct Span: Equatable, Sendable {
        package let channel: Int
        package let start: Double
        package let end: Double

        package init(channel: Int, start: Double, end: Double) {
            self.channel = channel
            self.start = start
            self.end = end
        }
    }

    /// Stretches shorter than this are not printed: too little of a voice to tell it by.
    package static let shortestSpan = 1.0

    /// Each span's voice print, by the speaker model built in; nil for one too short to tell a voice by, or past the end
    /// of the recording. `progress` is told how many are done, now and then.
    package static func prints(
        of spans: [Span],
        in audio: URL,
        progress: @escaping @Sendable (Int) -> Void = { _ in }
    ) async throws -> [[Float]?] {
        try prints(of: spans, in: audio, by: try VoicePrinter(model: try await SpeakerModel.builtIn()), progress)
    }

    static func prints(
        of spans: [Span],
        in audio: URL,
        by printer: any VoicePrinting,
        _ progress: (Int) -> Void = { _ in }
    ) throws -> [[Float]?] {
        let file = try AVAudioFile(forReading: audio, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let resampler = try VoiceResampler(sampleRate: format.sampleRate)
        var prints: [[Float]?] = []
        for (index, span) in spans.enumerated() {
            try Task.checkCancellation()
            let start = AVAudioFramePosition(max(0, span.start) * format.sampleRate)
            let count = min(AVAudioFramePosition((span.end - span.start) * format.sampleRate), file.length - start)
            guard span.end - span.start >= shortestSpan, count > 0,
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
            else {
                prints.append(nil)
                continue
            }
            file.framePosition = start
            try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
            let channel = min(span.channel, Int(format.channelCount) - 1)
            let samples = resampler.resample(buffer.samples(channel: channel))
            let frames = printer.frames(of: samples[...])
            prints.append(
                Double(frames.count * VoicePrinter.hopLength) / VoicePrinter.sampleRate < shortestSpan
                    ? nil : try printer.voicePrint(of: frames)
            )
            if index % 20 == 19 { progress(index + 1) }
        }
        progress(spans.count)
        return prints
    }

    /// Which of a label's lines, `candidates`, are one of two people, by their prints, nil for those too short to have
    /// one, given some lines of each: `theirs`, of the one they might be, and `others`, of the one the label is. Each
    /// line goes to whichever of the two it sounds more like, each's voice the average of its lines, marked or found,
    /// again and again until no line changes sides. A line without a print goes with the lines around it, when both
    /// go the same way.
    ///
    /// Lines of both are needed: with those of only one, the other's voice has to be guessed from the rest, and one
    /// person's lines, which differ from one another nearly as much as two people's, then split in two all the same.
    /// Benchmarked on two real meetings, two people's lines taken for one, `fewestMarked` of each agreed with the
    /// identifier on 83-99% of the rest, over 12 pairs; one of each, as little as 24%.
    package static func split(theirs: [[Float]], others: [[Float]], candidates: [[Float]?]) -> [Bool] {
        let printed = candidates.indices.filter { candidates[$0] != nil }
        guard theirs.count >= fewestMarked, others.count >= fewestMarked, !printed.isEmpty else {
            return candidates.map { _ in false }
        }
        let lines = printed.map { candidates[$0]! }
        var voices = (average(theirs), average(others))
        var sides: [Bool]?
        for _ in 0..<50 {
            let next = lines.map { voiceDistance($0, voices.0) < voiceDistance($0, voices.1) }
            if next == sides { break }
            sides = next
            voices = (
                average(theirs + lines.indices.filter { next[$0] }.map { lines[$0] }),
                average(others + lines.indices.filter { !next[$0] }.map { lines[$0] })
            )
        }
        var isTheirs = [Bool](repeating: false, count: candidates.count)
        for (offset, index) in printed.enumerated() { isTheirs[index] = sides?[offset] ?? false }
        for index in candidates.indices where candidates[index] == nil {
            let before = printed.last { $0 < index }.map { isTheirs[$0] }
            let after = printed.first { $0 > index }.map { isTheirs[$0] }
            isTheirs[index] = (before ?? after ?? false) && (after ?? before ?? false)
        }
        return isTheirs
    }

    /// How many lines of each `split` needs to go by.
    package static let fewestMarked = 2

    private static func average(_ prints: [[Float]]) -> [Float] {
        var sum = [Float](repeating: 0, count: prints.first?.count ?? VoicePrinter.printLength)
        for print in prints where print.count == sum.count { vDSP.add(sum, print, result: &sum) }
        return vDSP.divide(sum, Float(max(prints.count, 1)))
    }
}
