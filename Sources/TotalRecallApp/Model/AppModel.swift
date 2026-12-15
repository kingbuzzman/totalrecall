import AppEngine
import AppKit
import AppSupport
import Foundation
import Observation
import Shared
import TotalRecall
import Transcribe
import os

/// What the app is doing, for the menu, the transcript window and the notifications: starts and stops recordings on the
/// `RecordingEngine`, and follows the transcript of the latest one. Like `scripts/record-meetings`, it warns of each of
/// today's meetings on the calendar shortly before it, and starts recording it when it starts if nothing is being
/// recorded; it never stops a recording itself.
@MainActor @Observable
final class AppModel {
    private(set) var state = State.idle {
        didSet {
            assistant.follow(state, language: transcriptLanguage, meeting: meeting.map { ($0.name, $0.directory) })
        }
    }
    /// The meeting being recorded, or the last one, which Continue records into again.
    var meeting: Meeting?
    /// The transcript of the latest recording so far, line by line, and the words still being recognized.
    var transcript: [TranscriptLine] = []
    var liveText = ""
    var lastMessage = ""
    /// Whether the microphone of the recording going on is recorded through voice processing; switched in
    /// AppModel+VoiceProcessing.swift too.
    var usesVoiceProcessing = false
    /// The transcript being switched to another language, while it is (see AppModel+Transcript.swift).
    var languageSwitch: LanguageSwitchStage?
    /// Where the transcript shown comes from, and who may say its lines; finding by voice the lines of a speaker that
    /// are someone else's, while it is, and its work (see AppModel+Speakers.swift).
    var shown = ShownTranscript()
    var voiceSearch: VoiceSearch?
    /// The transcripts recordings are still writing, which are not to be changed in their files.
    @ObservationIgnored var transcriptsBeingWritten = TranscriptsBeingWritten()
    @ObservationIgnored var voiceSearchTask: Task<Void, Never>?
    let speech = SpeechModels()
    /// Recordings being saved, and transcripts going on, the one being recorded included, as `showProgress()` sets them.
    private(set) var savingCount = 0
    private(set) var transcribingCount = 0
    @ObservationIgnored private var progress = RecordingProgress()
    /// Unsaved recordings being saved (see AppModel+UnsavedRecordings.swift).
    @ObservationIgnored var restoringCount = 0 { didSet { showProgress() } }
    /// Partial recordings a crash or a forced quit left unsaved, which the menu offers to save.
    var unsavedRecordings: [(partial: URL, output: URL)] = []
    /// Now, every second, for the warnings and starting meetings. Not observed: anything the menu reads redraws it, and
    /// a redraw closes the submenu open in it, so what the menu shows changes only when it must.
    @ObservationIgnored private(set) var now = Date()
    /// How long the recording has been going, as H:MM:SS, every second while recording and a menu is open; only the
    /// line showing it reads it.
    private(set) var elapsed = "0:00:00"
    /// The menus open, submenus included: the elapsed time only needs updating while one is, and must not while a
    /// submenu is open or about to open (see `updateElapsed()`).
    @ObservationIgnored private var openMenus: [NSMenu] = []
    /// The time the meetings' places in the menu go by, such as whether one is underway: now as of when a meeting last
    /// started or ended.
    private(set) var scheduleTime = Date()
    /// Today's meetings on the calendar, and those recorded (or being recorded) or skipped, which are not started again.
    private(set) var todaysMeetings: [ScheduledMeeting] = []
    private(set) var recordedMeetings: Set<ScheduledMeeting> = []
    private(set) var skippedMeetings: Set<ScheduledMeeting> = []
    /// The calendars whose meetings are recorded, which a meeting started from the menu can be filed under, and the
    /// one it is unless another is picked: the default meeting calendar of Settings.
    private(set) var meetingCalendars: [CalendarSource.Calendar] = []
    private(set) var defaultMeetingCalendar: CalendarSource.Calendar?
    let calendar: CalendarSource

    var isRecording: Bool { state != .idle }
    var isBusy: Bool { savingCount > 0 || transcribingCount > 0 }
    /// Transcripts of recordings that have stopped, still being finished.
    var finishingTranscripts: Int { progress.finishingTranscripts }

