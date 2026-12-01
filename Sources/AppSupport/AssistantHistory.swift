package import Foundation

/// What the call has been about, as it went: the careful agent's recap each time it changed, with when.
package struct AssistantHistory: Equatable, Sendable {
    package struct Entry: Equatable, Sendable, Identifiable {
        package let id: Int
        package let time: Date
        package let recap: String
    }

    /// Earliest first.
    package private(set) var entries: [Entry] = []

    package init() {}

    /// Adds `recap`, unless it is empty or says what the last one said, whatever its case and punctuation.
    package mutating func add(_ recap: String, at time: Date) {
        let recap = recap.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recap.isEmpty, entries.last.map({ Self.words($0.recap) != Self.words(recap) }) ?? true else { return }
        entries.append(Entry(id: entries.count, time: time, recap: recap))
    }

    /// "They're asking: Tuesday?" -> "theyre asking tuesday".
    private static func words(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
            .split(separator: " ").joined(separator: " ")
    }
}
