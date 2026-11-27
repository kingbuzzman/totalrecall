import AppKit
import AppSupport
import SwiftUI
import Transcribe

/// What a right click on the transcript's lines offers: naming their speaker while it records; once the transcript is
/// written for good, changing who said them, or every line of their speaker, or finding more of the lines in their
/// voice; and copying them. `pick` asks who, with a title, then does what it is given with the name picked.
@MainActor
struct TranscriptMenu {
    let model: AppModel
    let pick: (_ title: String, _ then: @escaping (String) -> Void) -> Void

    func entries(for rows: IndexSet) -> [TranscriptTable.MenuEntry] {
        let lines = model.transcript
        guard let first = rows.first, lines.indices.contains(first) else { return [] }
        let (label, side) = (lines[first].speaker, lines[first].side)
        let oneSpeaker = rows.allSatisfy {
            lines.indices.contains($0) && lines[$0].speaker == label && lines[$0].side == side
        }
        let entries: [TranscriptTable.MenuEntry]
        if model.namesAsItGoes {
            entries = [
                .item("Name “\(label)”…", isEnabled: oneSpeaker && model.canName(label)) {
                    pick("Who is \(label)?") { model.name(label, on: side, as: $0) }
                }
            ]
        } else if let search = model.voiceSearch, search.stage == .needsOthers {
            entries = [
                .item("Use as \(search.label)’s Own Lines", isEnabled: model.canBeOthers(rows)) {
                    model.findByVoice(others: rows)
                }
            ]
        } else {
            entries = changing(rows, of: label, on: side, oneSpeaker: oneSpeaker)
        }
        return entries + [.separator, .item("Copy") { Self.copy(rows, of: lines) }]
    }

    /// Changing who said the lines, or every line of their speaker, or finding more of the lines in their voice.
    private func changing(
        _ rows: IndexSet,
        of label: String,
        on side: TranscriptLine.Side,
        oneSpeaker: Bool
    ) -> [TranscriptTable.MenuEntry] {
        let canChange = model.canChangeSpeakers && !label.isEmpty
        let these = rows.count == 1 ? "this line" : "these \(rows.count) lines"
        let canFind =
            canChange && oneSpeaker && rows.count >= LineVoices.fewestMarked && model.transcriptAudio != nil
            && model.voiceSearch == nil
        return [
            .item(rows.count == 1 ? "Change Speaker…" : "Change Speaker of \(rows.count) Lines…", isEnabled: canChange)
            {
                pick("Who said \(these)?") { model.changeSpeaker(of: rows, to: $0) }
            },
            .item("Change Every Line of “\(label)”…", isEnabled: canChange && oneSpeaker) {
                pick("Who is \(label)?") { model.changeSpeaker(label, on: side, to: $0) }
            },
            .item("Find More Lines in This Voice…", isEnabled: canFind) {
                pick("Whose voice is this, in \(these)?") { model.findByVoice(theirs: rows, name: $0) }
            },
        ]
    }

    /// Puts the lines at `rows` on the clipboard, as the text file has them: Copy in this menu, or ⌘C in the table.
    static func copy(_ rows: IndexSet, of lines: [TranscriptLine]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            rows.filter { $0 < lines.count }.map { lines[$0].written + "\n" }.joined(),
            forType: .string
        )
    }
}

/// Over the lines while someone's are found by voice: what to do next, how far it has got, and what it found, to
/// change or not.
struct VoiceSearchStrip: View {
    @Environment(AppModel.self) private var model
    let search: VoiceSearch
    let selection: IndexSet

    var body: some View {
        HStack(spacing: 10) {
            switch search.stage {
            case .needsOthers:
                Text(
                    "Now select \(LineVoices.fewestMarked) or more of \(search.label)’s lines that really are "
                        + "\(search.label), not \(search.name), to tell the two voices apart."
                )
                Spacer()
                Button("Find") { model.findByVoice(others: selection) }
                    .disabled(!model.canBeOthers(selection))
                    .keyboardShortcut(.defaultAction)
            case .listening(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .frame(width: 120)
                Text("Listening to \(search.label)’s lines… \(done) of \(total)")
                Spacer()
            case .found(let rows):
                Text(
                    rows.isEmpty
                        ? "None of the rest of \(search.label)’s lines sound like \(search.name)."
                        : "\(rows.count) more of \(search.label)’s lines sound like \(search.name), marked below."
                )
                Spacer()
                Button("Change \(rows.count + search.theirs.count) Lines to \(search.name)") {
                    model.applyVoiceSearch()
                }
                .keyboardShortcut(.defaultAction)
            }
            Button("Cancel", role: .cancel) { model.cancelVoiceSearch() }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.1))
    }
}
