import AppSupport
import Foundation
import Shared
import TotalRecall

/// The settings, kept in ~/Library/Application Support/TotalRecall/Settings.plist, beside the people the app remembers;
/// Settings changes them through `@Setting` with the same keys.
enum AppSettings {
    /// Where the app keeps what it keeps: its settings, and the people it remembers.
    static let folder = URL.applicationSupportDirectory.appending(path: "TotalRecall")

    /// The people Identify Speakers remembers: the app's own, apart from those `transcribe` remembers.
    static let speakers = folder.appending(path: "speakers.db")

    static let file = SettingsFile(url: folder.appending(path: "Settings.plist"))

    enum Key {
        static let recordingsFolder = "recordingsFolder"
        static let format = "audioFormat"
        static let microphone = "microphone"
        static let language = "language"
        static let identifiesSpeakers = "identifiesSpeakers"
        static let recordsAutomatically = "recordsAutomatically"
        static let warningMinutes = "warningMinutes"
        static let calendarRules = "calendarRules"
        static let defaultMeetingCalendar = "defaultMeetingCalendar"
        static let lastMeetingName = "lastMeetingName"
        static let newMeetingMinutes = "newMeetingMinutes"
        static let trashesAudioOnceTranscribed = "trashesAudioOnceTranscribed"
        static let hidesTranscriptFromCapture = "hidesTranscriptFromCapture"
        static let hidesMenuBarIconFromCapture = "hidesMenuBarIconFromCapture"
        static let tunesEchoByHand = "tunesEchoByHand"
        static let echoLateSeconds = "echoLateSeconds"
        static let assistantIsOn = "assistantIsOn"
        static let assistantAgent = "assistantAgent"
        static let assistantFlashModel = "assistantFlashModel"
        static let assistantCarefulModel = "assistantCarefulModel"
        static let assistantShowsHistory = "assistantShowsHistory"
        static let assistantPlacement = "assistantPlacement"
        static let assistantTopicPrompt = "assistantTopicPrompt"
        static let assistantRepliesPrompt = "assistantRepliesPrompt"
        static let assistantOpacity = "assistantOpacity"
        static let assistantPace = "assistantPace"
        static let assistantShowsAnswersAsWritten = "assistantShowsAnswersAsWritten"
        static let assistantHoldSeconds = "assistantHoldSeconds"
        static let assistantHoldsWhileRead = "assistantHoldsWhileRead"
        static let assistantKeepsTopic = "assistantKeepsTopic"
        static let assistantAboutYou = "assistantAboutYou"
        static let assistantReadsEarlierCalls = "assistantReadsEarlierCalls"
        static let assistantSavesNotes = "assistantSavesNotes"
        static let settingsHeight = "settingsHeight"
    }

    /// How echo cancelling is tuned: automatically, unless set by hand in Settings › Recording to how late the
    /// speakers reach the microphone.
    static var echoMode: EchoTuning.Mode {
        guard flag(Key.tunesEchoByHand, unset: false) else { return .automatic }
        return .manual(lateSeconds: file[Key.echoLateSeconds] as? Double ?? 0)
    }

    /// Whether the menu bar icon, red dot and all, is kept out of screenshots and screen sharing; on unless turned off.
    static var hidesMenuBarIconFromCapture: Bool {
        flag(Key.hidesMenuBarIconFromCapture, unset: true)
    }

    /// Whether the transcript window and the assistant are kept out of screenshots and screen sharing; on unless turned
    /// off.
    static var hidesTranscriptFromCapture: Bool {
        flag(Key.hidesTranscriptFromCapture, unset: true)
    }

    /// Whether the assistant shows while recording; off unless turned on.
    static var assistantIsOn: Bool {
        flag(Key.assistantIsOn, unset: false)
    }

    /// The agent the assistant runs: Claude Code unless changed.
    static var assistantAgent: AssistantAgent {
        (file[Key.assistantAgent] as? String).flatMap(AssistantAgent.init) ?? .claude
    }

