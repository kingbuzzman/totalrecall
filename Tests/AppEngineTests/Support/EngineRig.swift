import AppEngine
import AppSupport
import AudioLab
import Foundation
import Testing
import TotalRecall
import VirtualAudio
import os

@testable import Transcribe

/// A `RecordingEngine` on made-up hardware (see `VirtualAudio`), as the app records with it: microphone A as the
/// system input, and whatever the test adds; recordings go in a folder of the test's own, and to a Trash of its own.
final class EngineRig: @unchecked Sendable {
    static let micA = "audiolab A"

    let folder = FileManager.default.temporaryDirectory.appending(path: "app-engine-\(UUID())")
    let events = EngineEvents()
    private(set) var engine: RecordingEngine!
    private let worldFile: URL
    private let lock = NSLock()
    private var world: VirtualAudioWorld
    private var nextID = 0

    var trash: URL { folder.appending(path: "Trash") }
    var meetingFolder: URL { folder.appending(path: "meeting") }

    init(_ world: VirtualAudioWorld = VirtualAudioWorld()) throws {
        self.world = world
        if self.world.microphones.isEmpty {
            self.world.microphones = [.init(name: Self.micA, tracks: [ClickTrack(pitch: 1_000)])]
        }
        self.world.systemInput = self.world.systemInput ?? self.world.microphones.first?.name
        worldFile = folder.appending(path: "world.json")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try self.world.write(to: worldFile)
        let trash = trash
        engine = RecordingEngine(
            audio: try VirtualAudio(following: worldFile),
            echo: EchoTuning(),
            speakers: folder.appending(path: "speakers.db"),
            trash: { file in
                let trashed = trash.appending(path: file.lastPathComponent)
                try FileManager.default.moveItem(at: file, to: trashed)
                return trashed
            }
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    /// `text` in the system voice, heard `after` seconds from now: on the microphone named `microphone`, or as the
    /// system audio.
    func say(_ text: String, after seconds: Double, onMicrophone microphone: String? = nil) async throws {
        let file = folder.appending(path: "speech-\(UUID()).f32")
        try VirtualAudioWorld.Sound.write(try await SystemVoice.samples(saying: text), to: file)
        let sound = VirtualAudioWorld.Sound(file: file, startsAt: hostSecondsNow() + seconds)
        try change { world in
            if let microphone, let index = world.microphones.firstIndex(where: { $0.name == microphone }) {
                world.microphones[index].sounds.append(sound)
            } else {
                world.systemSounds.append(sound)
            }
        }
    }

    func change(_ body: (inout VirtualAudioWorld) -> Void) throws {
        try lock.withLock {
            body(&world)
            try world.write(to: worldFile)
        }
    }

    /// Starts a recording into `meetingFolder`, as the app does, and returns its ID.
    @discardableResult
    func start(
        format: AudioFormatChoice = .m4a,
        microphone: String? = nil,
        trashesAudioOnceTranscribed: Bool = false
    ) -> Int {
        let id = lock.withLock {
            nextID += 1
            return nextID
        }
        let request = RecordingEngine.Request(
            id: id,
            directory: meetingFolder,
            format: format,
            microphone: microphone,
            language: nil,
            identifiesSpeakers: false,
            trashesAudioOnceTranscribed: trashesAudioOnceTranscribed
        )
        let events = events
        engine.start(request) { id, event in events.append(event, of: id) }
        return id
    }

    /// Stops the recording going on, and waits for it to be saved and its transcript finished.
    func stopAndFinish(_ id: Int) async throws {
        engine.stop()
        try await events.waitFor("recording \(id) to be saved", of: id) { if case .saved = $0 { true } else { false } }
        try await events.waitFor("the transcript of \(id) to finish", of: id, timeout: .seconds(60)) {
            if case .transcriptFinished = $0 { true } else { false }
        }
    }
}

/// What the engine reported, by recording, in order.
final class EngineEvents: Sendable {
    private let events = OSAllocatedUnfairLock<[(id: Int, event: RecordingEngine.Event)]>(initialState: [])

    func append(_ event: RecordingEngine.Event, of id: Int) {
        events.withLock { $0.append((id, event)) }
    }

    func of(_ id: Int) -> [RecordingEngine.Event] {
        events.withLock { $0.filter { $0.id == id }.map(\.event) }
    }

    /// The first event of `id` that `matches`, once there is one; fails after `timeout`.
    @discardableResult
    func waitFor(
        _ what: String,
        of id: Int,
        timeout: Duration = .seconds(20),
        matching matches: (RecordingEngine.Event) -> Bool
    ) async throws -> RecordingEngine.Event {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let event = of(id).first(where: matches) { return event }
            guard ContinuousClock.now < deadline else {
                throw TimedOut(description: "timed out waiting for \(what); events: \(of(id))")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

struct TimedOut: Error, CustomStringConvertible {
    let description: String
}

extension Trait where Self == ConditionTrait {
    static var needsSpeechRecognition: Self {
        .enabled("needs on-device speech recognition, which GitHub's machines do not have") {
            guard ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted" else { return true }
            return await speechRecognitionIsAvailable()
        }
    }
}
