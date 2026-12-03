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
/// takes over only once it hears speech clearly louder than the plain microphone in the same second; then it stays for
/// as long as the device is recorded. While a trial runs, macOS turns other apps' audio down a little, so a microphone
/// that only is quiet, such as one nobody speaks into while the call is in headphones, is tried less and less often.
///
/// Only one voice-processing session runs at a time: one started while another reconfigured has deadlocked inside
/// macOS for good.
///
/// Thread-safe: audio callbacks, device listeners and the capture queue share the state below under `lock`.
final class MicrophoneCapture {
    /// Starts capturing a device: `(device, sessionID, onSamples, onDeviceChange)`.
    typealias SessionFactory = (
        InputDevice, Int, @escaping MicrophoneAudioHandler, @escaping () -> Void
    ) throws -> any MicrophoneCaptureSession

    /// How long a pending switch keeps the capture from counting as stalled while the new device starts up.
    private static let switchTimeoutSeconds = 5.0
    /// Below this level, a second of a microphone is quieter than speech into it, or than the call coming back from the
    /// speakers: silenced, at about -82 dB, or turned down, with speech at -55 to -70 dB.
    static let quietLevel = -50.0
    /// Voice processing is tried once all but one of the last `quietSeconds` seconds were that quiet, the one allowed
    /// for a click or a cough.
    static let quietSeconds = 20
    /// How much louder voice processing must hear speech, in dB, than the plain microphone in the same second to take
    /// over: 30 dB or more on a turned-down microphone, a few at most on one that works.
    static let takeoverMargin = 15.0
    /// Seconds a voice-processing trial gets to hear speech louder before it is given up.
    static let trialSeconds = 10
    /// The waits before the next trial after one gave up, as each ducks other apps' audio while it runs: 30 s, doubling
    /// after each one that gave up in a row, up to 5 minutes; and 5 minutes after voice processing was turned off.
    static let firstWaitBetweenTrials = 30.0
    static let longestWaitBetweenTrials = 300.0

    /// The wait before the next trial after `failures` gave up in a row.
    static func waitBetweenTrials(afterFailures failures: Int) -> Double {
        min(longestWaitBetweenTrials, firstWaitBetweenTrials * pow(2, Double(max(0, failures - 1))))
    }

    private let preferredName: String?
    private let onSamples: MicrophoneAudioHandler
    private let findTarget: (String?) -> InputDevice?
    private let makeSession: SessionFactory
    private let makeVoiceProcessingSession: SessionFactory
    private let canUseVoiceProcessing: (InputDevice) -> Bool
    private let lock = UnfairLock()
    /// The session being recorded.
    private var active: (any MicrophoneCaptureSession)?
    /// A newly started session that takes over as soon as it delivers real audio.
    private var pending: (any MicrophoneCaptureSession)?
    /// Sessions switched away from; `finishSwitch()` stops them outside the audio callbacks.
    private var replaced: [any MicrophoneCaptureSession] = []
    /// The device a switch to another device completed to, until `finishSwitch()` reports it.
    private var switchedTo: InputDevice?
    private var lastActiveAudioUptime = 0.0
    private var nextSessionID = 0
    private var deviceChanged = false
    /// The level of the plain session being recorded, by the second.
    private var plainLevel = LoudnessWindow()
    private var lastPlainLevel: Double?
    /// The levels of the plain session's last `quietSeconds` seconds, oldest first.
    private var recentLevels: [Double] = []
    /// Set from the audio thread when the microphone stayed quiet; `tryVoiceProcessing()` starts the trial.
    private var wantsTrial = false
    private var nextTrialUptime = 0.0
    /// Trials of the device being recorded that gave up, in a row.
    private var failedTrials = 0
    private var trial: Trial?
    /// The device voice processing took over, until `takeVoiceProcessingTakeover()` reports it.
    private var voiceProcessingTookOver: InputDevice?

    /// A voice-processing session tried against the dead microphone, and what it heard.
    private struct Trial {
        let session: any MicrophoneCaptureSession
        var level = LoudnessWindow()
        var seconds = 0
    }

