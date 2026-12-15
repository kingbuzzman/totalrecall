import AppEngine
import AppSupport
import Foundation
import Shared
import Transcribe
import os

/// Who said the lines of the transcript shown. While a recording's transcript goes on, a speaker it tells apart is
/// named, and their lines go by the name from then on, and once the call is over, the person they are is named it.
/// Once its text file is written for good, or for a transcript opened from one, who said lines is changed in the file:
/// some lines, every line of a speaker, or the lines of a speaker that sound like some marked as someone else's, as
/// when two people were taken for one.
extension AppModel {
    /// What the transcript window calls the transcript: the opened file's meeting, else the latest recording's.
    var transcriptTitle: String {
        shown.opened ?? meeting?.name ?? "TotalRecall"
    }

    /// The folder the transcript shown is in, once it has one.
    var transcriptDirectory: URL? {
        shown.file?.deletingLastPathComponent() ?? meeting?.directory
    }

    /// Whether the transcript shown is the latest recording's still going on, its people told apart: they can be named
    /// then, and only then.
    var namesAsItGoes: Bool { shown.namesAsItGoes }

    /// Whether who said the lines can be changed in the transcript's text file: once written for good, and not while
    /// lines found by voice are waiting to be changed.
    var canChangeSpeakers: Bool { shown.canChangeSpeakers(searching: voiceSearch) }

    /// Whether `label` is someone who can be named as the transcript goes on: not "You", nor the plain "Them" and
    /// "Speaker" of a transcript that tells no one apart.
    func canName(_ label: String) -> Bool { shown.canName(label) }

    /// The recording the transcript is of, if it is still there, to hear its lines' voices in.
    var transcriptAudio: URL? {
        shown.file.flatMap(RecordingFolder.audio(of:))
    }

    /// The names to pick from for who said a line, those `query` is part of (see `SpeakerChoices`).
    func speakerChoices(query: String) -> [SpeakerChoices.Section] {
        var used: [String] = []
        for line in transcript where !used.contains(line.speaker) { used.append(line.speaker) }
        return SpeakerChoices.sections(used: used, invited: shown.invited, remembered: shown.remembered, query: query)
    }

    /// Reads the names of the people remembered afresh, for picking who said a line.
    func readRememberedNames() {
        shown.remembered = (try? SpeakerDatabase(url: AppSettings.speakers).people().compactMap(\.name)) ?? []
    }

    /// Starts following the latest recording's transcript: nothing opened, nothing being found, and those invited to
    /// its meeting, if it is one on the calendar.
    func followLatestRecording(identifyingSpeakers: Bool, invited meeting: ScheduledMeeting?) {
        cancelVoiceSearch()
        shown = ShownTranscript(
            identifiesSpeakers: identifyingSpeakers,
            invited: meeting.map(calendar.invited(to:)) ?? []
        )
    }

    /// The latest recording's transcript is complete, or stopped short: its file is written for good.
    func transcriptEnded() {
        languageSwitch = nil
        if shown.opened == nil { shown.isFinished = true }
    }

    // MARK: - Naming as it goes on

    /// Names whoever the transcript going on calls `label`, on `side`: their lines so far go by `name` in the window
    /// at once, and in the file once the call is over, as do those to come.
    func name(_ label: String, on side: TranscriptLine.Side, as name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard canName(label), !name.isEmpty, name != label else { return }
        log.info("naming \(label, privacy: .public) \(name, privacy: .public)")
        engine.nameSpeaker(label, isYours: side == .you, as: name)
        transcript = transcript.map { $0.speaker == label && $0.side == side ? $0.said(by: name) : $0 }
    }

    // MARK: - Changing the file

