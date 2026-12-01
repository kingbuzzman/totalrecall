import AppKit
import AppSupport
import SwiftUI

/// The assistant: on or off, which agent it runs, with which models, told what, and where its window goes.
struct AssistantSettings: View {
    @Setting(AppSettings.Key.assistantIsOn) private var isOn = false
    @Setting(AppSettings.Key.assistantAgent) private var agent = AssistantAgent.claude
    @Setting(AppSettings.Key.assistantFlashModel) private var flashModel = ""
    @Setting(AppSettings.Key.assistantCarefulModel) private var carefulModel = ""
    @Setting(AppSettings.Key.assistantOpacity) private var opacity = AppSettings.defaultAssistantOpacity
    /// The instructions being edited, until applied: changing them starts the agents afresh, so not at each key.
    @State private var topicDraft: String?
    @State private var repliesDraft: String?
    /// The models tried, and how each did, until the agent or a model changes; and whether they are being tried.
    @State private var checked: [AssistantCheck.Outcome] = []
    @State private var isChecking = false

    /// Instructions as being edited: the draft once there is one, else as saved.
    private func draft(_ draft: Binding<String?>, saved: String) -> Binding<String> {
        Binding {
            draft.wrappedValue ?? saved
        } set: {
            draft.wrappedValue = $0 == saved ? nil : $0
        }
    }

    /// The displays other than the main one, by name, and the one set, if it is not connected.
    private var otherDisplays: [String] {
        let names = NSScreen.screens.dropFirst().map(\.localizedName)
        let set = AppSettings.assistantPlacement.display
        return names + (set.isEmpty || names.contains(set) ? [] : [set])
    }