    /// Whether the assistant's window lists what the call has been about, as it went; off unless turned on there.
    static var assistantShowsHistory: Bool {
        get { flag(Key.assistantShowsHistory, unset: false) }
        set { file[Key.assistantShowsHistory] = newValue }
    }

    /// Where the assistant's window opens: at the top right of the main display unless changed in Settings › Assistant.
    static var assistantPlacement: AssistantPlacement {
        get { AssistantPlacement(plist: file[Key.assistantPlacement]) }
        set { if newValue != assistantPlacement { file[Key.assistantPlacement] = newValue.plist } }
    }

    /// How visible the assistant's window is while not in use, from 5% to all of it: 85% unless changed in Settings ›
    /// Assistant.
    static let defaultAssistantOpacity = 0.85
    static var assistantOpacity: Double {
        min(1, max(0.05, file[Key.assistantOpacity] as? Double ?? defaultAssistantOpacity))
    }

    /// When the assistant's quick agent suggests replies: when a sentence ends unless changed in Settings › Assistant.
    static var assistantPace: AssistantPace {
        (file[Key.assistantPace] as? String).flatMap(AssistantPace.init) ?? .sentences
    }

    /// Whether the assistant's answers show as they are written, rather than whole once done; off unless turned on.
    static var assistantShowsAnswersAsWritten: Bool {
        flag(Key.assistantShowsAnswersAsWritten, unset: false)
    }

    /// How many seconds each answer of the assistant's stays before a newer one may take its place: 10 unless changed
    /// in Settings › Assistant, 0 for none.
    static let defaultAssistantHoldSeconds = 10
    static let assistantHoldChoices = [0, 5, 10, 15, 20, 30]
    static var assistantHoldSeconds: Int {
        max(0, file[Key.assistantHoldSeconds] as? Int ?? defaultAssistantHoldSeconds)
    }

    /// Whether the assistant's window stays as it is while the pointer is over it; on unless turned off.
    static var assistantHoldsWhileRead: Bool {
        flag(Key.assistantHoldsWhileRead, unset: true)
    }

    /// Whether the assistant keeps the topic in the same words until the subject changes; on unless turned off.
    static var assistantKeepsTopic: Bool {
        flag(Key.assistantKeepsTopic, unset: true)
    }

