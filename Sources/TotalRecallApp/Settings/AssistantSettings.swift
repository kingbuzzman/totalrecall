import AppKit
import AppSupport
import SwiftUI

/// The assistant: on or off, which agent it runs, with which models, told what, how often what it shows changes, and
/// where its window goes.
struct AssistantSettings: View {
    @Setting(AppSettings.Key.assistantIsOn) private var isOn = false
    @Setting(AppSettings.Key.assistantAgent) private var agent = AssistantAgent.claude
    @Setting(AppSettings.Key.assistantFlashModel) private var flashModel = ""
    @Setting(AppSettings.Key.assistantCarefulModel) private var carefulModel = ""
    @Setting(AppSettings.Key.assistantOpacity) private var opacity = AppSettings.defaultAssistantOpacity
    @Setting(AppSettings.Key.assistantPace) private var pace = AssistantPace.sentences
    @Setting(AppSettings.Key.assistantShowsAnswersAsWritten) private var showsAnswersAsWritten = false
    @Setting(AppSettings.Key.assistantHoldSeconds) private var holdSeconds = AppSettings.defaultAssistantHoldSeconds
    @Setting(AppSettings.Key.assistantHoldsWhileRead) private var holdsWhileRead = true
    @Setting(AppSettings.Key.assistantKeepsTopic) private var keepsTopic = true
    @Setting(AppSettings.Key.assistantReadsEarlierCalls) private var readsEarlierCalls = true
    @Setting(AppSettings.Key.assistantSavesNotes) private var savesNotes = true
    /// The instructions being edited, until applied: changing them starts the agents afresh, so not at each key.
    @State private var topicDraft: String?
    @State private var repliesDraft: String?
    @State private var aboutYouDraft: String?
    /// How each model did when last tried, until it is tried again; and those being tried, by which try, so that only
    /// the last try of each shows.
    @State private var checked: [AssistantTier: AssistantCheck.Outcome] = [:]
    @State private var checking: [AssistantTier: UUID] = [:]

    /// Instructions as being edited: the draft once there is one, else as saved.
    private func draft(_ draft: Binding<String?>, saved: String) -> Binding<String> {
        Binding {
            draft.wrappedValue ?? saved
        } set: {
            draft.wrappedValue = $0 == saved ? nil : $0
        }
    }

    /// Tries the models of `tiers`, as set now.
    private func check(_ tiers: Set<AssistantTier>) {
        let attempt = UUID()
        for tier in tiers {
            checked[tier] = nil
            checking[tier] = attempt
        }
        Task {
            for outcome in await AssistantCheck.run(tiers) where checking[outcome.tier] == attempt {
                checked[outcome.tier] = outcome
                checking[outcome.tier] = nil
            }
        }
    }

