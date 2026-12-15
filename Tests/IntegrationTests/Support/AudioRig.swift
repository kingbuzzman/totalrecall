import AudioLab
import Foundation
import Testing

enum Pitch {
    static let micA = 1_000.0
    static let micB = 1_500.0
    static let system = 3_000.0
}

/// How the recording tests record, as `AUDIO_TESTS` says.
enum AudioTestMode: String {
    /// totalrecall's recorder on made-up hardware, in `TotalRecallHarness`: nothing of the Mac's audio is used or
    /// changed, so any number of tests record at once, with no devices to install and no permission to grant.
    case virtual
    /// The released totalrecall on the Mac's own audio: fake microphones on BlackHole loopback devices, the system
    /// input and output switched to them, and every process's audio tapped, as a user records. One run at a time.
    case real

    static func current() throws -> AudioTestMode {
        let value = ProcessInfo.processInfo.environment["AUDIO_TESTS"] ?? AudioTestMode.virtual.rawValue
        guard let mode = AudioTestMode(rawValue: value) else {
            throw AudioLabError("AUDIO_TESTS is \"\(value)\"; it is virtual, the default, or real")
        }
        return mode
    }
}

extension Trait where Self == ConditionTrait {
    /// For what only the Mac's own audio shows, through Core Audio's devices: run with `AUDIO_TESTS=real`, as CI does.
    /// On made-up hardware it would show only what TotalRecallTests already does, with fake captures, in a moment.
    static var realAudioOnly: Self {
        .enabled("tests Core Audio's devices: runs with AUDIO_TESTS=real") { (try? AudioTestMode.current()) == .real }
    }
}

/// A microphone of the test's.
struct RigMicrophone: Sendable {
    let name: String
    fileprivate let unplug: @Sendable () async throws -> Void

    /// Unplugs it.
    func remove() async throws {
        try await unplug()
    }
}

/// Audio hardware for one test: speakers playing system clicks, and microphone A as the system input, made up or on
/// the Mac's own audio as `AudioTestMode` says; the recording runs on it through `command`.
final class AudioRig: @unchecked Sendable {
    static let systemOffsetMilliseconds = 50.0
    /// A device switch that cannot overlap (the old device is gone or restarting) may lose this much audio.
    static let restartGapMilliseconds = 500.0

    @TaskLocal static var current: AudioRig?

    let micA: RigMicrophone
    private let hardware: any RigHardware

    /// What runs totalrecall on this rig: the executable, and the arguments before totalrecall's own.
    var command: (executable: URL, arguments: [String]) { hardware.command }

    private init(hardware: any RigHardware, micA: RigMicrophone) {
        self.hardware = hardware
        self.micA = micA
    }

    static func start() async throws -> AudioRig {
        let systemAudio = [ClickTrack(pitch: Pitch.system, offsetMilliseconds: systemOffsetMilliseconds)]
        let hardware: any RigHardware =
            switch try AudioTestMode.current() {
            case .virtual: try VirtualRigHardware(systemAudio: systemAudio)
            case .real: try await RealRigHardware(systemAudio: systemAudio)
            }
        do {
            let micA = try await hardware.addMicrophone(
                name: "audiolab A",
                tracks: [ClickTrack(pitch: Pitch.micA)],
                silentFor: 0,
                isMicA: true
            )
            try hardware.selectSystemInput(micA.name)
            return AudioRig(hardware: hardware, micA: micA)
        } catch {
            await hardware.tearDown()
            throw error
        }
    }

    /// Microphone B; removed with the rig if the test does not remove it.
    func addMicB(
        tracks: [ClickTrack] = [ClickTrack(pitch: Pitch.micB)],
        silentFor: Double = 0
    ) async throws -> RigMicrophone {
        try await addMicrophone(name: "audiolab B", tracks: tracks, silentFor: silentFor)
    }

    /// Another microphone, which hears `tracks`, after `silentFor` seconds of silence.
    func addMicrophone(name: String, tracks: [ClickTrack], silentFor: Double = 0) async throws -> RigMicrophone {
        try await hardware.addMicrophone(name: name, tracks: tracks, silentFor: silentFor, isMicA: false)
    }

    /// Makes `microphone` the system input.
    func selectSystemInput(_ microphone: RigMicrophone) throws {
        try hardware.selectSystemInput(microphone.name)
    }

    func setSampleRate(_ rate: Double, of microphone: RigMicrophone) async throws {
        try await hardware.setSampleRate(rate, of: microphone.name)
    }

    func tearDown() async {
        await hardware.tearDown()
    }
}

private protocol RigHardware: Sendable {
    var command: (executable: URL, arguments: [String]) { get }
    func addMicrophone(
        name: String,
        tracks: [ClickTrack],
        silentFor: Double,
        isMicA: Bool
    ) async throws
        -> RigMicrophone
    func selectSystemInput(_ name: String) throws
    func setSampleRate(_ rate: Double, of name: String) async throws
    func tearDown() async
}

