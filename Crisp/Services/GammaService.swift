import AppKit
import CoreGraphics
@preconcurrency import ColorSync

extension Notification.Name {
    /// Posted by GammaService.set with the display UUID as object, so an open Image Adjustment view sees outside changes.
    static let crispGammaAdjustmentDidChange = Notification.Name("crisp.gammaAdjustmentDidChange")
}

final class GammaService: @unchecked Sendable {
    static let shared = GammaService()
    private let adjustmentsLock = NSLock()

    private init() {
        NotificationCenter.default.onMain(NSApplication.willTerminateNotification) {
            for displayID in CGHelpers.onlineDisplays() { Self.setRamp(for: displayID) }
        }
        observeProfileChanges()
    }

    /// The same straight ramp on every channel, black to `top`. 1 is the identity table, which every factory profile
    /// carries.
    static func setRamp(top: Float = 1, for displayID: CGDirectDisplayID) {
        let ramp = (0..<256).map { CGGammaValue($0) / 255 * top }
        CGSetDisplayTransferByTable(displayID, 256, ramp, ramp, ramp)
    }

    /// Reapplies on ColorSync profile changes (#25; docs/brightness-notes.md). No feedback loop: it writes tables, never profiles.
    private func observeProfileChanges() {
        let names = [
            kColorSyncDeviceProfilesNotification,
            kColorSyncDisplayDeviceProfilesNotification
        ].compactMap { $0?.takeUnretainedValue() as String? }
        for name in names {
            DistributedNotificationCenter.default().onMain(Notification.Name(name)) { [weak self] in self?.reapplyAllActive() }
        }
        // A profile change on macOS 27.3 posts neither of those, only this one, after the table is reset.
        NotificationCenter.default.onMain(NSScreen.colorSpaceDidChangeNotification) { [weak self] in self?.reapplyAllActive() }
    }

    /// The software dim is in the same table, so the profile change reset it too.
    private func reapplyAllActive() {
        for id in CGHelpers.onlineDisplays() where !reapply(for: id) {
            BrightnessService.shared.reapplySoftwareDim(for: id)
        }
    }

    // MARK: - Active Adjustment Tracking

    private var activeAdjustments: [CGDirectDisplayID: GammaAdjustment] = [:]

    func hasActiveAdjustment(for displayID: CGDirectDisplayID) -> Bool {
        adjustmentsLock.withLock { activeAdjustments[displayID]?.isPaused == false }
    }

    /// False when no adjustment owns the display's table.
    @discardableResult
    func reapply(for displayID: CGDirectDisplayID) -> Bool {
        let adj = adjustmentsLock.withLock { activeAdjustments[displayID] }
        guard let adj, !adj.isPaused else { return false }
        applyInternal(adj, for: displayID)
        return true
    }

    // MARK: - Public API

    func apply(_ adj: GammaAdjustment, for displayID: CGDirectDisplayID) {
        guard !adj.isPaused else { return }
        adjustmentsLock.withLock { activeAdjustments[displayID] = adj }
        applyInternal(adj, for: displayID)
    }

    /// Drops the in-memory adjustment only: display IDs are reused, and a stale entry
    /// would otherwise leak onto whatever display inherits the ID next. The UUID-keyed
    /// persisted copy is untouched; reapplyIfNeeded restores it on reconnect.
    func invalidate(for displayID: CGDirectDisplayID) {
        _ = adjustmentsLock.withLock { activeAdjustments.removeValue(forKey: displayID) }
        fades.removeValue(forKey: displayID)?.cancel()
    }

    private var fades: [CGDirectDisplayID: BrightnessAnimator] = [:]

    /// Sets, applies and saves an adjustment. Neutral values clear the saved state and reset the table; paused
    /// values are saved but show identity. With `fade` the display glides there (presets); the saved state and
    /// notification change at once. A new set stops a fade.
    @MainActor
    func set(_ adj: GammaAdjustment, for display: DisplayInfo, fade: TimeInterval = 0) {
        let displayID = display.displayID
        let shown = adjustmentsLock.withLock { activeAdjustments[displayID] }
            .flatMap { $0.isPaused ? nil : $0 } ?? GammaAdjustment()
        fades[displayID]?.cancel()
        if adj.isNeutral {
            clearSavedState(for: display)
        } else {
            saveState(adj, for: display)
        }
        if fade > 0, !adj.isPaused, shown != adj {
            let animator = fades[displayID] ?? BrightnessAnimator()
            fades[displayID] = animator
            // 60 steps a second: a table write takes about 0.06 ms.
            animator.animate(from: 0, to: 1, steps: Int(fade * 60), duration: fade) { [weak self] fraction, isLast in
                guard let self else { return }
                if isLast {
                    self.show(adj, on: displayID)
                } else {
                    self.apply(shown.interpolated(to: adj, fraction: fraction), for: displayID)
                }
            }
        } else {
            show(adj, on: displayID)
        }
        NotificationCenter.default.post(name: .crispGammaAdjustmentDidChange, object: display.displayUUID)
        PresetService.shared.noteManualChange()
    }

