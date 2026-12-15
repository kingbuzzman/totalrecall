import CoreAudio
import Foundation
import Shared

/// Records the preferred microphone when it is present, otherwise the system input. Switching is make-before-break:
/// the old microphone keeps recording until the new one delivers real audio, which hides the ~2 s AirPods take to
/// switch Bluetooth into their call profile.
///
/// Another app's voice processing can silence the microphone, or all but: while a call in Firefox runs it on the
/// MacBook mic, every other app reading that mic gets about -82 dB; while one in Google Meet does, speech comes through
/// 30 to 40 dB down, at -55 to -70 dB, with near silence between words. A built-in microphone that stays well below
/// speech, and below the call's own sound coming back from the speakers, is tried through voice processing as well
/// (`VoiceProcessingSession`), which macOS does not turn down. A trial runs its whole length, whoever speaks, and
/// takes over only once it hears speech clearly louder than the plain microphone in the same second (`judgeTrial`);
/// then it stays for as long as the device is recorded. While a trial runs, macOS turns other apps' audio down a
/// little, so a microphone that only is quiet is tried less and less often, and not at all once it was turned off.
///
/// Only one voice-processing session runs at a time: one started while another reconfigured has deadlocked inside
/// macOS for good.
///
/// Thread-safe: audio callbacks, device listeners and the capture queue share the state below under `lock`. Trying,
/// judging and turning voice processing on and off is in MicrophoneCapture+VoiceProcessing.swift, which shares it.
final class MicrophoneCapture {
    /// Starts capturing a device: `(device, sessionID, onSamples, onDeviceChange)`.
    typealias SessionFactory = (
        InputDevice, Int, @escaping MicrophoneAudioHandler, @escaping () -> Void
    ) throws -> any MicrophoneCaptureSession

    /// How long a pending switch keeps the capture from counting as stalled while the new device starts up.
    private static let switchTimeoutSeconds = 5.0
    private let preferredName: String?
    private let onSamples: MicrophoneAudioHandler
    private let findTarget: (String?) -> InputDevice?
    private let makeSession: SessionFactory
    private let makeVoiceProcessingSession: SessionFactory
    let canUseVoiceProcessing: (InputDevice) -> Bool
    let lock = UnfairLock()
    /// The session being recorded.
    var active: (any MicrophoneCaptureSession)?
    /// A newly started session that takes over as soon as it delivers real audio.
    var pending: (any MicrophoneCaptureSession)?
    /// Sessions switched away from; `finishSwitch()` stops them outside the audio callbacks.
    var replaced: [any MicrophoneCaptureSession] = []
    /// The device a switch to another device completed to, until `finishSwitch()` reports it.
    private var switchedTo: InputDevice?
    var lastActiveAudioUptime = 0.0
    var nextSessionID = 0
    private var deviceChanged = false
    /// The level of the plain session being recorded, by the second.
    var plainLevel = LoudnessWindow()
    var lastPlainLevel: Double?
    /// The levels of the plain session's last `quietSeconds` seconds, oldest first.
    var recentLevels: [Double] = []
    /// Set from the audio thread when the microphone stayed quiet; `tryVoiceProcessing()` starts the trial.
    var wantsTrial = false
    var nextTrialUptime = 0.0
    /// Trials of the device being recorded that gave up, in a row.
    var failedTrials = 0
    var trial: Trial?
    /// The device voice processing took over, until `takeVoiceProcessingTakeover()` reports it.
    var voiceProcessingTookOver: InputDevice?
    /// The device voice processing failed to restart on, and why, until `takeVoiceProcessingFailure()` reports it.
    var voiceProcessingFailure: (device: InputDevice, reason: String)?
    /// Whether voice processing was turned off: it is not tried again for the rest of the recording.
    var voiceProcessingIsOff = false

    /// A voice-processing session tried against the dead microphone: its seconds, and those not judged yet.
    struct Trial {
        let session: any MicrophoneCaptureSession
        var level = LoudnessWindow()
        var seconds = 0
        var unjudged: [Double] = []
    }

    /// Records the microphones of `audio`. `onSamples` is called on the session's thread, only for the session being
    /// recorded.
    convenience init(preferredName: String?, audio: any AudioHardware, onSamples: @escaping MicrophoneAudioHandler) {
        self.init(
            preferredName: preferredName,
            onSamples: onSamples,
            findTarget: { audio.microphoneTarget(preferredName: $0) },
            makeSession: {
                try audio.microphoneSession(of: $0, id: $1, voiceProcessing: false, onSamples: $2, onDeviceChange: $3)
            },
            makeVoiceProcessingSession: {
                try audio.microphoneSession(of: $0, id: $1, voiceProcessing: true, onSamples: $2, onDeviceChange: $3)
            },
            canUseVoiceProcessing: { audio.canUseVoiceProcessing($0) }
        )
    }

