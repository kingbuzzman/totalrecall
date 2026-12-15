import AppSupport
import SwiftUI
import TotalRecall

/// The last seconds of echo cancelling, scrolling: how loud the call was, and the microphone as heard and as cleaned,
/// the newest on the right. The call is drawn `callLateSeconds` later, where its echo comes, to line the two up.
///
/// Drawn as a level meter is: each level rises at once and falls back at `fallPerSecond`, then is smoothed, so the
/// lines follow speech, not every frame's flicker. The microphone as heard is an area, the cleaned microphone and the
/// call lines over it; the oldest seconds fade out on the left. The graph's top rises with the loudest level shown, and
/// its marks with it (`LevelScale`), so that a loud stretch is drawn as loud as it is, not flat along the top.
///
/// The readings come a quarter of a second at a time; drawn as of `now`, `behindSeconds` behind, they scroll on
/// smoothly in between, each batch there before it comes into view.
struct EchoGraph: View {
    /// How far behind `now` the right edge is: more than the time between batches.
    static let behindSeconds = 0.4
    /// A batch late by more than this is waited for where it is, rather than scrolled past.
    private static let longestWait = 1.0

    let readings: EchoTuning.Readings?
    let callLateSeconds: Double
    let now: ContinuousClock.Instant

    static let callColor = Color(red: 1, green: 0.62, blue: 0.2)
    static let heardColor = Color(red: 0.45, green: 0.6, blue: 0.95)
    static let cleanedColor = Color(red: 0.25, green: 0.6, blue: 1)
    /// The loudness at the bottom of the graph, in dB; the top depends on what it shows (`LevelScale`).
    private static let quietest: Float = -90
    /// A level is drawn only above this: below, there is nothing to hear, and no line along the bottom.
    private static let floor: Float = -89
    /// How fast a level falls back after it peaked, in dB a second, as a meter's needle does.
    private static let fallPerSecond: Float = 150
    /// Frames each level is averaged over, either side, once it has fallen back.
    private static let smoothing = 4
    /// How much of the width, from the left, the oldest levels fade out over.
    private static let fadeShare = 0.15

