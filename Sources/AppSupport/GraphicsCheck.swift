/// Whether the Mac has its graphics on, from the System Capabilities its power manager publishes, as read: off in the
/// wakes it makes while asleep to check mail and the like, which can look for a moment as if a display woke. When they
/// can't be read, it says so, once, rather than letting the sleep and wake notifications decide alone unseen.
package struct GraphicsCheck: Sendable {
    /// The capability bit for the graphics (`kIOPMSystemCapabilityGraphics`).
    private let graphicsBit: UInt32
    private var hasWarned = false

    package init(graphicsBit: UInt32) {
        self.graphicsBit = graphicsBit
    }

    /// Whether the graphics are on, by `capabilities`, nil when they couldn't be read: then they count as on, so that
    /// the sleep and wake notifications decide alone, and the first time `warning` says so.
    package mutating func hasGraphics(_ capabilities: UInt32?) -> (isOn: Bool, warning: String?) {
        guard let capabilities else {
            defer { hasWarned = true }
            return (
                true,
                hasWarned
                    ? nil
                    : "Can't read whether the Mac is awake from its power manager: meetings start recording by macOS's "
                        + "sleep and wake notifications alone, and may start in a wake the Mac makes while asleep."
            )
        }
        return (capabilities & graphicsBit != 0, nil)
    }
}
