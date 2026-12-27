import SwiftUI
import AppKit

/// Per-display HDR toggle for HDR-capable externals only (see BrightnessBoostService.isEligibleForHDRToggle);
/// the built-in never shows it, as in System Settings.
struct HDRToggleView: View {
    @ObservedObject var display: DisplayInfo
    @ObservedObject private var abilities = DisplayAbilities.shared
    @State private var isOn: Bool = false
    /// A user HDR request not yet settled by setHDRPreference. Resyncs skip while it's in flight so a
    /// reconfiguration can't overwrite it with stale state.
    @State private var requestInFlight = false

    var body: some View {
        if BrightnessBoostService.shared.isEligibleForHDRToggle(display) {
            SettingSwitchRow(icon: "tv.fill", color: .purple, label: "HDR",
                             isOn: Binding(get: { isOn }, set: request))
            .onAppear { resyncFromLiveState() }
            // HDR can change outside Crisp (System Settings, auto-boost teardown) while the panel is open;
            // every flip fires a reconfiguration, so re-read.
            .onScreensSettled(perform: resyncFromLiveState)
        }
    }

    private func request(_ newValue: Bool) {
        isOn = newValue
        guard newValue != BrightnessBoostService.shared.isHDREnabled(for: display) else { return }
        requestInFlight = true
        Task { @MainActor in
            _ = await BrightnessBoostService.shared.setHDRPreference(newValue, for: display)
            // Read back the live state rather than trust newValue: confirms success and quietly reverts on
            // failure.
            isOn = BrightnessBoostService.shared.isHDREnabled(for: display)
            requestInFlight = false
        }
    }

    private func resyncFromLiveState() {
        guard !requestInFlight else { return }
        isOn = BrightnessBoostService.shared.isHDREnabled(for: display)
    }
}
