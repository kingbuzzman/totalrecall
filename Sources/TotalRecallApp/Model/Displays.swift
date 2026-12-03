import Foundation
import IOKit
import IOKit.pwr_mgt

/// The System Capabilities the power manager publishes, such as whether the graphics are on: the V of a wake's [CDNVA]
/// in `pmset -g log`, missing from the dark wakes, [CDNP], it makes while asleep to check mail and the like (see
/// `GraphicsCheck`). Nil when they can't be read. Asked once a meeting is due, not every second: whether the Mac and its
/// displays are awake comes from macOS's sleep and wake notifications (`Wakefulness`), but a wake the Mac makes while
/// asleep can look, for a moment, as if a display woke, as one did in a 2-second wake in which a meeting started
/// recording.
func systemCapabilities() -> UInt32? {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    defer { IOObjectRelease(root) }
    let capabilities =
        IORegistryEntryCreateCFProperty(root, "System Capabilities" as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? NSNumber
    return capabilities?.uint32Value
}

/// The System Capabilities bit for the graphics.
let graphicsCapability = UInt32(kIOPMSystemCapabilityGraphics)
