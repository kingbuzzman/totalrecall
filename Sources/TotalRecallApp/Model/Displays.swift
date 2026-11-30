import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt
import Shared
import Synchronization
import os

/// Whether the Mac is awake for its user, with a display on: not while it sleeps, nor in the wakes it makes meanwhile to
/// check mail and the like, nor with its lid closed and nothing else plugged in. Only then does a meeting start
/// recording by itself: one started in such a wake is not heard until the Mac is opened, and keeps the meetings after
/// it from being recorded. One still on when a display wakes is asked about then (`Wakefulness`).
///
/// Core Graphics alone can't tell those wakes from being awake: it can take a display for awake in them, as it did in a
/// 2-second one in which a meeting started recording, so the power manager is asked first (`hasGraphics()`).
func aDisplayIsAwake() -> Bool {
    guard hasGraphics() else { return false }
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
    var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return false }
    return displays.prefix(Int(count)).contains { CGDisplayIsAsleep($0) == 0 }
}

/// Whether the system has its graphics on, as the power manager says in the System Capabilities it publishes: the V of
/// a wake's [CDNVA] in `pmset -g log`, missing from the dark wakes, [CDNP], it makes while asleep. When it can't tell,
/// which is logged as an error, once, the displays decide alone.
private func hasGraphics() -> Bool {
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
            Log.app.error("the power manager's System Capabilities can't be read: the displays alone tell when awake")
        }
        return true
    }
    return capabilities.uint32Value & UInt32(kIOPMSystemCapabilityGraphics) != 0
}

private let missingCapabilitiesLogged = Mutex(false)
