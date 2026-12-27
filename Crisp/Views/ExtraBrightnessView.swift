import SwiftUI
import AppKit

/// Per-display toggle that unlocks the slider past 100% through the EDR overlay, only where boost is possible
/// (built-in XDR, HDR externals). On an external in SDR, enabling also switches it to HDR.
struct ExtraBrightnessView: View {
    @ObservedObject var display: DisplayInfo
    @ObservedObject private var abilities = DisplayAbilities.shared
    @State private var isOn: Bool = false

    var body: some View {
        if BrightnessBoostService.shared.isEligible(display) {
            SettingSwitchRow(icon: "sun.max.fill", color: .yellow,
                             label: "Extra Brightness", isOn: Binding(get: { isOn }, set: request))
            .onAppear { isOn = BrightnessBoostService.shared.isEnabled(for: display) }
            // The service can silently disable boost (BrightnessBoostService, lost headroom); re-read on every
            // panel open.
            .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in
                isOn = BrightnessBoostService.shared.isEnabled(for: display)
            }
            // Catches the same auto-disable while the panel stays open, once maxBrightness collapses to 100.
            .onReceive(display.levels.$maxBrightness) { newValue in
                guard isOn, newValue <= 100.5, !BrightnessBoostService.shared.isEnabled(for: display) else { return }
                isOn = false
            }
        }
    }

    private func request(_ newValue: Bool) {
        isOn = newValue
        Task { @MainActor in
            if !(await BrightnessBoostService.shared.setEnabled(newValue, for: display)) { isOn = false }
        }
    }
}