    /// `onSamples` is called on the session's thread, only for the session being recorded. `findTarget` finds the
    /// device to record given the preferred one's name.
    init(
        preferredName: String?,
        onSamples: @escaping MicrophoneAudioHandler,
        findTarget: @escaping (String?) -> InputDevice?,
        makeSession: @escaping SessionFactory,
        makeVoiceProcessingSession: @escaping SessionFactory,
        canUseVoiceProcessing: @escaping (InputDevice) -> Bool
    ) {
        self.preferredName = preferredName
        self.onSamples = onSamples
        self.findTarget = findTarget
        self.makeSession = makeSession
        self.makeVoiceProcessingSession = makeVoiceProcessingSession
        self.canUseVoiceProcessing = canUseVoiceProcessing
    }

    /// The device being recorded, or the one being switched to.
    var device: InputDevice? {
        lock.withLock { (pending ?? active)?.device }
    }

    var isSwitching: Bool {
        lock.withLock { pending.map { uptimeSeconds() - $0.startedAt < Self.switchTimeoutSeconds } ?? false }
    }

    func targetDevice() -> InputDevice? {
        findTarget(preferredName)
    }

    /// Starts recording the target device. While another device is recording, the new one waits as pending. A device
    /// recorded through voice processing restarts through it, as its plain signal is still silenced; plainly, if
    /// voice processing fails to start.
    func start() throws {
        guard let target = targetDevice() else { throw MessageError("no microphone available") }
        let (sessionID, staysOnVoiceProcessing) = lock.withLock {
            nextSessionID += 1
            return (nextSessionID, active?.usesVoiceProcessing == true && active?.device.id == target.id)
        }
        let session: any MicrophoneCaptureSession
        do {
            session = try startSession(of: target, id: sessionID, voiceProcessing: staysOnVoiceProcessing)
        } catch  where staysOnVoiceProcessing {
            session = try startSession(of: target, id: sessionID, voiceProcessing: false)
            lock.withLock { voiceProcessingFailure = (target, error.localizedDescription) }
        }
        lock.withLock {
            if let pending { replaced.append(pending) }
            if let trial, trial.session.device.id != target.id { endTrial() }
            // Another microphone is tried as soon as it stays quiet, whatever came of the trials of this one.
            if (pending ?? active)?.device.id != target.id {
                failedTrials = 0
                nextTrialUptime = 0
            }
            plainLevel = LoudnessWindow()
            recentLevels = []
            if active == nil {
                active = session
                lastActiveAudioUptime = uptimeSeconds()
            } else {
                pending = session
            }
        }
    }

    /// Whether a recorded device changed format or disappeared since the last call.
    func takeDeviceChange() -> Bool {
        lock.withLock {
            defer { deviceChanged = false }
            return deviceChanged
        }
    }

    /// Stops sessions that were switched away from and returns the new device if a switch to another device completed.
    /// Runs on the capture queue, never inside an audio callback.
    func finishSwitch() -> InputDevice? {
        let (finished, newDevice) = lock.withLock {
            defer {
                replaced.removeAll()
                switchedTo = nil
            }
            return (replaced, switchedTo)
        }
        finished.forEach { $0.stop() }
        return newDevice
    }

    func stop() {
        let sessions = lock.withLock {
            let sessions = [active, pending, trial?.session].compactMap { $0 } + replaced
            active = nil
            pending = nil
            trial = nil
            replaced.removeAll()
            return sessions
        }
        sessions.forEach { $0.stop() }
    }

    /// Starts a session of `device`, through voice processing or not, that delivers to this capture; through voice
    /// processing, once every other session through it is stopped.
    func startSession(
        of device: InputDevice,
        id: Int,
        voiceProcessing: Bool
    ) throws -> any MicrophoneCaptureSession {
        if voiceProcessing { stopVoiceProcessingSessions() }
        return try (voiceProcessing ? makeVoiceProcessingSession : makeSession)(
            device,
            id,
            { [weak self] in self?.deliver($0, hostTime: $1, from: $2) },
            { [weak self] in self?.noteDeviceChange() }
        )
    }

    private func noteDeviceChange() {
        lock.withLock { deviceChanged = true }
    }

    /// Forwards audio from the active session. The pending session's first non-silent buffer, or any buffer once the
    /// active session has gone quiet, completes the switch.
    private func deliver(_ samples: [Float], hostTime: UInt64, from sessionID: Int) {
        let shouldRecord: Bool = lock.withLock {
            let now = uptimeSeconds()
            if sessionID == active?.id {
                lastActiveAudioUptime = now
                if active?.usesVoiceProcessing == false { watchLevel(samples, now: now) }
                return true
            }
            if sessionID == trial?.session.id { return hearTrial(samples, now: now) }
            guard let pending, sessionID == pending.id else { return false }
            let activeWentQuiet = now - lastActiveAudioUptime > captureStallSeconds
            guard samples.contains(where: { $0 != 0 }) || activeWentQuiet else { return false }
            // A restart of the same device (after a stall or a device change) is not a switch to announce.
            if active?.device.id != pending.device.id { switchedTo = pending.device }
            if let active { replaced.append(active) }
            active = pending
            self.pending = nil
            plainLevel = LoudnessWindow()
            recentLevels = []
            lastActiveAudioUptime = now
            return true
        }
        if shouldRecord { onSamples(samples, hostTime, sessionID) }
    }

}
