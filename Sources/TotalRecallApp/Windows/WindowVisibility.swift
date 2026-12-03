import AppKit
import SwiftUI

extension View {
    /// Tells `action` whether the window this view is in can be seen: open, not minimized, nor covered by other windows
    /// whole; once it is in one, on each change, and false once the view leaves it, as it does for another tab.
    func onWindowVisibilityChange(_ action: @escaping (Bool) -> Void) -> some View {
        background(VisibilityWatcher(action: action))
    }
}

/// Follows the visibility of the window it is placed in, as AppKit tells it.
private struct VisibilityWatcher: NSViewRepresentable {
    let action: (Bool) -> Void

    func makeNSView(context: Context) -> WatcherView {
        WatcherView(action: action)
    }

    func updateNSView(_ view: WatcherView, context: Context) {
        view.action = action
    }

    final class WatcherView: NSView {
        private static let changes = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.willCloseNotification,
        ]

        var action: (Bool) -> Void
        private var observers: [any NSObjectProtocol] = []
        private var isVisible: Bool?

        init(action: @escaping (Bool) -> Void) {
            self.action = action
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let window {
                observers = Self.changes.map { name in
                    NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                        [weak self] notification in
                        let isClosing = notification.name == NSWindow.willCloseNotification
                        MainActor.assumeIsolated { self?.report(isClosing: isClosing) }
                    }
                }
            }
            report(isClosing: false)
        }

        private func report(isClosing: Bool) {
            let visible =
                !isClosing && window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false
            guard visible != isVisible else { return }
            isVisible = visible
            action(visible)
        }
    }
}
