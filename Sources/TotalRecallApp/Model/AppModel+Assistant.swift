import AppEngine
import AppSupport
import Foundation

/// The assistant follows the recording going on (see Assistant.swift): from when it starts until it stops, as `state`
/// tells it; its transcript, whatever the transcript window shows; and Settings.
extension AppModel {
    /// A setting changed, such as a calendar turned off, or the assistant turned on. The assistant's own
    /// settings have nothing to do with the calendars, which are not read again for them: its opacity changes many times
    /// a second as its slider moves.
    func settingsChanged(_ notification: Notification) {
        let key = notification.userInfo?[SettingsFile.changedKey] as? String
        // How tall Settings is changes nothing else.
        guard key != AppSettings.Key.settingsHeight else { return }
        if key?.hasPrefix("assistant") != true { readCalendar() }
        assistant.settingsChanged(isRecording: isRecording)
    }

    /// An event of the latest recording's transcript: for the assistant while it records, and for the transcript
    /// window, unless it shows one opened from a file.
    func hearTranscript(_ event: RecordingEngine.Event) {
        if isRecording { assistant.hear(event) }
        if shown.opened == nil { followTranscript(event) }
    }
}
