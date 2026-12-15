package import AudioLab
import CoreAudio
package import Foundation
package import TotalRecall

/// `AudioHardware` made of the `VirtualAudioWorld` a test writes to a file, followed as the test changes it. Each
/// microphone, and the system audio, delivers its click tracks and sounds in real time, 10 ms at a time, each buffer
/// stamped with the host time it is heard at, as Core Audio's captures do; a microphone that is unplugged, or changes
/// sample rate, tells its sessions its device changed, and one plugged in again is a new device. Records nothing of the
/// Mac's, so it needs no permission, whatever the world says the user allows.
package final class VirtualAudio: AudioHardware, @unchecked Sendable {
    /// How often it reads the file again.
    private static let checkInterval = DispatchTimeInterval.milliseconds(10)

    private let file: URL
    private let lock = NSLock()
    private var world: VirtualAudioWorld
    /// The IDs of the microphones present, by name.
    private var deviceIDs: [String: AudioDeviceID] = [:]
    private var nextDeviceID = AudioDeviceID(1_000)
    private var sessions: [Weak<VirtualMicrophoneSession>] = []
    private var watchers: [UUID: (queue: DispatchQueue, handler: () -> Void)] = [:]
    /// The samples of the sounds heard so far, by file.
    private var sounds: [String: [Float]] = [:]
    private let checkTimer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "VirtualAudio.world"))

    package init(following file: URL) throws {
        self.file = file
        world = try VirtualAudioWorld.read(from: file)
        try loadSounds()
        for microphone in world.microphones { assignID(to: microphone.name) }
        checkTimer.schedule(deadline: .now() + Self.checkInterval, repeating: Self.checkInterval)
        checkTimer.setEventHandler { [weak self] in self?.readWorld() }
        checkTimer.resume()
    }

    deinit {
        checkTimer.cancel()
    }

    package func inputDevices() -> [InputDevice] {
        lock.withLock { world.microphones.compactMap { device(named: $0.name) } }
    }

    package func systemInput() -> InputDevice? {
        lock.withLock { world.systemInput.flatMap(device(named:)) }
    }

    package func requestSystemAudioAccess() -> Bool {
        lock.withLock { world.allowsRecording }
    }

    package func requestMicrophoneAccess() -> Bool {
        lock.withLock { world.allowsRecording }
    }

    package func systemAudioCapture(onSamples: @escaping SystemAudioHandler) -> any RestartableCapture {
        VirtualSystemCapture(audio: self, onSamples: onSamples)
    }

    package func microphoneSession(
        of device: InputDevice,
        id: Int,
        voiceProcessing: Bool,
        onSamples: @escaping MicrophoneAudioHandler,
        onDeviceChange: @escaping () -> Void
    ) throws -> any MicrophoneCaptureSession {
        guard !voiceProcessing else { throw AudioLabError("made-up microphones have no voice processing") }
        let session = VirtualMicrophoneSession(device: device, id: id, onDeviceChange: onDeviceChange)
        try lock.withLock {
            guard deviceIDs[device.name] == device.id else { throw AudioLabError("no microphone \(device.name)") }
            sessions = sessions.filter { $0.value != nil } + [Weak(session)]
        }
        session.start(
            ClickStream(
                source: { [weak self] in self?.microphone(device) },
                deliver: { onSamples($0, $1, id) }
            )
        )
        return session
    }

    package func canUseVoiceProcessing(_ device: InputDevice) -> Bool { false }

    package func isOutputPlaying() -> Bool {
        lock.withLock { !world.systemAudio.isEmpty || !world.systemSounds.isEmpty }
    }

    package func onDeviceChange(queue: DispatchQueue, _ handler: @escaping () -> Void) -> () -> Void {
        let key = UUID()
        lock.withLock { watchers[key] = (queue, handler) }
        return { [weak self] in
            guard let self else { return }
            lock.withLock { watchers[key] = nil }
        }
    }

    /// What the system audio plays now.
    fileprivate func systemAudio() -> ClickStream.Source? {
        lock.withLock {
            guard !world.systemAudio.isEmpty || !world.systemSounds.isEmpty else { return nil }
            return ClickStream.Source(tracks: world.systemAudio, sounds: loaded(world.systemSounds), silentUntil: 0)
        }
    }

    /// What `device` hears now; nil once it is unplugged.
    private func microphone(_ device: InputDevice) -> ClickStream.Source? {
        lock.withLock {
            guard deviceIDs[device.name] == device.id,
                let microphone = world.microphones.first(where: { $0.name == device.name })
            else { return nil }
            return ClickStream.Source(
                tracks: microphone.tracks,
                sounds: loaded(microphone.sounds),
                silentUntil: microphone.silentUntil
            )
        }
    }

    /// Called under the lock.
    private func loaded(_ sounds: [VirtualAudioWorld.Sound]) -> [(samples: [Float], startsAt: Double)] {
        sounds.compactMap { sound in self.sounds[sound.file].map { ($0, sound.startsAt) } }
    }

    /// Reads the files of the sounds not read yet. Called under the lock, or before there is any other thread.
    private func loadSounds() throws {
        let files = (world.systemSounds + world.microphones.flatMap(\.sounds)).map(\.file)
        for file in files where sounds[file] == nil {
            sounds[file] = try VirtualAudioWorld.Sound.samples(in: file)
        }
    }

    private func device(named name: String) -> InputDevice? {
        deviceIDs[name].map { InputDevice(id: $0, name: name) }
    }

    private func assignID(to name: String) {
        nextDeviceID += 1
        deviceIDs[name] = nextDeviceID
    }

    /// Takes in the file as the test last wrote it: tells the sessions of a microphone unplugged or changed, and the
    /// watchers, when the microphones or the system input changed.
    private func readWorld() {
        guard let new = try? VirtualAudioWorld.read(from: file) else { return }
        let (changedDevices, watchersToTell) = lock.withLock {
            guard new != world else { return ([AudioDeviceID](), [(queue: DispatchQueue, handler: () -> Void)]()) }
            let old = world
            world = new
            try? loadSounds()
            var changed: [AudioDeviceID] = []
            for microphone in old.microphones {
                guard let id = deviceIDs[microphone.name] else { continue }
                let now = new.microphones.first { $0.name == microphone.name }
                if now == nil { deviceIDs[microphone.name] = nil }
                if now?.sampleRate != microphone.sampleRate { changed.append(id) }
            }
            for microphone in new.microphones where deviceIDs[microphone.name] == nil {
                assignID(to: microphone.name)
            }
            let devicesChanged =
                old.microphones.map(\.name) != new.microphones.map(\.name) || old.systemInput != new.systemInput
            return (changed, devicesChanged ? Array(watchers.values) : [])
        }
        let sessions = lock.withLock { self.sessions.compactMap(\.value) }
        for session in sessions where changedDevices.contains(session.device.id) {
            session.deviceChanged()
        }
        for watcher in watchersToTell {
            // Called only on the queue it was registered with, as Core Audio's device listeners are.
            nonisolated(unsafe) let handler = watcher.handler
            watcher.queue.async { handler() }
        }
    }
}

