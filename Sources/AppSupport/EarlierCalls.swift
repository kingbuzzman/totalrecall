package import Foundation

/// The transcripts of the calls before this one, which the assistant's careful agent reads first, so that it knows what
/// You would remember of them: those already in the recording's folder, as when a meeting is continued, and those of
/// meetings of the same name on the same calendar in the days before, as `RecordingFolder` files them; the latest
/// first, as many as fit.
package enum EarlierCalls {
    package struct Call: Equatable, Sendable {
        /// Which call it was: its day and its folder, and which of the folder's transcripts, if not the first, such as
        /// "12-15 12h00-james-javier-tag-up".
        package let name: String
        package let transcript: String

        package init(name: String, transcript: String) {
            self.name = name
            self.transcript = transcript
        }
    }

    /// The calls before the recording into `directory` that started at `start`: the transcripts last written before it,
    /// and in the `days` before it, with words in them, in `directory` itself and in the folders of meetings of the
    /// same name filed beside it in those days. The latest `limit` of them, as many as `budget` characters hold: one too
    /// long for what is left gives its end, where it got to.
    package static func find(
        for directory: URL,
        before start: Date,
        days: Int = 14,
        limit: Int = 4,
        budget: Int = 60_000,
        timeZone: TimeZone = .current
    ) -> [Call] {
        let earliest = start.addingTimeInterval(-Double(days) * 24 * 60 * 60)
        let found = folders(alike: directory, before: start, days: days, timeZone: timeZone)
            .flatMap { transcripts(in: $0) }
            .compactMap { url -> (url: URL, written: Date)? in
                let written = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                guard let written, written < start, written > earliest else { return nil }
                return (url, written)
            }
            .sorted { $0.written > $1.written }
        var calls: [Call] = []
        var left = budget
        for (url, _) in found.prefix(limit) {
            guard left >= 1_000, let text = try? String(contentsOf: url, encoding: .utf8) else { break }
            let transcript = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !transcript.isEmpty else { continue }
            let kept = transcript.count > left ? "…" + String(transcript.suffix(left - 1)) : transcript
            calls.append(Call(name: name(of: url), transcript: kept))
            left -= kept.count
        }
        return calls
    }

    /// `directory`, and, if it is filed as `RecordingFolder` files a meeting, ".../WW-YYYY/MM-DD/HHhMM-name", the
    /// folders of the meetings of the same name filed beside it on each of the `days` before `start`, that day
    /// included; not those of meetings with no name, all "meeting", which need not be the same one.
    static func folders(alike directory: URL, before start: Date, days: Int, timeZone: TimeZone) -> [URL] {
        let directory = directory.standardizedFileURL
        let day = directory.deletingLastPathComponent()
        let week = day.deletingLastPathComponent()
        guard let name = directory.lastPathComponent.wholeMatch(of: /\d\dh\d\d-(.+)/)?.1,
            name != "meeting",
            day.lastPathComponent.wholeMatch(of: /\d\d-\d\d/) != nil,
            week.lastPathComponent.wholeMatch(of: /\d\d-\d{4}/) != nil
        else { return [directory] }
        let base = week.deletingLastPathComponent()
        var folders = [directory]
        for back in 0..<max(1, days) {
            let date = start.addingTimeInterval(-Double(back) * 24 * 60 * 60)
            let folder = RecordingFolder.directory(root: base, name: "x", start: date, timeZone: timeZone)
                .deletingLastPathComponent()
            let meetings = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
            for meeting in meetings ?? [] {
                let meeting = meeting.standardizedFileURL
                guard meeting.lastPathComponent.wholeMatch(of: /\d\dh\d\d-(.+)/)?.1 == name,
                    !folders.contains(meeting)
                else { continue }
                folders.append(meeting)
            }
        }
        return folders
    }

    /// The transcripts in `folder`: transcript.txt, transcript-2.txt and so on.
    static func transcripts(in folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.wholeMatch(of: /transcript.*\.txt/) != nil }
    }

    /// "12-15 12h00-james-javier-tag-up", and " (transcript-2.txt)" for any transcript of it but the first.
    static func name(of transcript: URL) -> String {
        let folder = transcript.deletingLastPathComponent()
        let name = "\(folder.deletingLastPathComponent().lastPathComponent) \(folder.lastPathComponent)"
        return transcript.lastPathComponent == "transcript.txt" ? name : "\(name) (\(transcript.lastPathComponent))"
    }
}
