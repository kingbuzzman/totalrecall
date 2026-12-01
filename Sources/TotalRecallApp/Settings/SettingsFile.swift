import Foundation
import Observation
import Shared
import os

/// Settings kept in a property list file of their own, read when the app starts and written whole, as plain XML, on
/// every change. Not user defaults: they keep an app's settings in ~/Library/Preferences, and drop writes to a file
/// anywhere else. A view that reads a setting is redrawn when it changes; anything else hears of changes through
/// `didChange`.
@Observable
final class SettingsFile: @unchecked Sendable {
    static let didChange = Notification.Name("local.totalrecall.app.settingsDidChange")

    @ObservationIgnored private let url: URL
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private let log = Log.app
    /// The settings, only ever touched holding `lock`. Its readers are told of a change by hand, once the lock is let
    /// go: told in the change itself, as observation does, a view can be redrawn there and then, and read a setting,
    /// which would wait for the lock the change holds, for ever. A slider's binding does just that as it is dragged.
    @ObservationIgnored private var values: [String: Any]

    init(url: URL) {
        self.url = url
        let saved = try? PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        values = saved as? [String: Any] ?? [:]
    }

    /// The setting `key`, as a property list value; nil when unset. Setting it saves the file, and says so with
    /// `didChange`, unless it is that already: a control that sets what it shows, such as a slider snapping to its
    /// steps, would otherwise set it again each time it is redrawn for it, without end.
    subscript(key: String) -> Any? {
        get {
            access(keyPath: \.values)
            return lock.withLock { values[key] }
        }
        set {
            let all: [String: Any]? = lock.withLock {
                let old = values[key]
                if old == nil && newValue == nil { return nil }
                if let old, let newValue, (old as AnyObject).isEqual(newValue) { return nil }
                values[key] = newValue
                return values
            }
            guard let all else { return }
            withMutation(keyPath: \.values) {}
            save(all)
            NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: [Self.changedKey: key])
        }
    }

    /// The key of the setting a `didChange` is about.
    static let changedKey = "key"

    private func save(_ all: [String: Any]) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try PropertyListSerialization.data(fromPropertyList: all, format: .xml, options: 0)
            try data.write(to: url, options: .atomic)
        } catch {
            log.error("cannot save \(self.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
