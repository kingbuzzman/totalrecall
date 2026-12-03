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

/// Writes `software` as the file's encoding tool (`writeMetadata`).
private func writeEncodingTool(_ software: String, into url: URL, as fileType: AVFileType) {
    try? writeMetadata([(.iTunesMetadataEncodingTool, software)], into: url, as: fileType)
}