    /// Opens a transcript's text file in the window, in place of the latest recording's, to change who said its lines.
    /// Lines of "You", of whoever is remembered as you, or of someone not remembered on your microphone ("Mic A"), are
    /// yours.
    func openTranscript(_ url: URL) {
        guard !transcriptsBeingWritten.contains(url) else {
            lastMessage =
                "\(url.lastPathComponent) is still being written: open it to change who said its lines once its "
                + "transcript is complete."
            return
        }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            lastMessage = "Could not open \(url.lastPathComponent): \(error.localizedDescription)"
            return
        }
        cancelVoiceSearch()
        let remembered = (try? SpeakerDatabase(url: AppSettings.speakers).people()) ?? []
        let yours = Set(remembered.filter(\.isYou).compactMap(\.name))
        transcript = TranscriptFile.lines(of: text).map { TranscriptLine(opening: $0, yours: yours) }
        liveText = ""
        lastMessage = ""
        let folder = url.deletingLastPathComponent()
        shown = ShownTranscript(
            file: url,
            isFinished: true,
            opened: folder.lastPathComponent,
            invited: calendar.invited(toMeetingIn: folder)
        )
        log.info("opened the transcript \(url.path, privacy: .public)")
    }

    /// Changes who said the lines at `rows` to `name`, in the window and the file; false if they couldn't be.
    @discardableResult
    func changeSpeaker(of rows: IndexSet, to name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard canChangeSpeakers, !name.isEmpty else { return false }
        var lines = transcript
        for row in rows where lines.indices.contains(row) && !lines[row].speaker.isEmpty {
            lines[row] = lines[row].said(by: name)
        }
        return write(lines)
    }

    /// Changes who said every line of `label` on `side` to `name`. Someone remembered without a name, as "Them 52",
    /// is named it too, if those lines sound like them (`nameRemembered`).
    func changeSpeaker(_ label: String, on side: TranscriptLine.Side, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard canChangeSpeakers, !name.isEmpty else { return }
        let rows = transcript.indices.filter { transcript[$0].speaker == label && transcript[$0].side == side }
        guard changeSpeaker(of: IndexSet(rows), to: name), let person = SpeakerChoices.rememberedNumber(label) else {
            return
        }
        nameRemembered(person, label: label, lines: rows, on: side, as: name)
    }

    /// Writes `lines` as the transcript, in the window and its file, unless the file changed since it was read, as
    /// when another app edited it: then it is left alone, and the window keeps showing what it had. False if not
    /// written.
    private func write(_ lines: [TranscriptLine]) -> Bool {
        guard let file = shown.file else { return false }
        // Never over a transcript still being written: what it writes next would be lost, and this change with it.
        guard !transcriptsBeingWritten.contains(file) else {
            lastMessage = "\(file.lastPathComponent) is still being written: change it once its transcript is complete."
            return false
        }
        do {
            guard try TranscriptFile.rewrite(file, from: transcript, to: lines) else {
                lastMessage = "\(file.lastPathComponent) changed since it was read: open it again to change it."
                return false
            }
            transcript = lines
            lastMessage = ""
            return true
        } catch {
            lastMessage = "Could not change \(file.lastPathComponent): \(error.localizedDescription)"
            log.error(
                "could not change \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    /// The lines of one remembered speaker a transcript says are theirs that are heard to tell it is them: the
    /// longest, as many as this.
    private static let linesToTellBy = 10

    /// Names `person`, whom the transcript calls `label` ("Them 52"), `name`, if they have no name yet and their voice
    /// is the one in `rows`, on `side`, heard from the recording in the background: a transcript's number may be
    /// another database's, such as `transcribe`'s, or one since given to someone else (`SpeakerDatabase.sounds`).
    private func nameRemembered(
        _ person: Int,
        label: String,
        lines rows: [Int],
        on side: TranscriptLine.Side,
        as name: String
    ) {
        guard let audio = transcriptAudio else {
            lastMessage =
                "\(label) in People isn't named \(name): the recording isn't there to tell it's them by voice."
            return
        }
        let longest = rows.sorted { transcript[$0].text.count > transcript[$1].text.count }.prefix(Self.linesToTellBy)
        let spans = spans(of: Array(longest), on: side == .you ? 0 : 1)
        Task { [weak self] in
            // Away from the main thread, which hearing the lines would hold up.
            let heard = await Task.detached(priority: .userInitiated) { () -> Result<[[Float]?], any Error> in
                do {
                    return .success(try await LineVoices.prints(of: spans, in: audio))
                } catch {
                    return .failure(error)
                }
            }.value
            self?.nameRemembered(person, label: label, as: name, ifTheirVoiceIsIn: heard)
        }
    }

    private func nameRemembered(
        _ person: Int,
        label: String,
        as name: String,
        ifTheirVoiceIsIn heard: Result<[[Float]?], any Error>
    ) {
        do {
            let database = try SpeakerDatabase(url: AppSettings.speakers)
            guard try database.person(person)?.name == nil else { return }
            guard try database.sounds(like: person, prints: try heard.get().compactMap(\.self)) else {
                lastMessage =
                    "\(label) in People isn't named \(name): who's \(label) there doesn't sound like these lines."
                return
            }
            try database.rename(person, to: name)
        } catch {
            lastMessage = "Could not name \(label) \(name): \(error.localizedDescription)"
            log.error("could not name \(label, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Finding the lines of a speaker that are someone else's by their voice.
extension AppModel {
    /// Starts finding which lines of the speaker of `rows` are `name`'s, `rows` being some of them; next, some lines
    /// that are the speaker's own are asked for (`findByVoice(others:)`).
    func findByVoice(theirs rows: IndexSet, name: String) {
        guard let search = VoiceSearch(theirs: Array(rows), name: name, in: transcript) else { return }
        cancelVoiceSearch()
        voiceSearch = search
    }

    /// Whether `rows` can be the lines of a voice search's speaker that are their own: enough of them, all theirs,
    /// none marked as someone else's.
    func canBeOthers(_ rows: IndexSet) -> Bool {
        voiceSearch?.canBeOthers(Array(rows), in: transcript, fewest: LineVoices.fewestMarked) ?? false
    }

    /// Goes on finding, `rows` being lines that are the speaker's own: hears every line of theirs from the recording,
    /// in the background, and sorts them.
    func findByVoice(others rows: IndexSet) {
        guard canBeOthers(rows), var search = voiceSearch, let audio = transcriptAudio else { return }
        search.listen(others: Array(rows), in: transcript)
        let spans = spans(of: search.lines, on: search.channel)
        voiceSearch = search
        log.info(
            "finding \(search.name, privacy: .public) among \(search.rest.count) lines of \(search.label, privacy: .public)"
        )
        voiceSearchTask = Task { [weak self] in
            let progress: @Sendable (Int) -> Void = { done in
                Task { @MainActor in self?.heard(done) }
            }
            // Away from the main thread, which hearing a long meeting's lines would hold up for seconds.
            let work = Task.detached(priority: .userInitiated) { () -> Result<[[Float]?], any Error> in
                do {
                    return .success(try await LineVoices.prints(of: spans, in: audio, progress: progress))
                } catch {
                    return .failure(error)
                }
            }
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled else { return }
            self?.sort(by: result)
        }
    }

    /// Where in the recording the lines at `rows` were said, on `channel`.
    private func spans(of rows: [Int], on channel: Int) -> [LineVoices.Span] {
        let stretches = TranscriptLine.stretches(of: transcript)
        return rows.map { row in
            stretches[row].map { LineVoices.Span(channel: channel, start: $0.start, end: $0.end) }
                ?? LineVoices.Span(channel: channel, start: 0, end: 0)
        }
    }

    /// `done` of the lines have been heard.
    private func heard(_ done: Int) {
        voiceSearch?.heard(done)
    }

    /// Sorts the rest of the speaker's lines by the prints of the search's lines, as heard; or gives up.
    private func sort(by heard: Result<[[Float]?], any Error>) {
        guard var search = voiceSearch else { return }
        switch heard {
        case .success(let prints):
            guard search.sort(by: prints, fewest: LineVoices.fewestMarked, split: LineVoices.split) else {
                voiceSearch = nil
                lastMessage =
                    "The lines marked are too short to tell a voice by: mark longer ones, "
                    + "\(LineVoices.fewestMarked) of each at least."
                return
            }
            voiceSearch = search
        case .failure(let error):
            voiceSearch = nil
            lastMessage = "Could not hear the lines' voices: \(error.localizedDescription)"
            log.error("could not hear the lines' voices: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Changes who said the lines marked as theirs and those found to sound like them, then stops the search.
    func applyVoiceSearch() {
        guard let search = voiceSearch, let rows = search.linesToChange else { return }
        voiceSearch = nil
        changeSpeaker(of: IndexSet(rows), to: search.name)
    }

    func cancelVoiceSearch() {
        voiceSearchTask?.cancel()
        voiceSearchTask = nil
        voiceSearch = nil
    }
}
