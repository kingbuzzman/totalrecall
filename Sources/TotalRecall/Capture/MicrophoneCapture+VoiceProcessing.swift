import Foundation

/// Trying voice processing on a microphone that stays quiet, judging the trial against the plain microphone, and
/// turning it on and off, as the user asks: see `MicrophoneCapture`.
extension MicrophoneCapture {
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
    /// after each one that gave up in a row, up to 5 minutes.
    static let firstWaitBetweenTrials = 30.0
    static let longestWaitBetweenTrials = 300.0

    /// The wait before the next trial after `failures` gave up in a row.
    static func waitBetweenTrials(afterFailures failures: Int) -> Double {
        min(longestWaitBetweenTrials, firstWaitBetweenTrials * pow(2, Double(max(0, failures - 1))))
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
    /// sound. Turned off, voice processing is not tried again for the rest of the recording. Runs on the capture queue.
    func useVoiceProcessing(_ isOn: Bool) throws {
        let started: (device: InputDevice, sessionID: Int)? = lock.withLock {
            voiceProcessingIsOff = !isOn
            if !isOn { recentLevels = [] }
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

    /// The device voice processing failed to restart on, and why, once; it is recorded plainly instead.
    func takeVoiceProcessingFailure() -> (device: InputDevice, reason: String)? {
        lock.withLock {
            defer { voiceProcessingFailure = nil }
            return voiceProcessingFailure
        }
    }

    /// Stops the sessions through voice processing, whichever they are: the one recorded, if it is one, is then
    /// replaced by the session starting.
    func stopVoiceProcessingSessions() {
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

    /// Follows the level of the plain session being recorded: judges the trial's seconds by each of its own, and asks for
    /// a trial once it has stayed quiet long enough. A trial under way is left to run its course: speech into a
    /// turned-down microphone makes it louder, but that is when voice processing shows it hears more. Under `lock`.
    func watchLevel(_ samples: [Float], now: Double) {
        guard let level = plainLevel.add(samples) else { return }
        let previous = lastPlainLevel ?? level
        lastPlainLevel = level
        recentLevels = Array((recentLevels + [level]).suffix(Self.quietSeconds))
        if trial != nil { return judgeTrial(plain: max(previous, level), now: now) }
        let quiet = recentLevels.count(where: { $0 < Self.quietLevel })
        if let active, recentLevels.count == Self.quietSeconds, quiet >= Self.quietSeconds - 1, pending == nil,
            now >= nextTrialUptime, !voiceProcessingIsOff, canUseVoiceProcessing(active.device)
        {
            wantsTrial = true
        }
    }

    /// Hears a buffer of the trial, not recorded: its seconds wait for the plain microphone to judge them. Under `lock`.
    func hearTrial(_ samples: [Float], now: Double) -> Bool {
        guard var trial else { return false }
        if let level = trial.level.add(samples) {
            trial.seconds += 1
            trial.unjudged.append(level)
        }
        self.trial = trial
        if trial.seconds > Self.trialSeconds + 1 { giveUpTrial(now: now) }  // The plain microphone judges it no more.
        return false
    }

    /// Judges the trial's seconds since the plain microphone's last against `plain`, the louder of its last two, which
    /// take in each of the trial's, as speech starting late in a trial's second is early in the plain one's next. Voice
    /// processing takes over once it heard speech clearly louder, and gives up after `trialSeconds`. Under `lock`.
    func judgeTrial(plain: Double, now: Double) {
        guard var trial, let active, !trial.unjudged.isEmpty else { return }
        if trial.unjudged.contains(where: { $0 >= Self.quietLevel && $0 >= plain + Self.takeoverMargin }) {
            replaced.append(active)
            self.active = trial.session
            self.trial = nil
            voiceProcessingTookOver = trial.session.device
            failedTrials = 0
            lastActiveAudioUptime = now
            return
        }
        trial.unjudged = []
        self.trial = trial
        if trial.seconds >= Self.trialSeconds { giveUpTrial(now: now) }
    }

    /// The trial heard nothing louder: it ends, and the next waits longer.
    func giveUpTrial(now: Double) {
        endTrial()
        failedTrials += 1
        nextTrialUptime = now + Self.waitBetweenTrials(afterFailures: failedTrials)
    }

    /// Gives up the voice-processing trial; `finishSwitch()` stops it. Under `lock`.
    func endTrial() {
        if let trial { replaced.append(trial.session) }
        trial = nil
        recentLevels = []
    }
}
