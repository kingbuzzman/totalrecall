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
