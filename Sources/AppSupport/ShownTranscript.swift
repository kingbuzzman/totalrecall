package import Foundation

/// Where the transcript shown comes from, and who may say its lines.
package struct ShownTranscript: Equatable, Sendable {
    /// Its text file, once known: the latest recording's, or one opened.
    package var file: URL?
    /// Whether its file is written for good, so who said its lines can be changed in it.
    package var isFinished: Bool
    /// What the window calls one opened from a file; nil for the latest recording's.
    package var opened: String?
    /// Whether the latest recording tells people apart, so they can be named as it goes on.
    package var identifiesSpeakers: Bool
    /// Who was invited to its meeting, and the names of the people remembered, to pick from for who said a line.
    package var invited: [String]
    package var remembered: [String]

    package init(
        file: URL? = nil,
        isFinished: Bool = false,
        opened: String? = nil,
        identifiesSpeakers: Bool = false,
        invited: [String] = [],
        remembered: [String] = []
    ) {
        self.file = file
        self.isFinished = isFinished
        self.opened = opened
        self.identifiesSpeakers = identifiesSpeakers
        self.invited = invited
        self.remembered = remembered
    }

    /// Whether it is the latest recording's, still going on, its people told apart: they can be named then, and only
    /// then.
    package var namesAsItGoes: Bool {
        opened == nil && file != nil && !isFinished && identifiesSpeakers
    }

    /// Whether `label` is someone who can be named as it goes on: not "You", nor the plain "Them" and "Speaker" of a
    /// transcript that tells no one apart.
    package func canName(_ label: String) -> Bool {
        namesAsItGoes && !["", "You", "Them", "Speaker"].contains(label)
    }

    /// Whether who said the lines can be changed in its text file: once written for good, and not while lines found
    /// by voice, in `search`, are waiting to be changed.
    package func canChangeSpeakers(searching search: VoiceSearch?) -> Bool {
        isFinished && file != nil && search.map { $0.stage == .needsOthers } ?? true
    }
}

/// The transcripts that recordings are still writing, by recording: the latest recording's, and any earlier one's still
/// finishing. Who said the lines of one of them must not be changed in its file: the change would put a new file in its
/// place, so that the lines written after it went to the old one, lost, and the change itself would be written over
/// once the call is over and the transcript is written again (see `transcribeLive`).
package struct TranscriptsBeingWritten: Sendable {
    private var files: [Int: String] = [:]

    package init() {}

    /// Recording `recording` started writing its transcript into `file`.
    package mutating func started(_ file: URL, by recording: Int) {
        files[recording] = Self.key(file)
    }

    /// Recording `recording`'s transcript is written for good, complete or stopped short.
    package mutating func finished(by recording: Int) {
        files[recording] = nil
    }

    /// Whether a recording is still writing `file`, however its path is spelled.
    package func contains(_ file: URL) -> Bool {
        files.values.contains(Self.key(file))
    }

    private static func key(_ file: URL) -> String {
        file.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
