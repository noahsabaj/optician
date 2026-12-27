import Combine
import Foundation

private let _SLSGetAppearanceTheme = privateSymbol(PrivateFramework.skyLight, "SLSGetAppearanceThemeLegacy",
    as: (@convention(c) () -> Bool).self)
private let _SLSSetAppearanceTheme = privateSymbol(PrivateFramework.skyLight, "SLSSetAppearanceThemeLegacy",
    as: (@convention(c) (Bool) -> Void).self)
// Animated variant: notify=true uses the crossfade Control Center uses, not the instant Legacy flip.
private let _SLSSetAppearanceThemeNotifying = privateSymbol(PrivateFramework.skyLight, "SLSSetAppearanceThemeNotifying",
    as: (@convention(c) (Bool, Bool) -> Void).self)

/// System Night Shift / True Tone / Dark Mode switches through private frameworks (CoreBrightness's
/// CBBlueLightClient / CBTrueToneClient, SkyLight), loaded at runtime, never linked.
@MainActor
final class CoreBrightnessService: ObservableObject {
    static let shared = CoreBrightnessService()

    @Published var nightShiftEnabled = false
    @Published var trueToneEnabled = false
    @Published var darkModeEnabled = false
    private(set) var nightShiftAvailable = false
    // Published because availability changes at runtime: CBTrueToneClient reports unavailable in clamshell,
    // so an app launched lid-closed must un-latch later.
    @Published private(set) var trueToneAvailable = false
    var darkModeAvailable: Bool { _SLSGetAppearanceTheme != nil && _SLSSetAppearanceTheme != nil }

    private var blueLightClient: NSObject?
    private var trueToneClient: NSObject?
    private var screenChanges: AnyCancellable?

    private init() {
        blueLightClient = privateClass(PrivateFramework.coreBrightness, "CBBlueLightClient")?.init()
        trueToneClient = privateClass(PrivateFramework.coreBrightness, "CBTrueToneClient")?.init()
        nightShiftAvailable = blueLightClient != nil
        trueToneAvailable = trueToneClient.map(Self.isTrueToneAvailable) ?? false
        refresh()
        observeSystemChanges()
    }

