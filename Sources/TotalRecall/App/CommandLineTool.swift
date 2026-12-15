import Foundation
import Shared
import os

/// The command-line tool on `audio`: records as `arguments` say, until a stop signal or the program reading the
/// stream exits, then saves and exits; or lists the microphones, or prints the version or the usage. Never returns.
@MainActor
package func runCommandLine(_ arguments: ArraySlice<String>, audio: any AudioHardware = MacAudio()) -> Never {
    let command: Command
    do {
        command = try Command.parse(arguments)
    } catch {
        fail(error.localizedDescription)
    }
    switch command {
    case .listMicrophones:
        let systemInput = audio.systemInput()
        for device in audio.inputDevices() {
            print("\(device.id == systemInput?.id ? "*" : " ") \(device.name)")
        }
        exit(0)
    case .help:
        print("totalrecall \(version)\n\n\(usage)")
        exit(0)
    case .version:
        print("\(version)")
        exit(0)
    case .record(let path, let options):
        record(to: path, options: options, audio: audio)
    }
}

/// Records to `outputPath` as `options` say, once they make sense and the permissions are granted, until stopped.
@MainActor
private func record(to outputPath: String, options: Options, audio: any AudioHardware) -> Never {
    let destination = checkedDestination(outputPath, options: options, audio: audio)
    checkPermissions(includingMicrophone: options.includesMicrophone, audio: audio)
    let session: RecordingSession
    do {
        session = try RecordingSession(options: options, destination: destination, audio: audio)
    } catch {
        guard let output = destination.file else { fail("cannot write to stdout: \(error.localizedDescription)") }
        fail("cannot create \(output.partialURL.path): \(error.localizedDescription)")
    }

    @MainActor func stopAndExit() -> Never {
        do {
            try session.stopAndSave()
        } catch let error as StoppedBeforeRecording {
            fail(error.localizedDescription)
        } catch {
            guard let output = destination.file else { fail(error.localizedDescription) }
            fail(
                "could not save \(output.url.path): \(error.localizedDescription); "
                    + "the raw recording is kept at \(output.partialURL.path)"
            )
        }
        exit(0)
    }

    let stopOnMain = stopAndExit
    session.onOutputClosed = { @Sendable in DispatchQueue.main.async { stopOnMain() } }
    do {
        try session.start()
    } catch {
        fail(error.localizedDescription)
    }
    let stopSignals = handleStopSignals { _ in stopAndExit() }
    withExtendedLifetime(stopSignals) { dispatchMain() }
}

/// Where to record `outputPath` to, once the microphone asked for is there, the output file can be created, and stdout
/// is a pipe exactly when the recording is streamed into it.
private func checkedDestination(_ outputPath: String, options: Options, audio: any AudioHardware) -> Destination {
    if let microphoneQuery = options.microphoneQuery, audio.inputDevices(matching: microphoneQuery).isEmpty {
        let available = audio.inputDevices().map { "  \($0.name)" }.joined(separator: "\n")
        fail("no microphone matches \"\(microphoneQuery)\"; available:\n\(available)")
    }
    let destination = Destination(path: outputPath, streams: options.streams)
    if let output = destination.file {
        do {
            try output.checkCanCreate(overwrite: options.overwrite)
        } catch {
            fail(error.localizedDescription)
        }
    }
    if destination.streams && isatty(STDOUT_FILENO) != 0 {
        fail("refusing to write audio to the terminal; pipe it into another program, e.g. totalrecall - | transcribe -")
    }
    if !destination.streams && standardOutputIsPipe() {
        fail(
            "stdout is a pipe, but nothing would be streamed into it; add --stream to stream the recording, "
                + "e.g. totalrecall \(outputPath) --stream | transcribe -"
        )
    }
    return destination
}

private func checkPermissions(includingMicrophone: Bool, audio: any AudioHardware) {
    if !audio.requestSystemAudioAccess() {
        fail(
            "system audio recording is not allowed; allow your terminal in System Settings > Privacy & Security > "
                + "Screen & System Audio Recording > System Audio Recording Only, then quit and reopen it"
        )
    }
    if includingMicrophone && !audio.requestMicrophoneAccess() {
        fail(
            "microphone access denied; allow your terminal in System Settings > Privacy & Security > Microphone, "
                + "or use --no-mic"
        )
    }
}

private func fail(_ message: String) -> Never {
    // On a terminal, start on a clean line, like every other message (see StatusLine).
    let clearLine = isatty(STDERR_FILENO) != 0 ? Terminal.clearLine : ""
    fputs("\(clearLine)totalrecall: \(message)\n", stderr)
    Log.recording.error("totalrecall: \(message, privacy: .public)")
    exit(1)
}

/// Whether stdout is a pipe into another program, rather than the terminal, a file or /dev/null.
private func standardOutputIsPipe() -> Bool {
    var info = stat()
    return fstat(STDOUT_FILENO, &info) == 0 && info.st_mode & S_IFMT == S_IFIFO
}
