import Testing

@testable import AppSupport

/// Whether the Mac has its graphics on, and saying so, once, when that can't be read.
struct GraphicsCheckTests {
    private let graphics: UInt32 = 0x2

    @Test func readsTheGraphicsBit() {
        var check = GraphicsCheck(graphicsBit: graphics)

        #expect(check.hasGraphics(0x1F) == (true, nil))
        #expect(check.hasGraphics(0x1D) == (false, nil))
    }

    @Test func saysOnceThatItCantTellAndLeavesItToTheNotifications() {
        var check = GraphicsCheck(graphicsBit: graphics)

        let first = check.hasGraphics(nil)
        let second = check.hasGraphics(nil)

        #expect(first.isOn)
        #expect(first.warning?.hasPrefix("Can't read whether the Mac is awake") == true)
        #expect(second == (true, nil))
    }
}