    let engine = RecordingEngine(echo: EchoTuning(mode: AppSettings.echoMode), speakers: AppSettings.speakers)
    let notifier = Notifier()
    /// Says what the call is about, and what you could say next, while recording (see AppModel+Assistant.swift).
    let assistant = Assistant()
    let log = Log.recording
    private var clock: Timer?
    /// The meetings already warned of, and when the calendar was last read.
    private var warnedMeetings: Set<ScheduledMeeting> = []
    private var lastCalendarRead = Date.distantPast
    /// How many of today's meetings' starts and ends have passed: when it changes, so do their places in the menu.
    private var boundariesPassed = 0
    /// Since when the Mac has been awake for its user, and the meetings it was opened in the middle of, each asked
    /// about once: see `startDueMeeting()`.
    @ObservationIgnored var wakefulness = Wakefulness()
    @ObservationIgnored var graphicsCheck = GraphicsCheck(graphicsBit: graphicsCapability)
    var askedMeetings: Set<ScheduledMeeting> = []
    /// What `observe` observes, for as long as the model is around.
    var observers: [any NSObjectProtocol] = []
    /// Played with each warning, as `record-meetings` does: one of macOS's own sounds, softly.
    private let chime: NSSound? = {
        let sound = NSSound(contentsOfFile: "/System/Library/Sounds/Glass.aiff", byReference: true)
        sound?.volume = 0.3
        return sound
    }()
    /// Called once nothing is being saved or transcribed any more, for quitting.
    private var whenIdle: (() -> Void)?