    /// What the assistant's topic is to say, and its replies: as set in Settings › Assistant, else as it comes.
    static var assistantTopicPrompt: String {
        (file[Key.assistantTopicPrompt] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? AssistantPrompt.defaultTopic
    }

    static var assistantRepliesPrompt: String {
        (file[Key.assistantRepliesPrompt] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? AssistantPrompt.defaultReplies
    }

    /// What You says of themself for the assistant's agents to know, as set in Settings › Assistant; nothing unless set.
    static var assistantAboutYou: String {
        (file[Key.assistantAboutYou] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Whether the assistant's careful agent reads the earlier calls of the meeting first; on unless turned off.
    static var assistantReadsEarlierCalls: Bool {
        flag(Key.assistantReadsEarlierCalls, unset: true)
    }

    /// Whether the assistant leaves its notes of a call next to its transcript; on unless turned off.
    static var assistantSavesNotes: Bool {
        flag(Key.assistantSavesNotes, unset: true)
    }

    /// The model the assistant's `tier` runs: as set, else the agent's own for it.
    static func assistantModel(for tier: AssistantTier) -> String? {
        let key = tier == .flash ? Key.assistantFlashModel : Key.assistantCarefulModel
        return (file[key] as? String)?.trimmingCharacters(in: .whitespaces).nonEmpty
            ?? assistantAgent.defaultModel(for: tier)
    }

    /// Whether meetings on the calendar are recorded when they start; on unless turned off.
    static var recordsAutomatically: Bool {
        flag(Key.recordsAutomatically, unset: true)
    }

    /// How many minutes before each meeting to warn of it, as `record-meetings --warn` does; 5 unless changed, 0 for
    /// no warnings.
    static let defaultWarningMinutes = 5
    static var warningMinutes: Int {
        file[Key.warningMinutes] as? Int ?? defaultWarningMinutes
    }

    /// What to record from each calendar set up in Settings, by calendar identifier. A calendar not set up goes by
    /// `CalendarRules.defaults`, so one added later is recorded too.
    static var calendarRules: [String: CalendarRules] {
        get { CalendarRules.decode(file[Key.calendarRules]) }
        set { file[Key.calendarRules] = CalendarRules.encode(newValue) }
    }

    /// The identifier of the calendar a meeting started from the menu is filed under, as chosen in Settings; nil when
    /// none was chosen.
    static var defaultMeetingCalendar: String? {
        (file[Key.defaultMeetingCalendar] as? String)?.nonEmpty
    }

    /// How long the event New Meeting adds lasts until the meeting is stopped, when its end moves to then; 30 minutes
    /// unless changed.
    static let defaultNewMeetingMinutes = 30
    static let newMeetingLengths = [15, 30, 45, 60, 90, 120]
    static var newMeetingMinutes: Int {
        let minutes = file[Key.newMeetingMinutes] as? Int ?? 0
        return minutes > 0 ? minutes : defaultNewMeetingMinutes
    }

    /// The name last given to New Meeting, which it suggests next time, to be changed or kept.
    static var lastMeetingName: String {
        get { file[Key.lastMeetingName] as? String ?? "" }
        set { file[Key.lastMeetingName] = newValue }
    }

    /// The rules of `calendar`: as set up, or its defaults; a read-only calendar is never recorded, whatever was set.
    static func rules(for calendar: CalendarSource.Calendar) -> CalendarRules {
        rules(for: calendar, in: calendarRules)
    }

    /// The rules of `calendar` among `rules`, as `rules(for:)` gives them.
    static func rules(for calendar: CalendarSource.Calendar, in rules: [String: CalendarRules]) -> CalendarRules {
        var calendarRules = rules[calendar.id] ?? CalendarRules.defaults(isMeetingCalendar: calendar.isMeetingCalendar)
        if calendar.isReadOnly { calendarRules.isRecorded = false }
        return calendarRules
    }

    /// Where the recordings go, as `record-meetings` puts them: ~/Meetings unless changed.
    static let defaultRecordingsFolder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Meetings")
        .path

    static var recordingsFolder: URL {
        URL(filePath: file[Key.recordingsFolder] as? String ?? defaultRecordingsFolder)
    }

    static var format: AudioFormatChoice {
        (file[Key.format] as? String).flatMap(AudioFormatChoice.init) ?? .default
    }

    /// Part of the name of a microphone to prefer whenever it is connected; nil for the system input.
    static var microphone: String? {
        (file[Key.microphone] as? String)?.nonEmpty
    }

    /// The language spoken, such as es or es-MX, unless a calendar says otherwise; nil for transcribe's default, en-US.
    static var language: String? {
        (file[Key.language] as? String)?.trimmingCharacters(in: .whitespaces).nonEmpty
    }

    /// The language spoken in a meeting on the calendar `id`: the calendar's own, if set, else `language`.
    static func language(forCalendar id: String?) -> String? {
        CalendarRules.language(ofCalendar: id, in: calendarRules, defaultLanguage: language)
    }

    /// Whether a recording goes to the Trash once saved and transcribed, keeping only the transcript; on unless turned
    /// off.
    static var trashesAudioOnceTranscribed: Bool {
        flag(Key.trashesAudioOnceTranscribed, unset: true)
    }

    static var identifiesSpeakers: Bool {
        flag(Key.identifiesSpeakers, unset: false)
    }

    /// A setting that is on or off, or `unset` when never set.
    private static func flag(_ key: String, unset: Bool) -> Bool {
        file[key] as? Bool ?? unset
    }
}
