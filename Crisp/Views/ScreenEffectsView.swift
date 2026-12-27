import SwiftUI

/// Night Shift / True Tone quick toggles (via CoreBrightnessService), modeled on the macOS 26 system displays
/// panel row.
struct ScreenEffectsView: View {
    @ObservedObject private var effects = CoreBrightnessService.shared

    var body: some View {
        HStack(spacing: 0) {
            if effects.darkModeAvailable {
                EffectCircleButton(
                    glyph: .darkMode,
                    label: "Dark Mode",
                    isOn: effects.darkModeEnabled
                ) {
                    effects.setDarkMode(!effects.darkModeEnabled)
                }
                .frame(maxWidth: .infinity)
            }
            if effects.nightShiftAvailable {
                EffectCircleButton(
                    glyph: .nightShift,
                    label: "Night Shift",
                    isOn: effects.nightShiftEnabled,
                    onFill: .orange,
                    onIcon: .white
                ) {
                    effects.setNightShift(!effects.nightShiftEnabled)
                }
                .frame(maxWidth: .infinity)
            }
            if effects.trueToneAvailable {
                EffectCircleButton(
                    glyph: .trueTone,
                    label: "True Tone",
                    isOn: effects.trueToneEnabled,
                    onFill: .blue,
                    onIcon: .white
                ) {
                    effects.setTrueTone(!effects.trueToneEnabled)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// No press feedback: the dark mode crossfade snapshot freezes anything else mid-flight (a stuck button), and
/// transaction tampering would strip the panel's layout spring.
private struct InstantPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// Circular toggle like the system panel: off is a translucent dark circle, on is the effect's tint.
private struct EffectCircleButton: View {
    let glyph: EffectGlyph
    let label: LocalizedStringResource
    let isOn: Bool
    var onFill: Color = .white
    var onIcon: Color = .black
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(isOn ? AnyShapeStyle(onFill) : AnyShapeStyle(Color.primary.opacity(0.12)))
                        .frame(width: 36, height: 36)
                    EffectGlyphView(glyph: glyph, color: isOn ? onIcon : .primary.opacity(0.85))
                }
                VStack(spacing: 1) {
                    Text(label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.primary)
                    Text(isOn ? "On" : "Off")
                        .font(.system(size: 11))
                        .foregroundColor(.secondaryReadable)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(InstantPressStyle())
        .accessibilityLabel(isOn ? "\(String(localized: label)), on" : "\(String(localized: label)), off")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Effect glyphs
// Dark Mode uses the public `circle.lefthalf.filled`; Night Shift and True Tone have no public symbol, so
// they are hand-drawn originals.

enum EffectGlyph { case darkMode, nightShift, trueTone }

private struct EffectGlyphView: View {
    let glyph: EffectGlyph
    let color: Color

    var body: some View {
        switch glyph {
        case .darkMode:
            Image(systemName: "circle.lefthalf.filled")
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(color)
        case .nightShift:
            ZStack { SunRaysGlyph(color: color); CrescentGlyph(color: color) }
                .frame(width: 18, height: 18)
        case .trueTone:
            ZStack { SunRaysGlyph(color: color); StripedDiscGlyph(color: color) }
                .frame(width: 18, height: 18)
        }
    }
}

/// Eight short rounded rays, the base of the Night Shift and True Tone glyphs.
private struct SunRaysGlyph: View {
    let color: Color
    var body: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { i in
                Capsule(style: .continuous)
                    .fill(color)
                    .frame(width: 1.6, height: 3)
                    .offset(y: -6.9)
                    .rotationEffect(.degrees(Double(i) * 45))
            }
        }
        .frame(width: 18, height: 18)
    }
}

private struct CrescentGlyph: View {
    let color: Color
    var body: some View {
        CutDisc(color: color) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
                .offset(x: 2.3, y: -0.7)
        }
    }
}

private struct StripedDiscGlyph: View {
    let color: Color
    var body: some View {
        CutDisc(color: color) {
            VStack(spacing: 0.9) {
                ForEach(0..<3, id: \.self) { _ in
                    Rectangle().fill(color).frame(width: 7.5, height: 0.8)
                }
            }
        }
    }
}

/// A disc with `cut` taken out of it.
private struct CutDisc<Cut: View>: View {
    let color: Color
    @ViewBuilder let cut: Cut
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7.5, height: 7.5)
            .overlay(cut.blendMode(.destinationOut))
            .compositingGroup()
    }
}
