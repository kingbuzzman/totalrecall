package import Foundation

/// The audio hardware a recording runs on: its input devices, the system audio, and the permissions to record them.
/// Everything a `RecordingSession` asks of the hardware goes through it. `MacAudio` is the Mac's own.
package protocol AudioHardware: Sendable {
    /// Every device that has an input.
    func inputDevices() -> [InputDevice]
    /// The system input, recorded unless another microphone is preferred; nil when there is none.
    func systemInput() -> InputDevice?
    /// Whether the system audio may be recorded, asking the user if they haven't said yet.
    func requestSystemAudioAccess() -> Bool
    /// Whether the microphones may be recorded, asking the user if they haven't said yet.
    func requestMicrophoneAccess() -> Bool
    /// A capture of the system audio, which calls `onSamples` on a thread of its own once started.
    func systemAudioCapture(onSamples: @escaping SystemAudioHandler) -> any RestartableCapture
    /// Starts capturing `device`, through voice processing if `voiceProcessing`. Both callbacks run on threads of the
    /// session's own; `onDeviceChange` when the device changes format or disappears.
    func microphoneSession(
        of device: InputDevice,
        id: Int,
        voiceProcessing: Bool,
        onSamples: @escaping MicrophoneAudioHandler,
        onDeviceChange: @escaping () -> Void
    ) throws -> any MicrophoneCaptureSession
    /// Whether `device` may be recorded through voice processing.
    func canUseVoiceProcessing(_ device: InputDevice) -> Bool
    /// Whether anything plays that the system audio capture hears; while nothing does, it delivers nothing.
    func isOutputPlaying() -> Bool
    /// Calls `handler` on `queue` whenever the system input or the devices change, until the returned function is
    /// called.
    func onDeviceChange(queue: DispatchQueue, _ handler: @escaping () -> Void) -> () -> Void
}

extension AudioHardware {
    /// The input devices whose name contains `query`, ignoring case and curly apostrophes.
    package func inputDevices(matching query: String) -> [InputDevice] {
        InputDevice.matching(query, among: inputDevices())
    }

    /// The microphone to record: the preferred one when it is present, otherwise the system input.
    func microphoneTarget(preferredName: String?) -> InputDevice? {
        preferredName.flatMap { inputDevices(matching: $0).first } ?? systemInput()
    }
}

/// The Mac's own audio hardware, through Core Audio: every process's audio as the system audio, the macOS system
/// input, and voice processing on built-in microphones, the ones seen silenced, as a trial on a quiet headset could
/// take over and duck audio for nothing.
package struct MacAudio: AudioHardware {
    package init() {}

    package func inputDevices() -> [InputDevice] {
        InputDevice.all()
    }

    package func systemInput() -> InputDevice? {
        InputDevice.systemInput()
    }

    package func requestSystemAudioAccess() -> Bool {
        TotalRecall.requestSystemAudioAccess()
    }

    package func requestMicrophoneAccess() -> Bool {
        TotalRecall.requestMicrophoneAccess()
    }

    package func systemAudioCapture(onSamples: @escaping SystemAudioHandler) -> any RestartableCapture {
        SystemAudioCapture(onSamples: onSamples)
    }

    package func microphoneSession(
        of device: InputDevice,
        id: Int,
        voiceProcessing: Bool,
        onSamples: @escaping MicrophoneAudioHandler,
        onDeviceChange: @escaping () -> Void
    ) throws -> any MicrophoneCaptureSession {
        guard voiceProcessing else {
            return try MicrophoneSession(device: device, id: id, onSamples: onSamples, onDeviceChange: onDeviceChange)
        }
        return try VoiceProcessingStarter.shared.guarding(VoiceProcessingSession.init)(
            device,
            id,
            onSamples,
            onDeviceChange
        )
    }

    package func canUseVoiceProcessing(_ device: InputDevice) -> Bool {
        device.isBuiltIn
    }

    package func isOutputPlaying() -> Bool {
        isAnyOutputPlaying()
    }

    package func onDeviceChange(queue: DispatchQueue, _ handler: @escaping () -> Void) -> () -> Void {
        onSystemDeviceChange(queue: queue, handler)
    }
}
