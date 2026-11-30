import AVFoundation
import AudioToolbox
import Testing

@testable import TotalRecall

struct RecordingSoftwareTests {
    @Test(arguments: ["caf", "m4a", "mp4"])
    func writesWhatRecordedTheFileLeavingItsAudioAsItWas(fileExtension: String) async throws {
        try await withTemporaryDirectory { directory in
            let url = directory.appending(path: "out.\(fileExtension)")
            try writeTone(to: url)
            let audio = try samples(of: url)

            try await offThePool { writeSoftware("TotalRecall 1.2.3", into: url) }

            #expect(encodingApplication(of: url) == "TotalRecall 1.2.3")
            #expect(try samples(of: url) == audio)
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [url.lastPathComponent])
        }
    }

    @Test(arguments: ["wav", "aiff", "flac"])
    func leavesTheFormatsMacOSCannotWriteItIntoAsTheyAre(fileExtension: String) throws {
        try withTemporaryDirectory { directory in
            let url = directory.appending(path: "out.\(fileExtension)")
            try writeTone(to: url)
            let file = try Data(contentsOf: url)

            writeSoftware("TotalRecall 1.2.3", into: url)

            #expect(try Data(contentsOf: url) == file)
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [url.lastPathComponent])
        }
    }

    @Test(arguments: ["caf", "m4a"])
    func savingARecordingWritesWhatRecordedItAndTheRawAudio(fileExtension: String) async throws {
        try await withTemporaryDirectory { directory in
            let output = OutputFile(
                path: directory.appending(path: "out.\(fileExtension)").path,
                environment: ["TOTALRECALL_RAW": "1"]
            )
            try writeTone(to: output.partialURL)
            try writeTone(to: try #require(output.rawURL))

            try await offThePool { try output.save(software: "TotalRecall 1.2.3") }

            #expect(encodingApplication(of: output.url) == "TotalRecall 1.2.3")
            #expect(encodingApplication(of: try #require(output.rawURL)) == "TotalRecall 1.2.3")
        }
    }

    @Test func savingARecordingFoundAfterACrashWritesNothing() throws {
        try withTemporaryDirectory { directory in
            let output = OutputFile(path: directory.appending(path: "out.m4a").path)
            try writeTone(to: output.partialURL)

            try output.save()

            #expect(encodingApplication(of: output.url) == nil)
        }
    }

    @Test(.enabled(if: FFmpeg.isInstalled, "needs ffmpeg"))
    func ffmpegWritesWhatRecordedTheFormatsItEncodes() throws {
        try withTemporaryDirectory { directory in
            let converted = OutputFile(path: directory.appending(path: "converted.mp3").path)
            try writeTone(to: converted.partialURL)
            let encoded = OutputFile(path: directory.appending(path: "encoded.mp3").path)
            try writeTone(to: encoded.partialURL)
            let encoder = try #require(LiveEncoder.start(for: encoded))
            let tone = sine(frequency: 440, count: 4_800)
            encoder.append(left: tone, right: tone, count: tone.count)

            try converted.save(software: "TotalRecall 1.2.3")
            try encoded.save(encoded: try encoder.finish())

            #expect(encodingApplication(of: converted.url) == "TotalRecall 1.2.3")
            #expect(encodingApplication(of: encoded.url) == recordingSoftware)
        }
    }

    private func writeTone(to url: URL) throws {
        let settings = nativeSettings(forExtension: url.pathExtension) ?? pcmSettings(bigEndian: false)
        let sink = try AudioFileSink(url: url, settings: settings)
        let tone = sine(frequency: 440, count: 4_800)
        try sink.write(left: tone, right: tone, count: tone.count)
        sink.close()
    }

    /// Every sample of the file at `url`, decoded, channel after channel.
    private func samples(of url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        )
        try file.read(into: buffer)
        let channels = UnsafeBufferPointer(start: buffer.floatChannelData, count: Int(buffer.format.channelCount))
        return channels.flatMap { Array(UnsafeBufferPointer(start: $0, count: Int(buffer.frameLength))) }
    }

    /// What macOS reads as the file's encoding application, if anything.
    private func encodingApplication(of url: URL) -> String? {
        var file: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let file else { return nil }
        defer { AudioFileClose(file) }
        var info: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<CFDictionary>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyInfoDictionary, &size, &info) == noErr else { return nil }
        let dictionary = info?.takeRetainedValue() as? [String: Any]
        return dictionary?[kAFInfoDictionary_EncodingApplication] as? String
    }
}
