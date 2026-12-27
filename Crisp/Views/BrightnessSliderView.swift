import SwiftUI

/// Sun step icon flanking a slider: steps once on click and keeps stepping while held, like a hardware key.
struct BrightnessStepButton: View {
    let systemName: String
    let action: () -> Void

    var body: some View {
        // A Button, not a raw DragGesture: the panel's ScrollView steals a
        // DragGesture, so onEnded never fires and "pressed" sticks on.
        // ButtonStyle.isPressed always resets on release instead.
        Button(action: {}) {
            Image(systemName: systemName)
                .font(.system(size: 15))
                // Widest glyph (speaker.wave.3.fill, 24pt), so stacked brightness and volume tracks line up.
                .frame(width: 24)
        }
        .buttonStyle(HoldRepeatButtonStyle(action: action))
        .accessibilityHidden(true)
    }
}

/// Lights the glyph only while held and repeats the step (initial delay, then steady).
private struct HoldRepeatButtonStyle: ButtonStyle {
    let action: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        HoldRepeatLabel(configuration: configuration, action: action)
    }

    private struct HoldRepeatLabel: View {
        let configuration: ButtonStyleConfiguration
        let action: () -> Void
        @State private var repeatTask: Task<Void, Never>? = nil

        var body: some View {
            configuration.label
                .foregroundColor(configuration.isPressed ? .primary : .secondary)
                .contentShape(Rectangle())
                .onChange(of: configuration.isPressed) { _, pressed in
                    if pressed {
                        action()
                        repeatTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            while !Task.isCancelled {
                                action()
                                try? await Task.sleep(nanoseconds: 150_000_000)
                            }
                        }
                    } else {
                        repeatTask?.cancel()
                        repeatTask = nil
                    }
                }
                // The panel can close while the button is held, and then no release comes.
                .onDisappear {
                    repeatTask?.cancel()
                    repeatTask = nil
                }
        }
    }
}

/// One click on a sun button.
private let brightnessStep = 10.0

/// Observes one display's level so a slider follows the real per-frame fade. Zero-sized.
struct LevelProbe: View {
    @ObservedObject var display: DisplayInfo
    let level: KeyPath<DisplayInfo, Double>
    let onChange: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: display[keyPath: level]) { _, _ in onChange() }
    }
}

struct BrightnessSliderView: View {
    @ObservedObject var display: DisplayInfo
    /// Advanced Settings: never the mode row, not even with the debug switch.
    var inForm = false
    @State private var localBrightness: Double = 50
    @State private var press = SliderPress()
    @State private var ddcStatus: Bool? = nil  // nil=unknown, true=DDC, false=Software
    /// The monitor had hardware control and stopped answering (BrightnessControlRoute.Row.lostHardware).
    @State private var lostHardware = false

    /// Debug switch: `defaults write com.crisp.app crisp.showBrightnessControlMode -bool true` (relaunch)
    /// shows the mode row on every slider. No Settings row on purpose.
    static let showControlMode = UserDefaults.standard.bool(forKey: "crisp.showBrightnessControlMode")