    private func show(_ adj: GammaAdjustment, on displayID: CGDirectDisplayID) {
        guard adj.isNeutral || adj.isPaused else { return apply(adj, for: displayID) }
        // Paused keeps its values and shows none.
        adjustmentsLock.withLock { activeAdjustments[displayID] = adj.isNeutral ? nil : adj }
        // Software dimming shares the table, so a dimmed display gets its ramp back. The user's profile stays:
        // clearing it reverted their choice at every reset.
        if let factor = BrightnessService.shared.currentSoftwareBrightness(for: displayID) {
            BrightnessService.shared.setSoftwareBrightness(factor * 100, for: displayID)
        } else {
            Self.setRamp(for: displayID)
        }
    }

    // MARK: - Persistence (displayUUID keyed, survives displayID reassignment; issue #32)

    /// Keyed by the display's UUID, not CGDirectDisplayID (#32; docs/brightness-notes.md).
    @MainActor
    func saveState(_ adj: GammaAdjustment, for display: DisplayInfo) {
        let dict: [String: Any] = [
            "contrast": adj.contrast,
            "gammaVal": adj.gammaVal,
            "gain": adj.gain,
            "colorTemperature": adj.colorTemperature,
            "rGamma": adj.rGamma, "gGamma": adj.gGamma, "bGamma": adj.bGamma,
            "rGain": adj.rGain, "gGain": adj.gGain, "bGain": adj.bGain,
            "quantizationLevels": adj.quantizationLevels,
            "isInverted": adj.isInverted,
            "isPaused": adj.isPaused
        ]
        UserDefaults.standard.set(dict, forKey: GammaPersistenceKey.uuidKey(for: display.displayUUID))
    }

    @MainActor
    func loadSavedState(for display: DisplayInfo) -> GammaAdjustment? {
        guard let dict = UserDefaults.standard.dictionary(forKey: GammaPersistenceKey.uuidKey(for: display.displayUUID)) else { return nil }
        var adj = GammaAdjustment()
        adj.contrast           = dict["contrast"]           as? Double ?? 0
        adj.gammaVal           = dict["gammaVal"]           as? Double ?? 0
        adj.gain               = dict["gain"]               as? Double ?? 0
        adj.colorTemperature   = dict["colorTemperature"]   as? Double ?? 0
        adj.rGamma             = dict["rGamma"]             as? Double ?? 0
        adj.gGamma             = dict["gGamma"]             as? Double ?? 0
        adj.bGamma             = dict["bGamma"]             as? Double ?? 0
        adj.rGain              = dict["rGain"]              as? Double ?? 0
        adj.gGain              = dict["gGain"]              as? Double ?? 0
        adj.bGain              = dict["bGain"]              as? Double ?? 0
        adj.quantizationLevels = dict["quantizationLevels"] as? Int    ?? 256
        adj.isInverted         = dict["isInverted"]         as? Bool   ?? false
        adj.isPaused           = dict["isPaused"]           as? Bool   ?? false
        return adj
    }

    @MainActor
    func clearSavedState(for display: DisplayInfo) {
        UserDefaults.standard.removeObject(forKey: GammaPersistenceKey.uuidKey(for: display.displayUUID))
    }

    /// Moves legacy displayID-keyed state onto the UUID key (#32). Idempotent; never overwrites a UUID entry;
    /// skips a legacy key with no live display, since guessing its owner is the bug being fixed.
    @MainActor
    func migrateLegacyStateIfNeeded(for displays: [DisplayInfo]) {
        let defaults = UserDefaults.standard
        let live = displays.map { (id: $0.displayID, uuid: $0.displayUUID) }
        let legacyIDsWithState = Set(live.map(\.id).filter {
            defaults.dictionary(forKey: GammaPersistenceKey.legacyKey(for: $0)) != nil
        })
        guard !legacyIDsWithState.isEmpty else { return }
        for target in GammaPersistenceKey.migrationTargets(liveDisplays: live, legacyDisplayIDsWithSavedState: legacyIDsWithState) {
            guard let legacyDict = defaults.dictionary(forKey: target.legacyKey) else { continue }
            if defaults.dictionary(forKey: target.uuidKey) == nil {
                defaults.set(legacyDict, forKey: target.uuidKey)
            }
            defaults.removeObject(forKey: target.legacyKey)
        }
    }

