import AppSupport
import Foundation
import Observation
import Shared
import os

/// The assistant: while a recording goes on, and it is turned on in Settings › Assistant, two agents read the transcript
/// as it comes, to say what the call is about and what you could say next, in a window over all the others (see
/// AssistantPanel.swift). The flash one is told each line as it settles, and the words still being said, and suggests
/// replies within a second or so. The careful one rereads the call every 20 seconds, in the background: it alone says
/// what the call is about, from all of it, and its replies replace the flash one's, which is told them, to build on. Each answer shows as it is written. An agent that fails says why in the
/// window and is tried again, less often the longer it keeps failing.
///
/// None of it touches the recording, which goes on on queues of its own whatever the assistant does: the agents are
/// processes of their own, started, fed and read on threads of their own (see AgentSession.swift); a crash or a hang of
/// theirs is only a turn that failed. All the main thread does is keep track of the turns, and show their answers.
@MainActor @Observable
final class Assistant {
    /// What Settings › Assistant says: whether it is on, which agent, with which models, told what.
    struct Configuration: Equatable {
        var isOn: Bool
        var agent: AssistantAgent
        var flashModel: String?
        var carefulModel: String?
        var topicPrompt: String
        var repliesPrompt: String

        static var current: Configuration {
            Configuration(
                isOn: AppSettings.assistantIsOn,
                agent: AppSettings.assistantAgent,
                flashModel: AppSettings.assistantModel(for: .flash),
                carefulModel: AppSettings.assistantModel(for: .careful),
                topicPrompt: AppSettings.assistantTopicPrompt,
                repliesPrompt: AppSettings.assistantRepliesPrompt
            )
        }

        func model(for tier: AssistantTier) -> String? {
            tier == .flash ? flashModel : carefulModel
        }
    }

