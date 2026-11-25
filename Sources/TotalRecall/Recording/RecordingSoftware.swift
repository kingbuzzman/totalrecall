import AVFoundation
import AudioToolbox
import Shared
import os

/// What records with this build, as written into the files it saves: "TotalRecall 0.7.0".
let recordingSoftware = "TotalRecall \(version)"

/// Writes `software` into the audio file at `url` as what recorded it, where its format has a place for it that macOS
/// can fill in without encoding the audio again: a .caf's info, or a .m4a's or .mp4's encoding tool, which macOS reads
/// back as each one's "encoding application". Any other file is left as it is, as is one this fails on: ffmpeg writes
/// it into the formats it encodes as it encodes them (`ffmpegArguments(software:)`), and macOS cannot into the others.
func writeSoftware(_ software: String, into url: URL) {
    switch url.pathExtension.lowercased() {
    case "caf": writeEncodingApplication(software, into: url)
    case "m4a": writeEncodingTool(software, into: url, as: .m4a)
    case "mp4": writeEncodingTool(software, into: url, as: .mp4)
    default: break
    }
}

/// ffmpeg's arguments to write `software` into the file it encodes as what encoded it: as `encoded_by`, which every
/// format it writes keeps, as it writes its own name over `encoder`.
func ffmpegArguments(software: String) -> [String] {
    ["-metadata", "encoded_by=\(software)"]
}

private func writeEncodingApplication(_ software: String, into url: URL) {
    var file: AudioFileID?
    guard AudioFileOpenURL(url as CFURL, .readWritePermission, 0, &file) == noErr, let file else { return }
    defer { AudioFileClose(file) }
    let info = [kAFInfoDictionary_EncodingApplication: software] as CFDictionary
    _ = withUnsafePointer(to: info) { info in
        AudioFileSetProperty(file, kAudioFilePropertyInfoDictionary, UInt32(MemoryLayout<CFDictionary>.size), info)
    }
}

/// Copies the audio as it is, packet for packet, into a new file with `software` as its encoding tool, then puts that
/// in place of the old one: about 0.2 s for an hour. macOS cannot add it to the file itself.
private func writeEncodingTool(_ software: String, into url: URL, as fileType: AVFileType) {
    let copy = url.deletingPathExtension().appendingPathExtension("tagging").appendingPathExtension(url.pathExtension)
    try? FileManager.default.removeItem(at: copy)
    do {
        try waitFor { try await copyAudio(url, to: copy, as: fileType, encodingTool: software) }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: copy)
    } catch {
        try? FileManager.default.removeItem(at: copy)
    }
}

private func copyAudio(_ source: URL, to copy: URL, as fileType: AVFileType, encodingTool: String) async throws {
    let asset = AVURLAsset(url: source)
    guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
        throw MessageError("cannot copy \(source.lastPathComponent)")
    }
    let tool = AVMutableMetadataItem()
    tool.identifier = .iTunesMetadataEncodingTool
    tool.value = encodingTool as NSString
    export.metadata = [tool]
    try await export.export(to: copy, as: fileType)
}

/// Runs `work` to the end, holding up the calling thread meanwhile, for code that cannot wait for it otherwise.
private func waitFor(_ work: @escaping @Sendable () async throws -> Void) throws {
    let done = DispatchSemaphore(value: 0)
    let failure = OSAllocatedUnfairLock<(any Error)?>(initialState: nil)
    Task {
        do {
            try await work()
        } catch {
            failure.withLock { $0 = error }
        }
        done.signal()
    }
    done.wait()
    if let error = failure.withLock({ $0 }) { throw error }
}