    /// `tier`'s model was set, as its field was left or a model picked: tried if it `changed`, or if it was not tried
    /// yet, or failed.
    private func modelSet(_ tier: AssistantTier, changed: Bool) {
        var failed = true
        if case .success = checked[tier]?.result { failed = false }
        guard changed || (checking[tier] == nil && failed) else { return }
        check([tier])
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
                ModelField(title: "Flash model", model: $flashModel, agent: agent, tier: .flash) {
                    modelSet(.flash, changed: $0)
                }
                ModelField(title: "Careful model", model: $carefulModel, agent: agent, tier: .careful) {
                    modelSet(.careful, changed: $0)
                }
                Text(
                    "Runs the agent's command, signed in as you. The flash model suggests replies within a second as "
                        + "the words come in; the careful one rereads the whole call every 20 seconds, says what it's "
                        + "about, and corrects the replies. Leave a model empty for the one shown. Give a model by its "
                        + "full name, such as claude-haiku-5-5, claude-sonnet-5-5 or claude-opus-5-5, which is that "
                        + "version and no other. A family alone, such as opus, also works: it is whatever the latest "
                        + "version of it is, which can change. For Cursor Agent, a name that cursor-agent models lists. "
                        + "Each model is tried once as you leave its field, or pick one, as a call would, to say which "
                        + "version it is."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                if !checked.isEmpty || !checking.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(AssistantTier.allCases, id: \.self) { tier in
                            CheckedModel(tier: tier, outcome: checked[tier], isChecking: checking[tier] != nil)
                        }
                    }
                }
            }
            .disabled(!isOn)
            .onChange(of: agent) { check(Set(AssistantTier.allCases)) }
            Section("Instructions") {
                InstructionsEditor(
                    title: "Topic",
                    text: draft($topicDraft, saved: AppSettings.assistantTopicPrompt)
                )
                InstructionsEditor(
                    title: "What to say next",
                    text: draft($repliesDraft, saved: AppSettings.assistantRepliesPrompt)
                )
                InstructionsEditor(
                    title: "About you",
                    text: draft($aboutYouDraft, saved: AppSettings.assistantAboutYou)
                )
                HStack {
                    Text(
                        "About you is what the agents know of you walking in: your name, role and team, what you're "
                            + "working on, how you like to talk. The app adds the rest: the transcript, the language "
                            + "of the call, which the answers are written in, and the form they take. Applying starts "
                            + "the agents afresh."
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
                    .help("Restores the topic and what to say next; leaves About you as it is")
                    .disabled(
                        topicDraft == nil && repliesDraft == nil
                            && AppSettings.assistantTopicPrompt == AssistantPrompt.defaultTopic
                            && AppSettings.assistantRepliesPrompt == AssistantPrompt.defaultReplies
                    )
                    Button("Apply") {
                        if let topicDraft { AppSettings.file[AppSettings.Key.assistantTopicPrompt] = topicDraft }
                        if let repliesDraft { AppSettings.file[AppSettings.Key.assistantRepliesPrompt] = repliesDraft }
                        if let aboutYouDraft { AppSettings.file[AppSettings.Key.assistantAboutYou] = aboutYouDraft }
                        topicDraft = nil
                        repliesDraft = nil
                        aboutYouDraft = nil
                    }
                    .disabled(topicDraft == nil && repliesDraft == nil && aboutYouDraft == nil)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .disabled(!isOn)
            Section("Context") {
                Toggle("Read earlier calls of the same meeting", isOn: $readsEarlierCalls)
                Text(
                    "As a recording starts, the careful agent reads the transcripts of meetings of the same name on "
                        + "the same calendar from the last 14 days, and any already in the meeting's folder, such as "
                        + "when you continue one: the latest four, up to about an hour of talk. It uses them as you'd "
                        + "remember them, and warns you if what you say isn't what was said then. They're sent to the "
                        + "agent as the transcript is."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Toggle("Save its notes next to the transcript", isOn: $savesNotes)
                Text(
                    "As the recording stops, what you promised to do on the call, and what it was about as it went, "
                        + "go in assistant-notes.md in the meeting's folder."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!isOn)
            Section("Updates") {
                Picker("Suggest replies", selection: $pace) {
                    ForEach(AssistantPace.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Show answers as they're written", isOn: $showsAnswersAsWritten)
                Picker("Keep each answer up for at least", selection: $holdSeconds) {
                    ForEach(AppSettings.assistantHoldChoices, id: \.self) { seconds in
                        Text(seconds == 0 ? "No time" : "\(seconds) seconds").tag(seconds)
                    }
                }
                Toggle("Keep still while the pointer is over it", isOn: $holdsWhileRead)
                Toggle("Keep the topic's words until the subject changes", isOn: $keepsTopic)
                Text(
                    "When a sentence ends, the replies change once someone finishes saying something; as the words "
                        + "come in, about every second while anyone talks. Answers that come while the window is kept "
                        + "still wait, the latest of them, and show after; a dot says one is waiting."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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

/// How a model did when tried: which version it is, and how long it took to answer; or what went wrong; or that it is
/// being tried.
private struct CheckedModel: View {
    let tier: AssistantTier
    let outcome: AssistantCheck.Outcome?
    let isChecking: Bool

    var body: some View {
        let name = tier == .flash ? "Flash" : "Careful"
        switch outcome?.result {
        case nil:
            if isChecking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("\(name): trying it…")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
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
/// latest version; empty for the one it uses unless told otherwise, shown in grey. What is typed is set as the field is
/// left, or on Return: the agents start afresh with each model set, so not at each key.
private struct ModelField: View {
    let title: String
    @Binding var model: String
    let agent: AssistantAgent
    let tier: AssistantTier
    /// Called with each model set, typed or picked: whether it changed.
    let onSet: (_ changed: Bool) -> Void
    @State private var typed: String?
    @FocusState private var isFocused: Bool

    /// Sets `value`, the model typed or picked.
    private func set(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespaces)
        typed = nil
        let changed = value != model
        if changed { model = value }
        onSet(changed)
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField(
                title,
                text: Binding(get: { typed ?? model }, set: { typed = $0 }),
                prompt: Text(agent.defaultModel(for: tier) ?? "Default")
            )
            .focused($isFocused)
            .onSubmit { set(typed ?? model) }
            .onChange(of: isFocused) { if !isFocused { set(typed ?? model) } }
            // Closed, or another tab chosen, with a model still being typed: kept, and tried when next left.
            .onDisappear { if let typed { model = typed.trimmingCharacters(in: .whitespaces) } }
            if !agent.versionedModels.isEmpty || !agent.latestModels.isEmpty {
                Menu {
                    Section("This version") {
                        ForEach(agent.versionedModels, id: \.name) { choice in
                            Button("\(choice.title) — \(choice.name)") { set(choice.name) }
                        }
                    }
                    Section("Always the latest") {
                        ForEach(agent.latestModels, id: \.name) { choice in
                            Button("Latest \(choice.title) — \(choice.name)") { set(choice.name) }
                        }
                    }
                    Divider()
                    Button("Default — \(agent.defaultModel(for: tier) ?? "the agent's own")") { set("") }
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
