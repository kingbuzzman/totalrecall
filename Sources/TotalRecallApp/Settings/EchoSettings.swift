import SwiftUI
import TotalRecall

/// Echo cancelling, in Settings › Recording: the call and the microphone, as heard and as cleaned, live, what the
/// canceller makes of them, and how it is tuned: automatically, or by hand, to how late the speakers reach the
/// microphone. While it shows and nothing is being recorded, it listens to both, keeping nothing.
struct EchoSettings: View {
    @Environment(AppModel.self) private var model
    @Setting(AppSettings.Key.tunesEchoByHand) private var tunesByHand = false
    @Setting(AppSettings.Key.echoLateSeconds) private var lateSeconds = 0.0
    @State private var problem: String?

    var body: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                let readings = model.echoReadings
                VStack(alignment: .leading, spacing: 8) {
                    EchoGraph(readings: readings, callLateSeconds: shownLate(readings)).frame(height: 120)
                    legend(readings)
                    Text(status(readings)).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Picker("Tuning", selection: $tunesByHand) {
                        Text("Automatic").tag(false)
                        Text("By hand").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: tunesByHand) { _, byHand in
                        if byHand { lateSeconds = automaticLate(readings) }
                        model.tuneEcho()
                    }
                    slider(readings)
                }
            }
        } header: {
            Text("Echo")
        } footer: {
            Text(
                "What your microphone picks up from your speakers is removed. Automatic finds how late it comes, and "
                    + "how long your room echoes, by trying settings side by side and keeping what removes most. By hand, "
                    + "move the slider until the call's line sits over its echo in your microphone's. With nothing "
                    + "recording, this listens while it shows, and keeps nothing."
            )
            .foregroundStyle(.secondary)
        }
        .onAppear(perform: check)
        .onDisappear { model.stopCheckingEcho() }
        .onChange(of: model.isRecording) { _, isRecording in
            if !isRecording { check() }
        }
    }

    private func check() {
        problem = nil
        model.checkEcho { problem = $0 }
    }

    private func slider(_ readings: EchoTuning.Readings?) -> some View {
        let late = tunesByHand ? lateSeconds : automaticLate(readings)
        return LabeledContent {
            Slider(
                value: Binding(
                    get: { late },
                    set: {
                        lateSeconds = $0
                        model.tuneEcho()
                    }
                ),
                in: 0...EchoTuning.longestLateSeconds,
                step: 0.01
            )
            .disabled(!tunesByHand)
        } label: {
            Text("Speakers reach the mic \(late, format: .number.precision(.fractionLength(2))) s late")
                .monospacedDigit()
        }
    }

    private func legend(_ readings: EchoTuning.Readings?) -> some View {
        let late = shownLate(readings)
        let call = late > 0 ? "Call, drawn \(late.formatted(.number.precision(.fractionLength(2)))) s later" : "Call"
        return HStack(spacing: 14) {
            key(call, EchoGraph.callColor)
            key("Your mic", EchoGraph.heardColor)
            key("Echo removed", EchoGraph.cleanedColor)
        }
        .font(.caption)
    }

    private func key(_ title: String, _ color: Color) -> some View {
        Label {
            Text(title)
        } icon: {
            Circle().fill(color).frame(width: 8, height: 8)
        }
    }

    /// How late the call's line is drawn: as set by hand, or as the canceller found the echo.
    private func shownLate(_ readings: EchoTuning.Readings?) -> Double {
        tunesByHand ? lateSeconds : readings?.echoLateSeconds ?? 0
    }

    /// How late the canceller takes the speakers to reach the microphone: as found, or as it holds the call back.
    private func automaticLate(_ readings: EchoTuning.Readings?) -> Double {
        guard let readings else { return lateSeconds }
        return readings.echoLateSeconds ?? readings.setup.lateSeconds
    }

    private func status(_ readings: EchoTuning.Readings?) -> String {
        guard let readings else {
            return problem ?? (model.isRecording ? "Starting…" : "Listening to your microphone and the call…")
        }
        guard let score = readings.score else {
            return "Waiting for the call to talk and pause. To try it now, play something with speech on your speakers."
        }
        guard score.isHeard, let late = readings.echoLateSeconds else {
            return "No echo heard: your microphone doesn't pick up the call."
        }
        let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))
        var text = "Echo heard \(late.formatted(.number.precision(.fractionLength(2)))) s late: "
        text += "\(Double(max(score.removed, 0)).formatted(number)) dB of it removed"
        text += score.isLeft ? ", \(Double(score.left).formatted(number)) dB left." : "."
        if let trying = readings.trying {
            text +=
                " Trying the call held back \(trying.heldBackSeconds.formatted(.number.precision(.fractionLength(2)))) s"
            text += ", reaching \(trying.reachSeconds.formatted(.number.precision(.fractionLength(2)))) s."
        }
        return text
    }
}
