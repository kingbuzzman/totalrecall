import Foundation
import Shared
import Testing

@testable import TotalRecall

struct MicrophoneCaptureTests {
    let devices = FakeMicrophones(target: macMic)
    let received = ReceivedAudio()

    private func makeCapture(preferredName: String? = nil) -> MicrophoneCapture {
        devices.capture(preferredName: preferredName, onSamples: received.append)
    }

    @Test func recordsTheTargetDevice() throws {
        let capture = makeCapture()

        try capture.start()
        devices.sessions[0].deliver([0.5])

        #expect(capture.device?.id == macMic.id)
        #expect(received.sessions == [1])
    }

    @Test func asksForThePreferredMicrophone() throws {
        let capture = makeCapture(preferredName: "AirPods")

        try capture.start()

        #expect(devices.preferredNames == ["AirPods"])
    }

    @Test func failsWithoutAMicrophone() {
        devices.target = nil
        let capture = makeCapture()

        #expect {
            try capture.start()
        } throws: { error in
            error.localizedDescription == "no microphone available"
        }
        #expect(capture.device == nil)
    }

    @Test func passesOnASessionThatFailsToStart() {
        devices.failure = MessageError("device is busy")
        let capture = makeCapture()

        #expect(throws: MessageError.self) { try capture.start() }
        #expect(capture.device == nil)
    }

    @Test func keepsTheOldMicUntilTheNewOneDeliversSound() throws {
        let capture = makeCapture()
        try capture.start()
        devices.target = airPods
        try capture.start()
        let (old, new) = (devices.sessions[0], devices.sessions[1])

        #expect(capture.device?.id == airPods.id)
        #expect(capture.isSwitching)
        new.deliver([0, 0])
        old.deliver([0.1])
        new.deliver([0.2])
        old.deliver([0.3])

        #expect(received.buffers.map(\.sample) == [0.1, 0.2])
        #expect(received.sessions == [1, 2])
        #expect(!capture.isSwitching)
    }

    @Test func reportsACompletedSwitchOnceAndStopsTheOldMic() throws {
        let capture = makeCapture()
        try capture.start()
        devices.target = airPods
        try capture.start()
        devices.sessions[1].deliver([0.2])

        #expect(capture.finishSwitch()?.id == airPods.id)
        #expect(devices.sessions[0].isStopped)
        #expect(capture.finishSwitch() == nil)
    }

    @Test func switchesOnSilenceOnceTheOldMicWentQuiet() async throws {
        let capture = makeCapture()
        try capture.start()
        devices.target = airPods
        try capture.start()

        try await Task.sleep(for: .seconds(captureStallSeconds + 0.1))
        devices.sessions[1].deliver([0, 0])

        #expect(received.sessions == [2])
    }

    @Test func doesNotAnnounceARestartOfTheSameMic() throws {
        let capture = makeCapture()
        try capture.start()
        try capture.start()
        devices.sessions[1].deliver([0.2])

        #expect(capture.finishSwitch() == nil)
        #expect(devices.sessions[0].isStopped)
    }

    @Test func replacesAPendingMicWithANewerOne() throws {
        let capture = makeCapture()
        try capture.start()
        devices.target = airPods
        try capture.start()
        devices.target = usbMic
        try capture.start()

        #expect(capture.device?.id == usbMic.id)
        #expect(capture.finishSwitch() == nil)
        #expect(devices.sessions[1].isStopped)
        #expect(!devices.sessions[0].isStopped)
    }

    @Test func stopsCountingAsSwitchingWhenTheNewMicTakesTooLong() throws {
        let capture = makeCapture()
        try capture.start()
        devices.target = airPods
        try capture.start()

        devices.sessions[1].startedAt -= 6

        #expect(!capture.isSwitching)
    }

    @Test func reportsADeviceChangeOnce() throws {
        let capture = makeCapture()
        try capture.start()

        devices.sessions[0].changeDevice()

        #expect(capture.takeDeviceChange())
        #expect(!capture.takeDeviceChange())
    }

    // MARK: A microphone silenced by another app's voice processing

    /// One second at a steady level: -86 dB is silenced; -66 dB, speech turned down by another app, as Google Meet
    /// does, or a quiet room; -40 dB, speech; -26 dB, speech close to the microphone.
    private let silencedSecond = [Float](repeating: 0.00005, count: LoudnessWindow.length)
    private let turnedDownSecond = [Float](repeating: 0.0005, count: LoudnessWindow.length)
    private let speechSecond = [Float](repeating: 0.01, count: LoudnessWindow.length)
    private let loudSpeechSecond = [Float](repeating: 0.05, count: LoudnessWindow.length)

    /// Starts a capture whose mic stayed silenced long enough to try voice processing, and starts the trial.
    private func captureTryingVoiceProcessing() throws -> MicrophoneCapture {
        let capture = makeCapture()
        try capture.start()
        for _ in 0..<MicrophoneCapture.quietSeconds { devices.sessions[0].deliver(silencedSecond) }
        try capture.tryVoiceProcessing()
        return capture
    }

    @Test func triesVoiceProcessingOnASilencedMic() throws {
        _ = try captureTryingVoiceProcessing()

        #expect(devices.sessions.map(\.usesVoiceProcessing) == [false, true])
    }

    @Test func leavesAMicThatHearsSpeechAlone() throws {
        let capture = makeCapture()
        try capture.start()
        // Someone speaking now and then, or the call coming back from the speakers, between quiet seconds.
        for second in 0..<(3 * MicrophoneCapture.quietSeconds) {
            devices.sessions[0].deliver(second.isMultiple(of: 8) ? speechSecond : turnedDownSecond)
        }

        try capture.tryVoiceProcessing()

        #expect(devices.sessions.count == 1)
    }

    @Test func triesAMicTurnedDownByAnotherAppEvenWithSomeoneSpeakingIntoIt() throws {
        let capture = makeCapture()
        try capture.start()
        for second in 0..<MicrophoneCapture.quietSeconds {
            devices.sessions[0].deliver(second.isMultiple(of: 3) ? turnedDownSecond : silencedSecond)
        }

        try capture.tryVoiceProcessing()

        #expect(devices.sessions.map(\.usesVoiceProcessing) == [false, true])
    }

    @Test func letsOneLouderSecondByAsTheMicStaysQuiet() throws {
        let capture = makeCapture()
        try capture.start()
        for second in 0..<MicrophoneCapture.quietSeconds {
            devices.sessions[0].deliver(second == 7 ? speechSecond : silencedSecond)
        }

        try capture.tryVoiceProcessing()

        #expect(devices.sessions.count == 2)
    }

    @Test func triesVoiceProcessingOnlyWhereItCanBeUsed() throws {
        devices.canUseVoiceProcessing = false
        let capture = makeCapture()
        try capture.start()
        for _ in 0..<MicrophoneCapture.quietSeconds { devices.sessions[0].deliver(silencedSecond) }

        try capture.tryVoiceProcessing()

        #expect(devices.sessions.count == 1)
    }

    @Test func switchesToVoiceProcessingOnceItHearsMore() throws {
        let capture = try captureTryingVoiceProcessing()
        let (plain, voiceProcessing) = (devices.sessions[0], devices.sessions[1])
        let recordedBefore = received.buffers.count

        voiceProcessing.deliver(speechSecond)
        plain.deliver(silencedSecond)

        #expect(received.sessions.dropFirst(recordedBefore) == [2])
        #expect(capture.takeVoiceProcessingTakeover()?.id == macMic.id)
        #expect(capture.takeVoiceProcessingTakeover() == nil)
        #expect(capture.finishSwitch() == nil)
        #expect(plain.isStopped)
    }

    @Test func takesOverATurnedDownMicTheFirstTimeSomeoneSpeaksDuringTheTrial() throws {
        let capture = try captureTryingVoiceProcessing()
        let (plain, voiceProcessing) = (devices.sessions[0], devices.sessions[1])

        // Quiet at first; then speech, which the turned-down mic gets 40 dB down, does not end the trial.
        for _ in 0..<3 {
            plain.deliver(silencedSecond)
            voiceProcessing.deliver(silencedSecond)
        }
        plain.deliver(turnedDownSecond)
        voiceProcessing.deliver(loudSpeechSecond)

        #expect(capture.takeVoiceProcessingTakeover()?.id == macMic.id)
    }

    @Test func keepsAMicThatHearsAsMuchAsVoiceProcessing() throws {
        let capture = try captureTryingVoiceProcessing()
        let (plain, voiceProcessing) = (devices.sessions[0], devices.sessions[1])

        for _ in 0..<MicrophoneCapture.trialSeconds {
            plain.deliver(speechSecond)
            voiceProcessing.deliver(loudSpeechSecond)
        }
        _ = capture.finishSwitch()

        #expect(voiceProcessing.isStopped)
        #expect(!plain.isStopped)
        #expect(capture.takeVoiceProcessingTakeover() == nil)
        #expect(received.sessions.allSatisfy { $0 == 1 })
    }

    @Test func doesNotTakeOverOnVoiceProcessingThatHearsNoSpeech() throws {
        let capture = try captureTryingVoiceProcessing()
        let voiceProcessing = devices.sessions[1]

        for _ in 0..<MicrophoneCapture.trialSeconds { voiceProcessing.deliver(turnedDownSecond) }

        #expect(capture.takeVoiceProcessingTakeover() == nil)
    }

    @Test func givesUpVoiceProcessingThatHearsNothingMore() throws {
        let capture = try captureTryingVoiceProcessing()
        let voiceProcessing = devices.sessions[1]

        for _ in 0..<MicrophoneCapture.trialSeconds { voiceProcessing.deliver(silencedSecond) }
        _ = capture.finishSwitch()

        #expect(voiceProcessing.isStopped)
        #expect(capture.takeVoiceProcessingTakeover() == nil)
    }

    @Test func waitsBeforeTryingVoiceProcessingAgain() throws {
        let capture = try captureTryingVoiceProcessing()
        for _ in 0..<MicrophoneCapture.trialSeconds { devices.sessions[1].deliver(silencedSecond) }

        for _ in 0..<MicrophoneCapture.quietSeconds { devices.sessions[0].deliver(silencedSecond) }
        try capture.tryVoiceProcessing()

        #expect(devices.sessions.count == 2)
    }

    @Test func waitsLongerAfterEachTrialThatGaveUp() {
        #expect(
            (1...6).map(MicrophoneCapture.waitBetweenTrials(afterFailures:)) == [30, 60, 120, 240, 300, 300]
        )
        #expect(MicrophoneCapture.waitBetweenTrials(afterFailures: 0) == 30)
    }

    @Test func restartsAMicOnVoiceProcessingThroughIt() throws {
        let capture = try captureTryingVoiceProcessing()
        devices.sessions[1].deliver(speechSecond)

        try capture.start()

        #expect(devices.sessions.map(\.usesVoiceProcessing) == [false, true, true])
    }

    @Test func stopsTheVoiceProcessingRecordedBeforeRestartingThroughIt() throws {
        let capture = try captureTryingVoiceProcessing()
        devices.sessions[1].deliver(speechSecond)
        devices.onVoiceProcessingStart = { [weak devices] in
            #expect(devices?.sessions.filter(\.usesVoiceProcessing).allSatisfy(\.isStopped) == true)
        }

        try capture.start()
        devices.sessions[2].deliver(speechSecond)

        #expect(devices.sessions[1].isStopped)
        #expect(capture.usesVoiceProcessing)
        #expect(received.sessions.last == 3)
    }

    @Test func restartsAMicPlainlyWhenVoiceProcessingFailsToStart() throws {
        let capture = try captureTryingVoiceProcessing()
        devices.sessions[1].deliver(speechSecond)
        devices.voiceProcessingFailure = MessageError("voice processing did not start within 10 s")

        try capture.start()
        devices.sessions[2].deliver(speechSecond)

        #expect(devices.sessions.map(\.usesVoiceProcessing) == [false, true, false])
        #expect(!capture.usesVoiceProcessing)
        #expect(received.sessions.last == 3)
    }

    @Test func stopsATrialBeforeTurningVoiceProcessingOn() throws {
        let capture = try captureTryingVoiceProcessing()
        devices.onVoiceProcessingStart = { [weak devices] in #expect(devices?.sessions[1].isStopped == true) }

        try capture.useVoiceProcessing(true)

        #expect(devices.sessions.count == 3)
    }

    @Test func movesToAnotherMicWithoutVoiceProcessing() throws {
        let capture = try captureTryingVoiceProcessing()
        devices.sessions[1].deliver(speechSecond)
        devices.target = airPods

        try capture.start()

        #expect(devices.sessions.last?.usesVoiceProcessing == false)
        #expect(devices.sessions.last?.device.id == airPods.id)
    }

    @Test func dropsAVoiceProcessingTrialWhenMovingToAnotherMic() throws {
        let capture = try captureTryingVoiceProcessing()
        devices.target = airPods

        try capture.start()
        _ = capture.finishSwitch()

        #expect(devices.sessions[1].isStopped)
    }

    @Test func passesOnVoiceProcessingThatFailsToStart() throws {
        devices.voiceProcessingFailure = MessageError("voice processing is unavailable")
        let capture = makeCapture()
        try capture.start()
        for _ in 0..<MicrophoneCapture.quietSeconds { devices.sessions[0].deliver(silencedSecond) }

        #expect(throws: MessageError.self) { try capture.tryVoiceProcessing() }
        #expect(devices.sessions.count == 1)
    }

    @Test func turnsVoiceProcessingOnWhenAsked() throws {
        let capture = makeCapture()
        try capture.start()

        try capture.useVoiceProcessing(true)
        devices.sessions[1].deliver([0.2])
        _ = capture.finishSwitch()

        #expect(capture.usesVoiceProcessing)
        #expect(devices.sessions.map(\.usesVoiceProcessing) == [false, true])
        #expect(devices.sessions[0].isStopped)
        #expect(received.sessions == [2])
    }

    @Test func turnsVoiceProcessingOffWhenAsked() throws {
        let capture = makeCapture()
        try capture.start()
        try capture.useVoiceProcessing(true)
        devices.sessions[1].deliver([0.2])

        try capture.useVoiceProcessing(false)
        devices.sessions[2].deliver([0.3])

        #expect(!capture.usesVoiceProcessing)
        #expect(devices.sessions.map(\.usesVoiceProcessing) == [false, true, false])
    }

    @Test func doesNotTryVoiceProcessingRightAfterItWasTurnedOff() throws {
        let capture = makeCapture()
        try capture.start()
        try capture.useVoiceProcessing(true)
        devices.sessions[1].deliver([0.2])
        try capture.useVoiceProcessing(false)
        devices.sessions[2].deliver([0.3])

        for _ in 0..<MicrophoneCapture.quietSeconds { devices.sessions[2].deliver(silencedSecond) }
        try capture.tryVoiceProcessing()

        #expect(devices.sessions.count == 3)
    }

    @Test func turningVoiceProcessingOnEndsATrial() throws {
        let capture = try captureTryingVoiceProcessing()

        try capture.useVoiceProcessing(true)
        _ = capture.finishSwitch()

        #expect(devices.sessions[1].isStopped)
        #expect(devices.sessions.map(\.usesVoiceProcessing) == [false, true, true])
        #expect(capture.usesVoiceProcessing)
    }

    @Test func leavesTheMicAloneWhenAlreadyAsAsked() throws {
        let capture = makeCapture()
        try capture.start()

        try capture.useVoiceProcessing(false)

        #expect(devices.sessions.count == 1)
    }

    @Test func stopsEverySession() throws {
        let capture = makeCapture()
        try capture.start()
        devices.target = airPods
        try capture.start()

        capture.stop()
        devices.sessions[0].deliver([0.1])

        #expect(devices.sessions.allSatisfy { $0.isStopped })
        #expect(capture.device == nil)
        #expect(received.buffers.isEmpty)
    }
}
