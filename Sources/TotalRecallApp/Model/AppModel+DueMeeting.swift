import AppKit
import AppSupport
import Foundation
import os

/// Recording the meeting whose time has come, or asking about it.
extension AppModel {
    /// Starts recording the next of today's meetings once it has started, if nothing is being recorded, that is on and
    /// the Mac was awake for its user when it started. One the Mac was opened in the middle of is asked about instead,
    /// once (`announceUnderway(_:)`); it can still be recorded from Today in the menu.
    func startDueMeeting() {
        guard AppSettings.recordsAutomatically, !isRecording else { return }
        let excluded = recordedMeetings.union(skippedMeetings).union(askedMeetings)
        guard
            let due = MeetingSchedule.due(in: todaysMeetings, excluding: excluded, now: now, wakefulness: wakefulness)
        else { return }
        // The graphics are asked about only now: a wake the Mac makes while asleep can look, for a moment, as if a
        // display woke.
        let graphics = graphicsCheck.hasGraphics(systemCapabilities())
        if let warning = graphics.warning {
            log.error("\(warning, privacy: .public)")
            notifier.post(title: "Can't tell whether the Mac is awake", body: warning)
        }
        guard graphics.isOn else { return }
        switch due {
        case .record(let meeting):
            log.info("“\(meeting.title, privacy: .public)” started: recording it")
            record(meeting)
        case .ask(let meeting):
            askedMeetings.insert(meeting)
            log.info("“\(meeting.title, privacy: .public)” is underway, the Mac opened in the middle of it: asking")
            announceUnderway(meeting)
        }
    }

    /// Follows whether the Mac is awake for its user, as macOS says each time it or its displays sleep or wake, rather
    /// than looking every second; and reads the calendar again on waking, as it may have changed meanwhile.
    func observeWakes() {
        let wakes: [(Notification.Name, Wakefulness.Change)] = [
            (NSWorkspace.willSleepNotification, .macSlept), (NSWorkspace.didWakeNotification, .macWoke),
            (NSWorkspace.screensDidSleepNotification, .displaysSlept),
            (NSWorkspace.screensDidWakeNotification, .displaysWoke),
        ]
        for (name, change) in wakes {
            observe(name, on: NSWorkspace.shared.notificationCenter) { model, _ in
                model.wakefulness.note(change, at: Date())
                if change == .macWoke { model.readCalendar() }
            }
        }
    }
}
