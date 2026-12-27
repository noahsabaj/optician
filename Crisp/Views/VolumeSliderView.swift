import SwiftUI

/// Speaker volume for externals with DDC volume (VCP 0x62), shown once the probe confirmed support (#23): of
/// one monitor, or of several at their average. Writes go through VolumeService's coalesced writer so drags
/// don't flood the I2C bus brightness shares. No click-glide: audio has no reason to fade.
struct VolumeSliderView: View {
    /// `speakers` filters on each use, since a volume probe can answer after the panel opens.
    let displays: [DisplayInfo]
    let label: LocalizedStringKey
    @State private var localVolume: Double = 0
    @State private var isDragging: Bool = false

    private var speakers: [DisplayInfo] { displays.filter(\.volumeSupported) }

    private var averageVolume: Double {
        let speakers = speakers
        guard !speakers.isEmpty else { return 0 }
        return speakers.map(\.volume).reduce(0, +) / Double(speakers.count)
    }

    var body: some View {
        HStack(spacing: 8) {
            BrightnessStepButton(systemName: "speaker.fill") { step(-BrightnessKeySteps.step) }

            Slider(value: $localVolume, in: 0...100) { editing in
                isDragging = editing
                if !editing { setAll(localVolume) }
            }
            // Same size as the brightness slider above it (docs/ui-notes.md).
            .controlSize(SystemLook.isMacOS27OrLater ? .regular : .small)
            .accessibilityLabel(label)
            .accessibilityValue("\(Int(localVolume))%")
            .onChange(of: localVolume) { _, newValue in
                guard isDragging else { return }
                setAll(newValue)
            }

            BrightnessStepButton(systemName: "speaker.wave.3.fill") { step(BrightnessKeySteps.step) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background {
            ForEach(displays) { display in
                LevelProbe(display: display, level: \.volume) {
                    if !isDragging { localVolume = averageVolume }
                }
            }
        }
        .onAppear { localVolume = averageVolume }
    }

    private func step(_ delta: Double) {
        localVolume = max(0, min(100, averageVolume + delta))
        setAll(localVolume)
    }

    private func setAll(_ volume: Double) {
        for display in speakers {
            VolumeService.shared.setVolume(volume, for: display)
        }
    }
}

/// Block holding the combined volume slider, under the Combined title.
struct CombinedVolumeBlock: View {
    let displays: [DisplayInfo]

    /// Volume sliders are on and there is more than one to combine.
    @MainActor
    static func isPossible(_ displays: [DisplayInfo]) -> Bool {
        SettingsService.shared.showVolumeSliders && displays.withVolume.count > 1
    }

    @MainActor
    static func isShown(_ displays: [DisplayInfo]) -> Bool {
        SettingsService.shared.showCombinedVolume && isPossible(displays)
    }

    var body: some View {
        VolumeSliderView(displays: displays.filter { !$0.isBuiltin }, label: "Combined speaker volume")
            .padding(.bottom, 4)
    }
}