    var body: some View {
        Canvas { context, size in
            guard let readings else {
                return drawMarks(LevelScale(showing: [], quietest: Self.quietest), in: context, size: size)
            }
            let heard = metered(readings.heard, step: readings.frameSeconds)
            let cleaned = metered(readings.cleaned, step: readings.frameSeconds)
            let call = metered(readings.call, step: readings.frameSeconds)
            let scale = LevelScale(showing: [heard, cleaned, call], quietest: Self.quietest)
            drawMarks(scale, in: context, size: size)
            let sinceUpdate = min(max((now - readings.updated) / .seconds(1), 0), Self.longestWait)
            let plot = Plot(
                size: size,
                step: readings.frameSeconds,
                shift: sinceUpdate - Self.behindSeconds,
                scale: scale
            )
            context.drawLayer { layer in
                layer.clipToLayer { mask in
                    mask.fill(
                        Path(CGRect(origin: .zero, size: size)),
                        with: .linearGradient(
                            Gradient(colors: [.clear, .white]),
                            startPoint: .zero,
                            endPoint: CGPoint(x: size.width * Self.fadeShare, y: 0)
                        )
                    )
                }
                layer.fill(
                    plot.area(heard, late: 0, above: Self.floor),
                    with: .linearGradient(
                        Gradient(colors: [Self.heardColor.opacity(0.32), Self.heardColor.opacity(0.04)]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
                layer.stroke(
                    plot.curves(heard, late: 0, above: Self.floor),
                    with: .color(Self.heardColor.opacity(0.55)),
                    style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)
                )
                layer.stroke(
                    plot.curves(cleaned, late: 0, above: Self.floor),
                    with: .color(Self.cleanedColor),
                    style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
                )
                layer.stroke(
                    plot.curves(call, late: callLateSeconds, above: Self.floor),
                    with: .color(Self.callColor),
                    style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Loudness of the call and your microphone over the last ten seconds")
    }

    /// The levels `scale` marks across, dashed, each with its level on the left.
    private func drawMarks(_ scale: LevelScale, in context: GraphicsContext, size: CGSize) {
        for level in scale.marks {
            let top = size.height * CGFloat(1 - scale.share(of: level))
            var line = Path()
            line.move(to: CGPoint(x: 0, y: top))
            line.addLine(to: CGPoint(x: size.width, y: top))
            context.stroke(
                line,
                with: .color(.secondary.opacity(0.22)),
                style: StrokeStyle(lineWidth: 0.5, dash: [3, 3])
            )
            context.draw(
                Text("\(Int(level)) dB").font(.system(size: 9, weight: .medium)).foregroundStyle(.tertiary),
                at: CGPoint(x: 6, y: top - 2),
                anchor: .bottomLeading
            )
        }
    }

    /// The levels as a meter shows them: rising at once, falling back at `fallPerSecond`, and smoothed; silence, below
    /// the graph, as its bottom, so that it does not pull what is around it down.
    private func metered(_ levels: [Float], step: Double) -> [Float] {
        let fall = Self.fallPerSecond * Float(step)
        let levels = levels.map { max($0, Self.quietest) }
        var held = levels
        for index in held.indices.dropFirst() {
            held[index] = max(levels[index], held[index - 1] - fall)
        }
        guard held.count > 2 * Self.smoothing else { return held }
        return held.indices.map { index in
            let window = held[max(index - Self.smoothing, 0)...min(index + Self.smoothing, held.count - 1)]
            return window.reduce(0, +) / Float(window.count)
        }
    }
}

/// Where levels go in the graph: one every `step` seconds, the newest at the right edge, `shift` seconds further left.
private struct Plot {
    let size: CGSize
    let step: Double
    let shift: Double
    let scale: LevelScale

    /// Smooth curves through the levels, drawn `late` seconds later, broken where they fall to `floor` or below.
    func curves(_ levels: [Float], late: Double, above floor: Float) -> Path {
        var path = Path()
        for run in runs(levels, late: late, above: floor) { addCurve(through: run, to: &path) }
        return path
    }

    /// The area under `curves`, down to the bottom edge.
    func area(_ levels: [Float], late: Double, above floor: Float) -> Path {
        var path = Path()
        for run in runs(levels, late: late, above: floor) {
            guard let first = run.first, let last = run.last else { continue }
            path.move(to: CGPoint(x: first.x, y: size.height))
            path.addLine(to: first)
            addCurve(through: run, to: &path, continuing: true)
            path.addLine(to: CGPoint(x: last.x, y: size.height))
            path.closeSubpath()
        }
        return path
    }

    /// The points of the levels above `floor`, in runs between those that are not, leaving out what is off the graph.
    private func runs(_ levels: [Float], late: Double, above floor: Float) -> [[CGPoint]] {
        let seconds = EchoTuning.Readings.seconds
        var runs: [[CGPoint]] = [[]]
        for (index, level) in levels.enumerated() {
            let age = Double(levels.count - 1 - index) * step + shift - late
            let left = size.width * (1 - age / seconds)
            guard level > floor, left >= -2, left <= size.width + 2 else {
                if !runs[runs.count - 1].isEmpty { runs.append([]) }
                continue
            }
            runs[runs.count - 1].append(CGPoint(x: left, y: y(level)))
        }
        return runs.filter { $0.count > 1 }
    }

    /// A curve through `points`, through the middle of each pair, bent toward each point; from the end of the path, if
    /// `continuing`, which is at the first point.
    private func addCurve(through points: [CGPoint], to path: inout Path, continuing: Bool = false) {
        guard let first = points.first else { return }
        if !continuing { path.move(to: first) }
        for (point, next) in zip(points, points.dropFirst()) {
            path.addQuadCurve(to: CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2), control: point)
        }
        if let last = points.last { path.addLine(to: last) }
    }

    private func y(_ level: Float) -> CGFloat {
        size.height * (1 - CGFloat(scale.share(of: level)))
    }
}
