import Foundation
import IOKit
import IOKit.pwr_mgt
import Shared
import Synchronization
import os

/// Whether the system has its graphics on, as the power manager says in the System Capabilities it publishes: the V of
/// a wake's [CDNVA] in `pmset -g log`, missing from the dark wakes, [CDNP], it makes while asleep to check mail and the
/// like. Asked once a meeting is due, not every second: whether the Mac and its displays are awake comes from macOS's
/// sleep and wake notifications (`Wakefulness`), but a wake the Mac makes while asleep can look, for a moment, as if a
/// display woke, as one did in a 2-second wake in which a meeting started recording. When it can't tell, which is
/// logged as an error, once, the notifications decide alone.
func macHasGraphics() -> Bool {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    defer { IOObjectRelease(root) }
    let capabilities =
        IORegistryEntryCreateCFProperty(root, "System Capabilities" as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? NSNumber
    guard let capabilities else {
        let isFirst = missingCapabilitiesLogged.withLock { logged in
            defer { logged = true }
            return !logged
        }
        if isFirst {
            Log.app.error(
                "the power manager's System Capabilities can't be read: the sleep and wake notifications alone tell when awake"
            )
        }
        return true
    }
    return capabilities.uint32Value & UInt32(kIOPMSystemCapabilityGraphics) != 0
}

private let missingCapabilitiesLogged = Mutex(false)