    init() {
        calendar = CalendarSource()
        calendar.onChange = { [weak self] in self?.readCalendar() }
        notifier.onAction { [weak self] action, info in self?.perform(action, info) }
        notifier.requestPermission()
        speech.prepare([AppSettings.language])
        findUnsavedRecordings()
        // For every run loop mode: an open menu runs the run loop in its own, in which a timer of the default mode
        // waits, so the elapsed time in the menu would stand still until it is opened again.
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
        observeWakes()
        // On opening the menu, the elapsed time as of now, not of when it was last open.
        for (name, opens) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            observe(name, queue: nil) { model, notification in
                guard let menu = notification.object as? NSMenu else { return }
                model.openMenus.removeAll { $0 === menu }
                if opens { model.openMenus.append(menu) }
                model.updateElapsed()
            }
        }
        // Such as calendars turned off in Settings, or the assistant turned on.
        observe(SettingsFile.didChange) { model, notification in model.settingsChanged(notification) }
        Task {
            await calendar.requestAccess()
            readCalendar()
        }
    }

    /// Starts recording a new meeting named `name`, filed under `calendar`, or the default meeting calendar, stopping
    /// the one being recorded first; when `addsEvent`, as New Meeting does, put on that calendar too.
    func startMeeting(named name: String, on calendar: CalendarSource.Calendar? = nil, addsEvent: Bool = false) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "Meeting" : trimmed
        let filedUnder = calendar ?? defaultMeetingCalendar
        if addsEvent, let target = filedUnder {
            let scheduled = ScheduledMeeting.startingNow(
                title,
                now: Date(),
                minutes: AppSettings.newMeetingMinutes,
                calendar: target.title,
                calendarID: target.id
            )
            do {
                let eventID = try self.calendar.add(scheduled)
                // Recorded already, so that once the calendar reads it back, it is not started again.
                recordedMeetings.insert(scheduled)
                let directory = scheduled.directory(root: AppSettings.recordingsFolder)
                return start(Meeting(name: title, directory: directory, scheduled: scheduled, eventID: eventID))
            } catch {
                log.error(
                    "could not add “\(title, privacy: .public)” to \(target.title, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
                notifier.post(title: "Could not add “\(title)” to \(target.title)", body: error.localizedDescription)
            }
        }
        let directory = RecordingFolder.directory(
            root: AppSettings.recordingsFolder,
            calendar: filedUnder?.title,
            name: title,
            start: Date()
        )
        start(Meeting(name: title, directory: directory, filedUnder: filedUnder?.id))
    }

    /// Records the last meeting again, into its folder, as rec-2, transcript-2 and so on, the way `record-meetings`
    /// does when a meeting is restarted.
    func continueMeeting() {
        guard let meeting else { return startMeeting(named: "") }
        start(meeting)
    }

    func stop() {
        guard isRecording else { return }
        log.info("recording \(self.progress.latest, privacy: .public): stopping, as asked")
        endEvent()
        engine.stop()
        progress.stop()
        showProgress()
    }

    /// Stops recording and calls `done` once every file is saved and every transcript finished, for quitting.
    func stopAndFinish(_ done: @escaping () -> Void) {
        if isRecording { endEvent() }
        progress.stop()
        showProgress()
        clock?.invalidate()
        clock = nil
        engine.stop { [weak self] in
            guard let self, isBusy else { return done() }
            whenIdle = done
        }
    }

    private func start(_ meeting: Meeting) {
        if isRecording {
            endEvent()
            engine.stop()
        }
        let id = progress.startNext()
        self.meeting = meeting
        transcript = []
        liveText = ""
        lastMessage = ""
        followLatestRecording(identifyingSpeakers: AppSettings.identifiesSpeakers, invited: meeting.scheduled)
        usesVoiceProcessing = false
        languageSwitch = nil
        showProgress()
        let request = RecordingEngine.Request(
            id: id,
            directory: meeting.directory,
            format: AppSettings.format,
            microphone: AppSettings.microphone,
            language: meeting.language,
            identifiesSpeakers: AppSettings.identifiesSpeakers,
            trashesAudioOnceTranscribed: AppSettings.trashesAudioOnceTranscribed
        )
        logStart(request, of: meeting)
        // Through the main queue rather than a task each, so the events keep their order.
        engine.start(request) { [weak self] id, event in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event, of: id) } }
        }
    }

    /// Ends the event the app added for the meeting being recorded, if it did, as it stops: to the minute.
    private func endEvent() {
        guard var meeting, let eventID = meeting.eventID, let scheduled = meeting.scheduled else { return }
        let stopped = scheduled.stopped(at: Date())
        do {
            try calendar.moveEnd(ofEvent: eventID, to: stopped.end)
            recordedMeetings.insert(stopped)
            meeting.scheduled = stopped
            self.meeting = meeting
        } catch {
            log.error(
                "could not end “\(meeting.name, privacy: .public)” on the calendar: \(error.localizedDescription, privacy: .public)"
            )
            notifier.post(title: "Could not end “\(meeting.name)” on the calendar", body: error.localizedDescription)
        }
    }

    private func handle(_ event: RecordingEngine.Event, of id: Int) {
        let before = progress.state
        let isLatest = progress.take(event, of: id, at: Date())
        showProgress()
        logEvent(event, of: id)
        switch event {
        case .started:
            guard progress.state != before else { return }
            updateElapsed()
            announceStarted(meeting?.name ?? "")
        case .failedToStart(let reason):
            log.error("could not start recording: \(reason, privacy: .public)")
            announceFailedToRecord(reason)
        case .nothingRecorded, .stopped:
            break
        case .saved(let url):
            announceSaved(url)
            becameIdleIfDone()
        case .failedToSave(let reason):
            log.error("could not save: \(reason, privacy: .public)")
            notifier.post(title: "Could not save the recording", body: reason)
            becameIdleIfDone()
        case .line, .rewritten, .liveText, .transcriptRestarted, .transcriptCaughtUp, .languageSwitchFailed:
            if isLatest { hearTranscript(event) }
        case .message(let message):
            if isLatest { lastMessage = message }
        case .voiceProcessing(let isOn):
            if isLatest { usesVoiceProcessing = isOn }
        case .transcriptStarted(let url):
            transcriptsBeingWritten.started(url, by: id)
            if isLatest { assistant.transcriptStarted(url) }
            if isLatest, shown.opened == nil { shown.file = url }
        case .transcriptFinished(let error):
            transcriptsBeingWritten.finished(by: id)
            if isLatest { transcriptEnded() }
            if let error {
                log.error("transcript stopped: \(error, privacy: .public)")
                if isLatest { lastMessage = "The transcript stopped: \(error)" }
                notifier.post(title: "The transcript stopped", body: error)
            }
            becameIdleIfDone()
        case .audioTrashed(let audio, let trashed, let transcript):
            announceTrashed(audio, to: trashed, keeping: transcript)
        }
    }

    /// Shows where the recordings stand, as `progress` and `restoringCount` say, setting only what changed: any set
    /// redraws the menu.
    func showProgress() {
        set(\.state, to: progress.state)
        set(\.savingCount, to: progress.saving + restoringCount)
        set(\.transcribingCount, to: progress.transcribing)
    }

    func becameIdleIfDone() {
        guard !isBusy, let whenIdle else { return }
        self.whenIdle = nil
        whenIdle()
    }
}

