import CoreAudio
import Shared
import Testing

@testable import TotalRecall

struct CaptureSupervisorTests {
    let recorder = Recorder(
        writingTo: CapturingSink(),
        includesMicrophone: true,
        isolatesSpeakers: true,
        echo: nil
    )
    let system = FakeSystemCapture()
    let devices = FakeMicrophones(target: macMic)
    let microphone: MicrophoneCapture
    let supervisor: CaptureSupervisor
    let announcements = Announcements()
    let output = FakeOutput()

    init() throws {
        microphone = devices.capture(onSamples: recorder.appendMicrophone)
        supervisor = CaptureSupervisor(
            recorder: recorder,
            systemCapture: system,
            microphoneCapture: microphone,
            announce: announcements.append,
            isOutputPlaying: { [output] in output.isPlaying }
        )
        try microphone.start()
    }

    @Test func leavesCapturesThatDeliverAudioAlone() {
        supervisor.supervise()

        #expect(devices.sessions.count == 1)
        #expect(system.starts == 0)
        #expect(announcements.messages.isEmpty)
    }

    @Test func announcesACompletedMicSwitch() throws {
        devices.target = airPods
        try microphone.start()
        devices.sessions[1].deliver([0.2])

        supervisor.supervise()

        #expect(announcements.messages == ["mic -> AirPods Pro"])
    }

