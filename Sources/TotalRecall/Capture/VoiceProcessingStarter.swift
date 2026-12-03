import Foundation
import Shared

/// Starts voice-processing sessions on a thread of their own and gives up on one that has not started within
/// `timeoutSeconds`: macOS has been seen to hang for good inside `AudioComponentInstanceNew`, and whoever waited on it
/// with it. A session that starts after it was given up on is stopped, and none is tried again in this process, as the
/// next would wait on the same locks.
final class VoiceProcessingStarter: @unchecked Sendable {
    static let shared = VoiceProcessingStarter()
    /// Voice processing starts in well under a second, a few with AirPods switching profile.
    static let defaultTimeoutSeconds = 10.0

    private let timeoutSeconds: Double
    private let lock = UnfairLock()
    private var hasHung = false

    init(timeoutSeconds: Double = defaultTimeoutSeconds) {
        self.timeoutSeconds = timeoutSeconds
    }

    /// `factory`, started on a thread of its own and given up on after `timeoutSeconds`.
    func guarding(_ factory: @escaping MicrophoneCapture.SessionFactory) -> MicrophoneCapture.SessionFactory {
        { [self] device, id, onSamples, onDeviceChange in
            try start { try factory(device, id, onSamples, onDeviceChange) }
        }
    }

    private func start(
        _ make: @escaping () throws -> any MicrophoneCaptureSession
    ) throws -> any MicrophoneCaptureSession {
        guard !lock.withLock({ hasHung }) else {
            throw MessageError("voice processing hung earlier; it is unavailable until TotalRecall is restarted")
        }
        let attempt = Attempt()
        nonisolated(unsafe) let make = make  // called once, on the thread it is handed to
        DispatchQueue.global(qos: .userInitiated).async { attempt.finish(Result { try make() }) }
        if let result = attempt.wait(seconds: timeoutSeconds) { return try result.get() }
        lock.withLock { hasHung = true }
        throw MessageError("voice processing did not start within \(String(format: "%g", timeoutSeconds)) s")
    }
}

/// One start: what came of it, unless it was given up on first, when a session it then starts is stopped.
private final class Attempt: @unchecked Sendable {
    private let lock = UnfairLock()
    private let finished = DispatchSemaphore(value: 0)
    private var result: Result<any MicrophoneCaptureSession, any Error>?
    private var isGivenUp = false

    func finish(_ result: Result<any MicrophoneCaptureSession, any Error>) {
        let isLate = lock.withLock {
            if !isGivenUp { self.result = result }
            return isGivenUp
        }
        if isLate, case .success(let session) = result { session.stop() }
        finished.signal()
    }

    /// What came of the start, or nil, giving it up, if it has not finished within `seconds`.
    func wait(seconds: Double) -> Result<any MicrophoneCaptureSession, any Error>? {
        _ = finished.wait(timeout: .now() + seconds)
        return lock.withLock {
            if result == nil { isGivenUp = true }
            return result
        }
    }
}
