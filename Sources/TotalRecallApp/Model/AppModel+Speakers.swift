import AppSupport
import Foundation
import Shared
import Transcribe
import os

/// Where the transcript shown comes from, and who may say its lines.
struct ShownTranscript {
    /// Its text file, once known: the latest recording's, or one opened.
    var file: URL?
    /// Whether its file is written for good, so who said its lines can be changed in it.
    var isFinished = false
    /// What the window calls one opened from a file; nil for the latest recording's.
    var opened: String?
    /// Whether the latest recording tells people apart, so they can be named as it goes on.
    var identifiesSpeakers = false
    /// Who was invited to its meeting, and the names of the people remembered, to pick from for who said a line.
    var invited: [String] = []
    var remembered: [String] = []
}

/// Finding which of a speaker's lines, `label`'s, are someone else's, `name`'s, by their voice: some lines marked as
/// theirs, then some as the speaker's own, then each of the rest heard, from the recording, and sorted by which of the
/// two it sounds like (see `LineVoices.split`), for those found to be changed, or not.
struct VoiceSearch: Equatable {
    enum Stage: Equatable {
        /// Waiting for lines that are the speaker's own.
        case needsOthers
        /// Hearing the lines: how many of how many.
        case listening(done: Int, total: Int)
        /// These lines sound like `name`.
        case found([Int])
    }

