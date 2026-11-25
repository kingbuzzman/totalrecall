package import Foundation

/// A transcript's lines as its text file has them, to change who said some and write it again, and roughly when each
/// was said, to hear whose voice it is in.
extension TranscriptLine {
    /// When it was said, in seconds from the start of the recording, to the second; nil for a line without a time.
    package var seconds: Double? {
        guard let match = time.wholeMatch(of: /(\d{2}):(\d{2}):(\d{2})/) else { return nil }
        return Double(match.1).map { $0 * 3600 }.flatMap { hours in
            Double(match.2).flatMap { minutes in Double(match.3).map { hours + minutes * 60 + $0 } }
        }
    }

    /// The line as the text file has it: "[00:01:23] Them 2: Sounds good.", as it was read (`init(parsing:)`).
    package var written: String {
        guard !time.isEmpty else { return speaker.isEmpty ? text : "\(speaker): \(text)" }
        return "[\(time)] " + (speaker.isEmpty ? "" : "\(speaker): ") + text
    }

    /// The same line, said by `speaker`, on the same side.
    package func said(by speaker: String) -> TranscriptLine {
        TranscriptLine(time: time, speaker: speaker, text: text, heardOn: side == .unknown ? nil : side)
    }

    /// Roughly when each line is said, in seconds from the start of the recording, nil for a line without a time: from
    /// half a second after its time, which is to the second, for as long as its words take to say, about 0.4 s a word
    /// and a second more, until the next line on its side starts.
    package static func stretches(of lines: [TranscriptLine]) -> [(start: Double, end: Double)?] {
        lines.indices.map { index in
            guard let time = lines[index].seconds else { return nil }
            let next = lines[(index + 1)...].first { $0.side == lines[index].side && $0.seconds != nil }?.seconds
            let words = Double(lines[index].text.split(separator: " ").count)
            let start = time + 0.5
            return (start, min(next ?? .infinity, start + max(1.5, words * 0.4 + 1)))
        }
    }
}

/// The names to pick from for who said a line, for a transcript window's list: those already in the transcript, then
/// those invited to the meeting, then the people remembered, each name once, in that order, those `query` is part of.
package enum SpeakerChoices {
    package struct Section: Equatable, Sendable {
        package let title: String
        package let names: [String]
    }

    /// `used`, the transcript's speakers, leaves out "You" and the plain "Them" and "Speaker", which are no one in
    /// particular. With a `query` none of the names is, it is offered as a name of its own, first.
    package static func sections(
        used: [String],
        invited: [String],
        remembered: [String],
        query: String
    ) -> [Section] {
        let query = query.trimmingCharacters(in: .whitespaces)
        var seen: Set<String> = []
        func matching(_ names: [String]) -> [String] {
            names.filter { name in
                let key = name.lowercased()
                guard !name.isEmpty, !seen.contains(key) else { return false }
                seen.insert(key)
                return query.isEmpty || name.localizedStandardContains(query)
            }
        }
        let sections = [
            Section(
                title: "In this transcript",
                names: matching(used.filter { !["You", "Them", "Speaker"].contains($0) })
            ),
            Section(title: "Invited", names: matching(invited)),
            Section(title: "People", names: matching(remembered)),
        ]
        let typed =
            query.isEmpty || seen.contains(query.lowercased()) ? [] : [Section(title: "New", names: [query])]
        return typed + sections.filter { !$0.names.isEmpty }
    }

    /// The person a label numbers, as the transcript calls someone remembered without a name: "Them 52" or
    /// "Speaker 52" is person 52.
    package static func rememberedNumber(_ label: String) -> Int? {
        label.wholeMatch(of: /(?:Them|Speaker) (\d+)/).flatMap { Int($0.1) }
    }
}

extension RecordingFolder {
    /// The recording a transcript is of, beside it: transcript-2.txt's is rec-2.EXT, whatever its format; nil if it is
    /// not there, as when it went to the Trash.
    package static func audio(of transcript: URL) -> URL? {
        let name = transcript.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("transcript") else { return nil }
        let base = "rec" + name.dropFirst("transcript".count)
        return AudioFormatChoice.allCases.map {
            transcript.deletingLastPathComponent().appending(path: "\(base).\($0.fileExtension)")
        }
        .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// When the meeting a recording's folder is for was meant to start, to the minute, and its name as the folder
    /// has it: ".../47-2026/11-20/15h00-cb-engineering-meeting" -> (Nov 20, 2026 at 15:00, "cb-engineering-meeting").
    /// Nil for a folder not named by `directory`.
    package static func meeting(
        in directory: URL,
        timeZone: TimeZone = .current
    ) -> (start: Date, shortName: String)? {
        let parts = directory.pathComponents.suffix(3)
        guard parts.count == 3 else { return nil }
        let (weekPart, dayPart, meetingPart) = (parts[parts.startIndex], parts[parts.startIndex + 1], parts.last!)
        guard let week = weekPart.wholeMatch(of: /(\d{2})-(\d{4})/),
            let day = dayPart.wholeMatch(of: /(\d{2})-(\d{2})/),
            let meeting = meetingPart.wholeMatch(of: /(\d{2})h(\d{2})-(.+)/),
            var year = Int(week.2), let weekNumber = Int(week.1), let month = Int(day.1)
        else { return nil }
        // The week's year is ISO's: the first days of January may be in the last week of the year before, and the
        // last days of December in the first week of the next.
        if month == 12 && weekNumber == 1 { year -= 1 }
        if month == 1 && weekNumber >= 52 { year += 1 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(
            year: year,
            month: month,
            day: Int(day.2),
            hour: Int(meeting.1),
            minute: Int(meeting.2)
        )
        return calendar.date(from: components).map { ($0, String(meeting.3)) }
    }
}
