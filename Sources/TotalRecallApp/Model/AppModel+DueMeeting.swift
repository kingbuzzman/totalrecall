import AppSupport
import Foundation
import os

/// Recording the meeting whose time has come, or asking about it.
extension AppModel {
    /// Starts recording the next of today's meetings once it has started, if nothing is being recorded, that is on and
    /// the Mac was awake for its user when it started. One the Mac was opened in the middle of is asked about instead,
    /// once (`announceUnderway(_:)`); it can still be recorded from Today in the menu.
    func startDueMeeting() {
        let excluded = recordedMeetings.union(skippedMeetings).union(askedMeetings)
        guard AppSettings.recordsAutomatically, !isRecording,
            let next = MeetingSchedule.next(in: todaysMeetings, excluding: excluded, now: now),
            next.start <= now, wakefulness.isAwake
        else { return }
        if wakefulness.sawStart(of: next) {
            log.info("“\(next.title, privacy: .public)” started: recording it")
            record(next)
        } else {
            askedMeetings.insert(next)
            log.info("“\(next.title, privacy: .public)” is underway, the Mac opened in the middle of it: asking")
            announceUnderway(next)
        }
    }
}
