package import AppSupport
package import Foundation
import Shared
package import TotalRecall
import Transcribe
import os

/// What the app records with: one recording at a time, as `record-meetings` runs `totalrecall DIR/rec.mp3 --stream |
/// transcribe - DIR/transcript.txt --live`, but in this process, the recording streamed to the transcriber through a
/// pipe.
///
/// Starting and stopping run in turn on a queue of their own, so a stop asked for while a recording is still starting
/// waits for it, and nothing blocks the user interface. Stopping returns as soon as the captures are stopped; the file
/// is saved, and the transcript finished, in the background, so the next recording can start at once.
package final class RecordingEngine: Sendable {
    /// What happened to recording `id`, reported from any thread, in order.
    package enum Event: Sendable {
        /// The recording started, once the captures delivered audio.
        case started
        /// It could not start; nothing is saved.
        case failedToStart(String)
        /// Stopped before it started, so there is nothing to save.
        case nothingRecorded
        /// Stopped: the file is being saved.
        case stopped
        case saved(URL)
        case failedToSave(String)
        /// A line of the transcript, as it settled.
        case line(String, isYours: Bool)
        /// The words still being recognized; "" once there are none.
        case liveText(String)
        /// All the lines again, once the call is over, each said by whoever turned out to say it.
        case rewritten([(line: String, isYours: Bool)])
        /// News from the recorder or the transcriber, such as a microphone switch.
        case message(String)
        /// The microphone went on or off voice processing.
        case voiceProcessing(Bool)
        /// The transcript started, into this text file; it goes on until the recording stops and the last words are
        /// written.
        case transcriptStarted(URL)
        /// The transcript is complete, or stopped short with this error.
        case transcriptFinished(String?)
        /// The recording, `audio`, went to the Trash, to `trashed`, as asked, once its transcript was complete.
        case audioTrashed(audio: URL, trashed: URL?, transcript: URL)
        /// The transcript started over in the language switched to, from the start of the recording; its lines come
        /// again, and the text file is written afresh.
        case transcriptRestarted(language: String)
        /// The transcript started over has caught up with the recording.
        case transcriptCaughtUp
        /// The transcript could not be switched to `language`, and goes on as it was.
        case languageSwitchFailed(language: String, reason: String)
    }

    package struct Request: Sendable {
        package let id: Int
        package let directory: URL
        package let format: AudioFormatChoice
        /// Part of a microphone's name to prefer whenever it is connected, or nil for the system input.
        package let microphone: String?
        package let language: String?
        package let identifiesSpeakers: Bool
        /// Whether the recording goes to the Trash once saved and transcribed, keeping only the transcript.
        package let trashesAudioOnceTranscribed: Bool

        package init(
            id: Int,
            directory: URL,
            format: AudioFormatChoice,
            microphone: String?,
            language: String?,
            identifiesSpeakers: Bool,
            trashesAudioOnceTranscribed: Bool
        ) {
            self.id = id
            self.directory = directory
            self.format = format
            self.microphone = microphone
            self.language = language
            self.identifiesSpeakers = identifiesSpeakers
            self.trashesAudioOnceTranscribed = trashesAudioOnceTranscribed
        }
    }

    /// Moves a file to the Trash; where it went, if it can tell.
    package typealias Trash = @Sendable (URL) throws -> URL?

    private let queue = DispatchQueue(label: "totalrecall.app.recording")
    fileprivate let audio: any AudioHardware
    /// How echo is cancelled, and what the canceller does: the same for every recording and check.
    package let echo: EchoTuning
    /// The database of the people remembered, for recordings that identify speakers.
    fileprivate let speakers: URL
    fileprivate let trash: Trash
    /// The recording going on; only used on `queue`.
    nonisolated(unsafe) private var current: Recording?
    /// Settings listening to the microphone and the call, with no recording going on; only used on `queue`.
    nonisolated(unsafe) private var check: RecordingSession?
    /// The names of the latest recording's people, kept past its stop, while its transcript goes on.
    private let names = OSAllocatedUnfairLock<SpeakerNames?>(initialState: nil)

    /// Records the microphones and system audio of `audio`, cancelling echo as `echo` says; remembers the people of
    /// recordings that identify speakers in the database at `speakers`; moves recordings to the Trash with `trash`.
    package init(
        audio: any AudioHardware = MacAudio(),
        echo: EchoTuning,
        speakers: URL,
        trash: @escaping Trash = RecordingEngine.moveToTrash
    ) {
        self.audio = audio
        self.echo = echo
        self.speakers = speakers
        self.trash = trash
    }

    /// Moves `file` to the user's Trash.
    package static func moveToTrash(_ file: URL) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: file, resultingItemURL: &trashed)
        return trashed.map { $0 as URL }
    }

    /// Starts a recording into a free rec.EXT and transcript.txt in `request.directory`.
    package func start(_ request: Request, events: @escaping @Sendable (Int, Event) -> Void) {
        queue.async { [self] in
            endCheck()
            let report: @Sendable (Event) -> Void = { event in events(request.id, event) }
            do {
                let names = SpeakerNames()
                current = try Recording(request, on: self, names: names, report: report)
                self.names.withLock { $0 = names }
            } catch {
                report(.failedToStart(error.localizedDescription))
            }
        }
    }

    /// Records the microphone of the recording going on through voice processing or not.
    package func useVoiceProcessing(_ isOn: Bool) {
        queue.async { [self] in current?.useVoiceProcessing(isOn) }
    }

    /// Switches the transcript of the recording going on to `language`, as `transcribeLive` does, the recording going
    /// on all the while.
    package func switchLanguage(to language: String) {
        queue.async { [self] in current?.switchLanguage(to: language) }
    }

    /// Names whoever the transcript of the recording going on calls `label`, on your microphone if `isYours`: their
    /// lines go by `name` from then on, and once the call is over, the person they are is named it (`SpeakerNames`).
    /// Its transcript goes on after the recording stops, until the call is concluded, and so can still be named then.
    package func nameSpeaker(_ label: String, isYours: Bool, as name: String) {
        _ = names.withLock { $0 }?.name(label, isYours: isYours, as: name)
    }

    /// Listens to the microphone, preferring `microphone`, and the call, cancelling echo as a recording would, with
    /// nothing kept, so Settings can show how it does; unless recording, when the recording shows it. Says on the main
    /// queue why it could not start.
    package func checkEcho(microphone: String?, failed: @escaping @MainActor @Sendable (String) -> Void) {
        queue.async { [self] in
            guard current == nil, check == nil else { return }
            do {
                try Recording.checkPermissions(of: audio)
                var options = Options()
                options.microphoneQuery = microphone.flatMap { audio.inputDevices(matching: $0).isEmpty ? nil : $0 }
                let session = try RecordingSession(
                    options: options,
                    destination: .nowhere,
                    audio: audio,
                    echo: echo
                ) { _ in }
                try session.start()
                check = session
            } catch {
                let reason = error.localizedDescription
                DispatchQueue.main.async { failed(reason) }
            }
        }
    }

    /// Stops listening for Settings.
    package func stopCheckingEcho() {
        queue.async { [self] in endCheck() }
    }

    /// Runs on `queue`.
    private func endCheck() {
        try? check?.stop()
        check = nil
    }

    /// Stops the recording going on, if any, and saves it in the background; then calls `done` on the main queue, after
    /// the events of the stop.
    package func stop(then done: (@MainActor @Sendable () -> Void)? = nil) {
        queue.async { [self] in
            current?.stop()
            current = nil
            if let done { DispatchQueue.main.async { done() } }
        }
    }
}

