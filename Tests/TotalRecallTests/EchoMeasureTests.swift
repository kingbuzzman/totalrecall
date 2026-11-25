import Testing

@testable import TotalRecall

/// Measuring the call's echo from loudness, frame by frame, in dB.
struct EchoMeasureTests {
    /// A call that talks and pauses, frame by frame: talking at -20 dB, pausing at -80, in turns of 7 to 25 frames.
    private static let call: [Float] = {
        var noise = Noise(seed: 1)
        var call: [Float] = []
        while call.count < 2_000 {
            let turn = 7 + Int(abs(noise.samples(1, amplitude: 18)[0]))
            call += [Float](repeating: call.count.isMultiple(of: 2) ? -20 : -80, count: turn)
        }
        return call
    }()

    /// The call heard `late` frames late, `level` dB down, over hiss at -90 dB.
    private static func echo(late: Int, level: Float = -30) -> [Float] {
        [Float](repeating: -90, count: late) + call.dropLast(late).map { max($0 + level, -90) }
    }

    @Test func findsHowLateTheEchoIs() {
        let heard = Self.echo(late: 43)

        let found = EchoMeasure.latest(heard: heard.suffix(500), call: Self.call.suffix(640))

        #expect(found?.late == 43)
        #expect((found?.alike ?? 0) > 0.9)
    }

    @Test func findsNothingInAFlatMicrophone() {
        #expect(EchoMeasure.latest(heard: [Float](repeating: -90, count: 500)[...], call: Self.call.suffix(640)) == nil)
    }

    @Test func tellsHowMuchLouderTheEchoIsWhileTheCallTalks() {
        let heard = Self.echo(late: 0)

        #expect(EchoMeasure.rise(of: heard[...], whileCall: Self.call[...]) == 40)
    }

    @Test func tellsThatSomeoneAnsweringIsNoEcho() {
        // Talking into the microphone just while the call pauses.
        let answering = Self.call.map { $0 > -50 ? Float(-90) : -30 }

        #expect((EchoMeasure.rise(of: answering[...], whileCall: Self.call[...]) ?? 0) < 0)
    }

    @Test func tellsNothingWhileTheCallIsSilent() {
        let silent = [Float](repeating: -90, count: 500)

        #expect(EchoMeasure.rise(of: Self.echo(late: 0).suffix(500), whileCall: silent[...]) == nil)
    }

    @Test func tellsWhichCancellerLeavesLessEcho() {
        let more = Self.echo(late: 0, level: -50)
        let less = Self.echo(late: 0, level: -70)

        #expect(EchoMeasure.echoLeft(less[...], over: more[...], whileCall: Self.call[...]) == -20)
        #expect(EchoMeasure.echoLeft(more[...], over: more[...], whileCall: Self.call[...]) == 0)
    }

    @Test func tellsWhichKeepsTheVoiceOnlyLongAfterTheCallPaused() {
        // Both leave a voice at -30 while the call pauses, one 6 dB quieter, after an echo tail of 5 frames that only
        // the first leaves.
        var quietFor = 0
        let (kept, cut) = Self.call.map { level -> (Float, Float) in
            quietFor = level > -50 ? 0 : quietFor + 1
            return quietFor == 0 ? (-90, -90) : quietFor <= 5 ? (-40, -90) : (-30, -36)
        }.reduce(into: ([Float](), [Float]())) {
            $0.0.append($1.0); $0.1.append($1.1)
        }

        let difference = EchoMeasure.voiceKept(
            cut[...],
            over: kept[...],
            heard: kept[...],
            whileCall: Self.call[...],
            quietFrames: 5
        )

        #expect(difference == -6)
    }
}