    /// A part of where the window opens, saved as it changes, which moves the window there at once.
    private func placement<Value>(_ part: WritableKeyPath<AssistantPlacement, Value>) -> Binding<Value> {
        Binding {
            AppSettings.assistantPlacement[keyPath: part]
        } set: { value in
            var placement = AppSettings.assistantPlacement
            placement[keyPath: part] = value
            AppSettings.assistantPlacement = placement
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show the assistant while recording", isOn: $isOn)
                Text(
                    "A small window over all the others says what the call is about and what you could say next, as "
                        + "it goes. It fades while you're not using it. The transcript is sent to the agent below as "
                        + "it's recognized."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Picker("Agent", selection: $agent) {
                    ForEach(AssistantAgent.allCases, id: \.self) { agent in
                        Text("\(agent.title) (\(agent.command))").tag(agent)
                    }
                }
                ModelField(title: "Flash model", model: $flashModel, agent: agent, tier: .flash)
                ModelField(title: "Careful model", model: $carefulModel, agent: agent, tier: .careful)
                Text(
                    "Runs the agent's command, signed in as you. The flash model suggests replies within a second as "
                        + "the words come in; the careful one rereads the whole call every 20 seconds, says what it's "
                        + "about, and corrects the replies. Leave a model empty for the one shown. Give a model by its "
                        + "full name, such as claude-haiku-5-5, claude-sonnet-5-5 or claude-opus-5-5, which is that "
                        + "version and no other. A family alone, such as opus, also works: it is whatever the latest "
                        + "version of it is, which can change. For Cursor Agent, a name that cursor-agent models lists."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(checked) { CheckedModel(outcome: $0) }
                        if checked.isEmpty && !isChecking {
                            Text("Check tries each model once, as a call would, and says which version it is.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if isChecking { ProgressView().controlSize(.small) }
                    Button("Check") {
                        isChecking = true
                        checked = []
                        Task {
                            checked = await AssistantCheck.run()
                            isChecking = false
                        }
                    }
                    .disabled(isChecking)
                }
            }
            .disabled(!isOn)
            .onChange(of: [agent.rawValue, flashModel, carefulModel]) { checked = [] }
            Section("Instructions") {
                InstructionsEditor(
                    title: "Topic",
                    text: draft($topicDraft, saved: AppSettings.assistantTopicPrompt)
                )
                InstructionsEditor(
                    title: "What to say next",
                    text: draft($repliesDraft, saved: AppSettings.assistantRepliesPrompt)
                )
                HStack {
                    Text(
                        "The app adds the rest: the transcript, the language of the call, which the answers are "
                            + "written in, and the form they take. Applying starts the agents afresh."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Restore Defaults") {
                        AppSettings.file[AppSettings.Key.assistantTopicPrompt] = nil
                        AppSettings.file[AppSettings.Key.assistantRepliesPrompt] = nil
                        topicDraft = nil
                        repliesDraft = nil
                    }
                    .disabled(
                        topicDraft == nil && repliesDraft == nil
                            && AppSettings.assistantTopicPrompt == AssistantPrompt.defaultTopic
                            && AppSettings.assistantRepliesPrompt == AssistantPrompt.defaultReplies
                    )
                    Button("Apply") {
                        if let topicDraft { AppSettings.file[AppSettings.Key.assistantTopicPrompt] = topicDraft }
                        if let repliesDraft { AppSettings.file[AppSettings.Key.assistantRepliesPrompt] = repliesDraft }
                        topicDraft = nil
                        repliesDraft = nil
                    }
                    .disabled(topicDraft == nil && repliesDraft == nil)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .disabled(!isOn)
            Section("Window") {
                Picker("Opens at", selection: placement(\.anchor)) {
                    ForEach(AssistantPlacement.Anchor.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("On", selection: placement(\.display)) {
                    Text("Main display").tag("")
                    ForEach(otherDisplays, id: \.self) { Text($0).tag($0) }
                }
                LabeledContent("Opacity while not in use") {
                    // To exactly a step, so that the value it shows is the one saved, and it does not set it again.
                    Slider(
                        value: Binding(get: { opacity }, set: { opacity = ($0 * 20).rounded() / 20 }),
                        in: 0.05...1,
                        step: 0.05
                    )
                    .frame(width: 160)
                    Text(opacity.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
                Text(
                    "Where it opens with each recording; from there, drag it anywhere. It's fully visible while "
                        + "you use it or the pointer is over it."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .disabled(!isOn)
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Instructions for the agents, a few lines of them, under their title.
private struct InstructionsEditor: View {
    let title: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            TextEditor(text: $text)
                .font(.callout)
                .frame(height: 72)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(.background.secondary, in: .rect(cornerRadius: 6))
        }
    }
}

/// How a model did when tried: which version it is, and how long it took to answer; or what went wrong.
private struct CheckedModel: View {
    let outcome: AssistantCheck.Outcome

    var body: some View {
        let name = outcome.tier == .flash ? "Flash" : "Careful"
        switch outcome.result {
        case .success(let answer):
            Label(
                "\(name): \(answer.model), answered in \(answer.seconds.formatted(.number.precision(.fractionLength(1)))) s",
                systemImage: "checkmark.circle.fill"
            )
            .font(.caption)
            .foregroundStyle(.green)
        case .failure(let failure):
            Label("\(name): \(failure.message)", systemImage: "xmark.octagon.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A model, typed, or picked from the agent's: a version, which stays that version, or a family, which is always its
/// latest version; empty for the one it uses unless told otherwise, shown in grey.
private struct ModelField: View {
    let title: String
    @Binding var model: String
    let agent: AssistantAgent
    let tier: AssistantTier

    var body: some View {
        HStack(spacing: 6) {
            TextField(title, text: $model, prompt: Text(agent.defaultModel(for: tier) ?? "Default"))
            if !agent.versionedModels.isEmpty || !agent.latestModels.isEmpty {
                Menu {
                    Section("This version") {
                        ForEach(agent.versionedModels, id: \.name) { choice in
                            Button("\(choice.title) — \(choice.name)") { model = choice.name }
                        }
                    }
                    Section("Always the latest") {
                        ForEach(agent.latestModels, id: \.name) { choice in
                            Button("Latest \(choice.title) — \(choice.name)") { model = choice.name }
                        }
                    }
                    Divider()
                    Button("Default — \(agent.defaultModel(for: tier) ?? "the agent's own")") { model = "" }
                } label: {
                    Image(systemName: "list.bullet")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Pick a version, which stays that version, or a family, which is always its latest version")
            }
        }
    }
}
