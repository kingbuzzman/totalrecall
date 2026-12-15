import AppEngine
import TotalRecall

/// Echo cancelling, for Settings › Recording: tuning it, and watching what it does.
extension AppModel {
    /// What the echo canceller has been doing, the recording's or the check's; nil while neither runs.
    var echoReadings: EchoTuning.Readings? { engine.echo.readings }

    /// Tunes echo cancelling as Settings now says, from now on, the recording going on included.
    func tuneEcho() {
        engine.echo.mode = AppSettings.echoMode
    }

    /// Listens to the microphone and the call, cancelling echo, keeping nothing, for Settings to show how it does;
    /// unless recording, when the recording shows it. Says on the main actor why it could not.
    func checkEcho(failed: @escaping @MainActor @Sendable (String) -> Void) {
        guard !isRecording else { return }
        engine.checkEcho(microphone: AppSettings.microphone, failed: failed)
    }

    func stopCheckingEcho() {
        engine.stopCheckingEcho()
    }
}
