import CoreAudio
import Foundation

/// A 10 ms tone burst every 100 ms, phase-locked to the host clock, so every device that plays one shares a time grid
/// and a recording can be checked for lost audio, silence and channel sync whichever device produced it.
package struct ClickTrack: Codable, Equatable, Sendable {
    package static let burstSeconds = 0.010
    package static let intervalSeconds = 0.1

    package let pitch: Double
    let offsetSeconds: Double
    let amplitude: Float

    package init(pitch: Double, offsetMilliseconds: Double = 0, gainDecibels: Double = -6) {
        self.pitch = pitch
        offsetSeconds = offsetMilliseconds / 1_000
        amplitude = Float(pow(10, gainDecibels / 20))
    }

    /// The track as one command-line argument, `pitch,offset-seconds,amplitude`, for the player tool; exact, as Swift
    /// prints the shortest digits that read back as the same value.
    package var argument: String {
        "\(pitch),\(offsetSeconds),\(amplitude)"
    }

    /// A track from its `argument`.
    package init?(argument: String) {
        let parts = argument.split(separator: ",")
        guard parts.count == 3, let pitch = Double(parts[0]), let offset = Double(parts[1]),
            let amplitude = Float(parts[2])
        else { return nil }
        self.pitch = pitch
        offsetSeconds = offset
        self.amplitude = amplitude
    }

    /// `tracks` mixed, `count` frames at `sampleRate` from `startSeconds` of host time, silent before `silentUntil`.
    package static func mix(
        _ tracks: [ClickTrack],
        from startSeconds: Double,
        count: Int,
        sampleRate: Double,
        silentUntil: Double = 0
    ) -> [Float] {
        (0..<count).map { frame in
            let seconds = startSeconds + Double(frame) / sampleRate
            return seconds < silentUntil ? 0 : tracks.reduce(0) { $0 + $1.sample(at: seconds) }
        }
    }

    func sample(at seconds: Double) -> Float {
        let phase = (seconds - offsetSeconds).truncatingRemainder(dividingBy: Self.intervalSeconds)
        let positivePhase = phase < 0 ? phase + Self.intervalSeconds : phase
        guard positivePhase < Self.burstSeconds else { return 0 }
        return amplitude * Float(sin(2 * .pi * pitch * positivePhase))
    }
}

/// Plays click tracks on one device. Each buffer is filled for the host time it will be heard at, at the device's
/// current sample rate, so the grid holds through latency and rate changes. The tests run each in a process of its own
/// (see `PlayerProcess`); the player tool is what runs it in-process.
package final class ClickPlayer: @unchecked Sendable {
    private let device: AudioDeviceID
    private let sampleRate: UnsafeMutablePointer<Double>
    private var ioProcID: AudioDeviceIOProcID?
    private var rateListener: AudioObjectPropertyListenerBlock?

    package init(deviceNamed name: String, tracks: [ClickTrack], silentUntil: Double = 0) throws {
        let device = try AudioDevices.requireDevice(named: name)
        self.device = device
        let sampleRate = UnsafeMutablePointer<Double>.allocate(capacity: 1)
        sampleRate.pointee = AudioDevices.nominalSampleRate(device)
        self.sampleRate = sampleRate

        let rateListener: AudioObjectPropertyListenerBlock = { _, _ in
            sampleRate.pointee = AudioDevices.nominalSampleRate(device)
        }
        var rateAddress = AudioDevices.propertyAddress(kAudioDevicePropertyNominalSampleRate)
        AudioObjectAddPropertyListenerBlock(device, &rateAddress, nil, rateListener)
        self.rateListener = rateListener

        try AudioDevices.check(
            AudioDeviceCreateIOProcIDWithBlock(&ioProcID, device, nil) { _, _, _, outputData, outputTime in
                let startSeconds = hostSeconds(outputTime.pointee.mHostTime)
                let rate = sampleRate.pointee
                for buffer in UnsafeMutableAudioBufferListPointer(outputData) {
                    guard let data = buffer.mData, buffer.mNumberChannels > 0 else { continue }
                    let channelCount = Int(buffer.mNumberChannels)
                    let samples = data.assumingMemoryBound(to: Float.self)
                    let frameCount = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channelCount)
                    for frame in 0..<frameCount {
                        let seconds = startSeconds + Double(frame) / rate
                        let value = seconds < silentUntil ? 0 : tracks.reduce(0) { $0 + $1.sample(at: seconds) }
                        for channel in 0..<channelCount { samples[frame * channelCount + channel] = value }
                    }
                }
            },
            "playing on \(name)"
        )
        // A deep buffer of this process's own (totalrecall's reads keep theirs), so a loaded CI machine that runs the
        // player late costs nothing instead of a cycle of silence, which would drop a click. Best effort: a device
        // that refuses it keeps its default.
        var bufferFrames: UInt32 = 2048
        var bufferAddress = AudioDevices.propertyAddress(kAudioDevicePropertyBufferFrameSize)
        AudioObjectSetPropertyData(device, &bufferAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &bufferFrames)
        try AudioDevices.check(AudioDeviceStart(device, ioProcID), "starting \(name)")
    }

    package func stop() {
        if let ioProcID {
            AudioDeviceStop(device, ioProcID)
            AudioDeviceDestroyIOProcID(device, ioProcID)
        }
        ioProcID = nil
        if let rateListener {
            var rateAddress = AudioDevices.propertyAddress(kAudioDevicePropertyNominalSampleRate)
            AudioObjectRemovePropertyListenerBlock(device, &rateAddress, nil, rateListener)
        }
        rateListener = nil
    }
}

package func hostSeconds(_ hostTime: UInt64) -> Double {
    Double(AudioConvertHostTimeToNanos(hostTime)) / 1e9
}

package func hostTime(seconds: Double) -> UInt64 {
    AudioConvertNanosToHostTime(UInt64(seconds * 1e9))
}

/// The host time now, in seconds, the clock click tracks are locked to.
package func hostSecondsNow() -> Double {
    hostSeconds(AudioGetCurrentHostTime())
}
