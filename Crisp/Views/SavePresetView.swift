import SwiftUI
import CoreGraphics

// MARK: - SavePresetView

/// Lets users save the current display state as a named preset: a "New Preset" row that expands into a
/// bounded card with Cancel / Save.
struct SavePresetView: View {
    @Binding var isShowingForm: Bool
    @State private var isHovered = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Fades row/card on the panel spring so nothing ghosts through glass mid-reveal.
            if isShowingForm {
                SavePresetForm(
                    onClose: { withAnimation(.panelResize) { isShowingForm = false } },
                    nameFocused: $nameFocused
                )
            } else {
                Button(action: {
                    // Focus via the reveal's completion handler, not a timer.
                    withAnimation(.panelResize) {
                        isShowingForm = true
                    } completion: {
                        nameFocused = true
                    }
                }) {
                    HStack {
                        MenuItemIcon(systemName: "plus", color: .blue, glyphSize: 14)
                        Text("New Preset")
                            .font(.body)
                        Spacer()
                    }
                    // Padding inside the label so the tappable area matches the hover highlight.
                    .panelRowInset()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .menuRowHover(isHovered)
                .onHover { isHovered = $0 }
                .transition(.opacity)
            }
        }
    }
}

// MARK: - SavePresetForm

/// Bounded card for naming and saving the display state. Icon and color sit behind the icon button.
struct SavePresetForm: View {
    /// nil = new preset (captures current state on save); non-nil = editing one.
    var editing: DisplayPreset? = nil
    let onClose: () -> Void

    @State private var presetName: String
    @State private var selectedIcon: String
    @State private var selectedColor: String
    @State private var captures: Set<PresetCapture>
    /// Edit mode only: when on, Save re-captures current values.
    @State private var recaptureValues: Bool = false
    /// Global shortcut (#61), held until Save like name and icon; also works in the New Preset form.
    @State private var recordedShortcut: KeyboardShortcut?
    @State private var showIdentityPicker: Bool = false
    /// Owned by the parent so it can focus via the reveal's completion handler; focusing mid-reveal janks it.
    @FocusState.Binding var nameFocused: Bool

    init(editing: DisplayPreset? = nil,
         onClose: @escaping () -> Void,
         nameFocused: FocusState<Bool>.Binding) {
        self.editing = editing
        self.onClose = onClose
        self._nameFocused = nameFocused
        _presetName = State(initialValue: editing?.name ?? "")
        _selectedIcon = State(initialValue: editing?.icon ?? "display")
        _selectedColor = State(initialValue: editing.map { $0.colorName ?? DisplayPreset.defaultColorName } ?? "blue")
        _captures = State(initialValue: editing?.captures ?? Self.newPresetCaptures)
        _recordedShortcut = State(initialValue: editing?.shortcut)
    }

    /// The usual three, plus image adjustment and connection when there is something to capture.
    private static var newPresetCaptures: Set<PresetCapture> {
        var captures: Set<PresetCapture> = [.resolution, .brightness, .arrangement]
        if PresetService.shared.anyImageAdjustment { captures.insert(.imageAdjustment) }
        if !PhysicalDisplayToggleService.shared.disconnected.isEmpty || !VirtualDisplayService.shared.inactiveConfigs.isEmpty {
            captures.insert(.connection)
        }
        return captures
    }

    /// A stored value shown inline, for a single display only; with several, specifics live in the arrangement
    /// balloon.
    private func storedValue(_ label: (DisplayPresetEntry) -> String?) -> String? {
        let labels = editing?.displays.compactMap(label) ?? []
        return labels.count == 1 ? labels[0] : nil
    }

    private var connectionDetail: String? {
        guard let editing else { return nil }
        let names = editing.displays.filter { $0.connected == false }.compactMap { entry in
            DisplayManagerAccessor.shared.displays.first { $0.displayUUID == entry.displayUUID }?.name
                ?? PhysicalDisplayToggleService.shared.disconnected.first { $0.uuid == entry.displayUUID }?.name
                ?? VirtualDisplayService.shared.configs.first { entry.matchesDisplay(uuid: $0.displayUUID) }?.name
        }
        guard !names.isEmpty else { return String(localized: "All displays on") }
        return String(localized: "\(names.formatted(.list(type: .and))) off")
    }

    private var selectedSwatch: Color { DisplayPreset.color(named: selectedColor) }

