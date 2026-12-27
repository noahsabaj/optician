import Foundation

/// Shared combined-brightness evaluation and application used by both
/// `CombinedBrightnessView` and multi-display `BrightnessKeyService`.
extension BrightnessService {
    @MainActor
    func combinedDisplayState(for display: DisplayInfo, brightness: Double? = nil) -> CombinedBrightnessMath.DisplayState {
        CombinedBrightnessMath.DisplayState(
            isBuiltin: display.isBuiltin,
            brightness: brightness ?? display.brightness,
            maxBrightness: display.maxBrightness,
            nominalMaxNits: display.nominalMaxNits,
            usesGammaCurve: SettingsService.shared.matchBrightnessByLuminance
                && brightnessControlRow(for: display).shown == .software
        )
    }

    @MainActor
    func combinedControlValue(for displays: [DisplayInfo]) -> Double {
        CombinedBrightnessMath.groupControlValue(
            for: displays.map { combinedDisplayState(for: $0) },
            matchByLuminance: SettingsService.shared.matchBrightnessByLuminance
        )
    }

    /// The scale the displays share. Take it once per change: it needs only their nits, so no route is looked up.
    @MainActor
    func combinedReferenceNits(for displays: [DisplayInfo]) -> Double? {
        CombinedBrightnessMath.referenceMaxNits(
            for: displays.map {
                .init(isBuiltin: $0.isBuiltin, brightness: 0, maxBrightness: 100, nominalMaxNits: $0.nominalMaxNits, usesGammaCurve: false)
            },
            matchByLuminance: SettingsService.shared.matchBrightnessByLuminance
        )
    }

    @MainActor
    private func combinedTarget(
        _ combined: Double, for display: DisplayInfo, referenceMaxNits: Double?
    ) -> CombinedBrightnessMath.DisplayTarget {
        let settings = SettingsService.shared
        return CombinedBrightnessMath.groupTarget(
            combined: combined,
            for: combinedDisplayState(for: display),
            referenceMaxNits: referenceMaxNits,
            matchByLuminance: settings.matchBrightnessByLuminance,
            builtinAdjustment: settings.combinedBuiltinBrightnessFactor,
            supportsBuiltinLinear: Self.supportsLinearBrightness
        )
    }

    /// Returns the level for the HUD.
    @MainActor
    @discardableResult
    func applyCombinedSmooth(
        _ combined: Double,
        to display: DisplayInfo,
        referenceMaxNits: Double?,
        onBuiltinSettled: (@MainActor @Sendable (Double) -> Void)? = nil
    ) -> Double {
        switch combinedTarget(combined, for: display, referenceMaxNits: referenceMaxNits) {
        case .builtinLinear(let linear):
            setBuiltinLinearBrightnessSmooth(linear, for: display, onSettled: onBuiltinSettled)
            return CombinedBrightnessMath.estimatedBuiltinPercent(forLinear: linear) / display.maxBrightness * 100.0
        case .brightness(let value):
            setBrightnessSmooth(value, for: display)
            return value / display.maxBrightness * 100.0
        }
    }

    @MainActor
    func applyCombinedImmediate(_ combined: Double, to display: DisplayInfo, referenceMaxNits: Double?) async {
        switch combinedTarget(combined, for: display, referenceMaxNits: referenceMaxNits) {
        case .builtinLinear(let linear):
            await setBuiltinLinearBrightness(linear, for: display)
        case .brightness(let value):
            setBrightness(value, for: display)
        }
    }
}
