package import AVFAudio
package import Foundation

/// Feeds `AVAudioConverter` one buffer per conversion. Newer SDKs declare the converter's input block `@Sendable`, so it
/// cannot capture the buffer or a "consumed" flag; it captures this instead. The converter calls the block only from
/// inside `convert`, on the calling thread, so nothing here is ever touched by two threads at once. Reuse one per
/// converter, from one thread at a time.
///
/// The converter is handed a copy, not the caller's buffer. A converter that resamples down, such as 48 kHz to 16 kHz,
/// holds back the end of each buffer, which it filters along with the next, and reads it from the buffer it was given,
/// at the next conversion: a caller that reuses its buffer has written the next chunk over it by then, so the end of
/// every chunk was the start of the next, and audio resampled 100 ms at a time came out choppy, 10 dB off. Each copy is
/// kept until the converter has asked for the next, in one of two buffers used in turn, which allocates nothing once
/// they are big enough, as on an audio thread.
package final class ConverterInput: @unchecked Sendable {
    private var pending: AVAudioPCMBuffer?
    private var copies: [AVAudioPCMBuffer?] = [nil, nil]
    private var turn = 0

    package init() {}

    /// Converts `buffer` into `output` with `converter`; returns the converter's error, if any.
    package func convert(
        _ buffer: AVAudioPCMBuffer,
        with converter: AVAudioConverter,
        into output: AVAudioPCMBuffer
    ) -> NSError? {
        guard let copy = copy(buffer) else {
            return NSError(
                domain: "ConverterInput",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "cannot copy \(buffer.frameLength) frames of audio to convert"]
            )
        }
        pending = copy
        defer { pending = nil }
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            guard let next = self.pending else {
                status.pointee = .noDataNow
                return nil
            }
            self.pending = nil
            status.pointee = .haveData
            return next
        }
        return error
    }

    /// `buffer`'s audio in the other of the two copies than last time, as the converter may still read that one; nil if
    /// there is no room for it.
    private func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        turn = 1 - turn
        let copy: AVAudioPCMBuffer
        if let kept = copies[turn], kept.format == buffer.format, kept.frameCapacity >= buffer.frameLength {
            copy = kept
        } else {
            guard let made = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: max(buffer.frameLength, 1))
            else {
                return nil
            }
            copies[turn] = made
            copy = made
        }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (original, kept) in zip(source, destination) {
            guard let data = original.mData, let target = kept.mData else { continue }
            target.copyMemory(from: data, byteCount: Int(original.mDataByteSize))
        }
        for index in destination.indices {
            destination[index].mDataByteSize = source[index].mDataByteSize
        }
        return copy
    }
}
