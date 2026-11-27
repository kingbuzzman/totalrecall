import CoreGraphics

/// Whether any display is on: none is while the Mac sleeps, in the wakes it makes meanwhile to check mail and the like,
/// or with its lid closed and nothing else plugged in. Only then does a meeting start recording by itself: one started
/// in such a wake is not heard until the Mac is opened, and keeps the meetings after it from being recorded. One still
/// on when a display wakes is recorded then.
func aDisplayIsAwake() -> Bool {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
    var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return false }
    return displays.prefix(Int(count)).contains { CGDisplayIsAsleep($0) == 0 }
}
