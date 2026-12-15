import AppEngine
import Foundation
import Testing

struct RecordingProgressTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    @Test func recordsFromWhenTheCapturesDeliverUntilStopped() {
        var progress = RecordingProgress()

        let id = progress.startNext()
        #expect(progress.state == .starting)
        let isLatest = progress.take(.started, of: id, at: start)
        #expect(isLatest)
        #expect(progress.state == .recording(since: start))
        progress.stop()
        #expect(progress.state == .idle)
        #expect(!progress.isRecording)
    }

    @Test func goesBackToIdleWhenTheRecordingCannotStart() {
        var progress = RecordingProgress()

        let id = progress.startNext()
        progress.take(.failedToStart("no microphone available"), of: id, at: start)

        #expect(progress.state == .idle)
    }

    /// The recording stopped and started again: the first one's late news is of no account to the second.
    @Test func leavesTheLatestRecordingAloneForAnEarlierOnesEvents() {
        var progress = RecordingProgress()
        let first = progress.startNext()
        progress.take(.started, of: first, at: start)
        let second = progress.startNext()

        let lateStart = progress.take(.started, of: first, at: start + 1)
        let lateFailure = progress.take(.failedToStart("late"), of: first, at: start + 1)
        #expect(!lateStart && !lateFailure)
        #expect(progress.state == .starting)
        let secondStart = progress.take(.started, of: second, at: start + 2)
        #expect(secondStart)
        #expect(progress.state == .recording(since: start + 2))
    }

    @Test func startsRecordingOnlyOnceStarting() {
        var progress = RecordingProgress()
        let id = progress.startNext()
        progress.stop()

        progress.take(.started, of: id, at: start)

        #expect(progress.state == .idle, "stopped before the captures delivered, it stays stopped")
    }

    /// Saving and transcribing go on after a recording stops, the next one's alongside.
    @Test func countsWhatIsStillBeingSavedAndTranscribedOfEveryRecording() {
        var progress = RecordingProgress()
        let first = progress.startNext()
        progress.take(.transcriptStarted(URL(filePath: "/m/transcript.txt")), of: first, at: start)
        progress.take(.started, of: first, at: start)
        progress.stop()
        progress.take(.stopped, of: first, at: start)
        let second = progress.startNext()
        progress.take(.transcriptStarted(URL(filePath: "/m/transcript-2.txt")), of: second, at: start)

        #expect(progress.saving == 1)
        #expect(progress.transcribing == 2)
        #expect(progress.finishingTranscripts == 1, "the latest recording's own transcript is not finishing yet")
        progress.take(.saved(URL(filePath: "/m/rec.mp3")), of: first, at: start)
        progress.take(.transcriptFinished(nil), of: first, at: start)
        #expect(progress.saving == 0)
        #expect(progress.transcribing == 1)
        progress.take(.failedToSave("disk full"), of: first, at: start)
        #expect(progress.saving == 0, "never below zero")
    }
}