    let name: String
    let label: String
    let side: TranscriptLine.Side
    let theirs: [Int]
    var others: [Int] = []
    var stage = Stage.needsOthers
}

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
    var namesAsItGoes: Bool {
        shown.opened == nil && shown.file != nil && !shown.isFinished && shown.identifiesSpeakers
    }

    /// Whether who said the lines can be changed in the transcript's text file: once written for good, and not while
    /// lines found by voice are waiting to be changed.
    var canChangeSpeakers: Bool {
        shown.isFinished && shown.file != nil && voiceSearch.map { $0.stage == .needsOthers } ?? true
    }

    /// Whether `label` is someone who can be named as the transcript goes on: not "You", nor the plain "Them" and
    /// "Speaker" of a transcript that tells no one apart.
    func canName(_ label: String) -> Bool {
        namesAsItGoes && !["", "You", "Them", "Speaker"].contains(label)
    }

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
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            lastMessage = "Could not open \(url.lastPathComponent): \(error.localizedDescription)"
            return
        }
        cancelVoiceSearch()
        let remembered = (try? SpeakerDatabase(url: AppSettings.speakers).people()) ?? []
        let yours = Set(["You"] + remembered.filter(\.isYou).compactMap(\.name))
        transcript = Self.lines(of: text).map { written in
            let line = TranscriptLine(parsing: written)
            return TranscriptLine(
                time: line.time,
                speaker: line.speaker,
                text: line.text,
                heardOn: yours.contains(line.speaker) || line.speaker.hasPrefix("Mic ") ? .you : .them
            )
        }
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

    /// Changes who said the lines at `rows` to `name`, in the window and the file.
    func changeSpeaker(of rows: IndexSet, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard canChangeSpeakers, !name.isEmpty else { return }
        var lines = transcript
        for row in rows where lines.indices.contains(row) && !lines[row].speaker.isEmpty {
            lines[row] = lines[row].said(by: name)
        }
        write(lines)
    }

    /// Changes who said every line of `label` on `side` to `name`. Someone remembered without a name, as "Them 52",
    /// is named it too.
    func changeSpeaker(_ label: String, on side: TranscriptLine.Side, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard canChangeSpeakers, !name.isEmpty else { return }
        let rows = IndexSet(
            transcript.indices.filter { transcript[$0].speaker == label && transcript[$0].side == side }
        )
        changeSpeaker(of: rows, to: name)
        guard let person = SpeakerChoices.rememberedNumber(label) else { return }
        do {
            let database = try SpeakerDatabase(url: AppSettings.speakers)
            if try database.person(person)?.name == nil { try database.rename(person, to: name) }
        } catch {
            lastMessage = "Could not name \(label) \(name): \(error.localizedDescription)"
        }
    }

    /// Writes `lines` as the transcript, in the window and its file, unless the file changed since it was read, as
    /// when another app edited it: then it is left alone, and the window keeps showing what it had.
    private func write(_ lines: [TranscriptLine]) {
        guard let file = shown.file else { return }
        do {
            let onDisk = Self.lines(of: try String(contentsOf: file, encoding: .utf8))
            guard onDisk == transcript.map(\.written) else {
                lastMessage = "\(file.lastPathComponent) changed since it was read: open it again to change it."
                return
            }
            try Data(lines.map { $0.written + "\n" }.joined().utf8).write(to: file, options: .atomic)
            transcript = lines
            lastMessage = ""
        } catch {
            lastMessage = "Could not change \(file.lastPathComponent): \(error.localizedDescription)"
            log.error(
                "could not change \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    /// A text file's lines, without the newline each ends with.
    private static func lines(of text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }
}

/// Finding the lines of a speaker that are someone else's by their voice.
extension AppModel {
    /// Starts finding which lines of the speaker of `rows` are `name`'s, `rows` being some of them; next, some lines
    /// that are the speaker's own are asked for (`findByVoice(others:)`).
    func findByVoice(theirs rows: IndexSet, name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard let first = rows.first, transcript.indices.contains(first), !name.isEmpty else { return }
        cancelVoiceSearch()
        voiceSearch = VoiceSearch(
            name: name,
            label: transcript[first].speaker,
            side: transcript[first].side,
            theirs: Array(rows)
        )
    }

    /// Whether `rows` can be the lines of a voice search's speaker that are their own: enough of them, all theirs,
    /// none marked as someone else's.
    func canBeOthers(_ rows: IndexSet) -> Bool {
        guard let search = voiceSearch, search.stage == .needsOthers else { return false }
        return rows.count >= LineVoices.fewestMarked
            && rows.allSatisfy {
                transcript.indices.contains($0) && transcript[$0].speaker == search.label
                    && transcript[$0].side == search.side && !search.theirs.contains($0)
            }
    }

    /// Goes on finding, `rows` being lines that are the speaker's own: hears every line of theirs from the recording,
    /// in the background, and sorts them.
    func findByVoice(others rows: IndexSet) {
        guard canBeOthers(rows), var search = voiceSearch, let audio = transcriptAudio else { return }
        let candidates = transcript.indices.filter {
            transcript[$0].speaker == search.label && transcript[$0].side == search.side
                && !search.theirs.contains($0) && !rows.contains($0)
        }
        search.others = Array(rows)
        let spans = spans(of: search.theirs + search.others + candidates, on: search.side)
        search.stage = .listening(done: 0, total: spans.count)
        voiceSearch = search
        log.info(
            "finding \(search.name, privacy: .public) among \(candidates.count) lines of \(search.label, privacy: .public)"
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
            self?.sort(candidates, by: result)
        }
    }

    /// Where in the recording the lines at `rows` were said, on `side`'s channel.
    private func spans(of rows: [Int], on side: TranscriptLine.Side) -> [LineVoices.Span] {
        let stretches = TranscriptLine.stretches(of: transcript)
        let channel = side == .you ? 0 : 1
        return rows.map { row in
            stretches[row].map { LineVoices.Span(channel: channel, start: $0.start, end: $0.end) }
                ?? LineVoices.Span(channel: channel, start: 0, end: 0)
        }
    }

    /// `done` of the lines have been heard.
    private func heard(_ done: Int) {
        guard var search = voiceSearch, case .listening(_, let total) = search.stage else { return }
        search.stage = .listening(done: done, total: total)
        voiceSearch = search
    }

    /// Sorts `candidates` by the prints of the search's lines, its marked ones first, as heard; or gives up.
    private func sort(_ candidates: [Int], by heard: Result<[[Float]?], any Error>) {
        guard var search = voiceSearch else { return }
        switch heard {
        case .success(let prints):
            let theirs = prints.prefix(search.theirs.count).compactMap { $0 }
            let others = prints.dropFirst(search.theirs.count).prefix(search.others.count).compactMap { $0 }
            guard theirs.count >= LineVoices.fewestMarked, others.count >= LineVoices.fewestMarked else {
                voiceSearch = nil
                lastMessage =
                    "The lines marked are too short to tell a voice by: mark longer ones, "
                    + "\(LineVoices.fewestMarked) of each at least."
                return
            }
            let split = LineVoices.split(
                theirs: theirs,
                others: others,
                candidates: Array(prints.dropFirst(search.theirs.count + search.others.count))
            )
            search.stage = .found(zip(candidates, split).filter(\.1).map(\.0))
            voiceSearch = search
        case .failure(let error):
            voiceSearch = nil
            lastMessage = "Could not hear the lines' voices: \(error.localizedDescription)"
            log.error("could not hear the lines' voices: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Changes who said the lines marked as theirs and those found to sound like them, then stops the search.
    func applyVoiceSearch() {
        guard let search = voiceSearch, case .found(let found) = search.stage else { return }
        voiceSearch = nil
        changeSpeaker(of: IndexSet(search.theirs + found), to: search.name)
    }

    func cancelVoiceSearch() {
        voiceSearchTask?.cancel()
        voiceSearchTask = nil
        voiceSearch = nil
    }
}
