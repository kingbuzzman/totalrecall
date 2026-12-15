import AppEngine
import AppSupport
import AudioLab
import Foundation
import Testing

/// The app's recordings whole, as `AppModel` asks for them, on made-up hardware: recording a meeting into its folder,
/// transcribing it as it goes, saving it, and what becomes of the recording after.
@Suite(.tags(.timeout60s))
struct RecordingEngineTests {
    private static let you = "Good morning everyone, thanks for joining the call."
    private static let them = "Happy to be here, let's get started."

    @Test(.needsSpeechRecognition) func recordsAndTranscribesACall() async throws {
        let rig = try EngineRig()
        try await rig.say(Self.you, after: 1, onMicrophone: EngineRig.micA)
        try await rig.say(Self.them, after: 5)

        let id = rig.start()
        try await rig.events.waitFor("the recording to start", of: id) { if case .started = $0 { true } else { false } }
        try await Task.sleep(for: .seconds(9))
        try await rig.stopAndFinish(id)

        let audio = rig.meetingFolder.appending(path: "rec.m4a")
        let transcript = try String(contentsOf: rig.meetingFolder.appending(path: "transcript.txt"), encoding: .utf8)
        let events = rig.events.of(id)
        #expect(events.contains { if case .saved(audio) = $0 { true } else { false } }, "\(events)")
        #expect(events.contains { if case .transcriptFinished(nil) = $0 { true } else { false } }, "\(events)")
        #expect(transcript.contains("You: Good morning"), "\(transcript)")
        #expect(transcript.contains("Them: Happy to be here"), "\(transcript)")
        let lines = events.compactMap { if case .line(let line, _) = $0 { line } else { nil } }
        #expect(lines == transcript.split(separator: "\n").map(String.init), "the lines shown are the ones saved")
        let recording = try Recording(contentsOf: audio)
        #expect(recording.duration >= 8, "\(recording.duration) s")
    }

    @Test(.needsSpeechRecognition) func movesTheRecordingToTheTrashOnceTranscribedWhenAsked() async throws {
        let rig = try EngineRig()
        try await rig.say(Self.them, after: 1)

        let id = rig.start(trashesAudioOnceTranscribed: true)
        try await rig.events.waitFor("the recording to start", of: id) { if case .started = $0 { true } else { false } }
        try await Task.sleep(for: .seconds(5))
        try await rig.stopAndFinish(id)
        try await rig.events.waitFor("the recording to go to the Trash", of: id) {
            if case .audioTrashed = $0 { true } else { false }
        }

        #expect(!FileManager.default.fileExists(atPath: rig.meetingFolder.appending(path: "rec.m4a").path))
        #expect(FileManager.default.fileExists(atPath: rig.trash.appending(path: "rec.m4a").path))
        #expect(FileManager.default.fileExists(atPath: rig.meetingFolder.appending(path: "transcript.txt").path))
    }

    /// A transcript with no words in it is no record of the meeting: the recording is all there is.
    @Test(.needsSpeechRecognition) func keepsTheRecordingWhenNothingWasSaid() async throws {
        let rig = try EngineRig()

        let id = rig.start(trashesAudioOnceTranscribed: true)
        try await rig.events.waitFor("the recording to start", of: id) { if case .started = $0 { true } else { false } }
        try await Task.sleep(for: .seconds(3))
        try await rig.stopAndFinish(id)
        try await Task.sleep(for: .seconds(1))

        #expect(!rig.events.of(id).contains { if case .audioTrashed = $0 { true } else { false } })
        #expect(FileManager.default.fileExists(atPath: rig.meetingFolder.appending(path: "rec.m4a").path))
    }

    /// As Continue does: the same meeting recorded again goes beside the first recording, not over it. Without speech
    /// recognition, as on GitHub's machines, a transcript stops short and leaves no file behind.
    @Test func recordsAMeetingAgainBesideItsFirstRecording() async throws {
        let rig = try EngineRig()

        var transcribed = true
        for _ in 1...2 {
            let id = rig.start(format: .caf)
            try await rig.events.waitFor("recording \(id) to start", of: id) {
                if case .started = $0 { true } else { false }
            }
            try await Task.sleep(for: .seconds(2))
            try await rig.stopAndFinish(id)
            let finished = rig.events.of(id).contains { if case .transcriptFinished(nil) = $0 { true } else { false } }
            transcribed = transcribed && finished
        }

        let files = try FileManager.default.contentsOfDirectory(atPath: rig.meetingFolder.path).sorted()
        let transcripts = transcribed ? ["transcript-2.txt", "transcript.txt"] : []
        #expect(files == ["rec-2.caf", "rec.caf"] + transcripts, "\(files)")
    }

    @Test func recordsTheSystemInputWhenThePreferredMicrophoneIsNotConnected() async throws {
        let rig = try EngineRig()

        let id = rig.start(format: .caf, microphone: "AirPods")
        try await rig.events.waitFor("the recording to start", of: id) { if case .started = $0 { true } else { false } }
        try await Task.sleep(for: .seconds(3))
        try await rig.stopAndFinish(id)

        let events = rig.events.of(id)
        let notice = "AirPods is not connected; recording the system input"
        #expect(events.contains { if case .message(notice) = $0 { true } else { false } }, "\(events)")
        // Heard, though not every click: the app suppresses noise, which learns the clicks as it goes, and fades them.
        let recording = try Recording(contentsOf: rig.meetingFolder.appending(path: "rec.caf"))
        let mic = recording.clicks(on: .left, pitches: [1_000], skipStart: 0.5, skipEnd: 0.3)
        #expect(mic.count >= 5, "\(mic)")
    }

    @Test func savesNothingWithoutPermissionToRecord() async throws {
        let rig = try EngineRig(VirtualAudioWorld(allowsRecording: false))

        let id = rig.start()
        let failure = try await rig.events.waitFor("the recording to fail", of: id) {
            if case .failedToStart = $0 { true } else { false }
        }

        guard case .failedToStart(let reason) = failure else { return }
        #expect(reason.contains("may not record system audio"), "\(reason)")
        #expect(!FileManager.default.fileExists(atPath: rig.meetingFolder.path))
    }
}

extension Tag {
    @Tag static var timeout60s: Self
}
