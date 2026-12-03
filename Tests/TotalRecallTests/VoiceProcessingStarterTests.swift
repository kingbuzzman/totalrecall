import Foundation
import Shared
import Testing

@testable import TotalRecall

struct VoiceProcessingStarterTests {
    private let release = DispatchSemaphore(value: 0)

    @Test func passesOnTheSessionItStarted() throws {
        let starter = VoiceProcessingStarter(timeoutSeconds: 5)

        let session = try starter.guarding(makeSession)(macMic, 7, { _, _, _ in }, {})

        #expect(session.id == 7)
        #expect(session.usesVoiceProcessing)
    }

    @Test func passesOnAFailureToStart() {
        let starter = VoiceProcessingStarter(timeoutSeconds: 5)
        let failing: MicrophoneCapture.SessionFactory = { _, _, _, _ in
            throw MessageError("voice processing is unavailable")
        }

        #expect(throws: MessageError.self) { try starter.guarding(failing)(macMic, 1, { _, _, _ in }, {}) }
    }

    @Test func givesUpOnAStartThatHangsAndStopsWhatItStartsLate() throws {
        let starter = VoiceProcessingStarter(timeoutSeconds: 0.1)
        let started = StartedSession()
        let hanging: MicrophoneCapture.SessionFactory = { device, id, onSamples, onDeviceChange in
            release.wait()
            let session = FakeMicrophones.Session(
                device: device,
                id: id,
                usesVoiceProcessing: true,
                onSamples: onSamples,
                onDeviceChange: onDeviceChange
            )
            started.set(session)
            return session
        }

        #expect {
            try starter.guarding(hanging)(macMic, 1, { _, _, _ in }, {})
        } throws: { error in
            error.localizedDescription == "voice processing did not start within 0.1 s"
        }
        release.signal()
        let deadline = Date().addingTimeInterval(2)
        while !started.isStopped, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        #expect(started.isStopped)
    }

    @Test func triesNoMoreOnceAStartHung() {
        let starter = VoiceProcessingStarter(timeoutSeconds: 0.1)
        let hanging: MicrophoneCapture.SessionFactory = { _, _, _, _ in
            release.wait()
            throw MessageError("too late")
        }
        _ = try? starter.guarding(hanging)(macMic, 1, { _, _, _ in }, {})
        defer { release.signal() }

        #expect {
            try starter.guarding(makeSession)(macMic, 2, { _, _, _ in }, {})
        } throws: { error in
            error.localizedDescription.contains("unavailable until TotalRecall is restarted")
        }
    }

    private func makeSession(
        device: InputDevice,
        id: Int,
        onSamples: @escaping MicrophoneAudioHandler,
        onDeviceChange: @escaping () -> Void
    ) throws -> any MicrophoneCaptureSession {
        FakeMicrophones.Session(
            device: device,
            id: id,
            usesVoiceProcessing: true,
            onSamples: onSamples,
            onDeviceChange: onDeviceChange
        )
    }
}

/// The session a start made, from the thread it made it on.
private final class StartedSession: @unchecked Sendable {
    private let lock = NSLock()
    private var session: FakeMicrophones.Session?

    func set(_ session: FakeMicrophones.Session) {
        lock.withLock { self.session = session }
    }

    var isStopped: Bool { lock.withLock { session?.isStopped == true } }
}
