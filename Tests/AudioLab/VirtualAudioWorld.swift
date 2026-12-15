package import Foundation

/// Audio hardware made up for a test, as it describes it in a file to the harness that records it
/// (`Tests/TotalRecallHarness`): the microphones present and the click tracks each hears, which of them is the system
/// input, and what plays as the system audio. The test writes the file again as it goes, as a user plugs devices in,
/// switches between them, and unplugs them.
package struct VirtualAudioWorld: Codable, Equatable, Sendable {
    package struct Microphone: Codable, Equatable, Sendable {
        package var name: String
        package var tracks: [ClickTrack]
        /// The host time, in seconds, it delivers silence until, like AirPods switching to their call profile.
        package var silentUntil: Double
        /// A change of it is a change of format, which the recorder restarts the microphone for.
        package var sampleRate: Double

        package init(name: String, tracks: [ClickTrack], silentUntil: Double = 0, sampleRate: Double = 48_000) {
            self.name = name
            self.tracks = tracks
            self.silentUntil = silentUntil
            self.sampleRate = sampleRate
        }
    }

    package var microphones: [Microphone]
    package var systemInput: String?
    package var systemAudio: [ClickTrack]

    package init(microphones: [Microphone] = [], systemInput: String? = nil, systemAudio: [ClickTrack] = []) {
        self.microphones = microphones
        self.systemInput = systemInput
        self.systemAudio = systemAudio
    }

    package static func read(from file: URL) throws -> VirtualAudioWorld {
        try JSONDecoder().decode(VirtualAudioWorld.self, from: Data(contentsOf: file))
    }

    /// Writes it whole, so that the harness never reads half of it.
    package func write(to file: URL) throws {
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
}
