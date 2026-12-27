import AppKit

extension NotificationCenter {
    /// Runs `action` on the main actor, inside the post when that comes from the main thread.
    @discardableResult
    func onMain(_ name: Notification.Name, _ action: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { action() } }
    }
}

extension NSWorkspace {
    /// Both, because a display idle timeout posts only the screens' one, with no system sleep (#82).
    static let sleepNotifications = [willSleepNotification, screensDidSleepNotification]
    static let wakeNotifications = [didWakeNotification, screensDidWakeNotification]
}