    var body: some View {
        VStack(spacing: 2) {
            if !inForm, Self.showControlMode { modeRow }

            HStack(spacing: 8) {
                BrightnessStepButton(systemName: "sun.min.fill") { step(-brightnessStep) }

                Slider(value: $localBrightness, in: 0...display.maxBrightness) { editing in
                    if editing {
                        press.began()
                    } else if press.ended() {
                        // A click glides to the target instead of jumping, like keys and presets.
                        // Measured: see docs/ui-notes.md (BrightnessSliderView: click-glide fade)
                        BrightnessService.shared.setBrightnessSmooth(localBrightness, for: display, duration: 0.2)
                        Task { @MainActor in
                            try? await Task.sleep(for: SliderPress.glideLimit)
                            press.glideEnded()
                            updateDDCStatus()
                        }
                    } else {
                        BrightnessService.shared.setBrightness(localBrightness, for: display)
                        updateDDCStatus()
                    }
                }
                .modifier(BoostTintModifier(progress: localBrightness > 100.5 ? 1 : 0))
                .animation(.easeInOut(duration: 0.3), value: localBrightness > 100.5)
                .overlay {
                    if display.maxBrightness > 100 {
                        GeometryReader { geo in
                            // Notch at 100%: the track to its right is Extra Brightness.
                            // ponytail: inset is eyeballed for .small; retune if it
                            // drifts off the thumb center at 100.
                            let inset: CGFloat = 10
                            let usable = geo.size.width - inset * 2
                            let x = inset + usable * 100.0 / display.maxBrightness
                            RoundedRectangle(cornerRadius: 0.75)
                                .fill(Color.secondary.opacity(0.55))
                                .frame(width: 1.5, height: 8)
                                .position(x: x, y: geo.size.height / 2)
                        }
                        .allowsHitTesting(false)
                    }
                }
                // Matches Control Center's slider size per OS version.
                // Measured: see docs/ui-notes.md (BrightnessSliderView: control size by OS)
                .controlSize(SystemLook.isMacOS27OrLater ? .regular : .small)
                .accessibilityLabel("Display brightness")
                .accessibilityValue("\(Int(localBrightness))%")
                .onChange(of: localBrightness) { _, newValue in
                    if press.changed() { BrightnessService.shared.setBrightness(newValue, for: display) }
                }

                BrightnessStepButton(systemName: "sun.max.fill") { step(brightnessStep) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)

            // In the panel only: Advanced Settings has the Brightness Control row right below.
            if lostHardware, !inForm {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The monitor stopped answering. Brightness is dimmed in software.")
                        .font(.caption)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Try Hardware Again") {
                        BrightnessService.shared.setBrightnessControl(.hardware, for: display)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundColor(.accentColor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.bottom, 2)
            }
        }
        .task(id: display.displayID) {
            localBrightness = display.brightness
            updateDDCStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: BrightnessService.routeChanged)) { _ in
            updateDDCStatus()
        }
        .onChange(of: display.brightness) { _, newValue in
            // External change (fade, keys, another app): NSSlider doesn't interpolate, so track every fade
            // step with a low threshold.
            if press.follows(newValue, thumb: localBrightness), abs(newValue - localBrightness) >= 0.1 {
                localBrightness = newValue
            }
        }
    }

    private var modeRow: some View {
        HStack(spacing: 4) {
            Spacer()
            if display.hasNativeBrightness {
                Circle()
                    .fill(Color.blue)
                    .frame(width: 5, height: 5)
                    .accessibilityHidden(true)
                Text("System")
                    .font(.caption2)
                    .foregroundColor(.blue)
            } else if let status = ddcStatus {
                Circle()
                    .fill(status ? Color.green : Color.orange)
                    .frame(width: 5, height: 5)
                    .accessibilityHidden(true)
                Text(status ? "DDC" : "Software")
                    .font(.caption2)
                    .foregroundColor(status ? .green : .orange)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .accessibilityLabel(
            display.hasNativeBrightness
                ? "Brightness control mode: System"
                : (ddcStatus == true
                    ? "Brightness control mode: DDC hardware"
                    : "Brightness control mode: Software emulation")
        )
    }

    /// Animates the tint accent -> boost yellow past 100: .tint doesn't interpolate, so progress is the
    /// animatable data.
    private struct BoostTintModifier: ViewModifier, Animatable {
        var progress: Double
        // ViewModifier's body is main-actor but Animatable's data is read off it, so this accessor says so
        // itself.
        nonisolated var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }
        func body(content: Content) -> some View {
            content.tint(boostTint)
        }

        private var boostTint: Color {
            guard progress > 0 else { return .accentColor }
            let fraction = min(1.0, progress)
            if #available(macOS 15.0, *) {
                return Color.accentColor.mix(with: .yellow, by: fraction)
            }
            // macOS 14 has no Color.mix (15+); AppKit's blend uses a slightly different space, invisible
            // across a tint ramp.
            return Color(nsColor: NSColor.controlAccentColor
                .blended(withFraction: fraction, of: .systemYellow) ?? .controlAccentColor)
        }
    }

