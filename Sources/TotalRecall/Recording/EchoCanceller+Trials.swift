import Shared
import os

/// Automatic tuning: measuring the echo, and trying other setups alongside while there is one.
extension EchoCanceller {
    /// Measures how late the echo is, and how much is heard and left, over the last `EchoTuning.Readings.seconds`; in
    /// automatic mode, judges the setup tried, or, while an echo is heard, starts trying another.
    ///
    /// The delay is the one found over the stretch before, measured over this one: the delay that fits a stretch best
    /// always fits it somewhat, by chance, but only an echo's fits the next stretch as well.
    func look() {
        let window = Int(EchoTuning.Readings.seconds / Self.frameSeconds)
        let longest = Int(Self.longestLateSeconds / Self.frameSeconds)
        guard traces.count >= window + longest else { return }
        lates.append(
            EchoMeasure.latest(heard: traces.heard.suffix(window), call: traces.call.suffix(window + longest))?.late
        )
        let looksPerWindow = Int(EchoTuning.Readings.seconds / Self.lookSeconds)
        if lates.count > 2 * looksPerWindow { lates.removeFirst(lates.count - looksPerWindow - 1) }
        guard lates.count > looksPerWindow, let late = lates[lates.count - 1 - looksPerWindow] else {
            found = nil
            return
        }
        let score = score(over: window, late: late)
        found = (late, score)
        guard mode == .automatic else { return }
        if trial != nil {
            judgeTrial()
        } else if let score, score.isHeard {
            tryAnotherSetup(forEchoLate: late)
        }
    }

    /// How much the echo, `late` frames late, is heard over the last `frames`, and left once cleaned.
    private func score(over frames: Int, late: Int) -> EchoScore? {
        let call = traces.call.dropLast(late).suffix(frames)
        guard let heard = EchoMeasure.rise(of: traces.heard.suffix(frames), whileCall: call),
            let left = EchoMeasure.rise(of: traces.cleaned.suffix(frames), whileCall: call)
        else { return nil }
        return EchoScore(heard: heard, left: max(left, 0))
    }

    /// Tries, alongside, the call held back to just before the echo, then a longer reach, then a shorter one, whichever
    /// is not in use and has not lost lately.
    private func tryAnotherSetup(forEchoLate late: Int) {
        let heldBack = Self.heldBack(forEchoLate: late * Self.frameSize)
        let reach = stage.setup.reachSeconds
        let reaches = [reach, Self.reaches.first { $0 > reach }, Self.reaches.last { $0 < reach }]
        let candidates = reaches.compactMap { $0 }.map { EchoSetup(heldBack: heldBack, reachSeconds: $0) }
        guard let candidate = candidates.first(where: { $0 != stage.setup && !hasLostLately($0) }) else { return }
        trial = (SpeexStage(candidate, hasHeardMicrophone: true), traces.frames, late)
    }

    /// Whether `setup` lost too lately to try again: `retrySeconds` after it first lost, twice that after it lost
    /// twice running, and so on, up to `longestRetrySeconds`.
    private func hasLostLately(_ setup: EchoSetup) -> Bool {
        guard let lost = lost[setup] else { return false }
        let wait = min(Self.retrySeconds * pow(2, Double(lost.times - 1)), Self.longestRetrySeconds)
        return Double(traces.frames - lost.frame) * Self.frameSeconds < wait
    }

    /// Keeps the setup tried as soon as, since it settled, it has left the microphone noticeably quieter while the call
    /// talked than the one in use did, the same audio through both, keeping the voice as well; drops it if it has not
    /// once it has run `trialSeconds`.
    private func judgeTrial() {
        guard let trial else { return }
        let age = traces.frames - trial.started
        let settled = Int(Self.settleSeconds / Self.frameSeconds)
        guard age >= settled + Int(Self.lookSeconds / Self.frameSeconds) else { return }
        let frames = age - settled
        let call = traces.call.dropLast(trial.late).suffix(frames)
        let (tried, cleaned) = (traces.tried.suffix(frames), traces.echoLeft.suffix(frames))
        // Only after the call paused longer than any reach, as the room may echo longer than either reaches.
        let voice = EchoMeasure.voiceKept(
            tried,
            over: cleaned,
            heard: traces.heard.suffix(frames),
            whileCall: call,
            quietFrames: Int((Self.reaches.max()! / Self.frameSeconds).rounded(.up))
        )
        guard let quieter = EchoMeasure.echoLeft(tried, over: cleaned, whileCall: call).map({ -$0 }),
            quieter >= EchoMeasure.noticeable, (voice ?? 0) > -EchoMeasure.noticeable
        else {
            guard age >= Int(Self.trialSeconds / Self.frameSeconds) else { return }
            self.trial = nil
            let times = (lost[trial.stage.setup]?.times ?? 0) + 1
            lost[trial.stage.setup] = (traces.frames, times)
            return
        }
        self.trial = nil
        stage = trial.stage
        lost[stage.setup] = nil
        let setup = stage.setup
        Log.recording.info(
            """
            echo: holding the call back \(setup.heldBackSeconds, format: .fixed(precision: 2)) s, reaching \
            \(setup.reachSeconds, format: .fixed(precision: 2)) s: \(quieter, format: .fixed(precision: 0)) dB less echo
            """
        )
    }
}