    /// `onSamples` is called on a Core Audio thread, only for the session being recorded. `findTarget`, the session
    /// factories and `canUseVoiceProcessing` default to the real devices; voice processing is tried only on built-in
    /// microphones, the ones seen silenced, as a trial on a quiet headset could take over and duck audio for nothing.
    init(
        preferredName: String?,
        onSamples: @escaping MicrophoneAudioHandler,
        findTarget: @escaping (String?) -> InputDevice? = MicrophoneCapture.systemTarget,
        makeSession: @escaping SessionFactory = MicrophoneSession.init,
        makeVoiceProcessingSession: @escaping SessionFactory = VoiceProcessingStarter.shared.guarding(
            VoiceProcessingSession.init
        ),
        canUseVoiceProcessing: @escaping (InputDevice) -> Bool = { $0.isBuiltIn }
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

    /// The preferred microphone when it is present, otherwise the system input.
    static func systemTarget(preferredName: String?) -> InputDevice? {
        if let preferredName, let preferred = InputDevice.matching(preferredName).first { return preferred }
        return InputDevice.systemInput()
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

    /// Starts trying voice processing on a microphone that stayed quiet, unless a trial gave up too lately. Runs on the
    /// capture queue.
    func tryVoiceProcessing() throws {
        let started: (device: InputDevice, sessionID: Int)? = lock.withLock {
            guard wantsTrial else { return nil }
            wantsTrial = false
            guard let active, !active.usesVoiceProcessing, pending == nil, trial == nil else { return nil }
            // Until the trial gives up, or if it fails to start.
            nextTrialUptime = uptimeSeconds() + Self.waitBetweenTrials(afterFailures: failedTrials)
            nextSessionID += 1
            return (active.device, nextSessionID)
        }
        guard let (device, sessionID) = started else { return }
        let session = try startSession(of: device, id: sessionID, voiceProcessing: true)
        lock.withLock {
            // The recording moved on while the session started.
            guard active?.device.id == device.id, active?.usesVoiceProcessing == false, pending == nil else {
                replaced.append(session)
                return
            }
            trial = Trial(session: session)
        }
    }

    /// Whether the microphone is recorded through voice processing, or about to be.
    var usesVoiceProcessing: Bool {
        lock.withLock { (pending ?? active)?.usesVoiceProcessing ?? false }
    }

    /// Records the microphone through voice processing or not, as the user asked, from the new session's first
    /// sound. Turned off, voice processing is not tried again for `longestWaitBetweenTrials`. Runs on the capture queue.
    func useVoiceProcessing(_ isOn: Bool) throws {
        let started: (device: InputDevice, sessionID: Int)? = lock.withLock {
            if !isOn {
                nextTrialUptime = uptimeSeconds() + Self.longestWaitBetweenTrials
                recentLevels = []
            }
            if trial != nil { endTrial() }
            guard let current = pending ?? active, current.usesVoiceProcessing != isOn else { return nil }
            nextSessionID += 1
            return (current.device, nextSessionID)
        }
        guard let (device, sessionID) = started else { return }
        let session = try startSession(of: device, id: sessionID, voiceProcessing: isOn)
        lock.withLock {
            if let pending { replaced.append(pending) }
            plainLevel = LoudnessWindow()
            pending = session
        }
    }

    /// The device voice processing took over, once.
    func takeVoiceProcessingTakeover() -> InputDevice? {
        lock.withLock {
            defer { voiceProcessingTookOver = nil }
            return voiceProcessingTookOver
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
    private func startSession(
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

    /// Stops the sessions through voice processing, whichever they are: the one recorded, if it is one, is then
    /// replaced by the session starting.
    private func stopVoiceProcessingSessions() {
        let sessions = lock.withLock {
            var sessions = replaced.filter(\.usesVoiceProcessing)
            replaced.removeAll { $0.usesVoiceProcessing }
            if let trial {
                sessions.append(trial.session)
                self.trial = nil
            }
            if let session = pending, session.usesVoiceProcessing {
                sessions.append(session)
                pending = nil
            }
            if let session = active, session.usesVoiceProcessing {
                sessions.append(session)
                active = nil
            }
            return sessions
        }
        sessions.forEach { $0.stop() }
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
            if sessionID == trial?.session.id { return judgeTrial(samples, now: now) }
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

    /// Follows the level of the plain session being recorded, and asks for a trial once it has stayed quiet long enough.
    /// A trial under way is left to run its course: speech into a turned-down microphone makes it louder, but that is
    /// when voice processing shows it hears more. Under `lock`.
    private func watchLevel(_ samples: [Float], now: Double) {
        guard let level = plainLevel.add(samples) else { return }
        lastPlainLevel = level
        recentLevels = Array((recentLevels + [level]).suffix(Self.quietSeconds))
        let quiet = recentLevels.count(where: { $0 < Self.quietLevel })
        if let active, trial == nil, recentLevels.count == Self.quietSeconds, quiet >= Self.quietSeconds - 1,
            pending == nil, now >= nextTrialUptime, canUseVoiceProcessing(active.device)
        {
            wantsTrial = true
        }
    }

    /// Whether to record a buffer from the voice-processing trial: only once it has heard speech clearly louder than the
    /// plain microphone in the same second, when it takes over. Under `lock`.
    private func judgeTrial(_ samples: [Float], now: Double) -> Bool {
        guard var trial, let active else { return false }
        guard let level = trial.level.add(samples) else {
            self.trial = trial
            return false
        }
        trial.seconds += 1
        self.trial = trial
        if let lastPlainLevel, level >= Self.quietLevel, level >= lastPlainLevel + Self.takeoverMargin {
            replaced.append(active)
            self.active = trial.session
            self.trial = nil
            voiceProcessingTookOver = trial.session.device
            failedTrials = 0
            lastActiveAudioUptime = now
            return true
        }
        if trial.seconds >= Self.trialSeconds {
            endTrial()
            failedTrials += 1
            nextTrialUptime = now + Self.waitBetweenTrials(afterFailures: failedTrials)
        }
        return false
    }

    /// Gives up the voice-processing trial; `finishSwitch()` stops it. Under `lock`.
    private func endTrial() {
        if let trial { replaced.append(trial.session) }
        trial = nil
        recentLevels = []
    }
}
