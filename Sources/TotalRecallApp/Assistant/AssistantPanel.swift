import AppKit
import AppSupport
import SwiftUI

/// The assistant's window: small, without a frame, over every other window, on every Space and over full-screen apps,
/// and never in the Dock or Cmd-Tab. Clicking it does not take the keyboard from the app in front, but makes it the
/// window in use; it fades once another is, unless the pointer is over it, to as visible as Settings › Assistant says,
/// 85% by default. Kept out of screenshots and screen sharing as the transcript is.
///
/// It opens, with each recording, where Settings › Assistant says (`AssistantPlacement`); from there, dragged by
/// anywhere in it but its buttons, it goes wherever it is put, and stays there. Only picking another place for it to
/// open in Settings moves it there. Its history, shown or hidden from its clock button, makes it taller, or shorter,
/// away from the edge it opens at.
@MainActor
final class AssistantPanel {
    private let panel: FloatingPanel
    private var isHovered = false
    /// Where it last opened, to move it only when Settings says to open it elsewhere.
    private var opened: AssistantPlacement?
    private var observers: [any NSObjectProtocol] = []

    /// How big it opens, and how much taller it is while it shows its history.
    private static let size = CGSize(width: 340, height: 230)
    private static let historyHeight: CGFloat = 200

    init(assistant: Assistant) {
        let mover = WindowMover()
        let content = HoverHostingView(rootView: AnyView(AssistantView(mover: mover).environment(assistant)))
        panel = FloatingPanel(content: content)
        mover.window = panel
        content.onHover = { [weak self, weak assistant] in
            self?.isHovered = $0
            self?.fade()
            assistant?.isBeingRead = $0
        }
        panel.onKeyChange = { [weak self] in self?.fade() }
        assistant.onShownChange = { [weak self] in self?.show($0) }
        assistant.onShowsHistoryChange = { [weak self] in self?.makeRoom(forHistory: $0) }
        observe(SettingsFile.didChange) { panel in
            panel.applySharing()
            panel.fade()
            if panel.panel.isVisible, panel.opened != AppSettings.assistantPlacement { panel.open() }
        }
        // A display gone with it on it: it opens again on one still there.
        observe(NSApplication.didChangeScreenParametersNotification) { panel in
            if panel.panel.isVisible, panel.panel.screen == nil { panel.open() }
        }
    }

    private func observe(_ name: Notification.Name, _ handle: @escaping @MainActor (AssistantPanel) -> Void) {
        observers.append(
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { handle(self) } }
            }
        )
    }

    private func show(_ isShown: Bool) {
        guard isShown else { return panel.orderOut(nil) }
        applySharing()
        open()
        panel.alphaValue = AppSettings.assistantOpacity
        // In front without the keyboard, which stays with the app in use, such as the call's.
        panel.orderFrontRegardless()
    }

    /// Puts it where Settings says it opens.
    private func open() {
        let placement = AppSettings.assistantPlacement
        let screen = NSScreen.screens.first { !placement.display.isEmpty && $0.localizedName == placement.display }
        guard let visible = (screen ?? NSScreen.screens.first)?.visibleFrame else { return }
        var size = Self.size
        if AppSettings.assistantShowsHistory { size.height += Self.historyHeight }
        panel.setFrame(placement.frame(of: size, in: visible), display: true)
        opened = placement
    }

    /// Taller by the history's height, or shorter, wherever it is.
    private func makeRoom(forHistory shows: Bool) {
        guard let visible = (panel.screen ?? NSScreen.screens.first)?.visibleFrame else { return }
        let change = shows ? Self.historyHeight : -min(Self.historyHeight, panel.frame.height - panel.minSize.height)
        panel.setFrame(AppSettings.assistantPlacement.resizing(panel.frame, by: change, on: visible), display: true)
    }

    /// Opaque while in use or under the pointer, otherwise as visible as Settings says, 85% by default.
    private func fade() {
        let alpha = panel.isKeyWindow || isHovered ? 1 : AppSettings.assistantOpacity
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = alpha
        }
    }

    private func applySharing() {
        panel.sharingType = AppSettings.hidesTranscriptFromCapture ? .none : .readOnly
    }
}

/// Moves a window as the pointer drags it, by where the pointer is on the screen: the view dragged moves with the
/// window, so how far the drag has gone in it says nothing of where the window is to be.
@MainActor
private final class WindowMover {
    weak var window: NSWindow?
    /// Where the pointer and the window were as the drag began.
    private var start: (pointer: NSPoint, origin: NSPoint)?

    /// The drag has gone `translation` in the view so far, which is how far it went on the screen until the window
    /// first moves.
    func drag(_ translation: CGSize) {
        guard let window else { return }
        let pointer = NSEvent.mouseLocation
        guard let start else {
            // The view's y grows downwards, the screen's upwards.
            let began = NSPoint(x: pointer.x - translation.width, y: pointer.y + translation.height)
            start = (began, window.frame.origin)
            return drag(translation)
        }
        window.setFrameOrigin(
            NSPoint(x: start.origin.x + pointer.x - start.pointer.x, y: start.origin.y + pointer.y - start.pointer.y)
        )
    }

    func end() {
        start = nil
    }
}

