package import Foundation

/// The tallest a view has been over the last `span` seconds: it grows at once, and shrinks only once it has been
/// shorter for that long, so that what is below it does not jump about as its text changes.
package struct HeldHeight: Equatable, Sendable {
    package let span: TimeInterval
    /// The height now, and those before it, each with when it stopped being the height; none older than `span`.
    private var current: Double = 0
    private var earlier: [Earlier] = []

    private struct Earlier: Equatable, Sendable {
        let height: Double
        let until: Date
    }

    package init(span: TimeInterval) {
        self.span = span
    }

    /// The view is `height` tall as of `time`.
    package mutating func measure(_ height: Double, at time: Date) {
        guard height != current else { return }
        earlier = earlier.filter { $0.until > time.addingTimeInterval(-span) && $0.height > height }
        earlier.append(Earlier(height: current, until: time))
        current = height
    }

    /// How tall it is to be at `time`: the tallest it has been since `span` seconds before.
    package func height(at time: Date) -> Double {
        earlier.filter { $0.until > time.addingTimeInterval(-span) }.map(\.height).reduce(current, max)
    }

    /// When the height it is to be next goes down, if it will; nil if it is as short as it will get.
    package func nextShrink(after time: Date) -> Date? {
        earlier.map { $0.until.addingTimeInterval(span) }.filter { $0 > time }.min()
    }
}
