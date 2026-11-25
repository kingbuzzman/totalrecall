import AppSupport
import SwiftUI

/// Picks who said some lines: typed, narrowing the names to those it is part of, or picked from them, those already in
/// the transcript first, then those invited to the meeting, then the people remembered (`SpeakerChoices`). Return picks
/// the first; a name none of them is is a name of its own.
struct SpeakerPicker: View {
    /// Who is being picked, as "Who said these 3 lines?".
    let title: String
    let choices: (_ query: String) -> [SpeakerChoices.Section]
    let pick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let sections = choices(query)
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            TextField("Name", text: $query, prompt: Text("Type a name, or pick one below"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let first = sections.first?.names.first { choose(first) } }
            List {
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.names, id: \.self) { name in
                            Button {
                                choose(name)
                            } label: {
                                Text(section.title == "New" ? "“\(name)”, someone new" : name)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(minHeight: 260)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .frame(width: 360)
    }

    private func choose(_ name: String) {
        pick(name)
        dismiss()
    }
}