    /// After wake or reconnect. No-op with no saved state or when paused.
    @MainActor
    func reapplyIfNeeded(for display: DisplayInfo) {
        if let saved = loadSavedState(for: display) { apply(saved, for: display.displayID) }
    }

    // MARK: - Transfer table

    /// One channel: `lo + (hi - lo) * x^gam`.
    private typealias Curve = (lo: Double, hi: Double, gam: Double)

    /// By hand, not via CGSetDisplayTransferByFormula (docs/brightness-notes.md, gamma and software brightness).
    private func applyInternal(_ adj: GammaAdjustment, for displayID: CGDirectDisplayID) {
        let levels = adj.quantizationLevels < 256 ? Double(max(2, adj.quantizationLevels)) : nil
        // The software brightness factor is in the same table. It scales the finished value, not one end of the ramp:
        // Invert swaps the ends, and a dim on the high end alone then did nothing. Above 1 (external boost in HDR)
        // entries rise to the boosted top.
        let dim = BrightnessService.shared.currentSoftwareBrightness(for: displayID) ?? 1.0
        func table(_ curve: Curve) -> [CGGammaValue] {
            (0..<256).map { entry in
                let value = max(0.0, min(1.0, curve.lo + (curve.hi - curve.lo) * pow(Double(entry) / 255, curve.gam)))
                return CGGammaValue((levels.map { floor(value * $0) / $0 } ?? value) * dim)
            }
        }
        let curves = curves(for: adj)
        CGSetDisplayTransferByTable(displayID, 256, table(curves.r), table(curves.g), table(curves.b))
    }

    private func curves(for adj: GammaAdjustment) -> (r: Curve, g: Curve, b: Curve) {
        let temperature = colorTempFactors(adj.colorTemperature)
        // Gamma exponent: slider 0 gives 1.0, +100 gives 0.5 (brighter), -100 gives 2.0.
        let globalGamma = pow(2.0, -adj.gammaVal / 100.0)
        // Gain: 0 gives 1.0, +100 gives 2.0, -100 gives 0.0.
        let globalGain = max(0.0, 1.0 + adj.gain / 100.0)
        // Contrast: +-100% shifts min and max by +-0.4.
        let shift = adj.contrast / 250.0
        // No [0,1] clamp of the ends (docs/brightness-notes.md, gamma and software brightness).
        func curve(gamma: Double, gain: Double, temperature: Double) -> Curve {
            let lo = 0.0 - shift
            let hi = max(0.0, globalGain * (1.0 + gain / 100.0)) * temperature + shift
            let gam = globalGamma * pow(2.0, -gamma / 100.0)
            return adj.isInverted ? (hi, lo, gam) : (lo, hi, gam)
        }
        return (curve(gamma: adj.rGamma, gain: adj.rGain, temperature: temperature.r),
                curve(gamma: adj.gGamma, gain: adj.gGain, temperature: temperature.g),
                curve(gamma: adj.bGamma, gain: adj.bGain, temperature: temperature.b))
    }

    // MARK: - Color temperature (Tanner Helland algorithm)

    /// Per-channel gains normalised so 6500 K gives (1, 1, 1).
    private func colorTempFactors(_ sliderValue: Double) -> (r: Double, g: Double, b: Double) {
        guard sliderValue != 0.0 else { return (1.0, 1.0, 1.0) }
        // Positive slider is warmer (lower K).
        let kelvin: Double
        if sliderValue > 0 {
            kelvin = 6500.0 - sliderValue / 100.0 * 4500.0  // 6500 K → 2000 K
        } else {
            kelvin = 6500.0 - sliderValue / 100.0 * 5500.0  // 6500 K → 12000 K
        }
        let (r, g, b) = kelvinToRGB(kelvin)
        let (rN, gN, bN) = kelvinToRGB(6500.0)
        return (
            rN > 0 ? r / rN : r,
            gN > 0 ? g / gN : g,
            bN > 0 ? b / bN : b
        )
    }

    private func kelvinToRGB(_ kelvin: Double) -> (Double, Double, Double) {
        let temp = max(1000.0, min(40000.0, kelvin)) / 100.0

        let r: Double
        if temp <= 66 {
            r = 1.0
        } else {
            r = max(0, min(1, 1.292936186 * pow(temp - 60, -0.1332047592)))
        }

        let g: Double
        if temp <= 66 {
            g = max(0, min(1, 0.390081579 * log(temp) - 0.631841444))
        } else {
            g = max(0, min(1, 1.129890861 * pow(temp - 60, -0.0755148492)))
        }

        let b: Double
        if temp >= 66 {
            b = 1.0
        } else if temp <= 19 {
            b = 0.0
        } else {
            b = max(0, min(1, 0.543206789 * log(temp - 10) - 1.196254089))
        }

        return (r, g, b)
    }
}
