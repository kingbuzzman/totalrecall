/// How echo cancelling is tuned, as asked, and what it is doing, to watch it: shared by the app with each recording, and
/// with the live check Settings runs, while their echo canceller runs. Used from any thread.
package final class EchoTuning: Sendable {
    /// How late the speakers can reach the microphone and still be found, or set by hand, in seconds.
    package static let longestLateSeconds = 3.0

    package enum Mode: Equatable, Sendable {
        /// The canceller finds how late the call comes back and how long the room echoes, and keeps what removes most.
        case automatic
        /// The call comes back from the speakers this many seconds late, as set by hand; nothing else is tried.
        case manual(lateSeconds: Double)
    }

    /// What the canceller has been doing, the last `seconds` of it.
    package struct Readings: Sendable {
        package static let seconds = 10.0

        /// How loud, in dB, the call was, the microphone as it came in, and the microphone once cleaned: a value every
        /// `frameSeconds`, the newest last.
        package var call: [Float] = []
        package var heard: [Float] = []
        package var cleaned: [Float] = []
        package let frameSeconds: Double
        /// How the canceller takes the call, and what it tries alongside, to remove more echo, if anything.
        package var setup: EchoSetup
        package var trying: EchoSetup?
        /// How late the call comes back, in seconds, when that can be told: how much the microphone rises and falls
        /// like the call is greatest then.
        package var echoLateSeconds: Double?
        /// How much the echo is heard and left over the last seconds; nil while the call does not talk and pause.
        package var score: EchoScore?
        /// When the canceller last added to them.
        package var updated: ContinuousClock.Instant

        /// Keeps the last `seconds` of each.
        mutating func trim() {
            let kept = Int(Self.seconds / frameSeconds)
            guard call.count > kept else { return }
            call.removeFirst(call.count - kept)
            heard.removeFirst(heard.count - kept)
            cleaned.removeFirst(cleaned.count - kept)
        }
    }

    private struct State {
        var mode: Mode
        var readings: Readings?
    }

    private let state: UnfairLockedState<State>

    package init(mode: Mode = .automatic) {
        state = UnfairLockedState(State(mode: mode))
    }

    package var mode: Mode {
        get { state.withLock { $0.mode } }
        set { state.withLock { $0.mode = newValue } }
    }

    /// What the canceller has been doing; nil when none has run for the last second, as no recording or check is on.
    package var readings: Readings? {
        state.withLock { state in
            guard let readings = state.readings, readings.updated.duration(to: .now) < .seconds(1) else { return nil }
            return readings
        }
    }

    /// The canceller's news: how loud each was over the frames it just went through, and how it is doing.
    func report(_ news: Readings) {
        state.withLock { state in
            guard var readings = state.readings, readings.updated.duration(to: news.updated) < .seconds(1) else {
                state.readings = news
                return
            }
            readings.call += news.call
            readings.heard += news.heard
            readings.cleaned += news.cleaned
            readings.trim()
            readings.setup = news.setup
            readings.trying = news.trying
            readings.echoLateSeconds = news.echoLateSeconds
            readings.score = news.score
            readings.updated = news.updated
            state.readings = readings
        }
    }
}

/// How a canceller takes the call: held back `heldBack` samples, it removes the call's echo for `reachSeconds` after.
package struct EchoSetup: Hashable, Sendable {
    package let heldBack: Int
    package let reachSeconds: Double

    /// How long the call is held back, in seconds.
    package var heldBackSeconds: Double { Double(heldBack) / sampleRate }

    /// How late an echo it is held back for, in seconds: one a little later than it is held back; 0 when it is not.
    package var lateSeconds: Double {
        heldBack > 0 ? Double(heldBack + EchoCanceller.leadFrames * EchoCanceller.frameSize) / sampleRate : 0
    }
}

/// How much the call's echo is heard on the microphone, and how much is left once cleaned: how much louder each is
/// while the call talks than while it pauses, in dB.
package struct EchoScore: Equatable, Sendable {
    package let heard: Float
    package let left: Float

    /// How much of the echo the canceller removes.
    package var removed: Float { heard - left }
    /// Whether the echo is heard at all: the microphone gets noticeably louder while the call talks.
    package var isHeard: Bool { heard >= EchoMeasure.noticeable }
    /// Whether what is left is still noticeable.
    package var isLeft: Bool { left >= EchoMeasure.noticeable }
}

/// A value behind an `os_unfair_lock`, sendable however its value is.
private final class UnfairLockedState<Value>: @unchecked Sendable {
    private let lock = UnfairLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.withLock { body(&value) }
    }
}
