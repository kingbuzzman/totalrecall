package import AVFoundation
package import Foundation
import os

/// Rewrites the MPEG-4 audio file (.m4a, .mp4) at `url` with `metadata`, such as its encoding tool or a comment, its
/// audio copied as it is, packet for packet, into a new file put in place of the old one, as macOS cannot add metadata
/// to the file itself: about 0.2 s for an hour. Holds up the calling thread until it is done; the file is left as it was
/// if this throws. Not for async code, which awaits the other one: AVFoundation exports on threads of the same pool,
/// so as many callers held up at once as the Mac has cores leave it none, and none of them ever goes on.
package func writeMetadata(
    _ metadata: [(identifier: AVMetadataIdentifier, value: String)],
    into url: URL,
    as fileType: AVFileType
) throws {
    try waitFor { try await writeMetadata(metadata, into: url, as: fileType) }
}

/// `writeMetadata`, awaited rather than holding up the calling thread.
package func writeMetadata(
    _ metadata: [(identifier: AVMetadataIdentifier, value: String)],
    into url: URL,
    as fileType: AVFileType
) async throws {
    let copy = url.deletingPathExtension().appendingPathExtension("tagging").appendingPathExtension(url.pathExtension)
    try? FileManager.default.removeItem(at: copy)
    do {
        try await exportCopy(of: url, to: copy, as: fileType, with: metadata)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: copy)
    } catch {
        try? FileManager.default.removeItem(at: copy)
        throw error
    }
}

private func exportCopy(
    of source: URL,
    to copy: URL,
    as fileType: AVFileType,
    with metadata: [(identifier: AVMetadataIdentifier, value: String)]
) async throws {
    let asset = AVURLAsset(url: source)
    guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
        throw MessageError("cannot copy \(source.lastPathComponent)")
    }
    export.metadata = metadata.map { identifier, value in
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        return item
    }
    try await export.export(to: copy, as: fileType)
}

/// Runs `work` to the end, holding up the calling thread meanwhile, for code that cannot wait for it otherwise. The work
/// runs on a queue of its own, not Swift's cooperative threads: the calling thread may be one of those, and when every one
/// of them is held up so, as with as many callers as the Mac has cores, work that needed one would never run.
private func waitFor(_ work: @escaping @Sendable () async throws -> Void) throws {
    let done = DispatchSemaphore(value: 0)
    let failure = OSAllocatedUnfairLock<(any Error)?>(initialState: nil)
    Task(executorPreference: QueueExecutor.shared) {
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

/// Runs tasks' jobs on a dispatch queue of its own, so they go on while every cooperative thread is held up.
private final class QueueExecutor: TaskExecutor {
    static let shared = QueueExecutor()
    private let queue = DispatchQueue(label: "AudioMetadata.waitFor", attributes: .concurrent)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}