/// Made-up hardware: a `VirtualAudioWorld` in a file of the test's own, which `TotalRecallHarness` follows.
private final class VirtualRigHardware: RigHardware, @unchecked Sendable {
    private let file = FileManager.default.temporaryDirectory.appending(path: "audio-world-\(UUID()).json")
    private let lock = NSLock()
    private var world: VirtualAudioWorld

    var command: (executable: URL, arguments: [String]) { (TestEnvironment.harness, [file.path]) }

    init(systemAudio: [ClickTrack]) throws {
        world = VirtualAudioWorld(systemAudio: systemAudio)
        try world.write(to: file)
    }

    func addMicrophone(name: String, tracks: [ClickTrack], silentFor: Double, isMicA: Bool) throws -> RigMicrophone {
        let silentUntil = silentFor > 0 ? hostSecondsNow() + silentFor : 0
        try change { $0.microphones.append(.init(name: name, tracks: tracks, silentUntil: silentUntil)) }
        return RigMicrophone(name: name) { [self] in try change { $0.microphones.removeAll { $0.name == name } } }
    }

    func selectSystemInput(_ name: String) throws {
        try change { $0.systemInput = name }
    }

    func setSampleRate(_ rate: Double, of name: String) throws {
        try change { world in
            for index in world.microphones.indices where world.microphones[index].name == name {
                world.microphones[index].sampleRate = rate
            }
        }
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: file)
    }

    private func change(_ body: (inout VirtualAudioWorld) -> Void) throws {
        try lock.withLock {
            body(&world)
            try world.write(to: file)
        }
    }
}

/// The Mac's own audio: fake microphones and speakers on BlackHole loopback devices, so no real microphone or speakers
/// are needed. Switches the system input and output to them, and restores them afterwards.
private final class RealRigHardware: RigHardware, @unchecked Sendable {
    static let micALoopback = device("MIC_A_LOOPBACK", default: "BlackHole 2ch")
    static let micBLoopback = device("MIC_B_LOOPBACK", default: "BlackHole 64ch")
    /// Not BlackHole 64ch: on CI the system-audio tap kept losing a long-running player there for seconds at a time.
    static let speakersDevice = device("SPEAKERS", default: "BlackHole 16ch")

    /// Plays the "system audio" every recording should capture.
    private let speakers: PlayerProcess
    private let originalInput: String?
    private let originalOutput: String?
    private let lock = NSLock()
    private var microphones: [FakeMicrophone] = []

    var command: (executable: URL, arguments: [String]) { (TestEnvironment.totalrecall, []) }

    init(systemAudio: [ClickTrack]) async throws {
        guard [Self.micALoopback, Self.micBLoopback, Self.speakersDevice].allSatisfy(AudioDevices.exists) else {
            throw AudioLabError(
                "missing the test devices; install them with: brew install --cask blackhole-2ch blackhole-16ch blackhole-64ch"
                    + " (or brew reinstall them), then load them with: sudo killall coreaudiod"
            )
        }
        AudioDevices.removeFakeMicrophones()
        (originalInput, originalOutput) = (AudioDevices.defaultInput, AudioDevices.defaultOutput)
        try AudioDevices.setDefaultOutput(Self.speakersDevice)
        speakers = try await PlayerProcess(deviceNamed: Self.speakersDevice, tracks: systemAudio)
    }

    func addMicrophone(
        name: String,
        tracks: [ClickTrack],
        silentFor: Double,
        isMicA: Bool
    ) async throws -> RigMicrophone {
        let microphone = try await FakeMicrophone(
            name: name,
            loopback: isMicA ? Self.micALoopback : Self.micBLoopback,
            tracks: tracks,
            silentFor: silentFor
        )
        lock.withLock { microphones.append(microphone) }
        return RigMicrophone(name: name) { try await microphone.remove() }
    }

    func selectSystemInput(_ name: String) throws {
        try AudioDevices.setDefaultInput(name)
    }

    func setSampleRate(_ rate: Double, of name: String) async throws {
        try await AudioDevices.setSampleRate(rate, of: name)
    }

    func tearDown() async {
        for microphone in lock.withLock({ microphones }) { try? await microphone.remove() }
        speakers.stop()
        AudioDevices.removeFakeMicrophones()
        if let originalInput, AudioDevices.exists(originalInput) { try? AudioDevices.setDefaultInput(originalInput) }
        if let originalOutput, AudioDevices.exists(originalOutput) {
            try? AudioDevices.setDefaultOutput(originalOutput)
        }
    }

    private static func device(_ variable: String, default name: String) -> String {
        ProcessInfo.processInfo.environment[variable] ?? name
    }
}

/// Gives each test case its own `AudioRig.current`.
struct AudioRigTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> AudioRigTrait? {
        testCase == nil ? nil : self
    }

    @concurrent func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        let rig = try await AudioRig.start()
        do {
            try await AudioRig.$current.withValue(rig) { try await function() }
        } catch {
            await rig.tearDown()
            throw error
        }
        await rig.tearDown()
    }
}

extension Trait where Self == AudioRigTrait {
    static var audioRig: Self { AudioRigTrait() }
}