    /// What it shows, and which agent last wrote it.
    private(set) var advice = AssistantAdvice()
    private(set) var adviceTier: AssistantTier?
    /// What the call has been about, as it went, from the start of the recording: each recap of the careful agent's
    /// that said something new.
    private(set) var history = AssistantHistory()
    /// The agents answering now, and what went wrong with each the last time, until one of its answers comes.
    private(set) var working: Set<AssistantTier> = []
    /// The model each agent runs, by its full name, once it has said.
    private(set) var models: [AssistantTier: String] = [:]
    private(set) var problems: [AssistantTier: String] = [:]
    /// Whether it follows a recording: one going on, with the assistant turned on.
    private(set) var isRunning = false
    private(set) var configuration = Configuration.current
    /// Whether its window shows: from the start of each recording it follows, unless hidden from the menu, which pauses
    /// its agents too.
    var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            onShownChange?(isShown)
            if isShown { askAll() }
        }
    }
    @ObservationIgnored var onShownChange: ((Bool) -> Void)?
    /// Whether its window lists `history`: as last left, from one recording, and one run of the app, to the next.
    var showsHistory = AppSettings.assistantShowsHistory {
        didSet {
            guard showsHistory != oldValue else { return }
            AppSettings.assistantShowsHistory = showsHistory
            onShowsHistoryChange?(showsHistory)
        }
    }
    @ObservationIgnored var onShowsHistoryChange: ((Bool) -> Void)?

    /// The recording's transcript: the language it is in, such as es-MX, which the agents answer in; its lines; and the
    /// words still being said.
    @ObservationIgnored private var language = "en-US"
    @ObservationIgnored private var lines: [TranscriptLine] = []
    @ObservationIgnored private var live: [TranscriptLine] = []
    @ObservationIgnored private var runners: [AssistantTier: Runner] = [:]
    /// The agent's command, once found, and each found before, for the next recording.
    @ObservationIgnored private var executable: AgentExecutable.Found?
    @ObservationIgnored private var found: [AssistantAgent: AgentExecutable.Found] = [:]
    @ObservationIgnored private var finding: Task<Void, Never>?
    /// The careful agent's last answer, until the flash one is told it.
    @ObservationIgnored private var carefulReading: AssistantAdvice?

    /// Follows the recording, transcribed in `language`: from its start, until it stops.
    func follow(_ state: AppModel.State, language: String) {
        switch state {
        case .starting: begin(in: language)
        case .idle: end()
        case .recording: break
        }
    }

    /// Starts following a recording, from its start, transcribed in `language`, if the assistant is on.
    func begin(in language: String) {
        end()
        self.language = language
        lines = []
        live = []
        advice = AssistantAdvice()
        adviceTier = nil
        history = AssistantHistory()
        configuration = .current
        guard configuration.isOn else { return }
        start()
        isShown = true
    }

    /// Stops following the recording, and hides.
    func end() {
        stopAgents()
        isRunning = false
        isShown = false
    }

    /// Settings changed: turned off, it stops; turned on, or set to another agent or model, while recording, it starts
    /// over, keeping what it heard of the recording.
    func settingsChanged(isRecording: Bool) {
        let changed = Configuration.current
        guard changed != configuration else { return }
        configuration = changed
        guard changed.isOn, isRecording else { return end() }
        let wasRunning = isRunning
        stopAgents()
        start()
        if !wasRunning { isShown = true }
    }

    /// Hears what the recording's transcript says, and asks the agents about it.
    func hear(_ event: RecordingEngine.Event) {
        switch event {
        case .line(let line, let isYours):
            lines.append(TranscriptLine(parsing: line, heardOn: isYours ? .you : .them))
        case .liveText(let text):
            live = TranscriptLine.parsing(liveText: text)
        case .transcriptRestarted(let language):
            // In another language, from the start: the agents start over with it, and answer in it.
            self.language = language
            lines = []
            live = []
            history = AssistantHistory()
            for runner in runners.values { runner.startOver() }
            working = []
        default:
            return
        }
        askAll()
    }

    private func start() {
        isRunning = true
        runners = Dictionary(uniqueKeysWithValues: AssistantTier.allCases.map { ($0, Runner(tier: $0)) })
        find(configuration.agent)
    }

    private func stopAgents() {
        finding?.cancel()
        finding = nil
        for runner in runners.values { runner.startOver() }
        runners = [:]
        executable = nil
        carefulReading = nil
        working = []
        problems = [:]
        models = [:]
    }

    /// Finds the agent's command, off the main thread, as it waits for the login shell, up to a few seconds; then asks it.
    private func find(_ agent: AssistantAgent) {
        if let known = found[agent] {
            executable = known
            return askAll()
        }
        finding = Task { [weak self] in
            let result = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: AgentExecutable.find(agent.command))
                }
            }
            guard let self, !Task.isCancelled, isRunning, configuration.agent == agent else { return }
            switch result {
            case .success(let executable):
                found[agent] = executable
                self.executable = executable
                askAll()
            case .failure(let failure):
                Log.app.error("assistant: \(failure.message, privacy: .public)")
                for tier in AssistantTier.allCases { problems[tier] = failure.message }
            }
        }
    }

    private func askAll() {
        for tier in AssistantTier.allCases {
            if let runner = runners[tier] { ask(runner) }
        }
    }

    /// Asks `runner`'s agent about what it has not been told yet, if anything, unless it is answering already; or,
    /// when it was asked too lately, once it may be again.
    private func ask(_ runner: Runner) {
        guard isRunning, isShown, let executable, runner.session?.isBusy != true,
            runner.feed.hasNews(lines: lines, live: live)
        else { return }
        let wait = runner.lastAsked.addingTimeInterval(runner.gap).timeIntervalSinceNow
        guard wait <= 0 else {
            return runner.wake(after: wait) { [weak self, weak runner] in
                if let self, let runner { ask(runner) }
            }
        }
        let tier = runner.tier
        let session =
            runner.session
            ?? AgentSession(
                agent: configuration.agent,
                tier: tier,
                model: configuration.model(for: tier),
                system: AssistantPrompt.system(
                    for: tier,
                    topic: configuration.topicPrompt,
                    replies: configuration.repliesPrompt,
                    language: language
                ),
                executable: executable,
                budget: runner.budget
            )
        runner.session = session
        let fresh = !session.remembers
        let careful = tier == .flash ? carefulReading : nil
        guard let message = runner.feed.next(lines: lines, live: live, careful: careful, fresh: fresh) else { return }
        if careful != nil { carefulReading = nil }
        runner.lastAsked = Date()
        working.insert(tier)
        session.ask(message, fresh: fresh, timeout: runner.timeout) { [weak self] text in
            self?.show(Self.reading(text, by: tier), from: tier)
        } done: { [weak self, weak runner] result in
            if let self, let runner { answered(result, by: runner) }
        }
    }

    /// What `tier`'s answer says: what the call is about only from the careful agent, which reads all of it.
    private static func reading(_ answer: String, by tier: AssistantTier) -> AssistantAdvice {
        var reading = AssistantAdvice(parsing: answer)
        if tier == .flash { reading.recap = "" }
        return reading
    }

    /// An answer as it is written: what it has so far shows in place of what was there.
    private func show(_ partial: AssistantAdvice, from tier: AssistantTier) {
        guard !partial.isEmpty else { return }
        advice = advice.updated(by: partial)
        adviceTier = tier
    }

    private func answered(_ result: Result<String, AgentSession.Failure>, by runner: Runner) {
        let tier = runner.tier
        working.remove(tier)
        if let model = runner.session?.resolvedModel { models[tier] = model }
        switch result {
        case .success(let answer):
            let reading = Self.reading(answer, by: tier)
            if reading.isEmpty {
                let start = answer.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)
                failed(runner, "\(configuration.agent.command) answered in another form: \(start)")
            } else {
                runner.failures = 0
                problems[tier] = nil
                advice = advice.completed(by: reading)
                adviceTier = tier
                if tier == .careful {
                    carefulReading = reading
                    history.add(reading.recap, at: Date())
                }
            }
        case .failure(let failure):
            failed(runner, failure.message)
        }
        ask(runner)
    }

    /// The agent is started afresh, and told the call again, once it may be asked again.
    private func failed(_ runner: Runner, _ problem: String) {
        runner.failures += 1
        problems[runner.tier] = problem
        runner.startOver()
    }
}

