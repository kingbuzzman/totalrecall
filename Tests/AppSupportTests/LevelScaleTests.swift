import AppSupport
import Testing

/// The loudness a level graph spans, its top rising with what it shows.
struct LevelScaleTests {
    @Test func keepsTheUsualTopForUsualLevels() {
        let scale = LevelScale(showing: [[-60, -45, -20], [-70]], quietest: -90)

        #expect(scale.loudest == -10)
        #expect(scale.marks == [-30, -50, -70])
    }

    @Test func keepsTheUsualTopWithNothingShown() {
        #expect(LevelScale(showing: [], quietest: -90).loudest == -10)
        #expect(LevelScale(showing: [[]], quietest: -90).loudest == -10)
    }

    @Test(arguments: [
        (Float(-16), Float(-10)),  // -11 with headroom: still fits under the usual top
        (-14, 0),  // -9 with headroom: up to the next 10 dB
        (-3, 10),
        (3, 10),
        (40, 20),  // no higher than the highest top
    ])
    func raisesTheTopAboveTheLoudestLevelWithHeadroom(peak: Float, top: Float) {
        #expect(LevelScale(showing: [[-60], [peak, -50]], quietest: -90).loudest == top)
    }

    @Test func drawsALevelAboveTheUsualTopBelowTheTop() {
        let scale = LevelScale(showing: [[-50, -4]], quietest: -90)

        #expect(scale.share(of: -4) < 1)
        #expect(scale.share(of: -90) == 0)
        #expect(scale.share(of: scale.loudest) == 1)
        #expect(scale.share(of: -200) == 0)
    }

    @Test func movesTheMarksWithTheTop() {
        // Every 20 dB from 20 below the top, none within 10 dB of the bottom, where its label would not fit.
        #expect(LevelScale(showing: [[-8]], quietest: -90).marks == [-20, -40, -60])
        #expect(LevelScale(showing: [[-4]], quietest: -90).marks == [-10, -30, -50, -70])
    }

    @Test func leavesOutLevelsThatAreNotNumbers() {
        let scale = LevelScale(showing: [[-50, .nan, .infinity, -.infinity]], quietest: -90)

        #expect(scale.loudest == -10)
    }
}
