package import Foundation

/// Where the app's recordings stand, from what `RecordingEngine` reports of them: whether the latest one is starting
/// or recording, and how many recordings are still being saved and transcripts finished, earlier ones' included. An
/// earlier recording, stopped and still finishing, changes only those counts: never whether the latest is recording.
package struct RecordingProgress: Equatable, Sendable {
    package enum State: Equatable, Sendable {
        case idle
        /// Waiting for the captures to deliver audio, which takes a second or so, 2–3 s with AirPods.
        case starting
        case recording(since: Date)
    }

    package private(set) var state = State.idle
    /// The latest recording's ID.
    package private(set) var latest = 0
    /// Recordings stopped and being saved.
    package private(set) var saving = 0
    /// Transcripts going on, the latest recording's included, until their last words are written.
    package private(set) var transcribing = 0

    package init() {}

    package var isRecording: Bool { state != .idle }

    /// Transcripts of recordings that have stopped, still being finished.
    package var finishingTranscripts: Int { max(0, transcribing - (isRecording ? 1 : 0)) }

    /// A new recording is starting: its ID.
    package mutating func startNext() -> Int {
        latest += 1
        state = .starting
        return latest
    }

    /// The latest recording was stopped, as asked; its saving and transcript go on.
    package mutating func stop() {
        state = .idle
    }

    /// Takes in `event` of recording `id`, which happened at `now`; whether it is the latest recording's.
    @discardableResult
    package mutating func take(_ event: RecordingEngine.Event, of id: Int, at now: Date) -> Bool {
        let isLatest = id == latest
        switch event {
        case .started:
            if isLatest, state == .starting { state = .recording(since: now) }
        case .failedToStart:
            if isLatest { state = .idle }
        case .stopped:
            saving += 1
        case .saved, .failedToSave:
            saving = max(0, saving - 1)
        case .transcriptStarted:
            transcribing += 1
        case .transcriptFinished:
            transcribing = max(0, transcribing - 1)
        case .nothingRecorded, .line, .liveText, .rewritten, .message, .voiceProcessing, .audioTrashed,
            .transcriptRestarted, .transcriptCaughtUp, .languageSwitchFailed:
            break
        }
        return isLatest
    }
}
