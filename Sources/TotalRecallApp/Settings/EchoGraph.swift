import SwiftUI
import TotalRecall

/// The last seconds of echo cancelling, scrolling: how loud the call was, and the microphone as heard and as cleaned,
/// the newest on the right. The call is drawn `callLateSeconds` later, where its echo comes, to line the two up.
struct EchoGraph: View {
    let readings: EchoTuning.Readings?
    let callLateSeconds: Double

    static let callColor = Color.orange
    static let heardColor = Color.blue.opacity(0.35)
    static let cleanedColor = Color.blue
    /// The loudness shown, in dB, from the bottom to the top.
    private static let quietest: Float = -90
    private static let loudest: Float = -10

    var body: some View {
        Canvas { context, size in
            guard let readings else { return }
            for level in stride(from: Self.quietest + 20, to: Self.loudest, by: 20) {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y(level, in: size)))
                line.addLine(to: CGPoint(x: size.width, y: y(level, in: size)))
                context.stroke(line, with: .color(.secondary.opacity(0.2)), lineWidth: 0.5)
            }
            let step = readings.frameSeconds
            context.stroke(
                trace(readings.call, step: step, late: callLateSeconds, in: size),
                with: .color(Self.callColor)
            )
            context.stroke(trace(readings.heard, step: step, late: 0, in: size), with: .color(Self.heardColor))
            context.stroke(trace(readings.cleaned, step: step, late: 0, in: size), with: .color(Self.cleanedColor))
        }
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel("Loudness of the call and your microphone over the last ten seconds")
    }

    /// A line through `levels`, one every `step` seconds, the newest at the right edge, drawn `late` seconds later.
    private func trace(_ levels: [Float], step: Double, late: Double, in size: CGSize) -> Path {
        let seconds = EchoTuning.Readings.seconds
        var path = Path()
        for (index, level) in levels.enumerated() {
            let age = Double(levels.count - 1 - index) * step - late
            let point = CGPoint(x: size.width * (1 - age / seconds), y: y(level, in: size))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    private func y(_ level: Float, in size: CGSize) -> CGFloat {
        let share = (min(max(level, Self.quietest), Self.loudest) - Self.quietest) / (Self.loudest - Self.quietest)
        return size.height * (1 - CGFloat(share))
    }
}
