import Foundation

extension AppModel {
    /// Calls `handle` with the model and the notification whenever `center` posts `name`, on `queue`, for as long as
    /// the model is around.
    func observe(
        _ name: Notification.Name,
        on center: NotificationCenter = .default,
        queue: OperationQueue? = .main,
        _ handle: @escaping @MainActor (AppModel, Notification) -> Void
    ) {
        observers.append(
            center.addObserver(forName: name, object: nil, queue: queue) { [weak self] notification in
                nonisolated(unsafe) let notification = notification  // delivered on the main thread, used there
                MainActor.assumeIsolated { if let self { handle(self, notification) } }
            }
        )
    }
}
