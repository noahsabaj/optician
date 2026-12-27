import Foundation
import CoreGraphics

/// Reads the built-in's brightness (macOS auto-adjusts it from ambient light) and syncs it to externals,
/// with no Intel-only LMU access.
@MainActor
final class AutoBrightnessService: ObservableObject, @unchecked Sendable {
    static let shared = AutoBrightnessService()
    private init() {
        if isEnabled { startTracking() }
    }

    // MARK: - State

    private static let enabledKey = "crisp.AutoBrightnessEnabled"
    private static let relativeKey = "crisp.AutoBrightnessRelative"

    @Published var isEnabled = UserDefaults.standard.bool(forKey: enabledKey) {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled { startTracking() } else { stopPolling() }
        }
    }

    /// On: externals keep their offset from the built-in and ride its changes. Off: they mirror its absolute
    /// level. Toggling on re-pins offsets from the current levels.
    @Published var relativeMode = UserDefaults.standard.savedBool(relativeKey) ?? true {
        didSet {
            UserDefaults.standard.set(relativeMode, forKey: Self.relativeKey)
            if relativeMode { needsRebaseline = true }
            // Re-aim externals at once on a toggle: off snaps them to the built-in, on re-pins offsets (no movement).
            if isEnabled { Task { applyBrightness(builtin: readBuiltinBrightness(), force: true) } }
        }
    }

    private var lastAppliedBrightness: Double = -1

    /// Per-display offset from the built-in (external minus built-in, percent). In memory only, kept across
    /// disconnects so a reconnected monitor gets it back.
    private var offsets: [CGDirectDisplayID: Double] = [:]
    /// Set when tracking (re)starts: the next apply re-pins offsets instead of moving anything.
    private var needsRebaseline = false
    /// Absolute mode's 30s grace (applyBrightness) keeps auto-sync from fighting the user's hand.
    private var lastExternalManualAdjust: Date?

    // MARK: - Private

    private var pollingTask: Task<Void, Never>?
    private let pollingInterval: TimeInterval = 2.0

    // MARK: - Builtin Brightness

    /// 0.0-1.0, nil without a built-in or when it does not answer. From the active displays: a mirrored or sleeping
    /// built-in shows no level to follow. DisplayServices only, since CoreDisplay's answer sticks at 100%
    /// (docs/brightness-notes.md). Safe off the main thread.
    nonisolated func readBuiltinBrightness() -> Double? {
        CGHelpers.activeDisplays().first(where: CGHelpers.isBuiltin).flatMap(displayServicesBrightness)
            .map { min(1.0, max(0.0, $0 / 100.0)) }
    }

    // MARK: - Polling

    private func startTracking() {
        needsRebaseline = true
        // Turning it on syncs now: without this the first apply waits for the built-in to move 2%
        // from the level of the last time it was on, or for 30 s after a manual change.
        lastAppliedBrightness = -1
        lastExternalManualAdjust = nil
        stopPolling()
        pollingTask = Task.detached { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let brightness = self.readBuiltinBrightness()
                await self.applyBrightness(builtin: brightness)
                try? await Task.sleep(nanoseconds: UInt64(self.pollingInterval * 1_000_000_000))
            }
        }
    }

    private func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    /// macOS moved the built-in (keys, ambient light), 0.0-1.0. Externals follow at once; the 2s poll stays as a
    /// fallback heartbeat.
    func builtinChanged(to level: Double) {
        if isEnabled { applyBrightness(builtin: level) }
    }

    /// A change made in Crisp, told before it is written and never through a queue: the offset must be there before
    /// any apply reads it (docs/brightness-notes.md).
    func noteManualChange(of display: DisplayInfo, to value: Double) {
        guard isEnabled else { return }
        if display.isBuiltin {
            // Intent, not the ambient signal: re-pin, so externals hold.
            if relativeMode { needsRebaseline = true }
        } else {
            lastExternalManualAdjust = Date()
            guard relativeMode else { return }
            // None with the lid closed: the first apply after that pins it. Against a built-in that counts as dark, the
            // whole level would be the offset, and opening the lid would send the display to full.
            offsets[display.displayID] = readBuiltinBrightness().map { value - $0 * 100.0 }
        }
    }

    private func applyBrightness(builtin: Double?, force: Bool = false) {
        // A read of 0 is real (a failed read is nil), so externals follow the built-in all the way down (#288).
        guard let builtin else { return }

        // Apply only on a >2% change, unless forced (a mode toggle re-aims externals now).
        guard force || abs(builtin - lastAppliedBrightness) >= 0.02 else { return }

        // Absolute mode: a fresh manual external adjustment wins for 30s (relative mode absorbs it); force bypasses.
        if !force, !relativeMode, let last = lastExternalManualAdjust,
           Date().timeIntervalSince(last) < 30 { return }

        let builtinPct = builtin * 100.0
        // Relative mode pins offsets on the first apply after tracking starts, so nothing snaps.
        let rebaselineNow = relativeMode && needsRebaseline
        needsRebaseline = false

        let snapshot = DisplayManagerAccessor.shared.displays
        let builtinDisplay = snapshot.first(where: { $0.isBuiltin })
        let settings = SettingsService.shared
        let builtinLinear = relativeMode || !settings.matchBrightnessByLuminance ? nil
            : builtinDisplay.flatMap { BrightnessService.shared.linearBrightness(for: $0.displayID) }
        for display in snapshot where !display.isBuiltin {
            var level = builtinPct
            if relativeMode {
                if rebaselineNow || offsets[display.displayID] == nil {
                    offsets[display.displayID] = display.brightness - builtinPct
                }
                level += offsets[display.displayID] ?? 0
            } else if let builtinLinear, let builtinMaxNits = builtinDisplay?.nominalMaxNits,
                      let externalMaxNits = display.nominalMaxNits {
                // Absolute means absolute luminance, not equal percentages (docs/brightness-notes.md); same calibration as Combined.
                level = CombinedBrightnessMath.externalBrightnessMatchingBuiltin(
                    builtinLinear: builtinLinear,
                    builtinMaxNits: builtinMaxNits,
                    externalMaxNits: externalMaxNits,
                    builtinAdjustment: settings.combinedBuiltinBrightnessFactor,
                    softwareRoute: BrightnessService.shared.brightnessControlRow(for: display).shown == .software)
            }
            // The display's own ceiling, not 100: with Extra Brightness 100 would drag a boosted display down.
            let target = min(display.maxBrightness, max(0.0, level))
            if abs(display.brightness - target) >= 2.0 {
                // Short glide (~0.4s, the DDC write floor): the built-in subscription re-aims continuously, so a longer one
                // makes the external trail it (docs/brightness-notes.md).
                BrightnessService.shared.setBrightnessSmooth(
                    target, for: display, isAutoAdjust: true, duration: 0.4)
            }
        }
        lastAppliedBrightness = builtin
    }
}
