package import Foundation

/// Audio hardware made up for a test, as the test describes it in a file to `VirtualAudio`, in the harness's process or
/// its own: the microphones present and what each hears, which of them is the system input, and what plays as the
/// system audio. The test writes the file again as it goes, as a user plugs devices in, switches between them, and
/// unplugs them.
package struct VirtualAudioWorld: Codable, Equatable, Sendable {
    package struct Microphone: Codable, Equatable, Sendable {
        package var name: String
        package var tracks: [ClickTrack]
        /// Recordings it hears, such as speech, over its tracks.
        package var sounds: [Sound]
        /// The host time, in seconds, it delivers silence until, like AirPods switching to their call profile.
        package var silentUntil: Double
        /// A change of it is a change of format, which the recorder restarts the microphone for.
        package var sampleRate: Double

        package init(
            name: String,
            tracks: [ClickTrack] = [],
            sounds: [Sound] = [],
            silentUntil: Double = 0,
            sampleRate: Double = 48_000
        ) {
            self.name = name
            self.tracks = tracks
            self.sounds = sounds
            self.silentUntil = silentUntil
            self.sampleRate = sampleRate
        }
    }

    /// A recording heard once, from `startsAt`, a host time in seconds: mono samples at 48 kHz, in a file as `write`
    /// writes them.
    package struct Sound: Codable, Equatable, Sendable {
        package var file: String
        package var startsAt: Double

        package init(file: URL, startsAt: Double) {
            self.file = file.path
            self.startsAt = startsAt
        }

        /// Writes `samples`, mono at 48 kHz, as a sound's file: 32-bit floats, as they are in memory.
        package static func write(_ samples: [Float], to file: URL) throws {
            try samples.withUnsafeBytes { Data($0) }.write(to: file)
        }

        package static func samples(in file: String) throws -> [Float] {
            let data = try Data(contentsOf: URL(filePath: file))
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
    }

    package var microphones: [Microphone]
    package var systemInput: String?
    package var systemAudio: [ClickTrack]
    package var systemSounds: [Sound]
    /// Whether the user lets the app record the system audio and the microphones.
    package var allowsRecording: Bool

    package init(
        microphones: [Microphone] = [],
        systemInput: String? = nil,
        systemAudio: [ClickTrack] = [],
        systemSounds: [Sound] = [],
        allowsRecording: Bool = true
    ) {
        self.microphones = microphones
        self.systemInput = systemInput
        self.systemAudio = systemAudio
        self.systemSounds = systemSounds
        self.allowsRecording = allowsRecording
    }

    package static func read(from file: URL) throws -> VirtualAudioWorld {
        try JSONDecoder().decode(VirtualAudioWorld.self, from: Data(contentsOf: file))
    }

    /// Writes it whole, so that `VirtualAudio` never reads half of it.
    package func write(to file: URL) throws {
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
}