    private let iconOptions: [(symbol: String, label: LocalizedStringResource)] = [
        ("display", "Display"),
        ("sparkles.rectangle.stack", "HiDPI"),
        ("rectangle.on.rectangle", "Mirror"),
        ("moon.fill", "Night"),
        ("sun.max.fill", "Day"),
        ("gamecontroller.fill", "Gaming"),
        ("person.fill", "Personal"),
        ("briefcase.fill", "Work")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                PresetIconButton(symbol: selectedIcon, color: selectedSwatch, isOpen: showIdentityPicker) {
                    withAnimation(.panelResize) { showIdentityPicker.toggle() }
                }
                // Explicit placeholder: macOS drops a plain field's own once focused.
                ZStack(alignment: .leading) {
                    if presetName.isEmpty {
                        Text("Preset name")
                            .font(.body)
                            .foregroundColor(.secondary)
                            .allowsHitTesting(false)
                    }
                    TextField("", text: $presetName)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .focused($nameFocused)
                        .onSubmit(save)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(nameFocused ? 0.10 : 0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(nameFocused ? 0.85 : 0), lineWidth: 2)
                )
                .animation(.easeOut(duration: 0.12), value: nameFocused)
            }

            if showIdentityPicker {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Icon")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        // Plain HStack, not LazyVGrid: lazy containers reposition items mid-flight during
                        // animated panel resizes.
                        // Measured: see docs/ui-notes.md (SavePresetView: icon grid width)
                        HStack(spacing: 3) {
                            ForEach(iconOptions, id: \.symbol) { option in
                                IconOptionButton(
                                    symbol: option.symbol,
                                    label: option.label,
                                    isSelected: selectedIcon == option.symbol,
                                    tint: selectedSwatch
                                ) {
                                    selectedIcon = option.symbol
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Color")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        HStack(spacing: 7) {
                            ForEach(DisplayPreset.colorOptions, id: \.name) { option in
                                Button {
                                    selectedColor = option.name
                                } label: {
                                    Circle()
                                        .fill(option.color)
                                        .frame(width: 16, height: 16)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(.white.opacity(selectedColor == option.name ? 0.9 : 0), lineWidth: 2)
                                        )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(String(localized: option.label)) color")
                                .accessibilityAddTraits(selectedColor == option.name ? [.isSelected] : [])
                            }
                        }
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black.opacity(0.18))
                )
                .transition(.opacity)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Captures")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                capture(.resolution, "Resolution", icon: "rectangle.on.rectangle", color: .blue,
                        detail: storedValue(\.resolutionLabel))
                capture(.brightness, "Brightness", icon: "sun.max.fill", color: .orange, detail: storedValue(\.brightnessLabel))
                capture(.arrangement, "Arrangement", icon: "display.2", color: .indigo)
                if captures.contains(.arrangement), let editing, editing.includes(.arrangement) {
                    PresetArrangementThumbnail(preset: editing,
                                               includeResolution: captures.contains(.resolution),
                                               includeBrightness: captures.contains(.brightness))
                        .frame(height: 72)
                        .padding(.top, 18) // headroom for the hover name callout
                        .padding(.leading, 34)
                        .padding(.trailing, 4)
                }
                capture(.connection, "Connection", icon: "power", color: .green, detail: connectionDetail)
                capture(.imageAdjustment, "Image Adjustment", icon: "slider.horizontal.3", color: .teal)
                capture(.color, "Color Profile", icon: "paintpalette.fill", color: .pink)
                if editing?.includes(.hdr) == true || PresetService.shared.anyHDRDisplay {
                    capture(.hdr, "HDR", icon: "tv.fill", color: .purple)
                }
                if editing?.includes(.nightShift) == true || CoreBrightnessService.shared.nightShiftAvailable {
                    capture(.nightShift, "Night Shift", icon: "moon.fill", color: .orange,
                            detail: editing?.nightShift.map { $0 ? String(localized: "On") : String(localized: "Off") })
                }
            }

            ShortcutRecorderRow(label: "Shortcut", shortcut: $recordedShortcut)
                .padding(.horizontal, -12)  // recorder row pads itself; cancel the form's inset

            // Edit mode only; new presets always capture fresh values.
            if editing != nil {
                Toggle(isOn: $recaptureValues) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Update to current values")
                            .font(.callout)
                        Text("Replace the stored values above with this display's current settings")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityElement(children: .combine)
                .tint(.accentColor)
            }

            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") {
                    NotificationCenter.default.post(name: .crispStopShortcutRecording, object: nil)
                    onClose()
                }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .disabled(captures.isEmpty || presetName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                )
        )
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 8)
        .transition(.opacity)
    }

    /// One switch under "Captures", with the stored value while it is on (e.g. "1512×982 HiDPI", "72%").
    private func capture(_ capture: PresetCapture, _ title: LocalizedStringKey, icon: String, color: Color,
                         detail: String? = nil) -> some View {
        PanelSwitch(title, icon: icon, color: color, isOn: $captures.contains(capture)) {
            if captures.contains(capture), let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func save() {
        let name = presetName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !captures.isEmpty else { return }

        // Stop recording first: commitShortcut re-syncs hotkeys, a no-op while suspended.
        NotificationCenter.default.post(name: .crispStopShortcutRecording, object: nil)

        if let editing {
            PresetService.shared.editPreset(
                id: editing.id, name: name, icon: selectedIcon, colorName: selectedColor, captures: captures)
            if recaptureValues {
                PresetService.shared.updatePreset(id: editing.id)
            }
            PresetService.shared.commitShortcut(recordedShortcut, forPresetID: editing.id)
        } else {
            var preset = PresetService.shared.captureCurrentState(name: name, icon: selectedIcon, captures: captures)
            preset.colorName = selectedColor
            PresetService.shared.addPreset(preset)
            PresetService.shared.commitShortcut(recordedShortcut, forPresetID: preset.id)
        }

        onClose()
    }
}

// MARK: - PresetIconButton

/// The preset's icon in its color; tapping expands the icon + color picker (chevron badge marks the
/// disclosure).
struct PresetIconButton: View {
    let symbol: String
    let color: Color
    let isOpen: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 34, height: 34)
                .background(Circle().fill(color))
                .overlay(
                    Circle()
                        .strokeBorder(Color.accentColor.opacity(isOpen ? 0.9 : (isHovered ? 0.3 : 0)), lineWidth: 2)
                )
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 13, height: 13)
                        .background(Circle().fill(Color(white: 0.16)))
                        .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                        .offset(x: 1, y: 1)
                }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Icon & color")
        .accessibilityLabel("Choose icon and color")
    }
}

