import AVFoundation
import Foundation
import Shared

/// Audio to transcribe, read in chunks of float samples, one array per channel.
protocol AudioSource {
    var sampleRate: Double { get }
    var channelCount: Int { get }
    /// The file it reads, if it reads one, to say where what is heard in it comes from.
    var file: URL? { get }
    /// Up to `maxFrames` frames, or nil at the end.
    func read(maxFrames: Int) throws -> [[Float]]?
}

/// Any audio file macOS can read (.m4a, .mp3, .wav, .caf, ...). Read by one task at a time.
final class FileAudioSource: AudioSource, @unchecked Sendable {
    private let audioFile: AVAudioFile
    /// Reused from one read to the next; each read copies what it read out of it.
    private var buffer: AVAudioPCMBuffer?

    var sampleRate: Double { audioFile.processingFormat.sampleRate }
    var channelCount: Int { Int(audioFile.processingFormat.channelCount) }
    var file: URL? { audioFile.url }

    init(url: URL) throws {
        audioFile = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func read(maxFrames: Int) throws -> [[Float]]? {
        guard audioFile.framePosition < audioFile.length else { return nil }
        if buffer?.frameCapacity != AVAudioFrameCount(maxFrames) {
            buffer = AVAudioPCMBuffer(
                pcmFormat: audioFile.processingFormat,
                frameCapacity: AVAudioFrameCount(maxFrames)
            )
        }
        let buffer = buffer!
        try audioFile.read(into: buffer)
        guard buffer.frameLength > 0 else { return nil }
        return (0..<channelCount).map { buffer.samples(channel: $0) }
    }
}

extension AudioSource {
    /// A stream, rather than a file: what is heard is said to come from the transcript instead.
    var file: URL? { nil }
}

/// A live WAV stream, such as `totalrecall -` on stdin.
extension WAVStreamReader: AudioSource {}