/// One capture of a made-up microphone.
private final class VirtualMicrophoneSession: MicrophoneCaptureSession, @unchecked Sendable {
    let device: InputDevice
    let id: Int
    let startedAt = uptimeSeconds()
    let usesVoiceProcessing = false
    private let onDeviceChange: () -> Void
    private var stream: ClickStream?

    init(device: InputDevice, id: Int, onDeviceChange: @escaping () -> Void) {
        self.device = device
        self.id = id
        self.onDeviceChange = onDeviceChange
    }

    func start(_ stream: ClickStream) {
        self.stream = stream
    }

    func deviceChanged() {
        onDeviceChange()
    }

    func stop() {
        stream?.stop()
    }
}

/// The made-up system audio.
private final class VirtualSystemCapture: RestartableCapture {
    private let audio: VirtualAudio
    private let onSamples: SystemAudioHandler
    private var stream: ClickStream?

    init(audio: VirtualAudio, onSamples: @escaping SystemAudioHandler) {
        self.audio = audio
        self.onSamples = onSamples
    }

    func start() throws {
        stream = ClickStream(source: { [weak audio] in audio?.systemAudio() }, deliver: onSamples)
    }

    func stop() {
        stream?.stop()
        stream = nil
    }
}

/// What a capture delivers: a buffer at the recording rate every 10 ms of host time, stamped with the host time of its
/// first frame, rendered for that time whenever the timer runs, so that a late run costs latency but never a gap.
/// Nothing is delivered while `source` gives nothing, as from an unplugged device.
private final class ClickStream: @unchecked Sendable {
    struct Source {
        let tracks: [ClickTrack]
        let sounds: [(samples: [Float], startsAt: Double)]
        /// The host time it is silent until.
        let silentUntil: Double

        /// `count` frames from `start`, a host time in seconds.
        func render(from start: Double, count: Int) -> [Float] {
            var samples = ClickTrack.mix(
                tracks,
                from: start,
                count: count,
                sampleRate: sampleRate,
                silentUntil: silentUntil
            )
            for sound in sounds {
                let offset = Int(((start - sound.startsAt) * sampleRate).rounded())
                for frame in 0..<count where frame + offset >= 0 && frame + offset < sound.samples.count {
                    if start + Double(frame) / sampleRate >= silentUntil {
                        samples[frame] += sound.samples[frame + offset]
                    }
                }
            }
            return samples
        }
    }

    private static let queue = DispatchQueue(label: "VirtualAudio.streams", qos: .userInteractive)
    private static let framesPerBuffer = 480

    private let timer = DispatchSource.makeTimerSource(flags: .strict, queue: ClickStream.queue)

    init(source: @escaping () -> Source?, deliver: @escaping ([Float], UInt64) -> Void) {
        let start = hostSecondsNow()
        let bufferSeconds = Double(Self.framesPerBuffer) / sampleRate
        var buffers = 0
        timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        timer.setEventHandler {
            let now = hostSecondsNow()
            while start + Double(buffers + 1) * bufferSeconds <= now {
                let bufferStart = start + Double(buffers) * bufferSeconds
                buffers += 1
                guard let source = source() else { continue }
                deliver(source.render(from: bufferStart, count: Self.framesPerBuffer), hostTime(seconds: bufferStart))
            }
        }
        timer.resume()
    }

    func stop() {
        timer.cancel()
    }
}

private struct Weak<Value: AnyObject> {
    weak var value: Value?

    init(_ value: Value) {
        self.value = value
    }
}
