import AppSupport
import Foundation
import Shared
import os

/// Moves a recording to the Trash once it is no longer needed, when asked to: once it is saved, and its transcript
/// finished without an error and has words in it. Otherwise, as when the transcript stopped short or nothing in it was
/// recognized, the recording stays: it is all there is of the meeting.
final class AudioDisposal: Sendable {
    let transcript: URL
    private let isOn: Bool
    private let trash: RecordingEngine.Trash
    private let report: @Sendable (RecordingEngine.Event) -> Void
    /// The recording once saved, and whether the transcript finished without an error.
    private let state = OSAllocatedUnfairLock<(audio: URL?, isTranscribed: Bool)>(initialState: (nil, false))

    init(
        transcript: URL,
        isOn: Bool,
        trash: @escaping RecordingEngine.Trash,
        report: @escaping @Sendable (RecordingEngine.Event) -> Void
    ) {
        self.transcript = transcript
        self.isOn = isOn
        self.trash = trash
        self.report = report
    }

    func saved(_ audio: URL) {
        state.withLock { $0.audio = audio }
        disposeIfDone()
    }

    /// The transcript finished without an error; one that stopped short never calls this, and its recording stays.
    func transcribed() {
        state.withLock { $0.isTranscribed = true }
        disposeIfDone()
    }

    private func disposeIfDone() {
        // Taken, so that it is only ever moved once.
        let audio = state.withLock { state -> URL? in
            guard isOn, state.isTranscribed, let audio = state.audio else { return nil }
            state.audio = nil
            return audio
        }
        guard let audio, RecordingFolder.hasWords(transcript: transcript) else { return }
        do {
            report(.audioTrashed(audio: audio, trashed: try trash(audio), transcript: transcript))
        } catch {
            Log.recording.error(
                "could not move \(audio.path, privacy: .public) to the Trash: \(error.localizedDescription, privacy: .public)"
            )
            report(.message("Could not move \(audio.lastPathComponent) to the Trash: \(error.localizedDescription)"))
        }
    }
}

/// Keeps macOS from napping the app while a recording goes on and its file is saved and its transcript finished, which
/// with no window open it would: a menu bar app then looks idle, and its timers, the transcript's among them, would be
/// held back until a window opened. Also keeps the Mac from sleeping, idle, through a meeting. Ends once nothing holds it.
final class Busy: @unchecked Sendable {
    private let activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiated,
        reason: "Recording and transcribing a meeting"
    )

    deinit {
        ProcessInfo.processInfo.endActivity(activity)
    }
}