/// Today's meetings: which is next, where each stands, recording or skipping them, and, every second, warning of
/// those about to start and starting the next once it has started.
extension AppModel {
    /// Records a meeting on the calendar now, such as one starting early, stopping what is being recorded first. It
    /// goes in the meeting's own folder, and is not started again when its time comes.
    func record(_ meeting: ScheduledMeeting) {
        skippedMeetings.remove(meeting)
        recordedMeetings.insert(meeting)
        let directory = meeting.directory(root: AppSettings.recordingsFolder)
        start(Meeting(name: meeting.shortTitle, directory: directory, scheduled: meeting))
    }

    /// Leaves a meeting out of recording and warnings, or puts it back.
    func toggleSkipped(_ meeting: ScheduledMeeting) {
        if skippedMeetings.remove(meeting) == nil { skippedMeetings.insert(meeting) }
    }

    /// Reads today's meetings from the calendar again.
    func readCalendar() {
        lastCalendarRead = Date()
        // The settings decoded once, rather than for every calendar and event.
        let saved = AppSettings.calendarRules
        let rules = { (calendar: CalendarSource.Calendar) in AppSettings.rules(for: calendar, in: saved) }
        let calendars = Dictionary(calendar.calendars.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Each set only if it changed: the menu redraws for any change, and a redraw closes the submenu open in it.
        let recorded = calendar.calendars.filter { rules($0).isRecorded }
        set(\.meetingCalendars, to: recorded)
        speech.prepare(recorded.map { rules($0).language })
        let chosen = AppSettings.defaultMeetingCalendar
        let defaultID = MeetingCalendar.resolve(chosen: chosen, recorded: recorded.map(\.id))
        set(\.defaultMeetingCalendar, to: recorded.first { $0.id == defaultID })
        let events = calendar.todaysEvents { rules($0).isRecorded }
        let meetings = MeetingSchedule.meetings(from: events) { calendars[$0].map(rules) ?? CalendarRules() }
        // Compared with the calendar too, which equality leaves out, so that a meeting moved to another is seen.
        if meetings.map(\.calendar) != todaysMeetings.map(\.calendar) || meetings != todaysMeetings {
            todaysMeetings = meetings
            scheduleTime = Date()
        }
        // Yesterday's are of no more use.
        let today = Set(todaysMeetings)
        set(\.recordedMeetings, to: recordedMeetings.intersection(today.union(meeting?.scheduled.map { [$0] } ?? [])))
        set(\.skippedMeetings, to: skippedMeetings.intersection(today))
        warnedMeetings.formIntersection(today)
        askedMeetings.formIntersection(today)
        tick()
    }

    /// Sets the property at `path` to `value`, unless it is that already: any set, even of the same value, redraws the
    /// menu.
    private func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<AppModel, Value>, to value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    /// Every second: warns of the meetings about to start, and starts recording the next one once it has started, or
    /// asks about it (`startDueMeeting()`). Reads the calendar again every minute.
    private func tick() {
        now = Date()
        if now.timeIntervalSince(lastCalendarRead) >= 60 { return readCalendar() }
        updateElapsed()
        let boundaries = todaysMeetings.reduce(0) { $0 + ($1.start <= now ? 1 : 0) + ($1.end <= now ? 1 : 0) }
        if boundaries != boundariesPassed {
            boundariesPassed = boundaries
            scheduleTime = now
        }
        let lead = TimeInterval(AppSettings.warningMinutes * 60)
        let excluded = warnedMeetings.union(recordedMeetings).union(skippedMeetings)
        for meeting in MeetingSchedule.warningsDue(in: todaysMeetings, lead: lead, excluding: excluded, now: now) {
            warnedMeetings.insert(meeting)
            let time = meeting.start.shortTime
            let body =
                AppSettings.recordsAutomatically && !isRecording
                ? "Recording starts at \(time)." : "It starts at \(time)."
            announceWarning(of: meeting, now: now, body: body)
            log.info("warned of “\(meeting.title, privacy: .public)” at \(time, privacy: .public)")
            chime?.stop()
            chime?.play()
        }
        startDueMeeting()
    }

    /// Only while a menu is open, and the pointer on none of its items: a change redraws the menu, which throws off the
    /// highlighted item and closes the submenu open, or about to open, under the pointer.
    private func updateElapsed() {
        guard !openMenus.isEmpty, !openMenus.contains(where: { $0.highlightedItem != nil }),
            case .recording(let since) = state
        else { return }
        elapsed = clockTime(max(0, Int(now.timeIntervalSince(since))), padsHours: false)
    }
}
