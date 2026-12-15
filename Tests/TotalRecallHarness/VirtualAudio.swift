import AudioLab
import CoreAudio
import Foundation
import TotalRecall

/// `AudioHardware` made of the `VirtualAudioWorld` a test writes to a file, followed as the test changes it. Each
/// microphone, and the system audio, delivers its click tracks in real time, 10 ms at a time, each buffer stamped with
/// the host time it is heard at, as Core Audio's captures do; a microphone that is unplugged, or changes sample rate,
/// tells its sessions its device changed, and one plugged in again is a new device. Asks no permission, as it records
/// nothing of the Mac's.
final class VirtualAudio: AudioHardware, @unchecked Sendable {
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
    private let checkTimer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "VirtualAudio.world"))

    init(following file: URL) throws {
        self.file = file
        world = try VirtualAudioWorld.read(from: file)
        for microphone in world.microphones { assignID(to: microphone.name) }
        checkTimer.schedule(deadline: .now() + Self.checkInterval, repeating: Self.checkInterval)
        checkTimer.setEventHandler { [weak self] in self?.readWorld() }
        checkTimer.resume()
    }

    func inputDevices() -> [InputDevice] {
        lock.withLock { world.microphones.compactMap { device(named: $0.name) } }
    }

    func systemInput() -> InputDevice? {
        lock.withLock { world.systemInput.flatMap(device(named:)) }
    }

    func requestSystemAudioAccess() -> Bool { true }

    func requestMicrophoneAccess() -> Bool { true }

    func systemAudioCapture(onSamples: @escaping SystemAudioHandler) -> any RestartableCapture {
        VirtualSystemCapture(audio: self, onSamples: onSamples)
    }

    func microphoneSession(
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

    func canUseVoiceProcessing(_ device: InputDevice) -> Bool { false }

    func isOutputPlaying() -> Bool {
        lock.withLock { !world.systemAudio.isEmpty }
    }

    func onDeviceChange(queue: DispatchQueue, _ handler: @escaping () -> Void) -> () -> Void {
        let key = UUID()
        lock.withLock { watchers[key] = (queue, handler) }
        return { [weak self] in
            guard let self else { return }
            lock.withLock { watchers[key] = nil }
        }
    }

    /// What the system audio plays now.
    fileprivate func systemAudio() -> ClickStream.Source? {
        lock.withLock { world.systemAudio.isEmpty ? nil : (world.systemAudio, 0) }
    }

    /// What `device` hears now; nil once it is unplugged.
    private func microphone(_ device: InputDevice) -> ClickStream.Source? {
        lock.withLock {
            guard deviceIDs[device.name] == device.id,
                let microphone = world.microphones.first(where: { $0.name == device.name })
            else { return nil }
            return (microphone.tracks, microphone.silentUntil)
        }
    }

    private func device(named name: String) -> InputDevice? {
        deviceIDs[name].map { InputDevice(id: $0, name: name) }
    }

    @discardableResult
    private func assignID(to name: String) -> AudioDeviceID {
        nextDeviceID += 1
        deviceIDs[name] = nextDeviceID
        return nextDeviceID
    }

    /// Takes in the file as the test last wrote it: tells the sessions of a microphone unplugged or changed, and the
    /// watchers, when the microphones or the system input changed.
    private func readWorld() {
        guard let new = try? VirtualAudioWorld.read(from: file) else { return }
        let (changedDevices, watchersToTell) = lock.withLock {
            guard new != world else { return ([AudioDeviceID](), [(queue: DispatchQueue, handler: () -> Void)]()) }
            let old = world
            world = new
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
        for session in lock.withLock({ sessions.compactMap(\.value) }) where changedDevices.contains(session.device.id)
        {
            session.deviceChanged()
        }
        for watcher in watchersToTell { watcher.queue.async(execute: watcher.handler) }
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

/// Click tracks delivered as a capture delivers them: a buffer at the recording rate every 10 ms of host time, stamped
/// with the host time of its first frame, rendered for that time whenever the timer runs, so that a late run costs
/// latency but never a gap. Nothing is delivered while `source` gives nothing, as from an unplugged device.
private final class ClickStream: @unchecked Sendable {
    /// The tracks it hears, and the host time it is silent until.
    typealias Source = (tracks: [ClickTrack], silentUntil: Double)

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
                let samples = ClickTrack.mix(
                    source.tracks,
                    from: bufferStart,
                    count: Self.framesPerBuffer,
                    sampleRate: sampleRate,
                    silentUntil: source.silentUntil
                )
                deliver(samples, hostTime(seconds: bufferStart))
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