/// One of the assistant's agents, what it has been told, and when it may be asked next.
@MainActor
private final class Runner {
    let tier: AssistantTier
    var feed: AssistantFeed
    var session: AgentSession?
    var lastAsked = Date.distantPast
    /// How many of its turns in a row went wrong.
    var failures = 0
    private var wakeUp: Task<Void, Never>?

    init(tier: AssistantTier) {
        self.tier = tier
        feed = AssistantFeed(window: tier == .flash ? 6_000 : 60_000, hearsLiveText: tier == .flash)
    }

    /// How long after a turn starts the next may: a second for the flash agent, as it answers in about half of one,
    /// 20 for the careful one; and, after a turn went wrong, a wait twice as long each time, up to 30 seconds more.
    var gap: TimeInterval {
        let backoff = failures == 0 ? 0 : min(30, pow(2, Double(failures - 1)))
        return (tier == .flash ? 1 : 20) + backoff
    }

    /// How long a turn may take, starting the agent included.
    var timeout: Duration { tier == .flash ? .seconds(30) : .seconds(120) }

    /// How much a session hears before it is started afresh, given the latest of the call: the longer it is, the
    /// slower each turn.
    var budget: Int { tier == .flash ? 60_000 : 300_000 }

    /// Calls `action` in `seconds`, unless it is already to be called.
    func wake(after seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        guard wakeUp == nil else { return }
        wakeUp = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.wakeUp = nil
            action()
        }
    }

    /// Stops its agent; the next turn starts another, which is told the call afresh.
    func startOver() {
        wakeUp?.cancel()
        wakeUp = nil
        session?.stop()
        session = nil
        feed.forget()
    }
}
