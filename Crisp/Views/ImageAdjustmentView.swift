import SwiftUI

/// Expandable section, 11 software gamma/image sliders, mirroring BetterDisplay's Image Adjustment panel.
struct ImageAdjustmentView: View {
    @ObservedObject var display: DisplayInfo
    /// Whether the parent section is expanded. The view stays instantiated when collapsed (a curtain), so the
    /// apply side effect keys off this, not onAppear/onDisappear.
    let isExpanded: Bool

    @State private var adjustment: GammaAdjustment

    // Seed @State at init, not onAppear: mutating it there hitched the section's open animation.
    init(display: DisplayInfo, isExpanded: Bool) {
        _display = ObservedObject(wrappedValue: display)
        self.isExpanded = isExpanded
        _adjustment = State(initialValue: Self.saved(for: display))
    }

    private static func saved(for display: DisplayInfo) -> GammaAdjustment {
        GammaService.shared.loadSavedState(for: display) ?? GammaAdjustment()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {

            // MARK: Global adjustments
            adjustRow(icon: "circle.righthalf.filled", label: "Contrast", value: $adjustment.contrast)
            adjustRow(icon: "sparkle", label: "Gamma", value: $adjustment.gammaVal)
            adjustRow(icon: "bolt.fill", label: "Gain", value: $adjustment.gain)
            adjustRow(icon: "thermometer.medium", label: "Color Temp", value: $adjustment.colorTemperature)
            quantizationRow

            Divider()
                .padding(.horizontal, 12)
                .padding(.vertical, 2)

            // MARK: Per-channel gamma
            adjustRow(icon: "r.circle", label: "Gamma R", value: $adjustment.rGamma, accent: .red)
            adjustRow(icon: "g.circle", label: "Gamma G", value: $adjustment.gGamma, accent: .green)
            adjustRow(icon: "b.circle", label: "Gamma B", value: $adjustment.bGamma, accent: .blue)

            Divider()
                .padding(.horizontal, 12)
                .padding(.vertical, 2)

            // MARK: Per-channel gain
            adjustRow(icon: "r.circle.fill", label: "Gain R", value: $adjustment.rGain, accent: .red)
            adjustRow(icon: "g.circle.fill", label: "Gain G", value: $adjustment.gGain, accent: .green)
            adjustRow(icon: "b.circle.fill", label: "Gain B", value: $adjustment.bGain, accent: .blue)

            Divider()
                .padding(.horizontal, 12)
                .padding(.vertical, 2)

            // MARK: HDR warning
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.yellow)
                    .font(.caption)
                Text("Adjustments may affect HDR content!")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)

            // MARK: Action buttons
            HStack(spacing: 8) {
                actionButton(
                    title: "Invert Colors",
                    systemImage: "circle.lefthalf.filled",
                    isActive: adjustment.isInverted
                ) {
                    adjustment.isInverted.toggle()
                    commitAdjustment()
                }

                actionButton(
                    title: adjustment.isPaused ? "Resume Adjustments" : "Pause Adjustments",
                    systemImage: adjustment.isPaused ? "play.circle" : "pause.circle",
                    isActive: adjustment.isPaused
                ) {
                    adjustment.isPaused.toggle()
                    commitAdjustment()
                }

                actionButton(
                    title: "Reset All",
                    systemImage: "arrow.counterclockwise",
                    isActive: false
                ) {
                    adjustment = GammaAdjustment()
                    commitAdjustment()
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        // initial: the panel builds this view only when it first opens, already expanded.
        .onChange(of: isExpanded, initial: true) { _, expanded in
            if expanded && !adjustment.isNeutral { GammaService.shared.apply(adjustment, for: display.displayID) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .crispGammaAdjustmentDidChange)) { note in
            // Also after a change made here: Pause on a neutral adjustment saves nothing and so switches itself back off.
            if note.object as? String == display.displayUUID { adjustment = Self.saved(for: display) }
        }
    }

    // MARK: - Slider row builder

    private func adjustRow(
        icon: String,
        label: LocalizedStringKey,
        value: Binding<Double>,
        accent: Color = .blue
    ) -> some View {
        AdjustRow(icon: icon, label: label, value: value, accent: accent, commitAction: commitAdjustment)
    }

    // MARK: - Quantization row

    private var quantizationRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "chart.bar.fill")
                .foregroundColor(.blue)
                .frame(width: 18)
                .font(.caption)
                .accessibilityHidden(true)

            Text("Quantization")
                .font(.caption)
                .frame(width: 72, alignment: .leading)

            // Round in the binding, not via `step:`, which would draw tick marks.
            Slider(value: Binding(get: { Double(adjustment.quantizationLevels) },
                                  set: { adjustment.quantizationLevels = Int($0.rounded()) }),
                   in: 2...256) { _ in
                commitAdjustment()
            }
            .accessibilityLabel("Quantization")

            Text(adjustment.quantizationLevels >= 255 ? "∞" : "\(adjustment.quantizationLevels)")
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 38, alignment: .trailing)
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
    }

    // MARK: - Action button builder

    private func actionButton(
        title: LocalizedStringKey,
        systemImage: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.caption)
                Text(title)
                    .font(.caption)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isActive ? Color.blue.opacity(0.15) : Color.secondary.opacity(0.08))
            .foregroundColor(isActive ? .blue : .primary)
            .cornerRadius(5)
        }
        .buttonStyle(.plain)
    }

    private func commitAdjustment() {
        GammaService.shared.set(adjustment, for: display)
    }
}

private struct AdjustRow: View {
    let icon: String
    let label: LocalizedStringKey
    @Binding var value: Double
    let accent: Color
    let commitAction: () -> Void

    @State private var highlighted: Bool = false

    private func percentLabel(_ v: Double) -> String {
        let sign = v > 0 ? "+" : ""
        return "\(sign)\(Int(v))%"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundColor(accent)
                .frame(width: 18)
                .font(.caption)
                .accessibilityHidden(true)

            Text(label)
                .font(.caption)
                .frame(width: 72, alignment: .leading)

            Slider(value: $value, in: -100...100) { editing in
                if !editing {
                    commitAction()
                    withAnimation(.easeOut(duration: 0.3)) { highlighted = true }
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        withAnimation(.easeOut(duration: 0.3)) { highlighted = false }
                    }
                }
            }
            .tint(accent)
            .accessibilityLabel(label)
            .accessibilityValue(percentLabel(value))

            Text(percentLabel(value))
                .font(.caption)
                .foregroundColor(highlighted ? accent : .secondary)
                .frame(width: 38, alignment: .trailing)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
    }
}
