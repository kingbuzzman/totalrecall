/// The loudness a level graph spans, in dB: from a fixed bottom up to a top that rises with what it shows, so that a level
/// louder than usual is drawn as loud as it is rather than flat along the top; and the levels marked across it.
package struct LevelScale: Equatable, Sendable {
    package let quietest: Float
    package let loudest: Float

    /// The top, when nothing shown is louder than fits under it with `headroom` to spare.
    package static let usualLoudest: Float = -10
    /// The highest the top goes: past full scale, as a level summed or boosted can be.
    package static let loudestTop: Float = 20
    /// The room left above the loudest level shown.
    package static let headroom: Float = 5
    /// Marks go every this many dB, down from this far below the top.
    package static let markEvery: Float = 20

    /// The scale for `levels`, from `quietest` up: its top at `usualLoudest`, or, for louder levels, raised to the next
    /// 10 dB above the loudest with `headroom`, `loudestTop` at most. Levels that are not numbers are left out.
    package init(showing levels: [[Float]], quietest: Float) {
        self.quietest = quietest
        let peak = levels.lazy.flatMap { $0 }.filter(\.isFinite).max() ?? quietest
        let raised = ((peak + Self.headroom) / 10).rounded(.up) * 10
        loudest = min(max(Self.usualLoudest, raised), Self.loudestTop)
    }

    /// The levels marked: every `markEvery` dB, from `markEvery` below the top down, above the bottom by more than 10 dB
    /// so that a mark's label fits. At the usual top: -30, -50 and -70.
    package var marks: [Float] {
        Array(stride(from: loudest - Self.markEvery, to: quietest + 10, by: -Self.markEvery))
    }

    /// How far up the graph `level` is, from 0 at the bottom to 1 at the top, held between them.
    package func share(of level: Float) -> Float {
        (min(max(level, quietest), loudest) - quietest) / (loudest - quietest)
    }
}