/// A panel without a frame that can be clicked into, and so made the window in use, without bringing the app forward.
private final class FloatingPanel: NSPanel {
    var onKeyChange: (() -> Void)?

    init(content: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 230),
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        // Dragged by `WindowMover`: AppKit's own dragging by the background does not reach into SwiftUI's views.
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        minSize = NSSize(width: 240, height: 140)
        contentView = content
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func becomeKey() {
        super.becomeKey()
        onKeyChange?()
    }

    override func resignKey() {
        super.resignKey()
        onKeyChange?()
    }
}

/// Hosts the assistant's view, and says when the pointer comes over it or leaves, whatever app is in front. The first
/// click on it counts, as a drag or on a button, rather than only making it the window in use.
private final class HoverHostingView: NSHostingView<AnyView> {
    var onHover: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(false)
    }
}

/// What the call is about, and what you could say next, with which agent wrote it, which are at work, and what went
/// wrong.
private struct AssistantView: View {
    let mover: WindowMover
    @Environment(Assistant.self) private var assistant
    /// The topic and the replies take the most room they took in the last 20 seconds, so that the history below them
    /// does not jump each time they change; and the time that goes by, which `held` reads.
    @State private var held = HeldHeight(span: 20)
    @State private var now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                heading("Topic")
                Spacer()
                if assistant.display.hasNewer {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 5))
                        .foregroundStyle(.tint)
                        .help("Newer suggestions wait while you read these, as Settings › Assistant says")
                }
                agentStatus(.flash, symbol: "bolt.fill", name: "Flash")
                agentStatus(.careful, symbol: "checkmark.seal.fill", name: "Careful")
                if !assistant.showsHistory, !assistant.advice.todos.isEmpty {
                    Label("\(assistant.advice.todos.count)", systemImage: "checklist")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .help("Things you promised on the call: the clock button lists them")
                }
                Button {
                    assistant.showsHistory.toggle()
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                }
                .buttonStyle(.plain)
                .foregroundStyle(assistant.showsHistory ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .help(
                    assistant.showsHistory
                        ? "Hide your to-dos and what the call has been about"
                        : "Show your to-dos and what the call has been about"
                )
                Button {
                    assistant.isShown = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Hide until the next recording, or Show Assistant in the menu")
            }
            advice
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: { height in
                    let time = Date()
                    held.measure(height, at: time)
                    now = time
                }
                .frame(height: held.height(at: now), alignment: .top)
                .task(id: held.nextShrink(after: now)) {
                    guard let shrink = held.nextShrink(after: now) else { return }
                    try? await Task.sleep(for: .seconds(shrink.timeIntervalSinceNow))
                    if !Task.isCancelled { now = Date() }
                }
            if assistant.showsHistory {
                Divider()
                heading(assistant.advice.todos.isEmpty ? "Earlier" : "To do, and earlier")
                history
            } else {
                Spacer(minLength: 0)
            }
            if let problem = assistant.problems[.flash] ?? assistant.problems[.careful] {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .help(problem)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        // Anywhere but on its buttons, whose clicks come first.
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { mover.drag($0.translation) }
                .onEnded { _ in mover.end() }
        )
    }

    /// What the call is about, and what you could say next, which fade into what comes next.
    private var advice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(assistant.advice.recap.isEmpty ? "Listening…" : assistant.advice.recap)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(assistant.advice.recap.isEmpty ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
            if !assistant.advice.note.isEmpty {
                Label(assistant.advice.note, systemImage: "exclamationmark.bubble.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.tint)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("For you only, not to say")
            }
            Divider()
            heading("You could say")
            ForEach(Array(assistant.advice.replies.enumerated()), id: \.offset) { _, reply in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("›").foregroundStyle(.secondary)
                    Text(reply).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: assistant.advice)
    }

    /// What You promised to do, then what the call has been about, latest first, each with the time it was.
    private var history: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if !assistant.advice.todos.isEmpty {
                    ForEach(Array(assistant.advice.todos.enumerated()), id: \.offset) { _, todo in
                        Label(todo, systemImage: "circle")
                            .font(.system(size: 11))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                }
                ForEach(assistant.history.entries.reversed()) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(entry.time.shortTime)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(entry.recap).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 11))
                }
                if assistant.history.entries.isEmpty {
                    Text("Each new subject shows here as the call moves on.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
    }

    private func heading(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    /// The agent's symbol: bright when what shows is its own, pulsing while it answers, orange when it went wrong.
    private func agentStatus(_ tier: AssistantTier, symbol: String, name: String) -> some View {
        let problem = assistant.problems[tier]
        let isWorking = assistant.working.contains(tier)
        let model = assistant.models[tier] ?? assistant.configuration.model(for: tier) ?? "default model"
        return Image(systemName: symbol)
            .font(.system(size: 10))
            .foregroundStyle(
                problem != nil
                    ? AnyShapeStyle(.orange)
                    : assistant.adviceTier == tier ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary)
            )
            .symbolEffect(.pulse, isActive: isWorking)
            .help(problem.map { "\(name) (\(model)): \($0)" } ?? "\(name) (\(model))\(isWorking ? ": answering" : "")")
    }
}
