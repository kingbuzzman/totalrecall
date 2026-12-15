import AppSupport
import Foundation
import Shared
import os

/// What the assistant knows of the meeting being recorded besides its transcript (see Assistant.swift): its name and
/// folder; the earlier calls of it, read off the main thread as its recording starts (see EarlierCalls.swift), which the
/// careful agent waits for; and its transcript, once written, next to which its notes are left as the recording stops
/// (see AssistantNotes.swift).
@MainActor
final class MeetingContext {
    let name: String
    let directory: URL?
    /// When its recording started: the earlier calls are those before.
    let started = Date()
    /// Its transcript, once written.
    var transcript: URL?
    /// The earlier calls of it, once read; and their reading.
    private(set) var earlierCalls: [EarlierCalls.Call]?
    private var reading: Task<Void, Never>?

    init(name: String = "", directory: URL? = nil) {
        self.name = name
        self.directory = directory
    }

    /// Whether the earlier calls are still to be read: never, for a recording with no folder.
    var isReadingEarlierCalls: Bool { directory != nil && earlierCalls == nil }

    /// Reads the earlier calls, off the main thread, unless they are read, or being read, already; then calls `done`.
    func readEarlierCalls(then done: @escaping @MainActor () -> Void) {
        guard earlierCalls == nil, reading == nil, let directory else { return }
        let started = started
        reading = Task { [weak self] in
            let calls = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: EarlierCalls.find(for: directory, before: started))
                }
            }
            guard let self, !Task.isCancelled else { return }
            reading = nil
            earlierCalls = calls
            Log.app.info("assistant: read \(calls.count, privacy: .public) earlier calls of the meeting")
            done()
        }
    }

    /// Stops reading the earlier calls, which the next `readEarlierCalls` reads again.
    func stopReading() {
        reading?.cancel()
        reading = nil
    }

    /// What `tier`'s agent is told before the call, as `configuration` says: what You says of themself, and, for the
    /// careful one, the earlier calls, if it reads them.
    func context(for tier: AssistantTier, as configuration: Assistant.Configuration) -> AssistantContext {
        let calls = tier == .careful && configuration.readsEarlierCalls ? earlierCalls ?? [] : []
        return AssistantContext(aboutYou: configuration.aboutYou, earlierCalls: calls)
    }

    /// Leaves what the call was about, and what You promised, as `display` last heard them, next to its transcript,
    /// off the main thread, if there is any.
    func saveNotes(of display: AssistantDisplay) {
        let latest = display.latest
        guard let transcript,
            let notes = AssistantNotes.markdown(title: name, todos: latest.advice.todos, history: latest.history)
        else { return }
        let url = AssistantNotes.url(forTranscript: transcript)
        DispatchQueue.global(qos: .utility).async {
            do {
                try notes.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                Log.app.error("assistant: could not save its notes: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