    private func updateDDCStatus() {
        let row = BrightnessService.shared.brightnessControlRow(for: display)
        if row.lostHardware != lostHardware { withAnimation(.panelResize) { lostHardware = row.lostHardware } }
        // Software by choice or in HDR: writes still ack, so the latch alone would say "DDC" while brightness
        // goes through gamma.
        if row.shown == .software {
            ddcStatus = .some(false)
            return
        }
        ddcStatus = BrightnessService.shared.isDDCAvailable(for: display.displayID)
    }

    private func step(_ delta: Double) {
        let target = max(0, min(display.maxBrightness, display.brightness + delta))
        // The fade updates display.brightness per frame; localBrightness follows through the onChange sync.
        BrightnessService.shared.setBrightnessSmooth(target, for: display)
    }
}

struct CombinedHeaderBlock: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionDivider()
            // Matches DisplayRowView's bold title; 14pt inset like the display titles, sliders below use
            // 12pt.
            Text("Combined")
                .fontWeight(.semibold)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 2)
        }
    }
}

struct CombinedBrightnessView: View {
    let displays: [DisplayInfo]
    @ObservedObject private var settings = SettingsService.shared
    @State private var combinedBrightness: Double = 50
    @State private var press = SliderPress()

    private var averageBrightness: Double {
        BrightnessService.shared.combinedControlValue(for: displays)
    }

    private func applySmooth(_ combined: Double, to targets: [DisplayInfo]) {
        let nits = BrightnessService.shared.combinedReferenceNits(for: displays)
        for display in targets {
            BrightnessService.shared.applyCombinedSmooth(combined, to: display, referenceMaxNits: nits)
        }
    }

    /// One display after the other: the built-in's level is read back before the next one is set.
    private func applyNow(_ combined: Double) async {
        let nits = BrightnessService.shared.combinedReferenceNits(for: displays)
        for display in displays {
            await BrightnessService.shared.applyCombinedImmediate(combined, to: display, referenceMaxNits: nits)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                BrightnessStepButton(systemName: "sun.min.fill") { stepAll(-brightnessStep) }

                Slider(value: $combinedBrightness, in: 0...100) { editing in
                    if editing {
                        press.began()
                    } else if press.ended() {
                        applySmooth(combinedBrightness, to: displays)
                        Task { @MainActor in
                            try? await Task.sleep(for: SliderPress.glideLimit)
                            press.glideEnded()
                        }
                    } else {
                        Task { await applyNow(combinedBrightness) }
                    }
                }
                .tint(Color.accentColor)
                .controlSize(SystemLook.isMacOS27OrLater ? .regular : .small)
                .accessibilityLabel("Combined brightness")
                .accessibilityValue("\(Int(combinedBrightness))%")
                .onChange(of: combinedBrightness) { _, newValue in
                    if press.changed() { Task { await applyNow(newValue) } }
                }

                BrightnessStepButton(systemName: "sun.max.fill") { stepAll(brightnessStep) }
            }
            .padding(.horizontal, 12)
        }
        .padding(.bottom, 4)
        .background {
            // Mirrors the displays' real brightness so the handle glides in sync; skipped while dragging.
            ForEach(displays) { display in
                LevelProbe(display: display, level: \.brightness) {
                    let average = averageBrightness
                    if press.follows(average, thumb: combinedBrightness) { combinedBrightness = average }
                }
            }
        }
        .onChange(of: settings.matchBrightnessByLuminance) { _, _ in
            if !press.isDragging { combinedBrightness = averageBrightness }
        }
        .onChange(of: settings.combinedBuiltinBrightnessFactor) { _, _ in
            guard !press.isDragging else { return }
            combinedBrightness = averageBrightness
            applySmooth(combinedBrightness, to: displays.filter(\.isBuiltin))
        }
        .onAppear {
            combinedBrightness = averageBrightness
        }
        .onReceive(NotificationCenter.default.publisher(for: BrightnessService.routeChanged)) { _ in
            // A fallback latch, HDR, or a Brightness Control click changes the readback curve without moving
            // any brightness, so the probe sync would keep the old handle position.
            if !press.isDragging { combinedBrightness = averageBrightness }
        }
    }

    private func stepAll(_ delta: Double) {
        let target = max(0, min(100, combinedBrightness + delta))
        // Handle follows the displays via LevelProbe rather than running its own ramp.
        applySmooth(target, to: displays)
    }
}