/// One recording and its transcript.
private final class Recording: @unchecked Sendable {
    private let session: RecordingSession
    private let pipe = Pipe()
    private let audio: URL
    /// Set when it stopped before it started: its transcript, empty, is then deleted once finished.
    private let isDiscarded = OSAllocatedUnfairLock(initialState: false)
    private let disposal: AudioDisposal
    private let report: @Sendable (RecordingEngine.Event) -> Void
    /// Held until the file is saved and the transcript finished: the save holds the recording, the transcript this.
    private let busy = Busy()
    /// Switches the transcript to another language.
    private let switches = LanguageSwitch()
    /// Names its people as it goes on.
    private let names: SpeakerNames
    /// The database of the people remembered.
    private let speakers: URL

    /// Starts recording into a free rec.EXT in `request.directory` on `engine`'s hardware, and transcribing it into the
    /// transcript.txt beside it as it records.
    init(
        _ request: RecordingEngine.Request,
        on engine: RecordingEngine,
        names: SpeakerNames,
        report: @escaping @Sendable (RecordingEngine.Event) -> Void
    ) throws {
        self.names = names
        speakers = engine.speakers
        let hardware = engine.audio
        try Self.checkPermissions(of: hardware)
        try FileManager.default.createDirectory(at: request.directory, withIntermediateDirectories: true)
        let (audio, transcript) = RecordingFolder.freePaths(
            in: request.directory,
            audioExtension: request.format.fileExtension
        )
        self.audio = audio
        self.report = report
        disposal = AudioDisposal(
            transcript: transcript,
            isOn: request.trashesAudioOnceTranscribed,
            trash: engine.trash,
            report: report
        )

        var options = Options()
        if let microphone = request.microphone, !hardware.inputDevices(matching: microphone).isEmpty {
            options.microphoneQuery = microphone
        } else if let microphone = request.microphone {
            report(.message("\(microphone) is not connected; recording the system input"))
        }
        // Once the transcriber has stopped reading, a write fails rather than killing the app.
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let destination = Destination(path: audio.path, streams: true, streamHandle: pipe.fileHandleForWriting)
        session = try RecordingSession(
            options: options,
            destination: destination,
            audio: hardware,
            echo: engine.echo
        ) { text in
            for line in text.split(separator: "\n") where !line.isEmpty {
                report(.message(String(line).replacing(#/^totalrecall: /#, with: "")))
            }
        }
        session.onRecordingStarted = { report(.started) }
        session.onVoiceProcessingChange = { report(.voiceProcessing($0)) }
        do {
            try session.start()
        } catch {
            try? pipe.fileHandleForWriting.close()
            throw error
        }
        transcribe(request)
    }

    /// Asks for the permissions recording on `audio` needs, the first time, and throws if either is not given.
    static func checkPermissions(of audio: any AudioHardware) throws {
        guard audio.requestSystemAudioAccess() else {
            throw MessageError(
                "TotalRecall may not record system audio. Allow it in System Settings › Privacy & Security › "
                    + "Screen & System Audio Recording › System Audio Recording Only, then quit and reopen TotalRecall."
            )
        }
        guard audio.requestMicrophoneAccess() else {
            throw MessageError(
                "TotalRecall may not use the microphone. Allow it in System Settings › Privacy & Security › Microphone."
            )
        }
    }

    /// Transcribes the recording, as it streams through the pipe, to `disposal.transcript`, in a task of its own. The
    /// transcript goes on to the end of the stream, after the recording stops. If it stops early, its end of the pipe
    /// is closed, so the recording goes on without it rather than wait for it. A recording discarded, stopped before it
    /// started, leaves no transcript behind.
    private func transcribe(_ request: RecordingEngine.Request) {
        // Not `self`, which would keep the recording, and its captures, until the transcript is finished.
        let (input, isDiscarded, disposal, report, busy, switches, names, speakers) = (
            pipe.fileHandleForReading, isDiscarded, disposal, report, busy, switches, names, speakers
        )
        // Opened now, before saving can delete it: a transcript switched to another language reads it from the start.
        let recording = try? FileHandle(forReadingFrom: OutputFile(path: audio.path).partialURL)
        let transcript = disposal.transcript
        report(.transcriptStarted(transcript))
        Task.detached(priority: .userInitiated) {
            defer {
                withExtendedLifetime(busy) {}
                try? input.close()
                try? recording?.close()
                if isDiscarded.withLock({ $0 }) { try? FileManager.default.removeItem(at: transcript) }
            }
            do {
                try await transcribeLive(
                    from: input,
                    recordedIn: recording,
                    to: transcript,
                    language: request.language,
                    switches: switches,
                    names: names,
                    identifyingSpeakersIn: request.identifiesSpeakers ? speakers : nil,
                    handlers: LiveTranscriptHandlers(
                        onLine: { report(.line($0, isYours: $1)) },
                        onLiveText: { report(.liveText($0)) },
                        onRewrite: { report(.rewritten($0)) },
                        onMessage: { report(.message($0)) },
                        onRestart: { report(.transcriptRestarted(language: $0)) },
                        onCaughtUp: { report(.transcriptCaughtUp) }
                    )
                )
                report(.transcriptFinished(nil))
                disposal.transcribed()
            } catch {
                report(.transcriptFinished(error.localizedDescription))
            }
        }
    }

    func useVoiceProcessing(_ isOn: Bool) {
        session.useVoiceProcessing(isOn)
    }

    /// Switches the transcript to `language` once its speech model is ready, in the background.
    func switchLanguage(to language: String) {
        let (switches, report) = (switches, report)
        Task.detached(priority: .userInitiated) {
            do {
                try await switches.switchTo(language)
            } catch {
                report(.languageSwitchFailed(language: language, reason: error.localizedDescription))
            }
        }
    }

    /// Stops recording at once, ends the stream so the transcript can finish, and saves the file in the background.
    func stop() {
        do {
            try session.stop()
        } catch {
            isDiscarded.withLock { $0 = true }
            try? pipe.fileHandleForWriting.close()
            report(.nothingRecorded)
            return
        }
        try? pipe.fileHandleForWriting.close()
        report(.stopped)
        DispatchQueue.global(qos: .utility).async { [self] in
            do {
                try session.save()
                report(.saved(audio))
                disposal.saved(audio)
            } catch {
                report(
                    .failedToSave(
                        "\(error.localizedDescription); the recording is kept as \(audio.lastPathComponent).partial.caf"
                    )
                )
            }
        }
    }
}