// MARK: - IconOptionButton

struct IconOptionButton: View {
    let symbol: String
    let label: LocalizedStringResource
    let isSelected: Bool
    let tint: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundColor(isSelected ? .white : (isHovered ? .primary : .secondary))
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isSelected ? tint : (isHovered ? Color.primary.opacity(0.08) : Color.clear))
                )
                // Without this, hover fires only over the glyph strokes.
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

// MARK: - PresetArrangementThumbnail

/// Schematic of a preset's saved arrangement; a legible stand-in for raw x/y coordinates.
struct PresetArrangementThumbnail: View {
    let preset: DisplayPreset
    var includeResolution: Bool = true
    var includeBrightness: Bool = true
    @EnvironmentObject private var displayManager: DisplayManager
    @State private var hoveredID: Int?

    var body: some View {
        GeometryReader { geo in
            let items = layout(in: geo.size)
            ZStack(alignment: .topLeading) {
                ForEach(items) { item in
                    thumbnail(for: item.display)
                        .frame(width: item.rect.width, height: item.rect.height)
                        .contentShape(Rectangle())
                        .onThumbnailHover(item.id, in: $hoveredID)
                        .overlay(alignment: .top) {
                            if hoveredID == item.id, let display = item.display {
                                DisplayNameBadge(name: display.name, detail: detail(for: display))
                                    .transition(.scale(scale: 0.85, anchor: .bottom).combined(with: .opacity))
                            }
                        }
                        .offset(x: item.rect.minX, y: item.rect.minY)
                        .zIndex(hoveredID == item.id ? 2 : 0)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.18))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
        )
    }

    @ViewBuilder
    private func thumbnail(for display: DisplayInfo?) -> some View {
        if let display {
            DisplayThumbnailView(display: display, isDragged: false)
        } else {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.primary.opacity(0.12))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.4), lineWidth: 1))
        }
    }

    private func detail(for display: DisplayInfo) -> String? {
        guard let e = preset.displays.first(where: { $0.matchesDisplay(uuid: display.presetUUID) }) else { return nil }
        let parts = [includeResolution ? e.resolutionLabel : nil, includeBrightness ? e.brightnessLabel : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private struct Placed: Identifiable {
        let id: Int
        let rect: CGRect
        let display: DisplayInfo?
    }

    private func layout(in size: CGSize) -> [Placed] {
        let raw: [(screen: CGRect, display: DisplayInfo?)] = preset.displays.compactMap { e in
            guard let x = e.arrangementX, let y = e.arrangementY else { return nil }
            let live = displayManager.displays.first { e.matchesDisplay(uuid: $0.presetUUID) }
            let sz = live.map { CGDisplayBounds($0.displayID).size } ?? pointSize(e)
            return (CGRect(x: x, y: y, width: sz.width, height: sz.height), live)
        }
        guard let layout = ArrangementLayout(screens: raw.map(\.screen), canvas: size, padding: 8) else { return [] }
        return zip(raw, layout.rects).enumerated().map { index, item in
            Placed(id: index, rect: item.1, display: item.0.display)
        }
    }

    private func pointSize(_ e: DisplayPresetEntry) -> CGSize {
        guard let w = e.width, let h = e.height else {
            return CGSize(width: 1440, height: 900) // ponytail: default box, arrangement-only preset
        }
        return CGSize(width: CGFloat(w), height: CGFloat(h))
    }
}
