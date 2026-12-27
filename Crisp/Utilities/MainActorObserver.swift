import AppKit

extension NotificationCenter {
    /// Runs `action` on the main actor, inside the post when that comes from the main thread.
    @discardableResult
    func onMain(_ name: Notification.Name, of object: Any? = nil,
                _ action: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        addObserver(forName: name, object: object, queue: .main) { _ in MainActor.assumeIsolated { action() } }
    }
}

extension Timer {
    /// Starts it on the main run loop so that it also fires while a menu is tracked or a list scrolls.
    func startedInCommonModes() -> Timer {
        RunLoop.main.add(self, forMode: .common)
        return self
    }
}

extension NSEvent {
    /// Command and this key, with no other modifier.
    func isCommand(_ key: String) -> Bool {
        modifierFlags.intersection(.deviceIndependentFlagsMask) == .command && charactersIgnoringModifiers == key
    }
}

extension NSWorkspace {
    /// Both, because a display idle timeout posts only the screens' one, with no system sleep (#82).
    static let sleepNotifications = [willSleepNotification, screensDidSleepNotification]
    static let wakeNotifications = [didWakeNotification, screensDidWakeNotification]
}
