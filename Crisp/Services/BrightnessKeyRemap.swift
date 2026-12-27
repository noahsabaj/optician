import AppKit
import IOKit.hid
import IOKit.hidsystem
import os

/// The brightness keys with no permission: macOS turns them into F19 and F20, which HotkeyService catches like any
/// global shortcut. Public API throughout. The remap belongs to the whole Mac until it restarts, so it is taken out
/// on quit and while another user is logged in, and what a crash leaves behind goes at the next launch. It does not
/// reach the lock screen, or keyboards that a tool such as Karabiner has taken over.
@MainActor
final class BrightnessKeyRemap: ObservableObject {
    static let shared = BrightnessKeyRemap()
    private static let log = Logger("keys")
    private static let defaultsKey = "optician.brightnessKeyRemap"
    /// The remap is in macOS right now; still set at launch, it was left by a crash.
    private static let presentKey = "optician.brightnessKeyRemapPresent"

    @Published private(set) var isOn = false
    /// A remapped key arrived, so it works on this keyboard.
    @Published private(set) var heardPress = false
    /// Something else already remaps the brightness keys.
    @Published private(set) var conflict = false

    private lazy var client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    private var observers: [NSObjectProtocol] = []

    private init() {}

    /// At launch: puts the remap back, or clears one that a crash left. The hotkeys are registered after it.
    func start() {
        if UserDefaults.standard.bool(forKey: Self.defaultsKey) {
            turn(true)
        } else if UserDefaults.standard.bool(forKey: Self.presentKey) {
            take(out: true)
        }
    }

    /// On quit. The choice is kept for the next launch.
    func stop() {
        guard isOn else { return }
        take(out: true)
    }

    func set(_ on: Bool) {
        if turn(on) { HotkeyService.shared.syncRegistrations() }
    }

    @discardableResult
    private func turn(_ on: Bool) -> Bool {
        conflict = false
        heardPress = false
        guard take(out: !on) else {
            conflict = on
            return false
        }
        isOn = on
        UserDefaults.standard.set(on, forKey: Self.defaultsKey)
        watchSession()
        Self.log.notice("brightness key remap \(on ? "on" : "off", privacy: .public)")
        return true
    }

    func heard() {
        if !heardPress { heardPress = true }
    }

    /// Adds the remap or takes it out, leaving every other remap on the Mac as it was. False when it can't.
    @discardableResult
    private func take(out: Bool) -> Bool {
        let key = kIOHIDUserKeyUsageMapKey as CFString
        let current = (IOHIDEventSystemClientCopyProperty(client, key) as? [[String: NSNumber]])?
            .map { $0.mapValues(\.uint64Value) } ?? []
        guard let wanted = out ? BrightnessKeyMapping.removing(from: current) : BrightnessKeyMapping.adding(to: current)
        else { return false }
        // Before the write, so a crash in between is cleaned up too.
        if !out { UserDefaults.standard.set(true, forKey: Self.presentKey) }
        guard wanted == current || IOHIDEventSystemClientSetProperty(client, key, wanted as CFArray) else { return false }
        if out { UserDefaults.standard.removeObject(forKey: Self.presentKey) }
        return true
    }

    /// Another user's session gets its keys back, and a keyboard that reconnects at wake is covered again.
    private func watchSession() {
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach(center.removeObserver)
        observers = []
        guard isOn else { return }
        for (name, out) in [(NSWorkspace.sessionDidResignActiveNotification, true),
                            (NSWorkspace.sessionDidBecomeActiveNotification, false),
                            (NSWorkspace.didWakeNotification, false)] {
            observers.append(center.onMain(name) { [weak self] in _ = self?.take(out: out) })
        }
    }
}
