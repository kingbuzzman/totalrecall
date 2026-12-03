import Foundation

/// Finding which of a speaker's lines, `label`'s, are someone else's, `name`'s, by their voice: some lines marked as
/// theirs, then some as the speaker's own, then each of the rest heard, from the recording, and sorted by which of the
/// two it sounds like (see `LineVoices.split`), for those found to be changed, or not.
package struct VoiceSearch: Equatable, Sendable {
    package enum Stage: Equatable, Sendable {
        /// Waiting for lines that are the speaker's own.
        case needsOthers
        /// Hearing the lines: how many of how many.
        case listening(done: Int, total: Int)
        /// These lines sound like `name`.
        case found([Int])
    }

    package let name: String
    package let label: String
    package let side: TranscriptLine.Side
    /// The lines marked as `name`'s, and those marked as the speaker's own.
    package let theirs: [Int]
    package private(set) var others: [Int] = []
    /// The rest of the speaker's lines, to sort.
    package private(set) var rest: [Int] = []
    package private(set) var stage = Stage.needsOthers

    /// Starts finding which lines of the speaker of `rows` are `name`'s, `rows` being some of them; nil without a name,
    /// or without a line at the first of `rows`.
    package init?(theirs rows: [Int], name: String, in transcript: [TranscriptLine]) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard let first = rows.first, transcript.indices.contains(first), !name.isEmpty else { return nil }
        self.name = name
        label = transcript[first].speaker
        side = transcript[first].side
        theirs = rows
    }

    /// The recording's channel the speaker is heard on: yours the left, theirs the right.
    package var channel: Int { side == .you ? 0 : 1 }

    /// The lines to hear, in order: those marked as `name`'s, those marked as the speaker's own, then the rest.
    package var lines: [Int] { theirs + others + rest }

    /// Whether `rows` can be the speaker's own lines: at least `fewest`, all theirs, none marked as `name`'s.
    package func canBeOthers(_ rows: [Int], in transcript: [TranscriptLine], fewest: Int) -> Bool {
        stage == .needsOthers && rows.count >= fewest
            && rows.allSatisfy { isTheSpeakers($0, in: transcript) && !theirs.contains($0) }
    }

    /// Goes on, `rows` being the speaker's own lines: all their lines are to be heard (`lines`).
    package mutating func listen(others rows: [Int], in transcript: [TranscriptLine]) {
        others = rows
        rest = transcript.indices.filter {
            isTheSpeakers($0, in: transcript) && !theirs.contains($0) && !rows.contains($0)
        }
        stage = .listening(done: 0, total: lines.count)
    }

    /// `done` of the lines have been heard.
    package mutating func heard(_ done: Int) {
        guard case .listening(_, let total) = stage else { return }
        stage = .listening(done: done, total: total)
    }

    /// Sorts the rest of the speaker's lines by `prints`, the voices heard in `lines`, in that order, nil for a line too
    /// short to tell: `split` says which of the rest sound like `name`, from the prints of the lines marked. Returns
    /// false, and sorts nothing, when fewer than `fewest` of either kind of marked line could be heard.
    package mutating func sort(
        by prints: [[Float]?],
        fewest: Int,
        split: (_ theirs: [[Float]], _ others: [[Float]], _ rest: [[Float]?]) -> [Bool]
    ) -> Bool {
        let theirPrints = prints.prefix(theirs.count).compactMap(\.self)
        let otherPrints = prints.dropFirst(theirs.count).prefix(others.count).compactMap(\.self)
        guard theirPrints.count >= fewest, otherPrints.count >= fewest else { return false }
        let soundLikeThem = split(theirPrints, otherPrints, Array(prints.dropFirst(theirs.count + others.count)))
        stage = .found(zip(rest, soundLikeThem).filter(\.1).map(\.0))
        return true
    }

    /// The lines to change to `name`'s, once found: those marked as theirs and those found to sound like them.
    package var linesToChange: [Int]? {
        guard case .found(let found) = stage else { return nil }
        return theirs + found
    }

    private func isTheSpeakers(_ row: Int, in transcript: [TranscriptLine]) -> Bool {
        transcript.indices.contains(row) && transcript[row].speaker == label && transcript[row].side == side
    }
}
