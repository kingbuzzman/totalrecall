import CoreAudio
import Foundation

/// Stopped before the captures were live and the recording started, so there is nothing to save.
package struct StoppedBeforeRecording: LocalizedError {
    package var errorDescription: String? { "stopped before the recording started; nothing was saved" }
}

/// One recording from start to save: starts the captures, starts the recording once they deliver audio and the echo
/// canceller has a baseline of ambient sound, writes to the destination on a timer while the supervisor keeps the
/// captures alive, shows levels, and saves the output file when stopped, encoding it as it records so that saving is
/// quick.
package final class RecordingSession {
    private static let tickSeconds = 0.25
    private static let ticksPerLevelUpdate = 4
    /// How long `stop()` waits for the captures to stop before it saves the recording without them.
    static let captureStopSeconds = 5.0

    /// Called on the writer queue when only streaming to stdout and the program reading it has gone away. With
    /// `--stream`, the file keeps recording instead.
    package var onOutputClosed: (@Sendable () -> Void)?
    /// Called on the writer queue the moment the recording starts, once the captures deliver audio (see `start()`).
    package var onRecordingStarted: (@Sendable () -> Void)?
    /// Called on the capture queue when the microphone goes on or off voice processing, automatically or as asked.
    package var onVoiceProcessingChange: (@Sendable (Bool) -> Void)?
    private let destination: Destination
    /// Encodes the recording into the output file's format as it records, when that needs encoding.
    private let encoder: LiveEncoder?
    private let recorder: Recorder
    private let audio: any AudioHardware
    private let systemCapture: any RestartableCapture
    private let microphoneCapture: MicrophoneCapture?
    private let supervisor: CaptureSupervisor
    private let status: StatusLine
    private let say: (String) -> Void
    /// Whether it runs in the command-line tool, which Ctrl-C stops, rather than an app given `messages`.
    private let isCommandLine: Bool
    private let writerQueue: DispatchQueue
    private let writerTimer: any DispatchSourceTimer
    /// Where the captures are restarted and stopped, apart from the writer queue: macOS can hang there for good, as it
    /// has starting voice processing, which must not keep the recording from being written and saved.
    private let captureQueue: DispatchQueue
    private let captureTimer: any DispatchSourceTimer
    /// Whether the recording started; used only on the writer queue.
    private var hasStarted = false
    /// Whether `stop()` came first, before the recording could start; used only on the writer queue.
    private var isStopped = false
    /// Whether `stop()` stopped the captures; used only on the capture queue.
    private var capturesAreStopped = false
    /// Whether `stop()` found the recording started, so `save()` has something to save.
    private var hasRecording = false
    private var isOutputClosed = false
    private var ticks = 0
    /// Used only on the capture queue.
    private var usesVoiceProcessing = false
    /// Stops the device-change notifications `start()` asked for; in an app, which goes on after a recording, they
    /// would otherwise keep each recording's session alive.
    private var stopWatchingDevices: () -> Void = {}

    /// Creates the partial recording and starts the stream, as the destination asks; throws if that fails. Records the
    /// microphones and system audio of `audio`. Progress goes to stderr, with a level meter on a terminal, or, given
    /// `messages`, to it, a line at a time. Echo is cancelled as `echo` asks, which shows what the canceller does.
    package init(
        options: Options,
        destination: Destination,
        audio: any AudioHardware = MacAudio(),
        echo: EchoTuning = EchoTuning(),
        messages: ((String) -> Void)? = nil
    ) throws {
        let sinks = try Sinks(for: destination)
        let recorder = Recorder(
            writingTo: sinks.recording,
            rawSink: sinks.raw,
            includesMicrophone: options.includesMicrophone,
            isolatesSpeakers: options.isolatesSpeakers,
            echo: options.cancelsEcho ? echo : nil
        )
        let systemCapture = audio.systemAudioCapture(onSamples: recorder.appendSystem)
        let microphoneCapture =
            options.includesMicrophone
            ? MicrophoneCapture(
                preferredName: options.microphoneQuery,
                audio: audio,
                onSamples: recorder.appendMicrophone
            )
            : nil
        let status =
            messages.map {
                StatusLine(recorder: recorder, isStreaming: destination.streams, isTerminal: false, write: $0)
            }
            ?? StatusLine(recorder: recorder, isStreaming: destination.streams)
        let writerQueue = DispatchQueue(label: "totalrecall.writer")
        let captureQueue = DispatchQueue(label: "totalrecall.captures")
        self.destination = destination
        encoder = sinks.encoder
        isCommandLine = messages == nil
        say = messages.map { write in { write($0 + "\n") } } ?? { fputs($0 + "\n", stderr) }
        self.recorder = recorder
        self.audio = audio
        self.systemCapture = systemCapture
        self.microphoneCapture = microphoneCapture
        self.status = status
        self.writerQueue = writerQueue
        self.captureQueue = captureQueue
        supervisor = CaptureSupervisor(
            recorder: recorder,
            systemCapture: systemCapture,
            microphoneCapture: microphoneCapture,
            announce: status.announce,
            isOutputPlaying: { audio.isOutputPlaying() }
        )
        writerTimer = DispatchSource.makeTimerSource(queue: writerQueue)
        captureTimer = DispatchSource.makeTimerSource(queue: captureQueue)
        if let fileAndStream = sinks.fileAndStream, let file = destination.file {
            fileAndStream.onStreamClosed = { [status] in
                status.announce("the program reading the stream exited; still recording to \(file.url.path)")
            }
        }
    }

    /// What the recording is written to, as the destination asks: the partial recording, encoded into the output
    /// file's format as it records, the stream, or both, and the raw audio with `TOTALRECALL_RAW=1`.
    private struct Sinks {
        let recording: any AudioSink
        let raw: AudioFileSink?
        let encoder: LiveEncoder?
        /// The file and the stream, when it is both.
        let fileAndStream: FileAndStreamSink?

        init(for destination: Destination) throws {
            let partial = try destination.file.map { try AudioFileSink(url: $0.partialURL) }
            raw = try destination.file?.rawURL.map { try AudioFileSink(url: $0) }
            let stream = destination.streams ? try WAVStreamSink(handle: destination.streamHandle) : nil
            let encoder = destination.file.flatMap(LiveEncoder.start)
            self.encoder = encoder
            let file: (any AudioSink)? = partial.map { partial in
                encoder.map { EncodingSink(file: partial, encoder: $0) as any AudioSink } ?? partial
            }
            if let file, let stream {
                let both = FileAndStreamSink(file: file, stream: stream)
                fileAndStream = both
                recording = both
            } else {
                fileAndStream = nil
                recording = file ?? stream ?? NoSink()
            }
        }
    }

    /// Starts the captures, and the recording the moment they run: not after the microphone's first sound, nor after a
    /// baseline of the room for the noise suppressor, which goes on learning the room as the recording goes. What a
    /// capture delivers later, as AirPods do while they switch into their call profile, is silence before it. If a
    /// capture cannot start, deletes the partial recording and throws.
    package func start() throws {
        do {
            try startCaptures()
        } catch {
            // In an app, unlike the command line, the process goes on: leave nothing running behind.
            microphoneCapture?.stop()
            systemCapture.stop()
            encoder?.cancel()
            removePartialRecording()
            throw error
        }
        stopWatchingDevices = audio.onDeviceChange(queue: captureQueue) { [supervisor] in
            supervisor.systemDevicesChanged()
        }
        captureTimer.schedule(deadline: .now() + Self.tickSeconds, repeating: Self.tickSeconds)
        captureTimer.setEventHandler { [weak self] in self?.superviseCaptures() }
        captureTimer.resume()
        nonisolated(unsafe) let session = self  // used on the writer queue, as everything else of the recording is
        writerQueue.async {
            guard !session.isStopped else { return }
            session.beginRecording()
        }
    }

    /// Starts the system audio's capture and the microphone's at once, rather than one after the other: each takes a
    /// second or two, the tap to be made, and AirPods to switch Bluetooth into their call profile. Throws the first
    /// failure, once both have tried.
    private func startCaptures() throws {
        nonisolated(unsafe) let systemCapture = systemCapture  // started on another thread, while this one waits
        nonisolated(unsafe) var systemFailure: (any Error)?  // written before `started.leave()`, read after the wait
        let started = DispatchGroup()
        started.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            do { try systemCapture.start() } catch { systemFailure = error }
            started.leave()
        }
        var microphoneFailure: (any Error)?
        do { try microphoneCapture?.start() } catch { microphoneFailure = error }
        started.wait()
        if let failure = systemFailure ?? microphoneFailure { throw failure }
    }

    /// Records the microphone through macOS voice processing or not, for when another app's voice processing silences
    /// it and that went unnoticed. Turning it on turns other apps' audio down about 8 dB.
    package func useVoiceProcessing(_ isOn: Bool) {
        nonisolated(unsafe) let session = self  // used on the capture queue, as the rest of the captures are
        captureQueue.async {
            guard !session.capturesAreStopped, let microphoneCapture = session.microphoneCapture else { return }
            do {
                try microphoneCapture.useVoiceProcessing(isOn)
            } catch {
                session.status.announce("voice processing is unavailable: \(error.localizedDescription)")
            }
            session.reportVoiceProcessing()
        }
    }

    /// Tells `onVoiceProcessingChange` when the microphone went on or off voice processing. Runs on the capture queue.
    private func reportVoiceProcessing() {
        let isOn = microphoneCapture?.usesVoiceProcessing ?? false
        guard isOn != usesVoiceProcessing else { return }
        usesVoiceProcessing = isOn
        onVoiceProcessingChange?(isOn)
    }

    /// Stops and saves: `stop()`, then `save()`.
    package func stopAndSave() throws {
        try stop()
        try save()
    }

    /// Ends the recording now, stops the captures and finishes the partial recording and the stream: quick, so that
    /// another recording can start at once. Captures that do not stop within `captureStopSeconds`, macOS stuck in
    /// them, are left behind, and the recording is finished all the same. Throws `StoppedBeforeRecording` if the
    /// recording had not started yet, having deleted what there was of it.
    package func stop() throws {
        let stopTime = AudioGetCurrentHostTime()
        if !stopCaptures(waitingAtMost: Self.captureStopSeconds) {
            status.announce("the mic or system audio did not stop; finishing the recording without them")
        }
        hasRecording = writerQueue.sync {
            isStopped = true
            if hasStarted {
                recorder.stopRecording(at: stopTime)
                writerTimer.cancel()
            }
            do {
                try recorder.close()
            } catch {
                // A stream's reader usually exits at the same time: Ctrl-C stops every program in the pipeline.
                if destination.file != nil { status.reportWriteFailure(error) }
            }
            return hasStarted
        }
        guard hasRecording else {
            encoder?.cancel()
            removePartialRecording()
            throw StoppedBeforeRecording()
        }
        if destination.file == nil {
            let reason = isOutputClosed ? " (the program reading it exited)" : ""
            status.say("Streamed \(status.elapsed) of audio\(reason).")
        }
    }

    /// After `stop()`, saves the output file: finishes the encoding done while recording, or, if there was none or it
    /// failed, converts the partial recording. If that fails, the partial recording is kept, and this throws.
    package func save() throws {
        guard hasRecording, let output = destination.file else { return }
        say((isCommandLine ? "\n" : "") + "Saving \(status.elapsed) of audio...")
        var encoded: URL?
        do {
            encoded = try encoder?.finish()
        } catch {
            status.announce("encoding while recording failed (\(error.localizedDescription)); converting the recording")
        }
        try output.save(encoded: encoded, software: recordingSoftware)
        say("Saved \(output.url.path)")
    }

    /// Starts the recording at the moment it tells the user so. Runs on the writer queue.
    private func beginRecording() {
        hasStarted = true
        recorder.startRecording()
        onRecordingStarted?()
        let channelLayout = recorder.isolatesSpeakers ? " (mic left, system right)" : " (mixed)"
        let source =
            microphoneCapture?.device.map { "system audio + mic \"\($0.name)\"\(channelLayout)" }
            ?? "system audio"
        say("Recording \(source) -> \(destination.description)")
        if isCommandLine { say("Press Ctrl-C to stop and save.") }
        status.showLevels(LevelSnapshot(microphonePeak: 0, systemPeak: 0))

        writerTimer.schedule(deadline: .now() + Self.tickSeconds, repeating: Self.tickSeconds)
        writerTimer.setEventHandler { [weak self] in self?.tick() }
        writerTimer.resume()
    }

    /// Keeps the captures alive. Runs on the capture queue.
    private func superviseCaptures() {
        guard !capturesAreStopped else { return }
        supervisor.supervise()
        reportVoiceProcessing()
    }

    /// Runs on the writer queue.
    private func tick() {
        do {
            try recorder.writeAvailable()
        } catch {
            handleWriteFailure(error)
        }
        guard !isOutputClosed else { return }
        ticks += 1
        guard ticks.isMultiple(of: Self.ticksPerLevelUpdate) else { return }
        let levels = recorder.levels()
        status.showLevels(levels)
    }

    /// When only streaming, a failed write means the program reading the stream has exited, which ends the recording.
    /// With a file, it is the file that failed: the stream's failures never get here (see `FileAndStreamSink`).
    private func handleWriteFailure(_ error: any Error) {
        guard destination.file == nil else {
            status.reportWriteFailure(error)
            return
        }
        guard !isOutputClosed else { return }
        isOutputClosed = true
        onOutputClosed?()
    }
}

/// Stopping what is left of the captures, and of the recording.
extension RecordingSession {
    /// Stops the captures, on the capture queue; false if they have not stopped within `seconds`.
    private func stopCaptures(waitingAtMost seconds: Double) -> Bool {
        nonisolated(unsafe) let session = self  // used on the capture queue, as the rest of the captures are
        let stopped = DispatchSemaphore(value: 0)
        captureQueue.async {
            session.capturesAreStopped = true
            session.captureTimer.cancel()
            session.stopWatchingDevices()
            session.microphoneCapture?.stop()
            session.systemCapture.stop()
            stopped.signal()
        }
        return stopped.wait(timeout: .now() + seconds) == .success
    }

    private func removePartialRecording() {
        if let output = destination.file { try? FileManager.default.removeItem(at: output.partialURL) }
    }
}