    /// Event-driven, never polled: dark mode through a distributed notification, Night Shift and True Tone
    /// through a CoreBrightness status callback, and changed screens, since the lid decides whether True Tone is
    /// available. All call refresh().
    private func observeSystemChanges() {
        screenChanges = screensSettled.sink { [weak self] _ in self?.refresh() }
        DistributedNotificationCenter.default().onMain(.systemThemeChanged) { [weak self] in
            self?.refresh()
        }
        // Each client calls this on any status change. responds(to:) guards a client without the selector.
        let onChange: @convention(block) () -> Void = { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        let sel = NSSelectorFromString("setStatusNotificationBlock:")
        for client in [blueLightClient, trueToneClient].compactMap({ $0 }) where client.responds(to: sel) {
            typealias Fn = @convention(c) (NSObject, Selector, @convention(block) () -> Void) -> Void
            unsafeBitCast(client.method(for: sel), to: Fn.self)(client, sel, onChange)
        }
    }

    /// The reads are XPC round trips: off main so the panel opens snappy.
    func refresh() {
        // The XPC client objects are safe to message from any thread, but NSObject is not Sendable: box them.
        let blueBox = UncheckedSendable(value: blueLightClient)
        let ttBox = UncheckedSendable(value: trueToneClient)
        DispatchQueue.global(qos: .userInitiated).async {
            var nightShift: Bool?
            if let c = blueBox.value {
                var buf = [UInt8](repeating: 0, count: 64)
                let sel = NSSelectorFromString("getBlueLightStatus:")
                if c.responds(to: sel) {
                    typealias Fn = @convention(c) (NSObject, Selector, UnsafeMutableRawPointer) -> Bool
                    let ok = buf.withUnsafeMutableBytes {
                        unsafeBitCast(c.method(for: sel), to: Fn.self)(c, sel, $0.baseAddress!)
                    }
                    // Status struct {BOOL active, BOOL enabled, ...}: enabled is at offset 1.
                    if ok { nightShift = buf[1] != 0 }
                }
            }
            var trueTone: Bool?
            var ttAvailable = false
            if let c = ttBox.value {
                // Re-checked every refresh: availability flips with the lid, and init may have run lid-closed.
                ttAvailable = Self.isTrueToneAvailable(c)
                if ttAvailable { trueTone = c.privateBool("enabled") }
            }
            let dark = _SLSGetAppearanceTheme?()
            DispatchQueue.main.async {
                // Only what changed, since each assignment redraws the row.
                if let nightShift, self.nightShiftEnabled != nightShift { self.nightShiftEnabled = nightShift }
                if self.trueToneAvailable != ttAvailable { self.trueToneAvailable = ttAvailable }
                if let trueTone, self.trueToneEnabled != trueTone { self.trueToneEnabled = trueTone }
                // Do not clobber an optimistic toggle while the theme change may be in flight (docs/brightness-notes.md).
                if let dark, self.darkModeEnabled != dark, Date().timeIntervalSince(self.lastDarkModeSetAt) > 3.0 {
                    self.darkModeEnabled = dark
                }
            }
        }
    }

    private var lastDarkModeSetAt = Date.distantPast

    func setDarkMode(_ on: Bool) {
        darkModeEnabled = on
        lastDarkModeSetAt = Date()
        // Once refresh() takes the answer again: the change may not have come, or was undone meanwhile.
        Task {
            try? await Task.sleep(for: .seconds(3.2))
            refresh()
        }
        // Crossfades through AppKit's private NSGlobalPreferenceTransition, as System Settings does. Acquiring it
        // BLOCKS in the window server: off main (docs/brightness-notes.md, CoreBrightness).
        Task.detached(priority: .userInitiated) {
            // The transition must snapshot the control already released and re-tinted.
            try? await Task.sleep(nanoseconds: 120_000_000)
            let transition = (NSClassFromString("NSGlobalPreferenceTransition") as? NSObject.Type)?
                .perform(NSSelectorFromString("transition"))?.takeUnretainedValue() as? NSObject
            if let setNotifying = _SLSSetAppearanceThemeNotifying {
                setNotifying(on, transition == nil)
            } else {
                _SLSSetAppearanceTheme?(on)
            }
            if let transition {
                let sel = NSSelectorFromString("postChangeNotification:completionHandler:")
                typealias Post = @convention(c) (NSObject, Selector, Int, @escaping @convention(block) () -> Void) -> Void
                unsafeBitCast(transition.method(for: sel), to: Post.self)(transition, sel, 0, { _ = transition })
            }
        }
    }

    func setNightShift(_ on: Bool) {
        guard let c = blueLightClient else { return }
        c.setPrivateBool("setEnabled:", on)
        nightShiftEnabled = on
        PresetService.shared.noteChange(of: .nightShift)
    }

    func setTrueTone(_ on: Bool) {
        guard let c = trueToneClient else { return }
        c.setPrivateBool("setEnabled:", on)
        trueToneEnabled = on
    }

    /// Toggles True Tone off and on to clear a stale tint an external keeps after a full wake (#131;
    /// docs/brightness-notes.md). Reads live, so a stale value cannot switch it on for someone who has it off.
    @discardableResult
    func reassertTrueTone() -> Bool {
        guard let c = trueToneClient, Self.isTrueToneAvailable(c),
              c.privateBool("enabled") else { return false }
        c.setPrivateBool("setEnabled:", false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            c.setPrivateBool("setEnabled:", true)
            self.trueToneEnabled = true
        }
        return true
    }

    private nonisolated static func isTrueToneAvailable(_ client: NSObject) -> Bool {
        client.privateBool("supported") && client.privateBool("available")
    }
}

/// For objects documented or observed thread-safe to message (the CoreBrightness XPC clients).
private struct UncheckedSendable<T>: @unchecked Sendable { let value: T }