    @Test func announcesAMicRecordedThroughVoiceProcessing() throws {
        let silenced = [Float](repeating: 0.00005, count: LoudnessWindow.length)
        for _ in 0..<MicrophoneCapture.quietSeconds { devices.sessions[0].deliver(silenced) }

        supervisor.supervise()
        devices.sessions[1].deliver([Float](repeating: 0.01, count: LoudnessWindow.length))
        devices.sessions[0].deliver(silenced)
        supervisor.supervise()

        #expect(devices.sessions[1].usesVoiceProcessing)
        #expect(
            announcements.messages == [
                "mic \"MacBook Pro Microphone\" silenced by another app; recording it through voice processing"
            ]
        )
    }

    @Test func announcesVoiceProcessingThatFailsToRestart() throws {
        let silenced = [Float](repeating: 0.00005, count: LoudnessWindow.length)
        for _ in 0..<MicrophoneCapture.quietSeconds { devices.sessions[0].deliver(silenced) }
        supervisor.supervise()
        devices.sessions[1].deliver([Float](repeating: 0.01, count: LoudnessWindow.length))
        devices.sessions[0].deliver(silenced)
        supervisor.supervise()
        devices.voiceProcessingFailure = MessageError("voice processing did not start within 10 s")

        devices.sessions[1].changeDevice()
        supervisor.supervise()

        #expect(devices.sessions.last?.usesVoiceProcessing == false)
        #expect(
            announcements.messages.last
                == "mic \"MacBook Pro Microphone\": voice processing failed to restart (voice processing did not "
                + "start within 10 s); recording it without, which the app that silenced it may still keep quiet"
        )
    }

    @Test func announcesVoiceProcessingThatFailsToStart() {
        devices.voiceProcessingFailure = MessageError("voice processing is unavailable")
        let silenced = [Float](repeating: 0.00005, count: LoudnessWindow.length)
        for _ in 0..<MicrophoneCapture.quietSeconds { devices.sessions[0].deliver(silenced) }

        supervisor.supervise()

        #expect(
            announcements.messages == [
                "mic silenced, and voice processing is unavailable: voice processing is unavailable"
            ]
        )
    }

    @Test func restartsTheMicWhenItsDeviceChanges() {
        devices.sessions[0].changeDevice()

        supervisor.supervise()

        #expect(devices.sessions.count == 2)
    }

    @Test func movesToANewSystemInput() {
        devices.target = airPods
        supervisor.systemDevicesChanged()

        supervisor.supervise()

        #expect(devices.sessions.map(\.device.id) == [macMic.id, airPods.id])
    }

    @Test func ignoresDeviceChangesThatKeepTheSameMic() {
        supervisor.systemDevicesChanged()

        supervisor.supervise()

        #expect(devices.sessions.count == 1)
    }

    @Test func waitsBeforeRestartingTheMicAgain() async throws {
        devices.sessions[0].changeDevice()
        supervisor.supervise()
        devices.sessions[1].changeDevice()
        supervisor.supervise()
        #expect(devices.sessions.count == 2)

        try await Task.sleep(for: .seconds(0.55))
        keepAudioFlowing()
        supervisor.supervise()

        #expect(devices.sessions.count == 3)
    }

    @Test func restartsAMicThatStoppedDeliveringAudio() async throws {
        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        recorder.resetStallTimer(for: .system)

        supervisor.supervise()

        #expect(devices.sessions.count == 2)
        #expect(recorder.secondsSinceAudio(from: .microphone) < captureStallSeconds)
    }

    @Test func givesASwitchingMicTimeToStart() async throws {
        devices.target = airPods
        try microphone.start()

        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        recorder.resetStallTimer(for: .system)
        supervisor.supervise()

        #expect(devices.sessions.count == 2)
    }

    @Test func retriesAMicThatCannotStart() {
        devices.sessions[0].changeDevice()
        devices.failure = MessageError("device is gone")

        supervisor.supervise()

        #expect(announcements.messages == ["mic unavailable, retrying: device is gone"])
    }

    @Test func restartsSystemAudioThatStoppedDelivering() async throws {
        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        recorder.resetStallTimer(for: .microphone)

        supervisor.supervise()

        #expect((system.stops, system.starts) == (1, 1))
        #expect(announcements.messages.isEmpty)
        #expect(recorder.secondsSinceAudio(from: .system) < captureStallSeconds)
    }

    @Test func retriesSystemAudioThatCannotStart() async throws {
        system.failure = MessageError("tap failed")
        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        recorder.resetStallTimer(for: .microphone)

        supervisor.supervise()

        #expect(announcements.messages == ["system audio unavailable, retrying: tap failed"])
    }

    @Test func waitsLongerBeforeEachRetryOfSystemAudio() async throws {
        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        supervisor.supervise()
        try await Task.sleep(for: .seconds(0.7))
        recorder.resetStallTimer(for: .microphone)
        supervisor.supervise()
        #expect(system.starts == 2)

        try await Task.sleep(for: .seconds(0.7))
        recorder.resetStallTimer(for: .microphone)
        supervisor.supervise()

        #expect(system.starts == 2)
    }

    @Test func retriesSystemAudioPromptlyAgainOnceItDeliversAudio() async throws {
        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        supervisor.supervise()
        try await Task.sleep(for: .seconds(0.7))
        recorder.resetStallTimer(for: .microphone)
        supervisor.supervise()
        recorder.appendSystem([0.1], hostTime: AudioGetCurrentHostTime())
        supervisor.supervise()

        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        recorder.resetStallTimer(for: .microphone)
        supervisor.supervise()

        #expect(system.starts == 3)
    }

    @Test func supervisesSystemAudioAloneWithoutAMic() async throws {
        let systemOnly = CaptureSupervisor(
            recorder: recorder,
            systemCapture: system,
            microphoneCapture: nil,
            announce: announcements.append,
            isOutputPlaying: { true }
        )
        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))

        systemOnly.supervise()

        #expect(system.starts == 1)
        #expect(devices.sessions.count == 1)
    }

    @Test func leavesSystemAudioAloneWhileNothingPlays() async throws {
        output.isPlaying = false
        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        recorder.resetStallTimer(for: .microphone)

        supervisor.supervise()
        try await Task.sleep(for: .seconds(CaptureOutage.announceAfterSeconds / 5))
        supervisor.supervise()

        #expect(system.starts == 0)
        #expect(announcements.messages.isEmpty)
    }

    @Test func givesSystemAudioTimeToDeliverOnceSomethingPlaysAgain() async throws {
        output.isPlaying = false
        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        recorder.resetStallTimer(for: .microphone)
        supervisor.supervise()

        output.isPlaying = true
        supervisor.supervise()
        #expect(system.starts == 0)

        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        recorder.resetStallTimer(for: .microphone)
        supervisor.supervise()
        #expect(system.starts == 1)
    }

    @Test func fillsInTheSilenceOfSystemAudioWhileNothingPlays() async throws {
        let sink = CapturingSink()
        let recorder = Recorder(writingTo: sink, includesMicrophone: true, isolatesSpeakers: true, echo: nil)
        let supervisor = CaptureSupervisor(
            recorder: recorder,
            systemCapture: system,
            microphoneCapture: nil,
            announce: announcements.append,
            isOutputPlaying: { false }
        )
        let start = AudioGetCurrentHostTime()
        recorder.startRecording(at: start)
        recorder.appendSystem([Float](repeating: 0, count: 480), hostTime: start)
        recorder.appendMicrophone([Float](repeating: 0.1, count: 480), hostTime: start, session: 1)
        try recorder.writeAvailable()
        let written = sink.left.count
        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        supervisor.supervise()

        let later = start + AudioConvertNanosToHostTime(10_000_000)
        recorder.appendMicrophone([Float](repeating: 0.1, count: 4_800), hostTime: later, session: 1)
        try recorder.writeAvailable()

        #expect(sink.left.count - written >= 4_800 - EchoCanceller.frameSize)
    }

    private func keepAudioFlowing() {
        recorder.resetStallTimer(for: .microphone)
        recorder.resetStallTimer(for: .system)
    }
}

/// Whether any app plays audio, as the test says.
final class FakeOutput {
    var isPlaying = true
}

final class Announcements {
    private(set) var messages: [String] = []

    func append(_ message: String) {
        messages.append(message)
    }
}
