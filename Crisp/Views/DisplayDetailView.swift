import SwiftUI

// The expanded per-display detail, split into canvas blocks (docs/panel-resize.md).

/// A display's reference preset and color profile, for the card's rows (created on block list rebuild) and for
/// Advanced Settings.
@MainActor
final class DisplayProfileController: ObservableObject {
    let display: DisplayInfo
    @Published private(set) var presets: [DisplayPresetService.Preset] = []
    @Published private(set) var activePresetIndex: Int?
    @Published private(set) var activeProfileName = ""
    @Published private(set) var profiles: [ICCProfile] = []
    @Published private(set) var profilePath: URL?
    @Published private(set) var isLoadingProfiles = false
    @Published private(set) var errorMessage: String?

    init(display: DisplayInfo) {
        self.display = display
    }

    /// Empty on a display without presets, which has a color profile to choose instead.
    var presetName: String { presets.first { $0.index == activePresetIndex }?.name ?? "" }

    func reload() {
        refreshActiveProfileName()
        // Never call MonitorPanel's KVC getters from a SwiftUI body: they can spin the run loop and crash
        // AttributeGraph mid-update. Cache a snapshot.
        presets = DisplayPresetService.shared.presets(for: display.displayID)
        activePresetIndex = DisplayPresetService.shared.activePresetIndex(for: display.displayID)
    }

    func refreshActiveProfileName() {
        activeProfileName = ColorProfileService.shared.currentColorSpaceName(for: display.displayID)
    }

    /// The spinner shows on the first load only; a later one just moves the checkmark.
    func loadProfiles() async {
        isLoadingProfiles = profiles.isEmpty
        (profiles, profilePath) = await ColorProfileService.shared.profiles(for: display)
        isLoadingProfiles = false
    }

    func select(presetIndex: Int) {
        guard presetIndex != activePresetIndex,
              DisplayPresetService.shared.setActivePreset(index: presetIndex, for: display.displayID) else { return }
        activePresetIndex = presetIndex
    }

    func select(_ profile: ICCProfile) {
        guard profile.path != profilePath else { return }
        errorMessage = nil
        guard ColorProfileService.shared.setProfile(profile, for: display.displayID) else {
            return showError(String(localized: "Failed to apply. Please try again."), in: Binding(self, \.errorMessage))
        }
        profilePath = profile.path
        activeProfileName = profile.name
    }
}

/// Preset (XDR built-in) or Color Profile header row, mutually exclusive as in System Settings.
struct ProfileHeadBlock: View {
    @ObservedObject var controller: DisplayProfileController
    @ObservedObject var state: PanelSectionState

    var body: some View {
        let preset = controller.presetName
        ExpandableRow(
            icon: preset.isEmpty ? "paintpalette.fill" : "camera.filters",
            iconActive: false,
            label: preset.isEmpty ? "Color Profile" : "Preset",
            subtitle: preset.isEmpty ? controller.activeProfileName : preset,
            isExpanded: state.openBinding(\.profileOpenIDs, controller.display.displayID)
        )
        .task { controller.reload() }
        // Re-read on panel open and on screen reconfiguration: System Settings, HDR switches and presets (#226)
        // change the profile outside this view.
        .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in
            controller.reload()
        }
        .onScreensSettled(perform: controller.refreshActiveProfileName)
    }
}

struct ProfileBodyBlock: View {
    @ObservedObject var controller: DisplayProfileController

    var body: some View {
        if !controller.presetName.isEmpty {
            DisplayPresetView(controller: controller)
        } else {
            ColorProfileView(controller: controller)
        }
    }
}

struct ImageHeadBlock: View {
    let display: DisplayInfo
    @ObservedObject var state: PanelSectionState

    var body: some View {
        ExpandableRow(
            icon: "slider.horizontal.3",
            iconActive: false,
            label: "Image Adjustment",
            isExpanded: state.openBinding(\.imageOpenIDs, display.displayID)
        )
    }
}

struct ImageBodyBlock: View {
    let display: DisplayInfo
    @ObservedObject var state: PanelSectionState

    var body: some View {
        ImageAdjustmentView(display: display, isExpanded: state.imageOpenIDs.contains(display.displayID))
            .padding(.leading, 8)
    }
}

/// Detail rows come in groups, each opened by a divider and header, as in the Battery and Wi-Fi menus.
struct GroupHeaderBlock: View {
    let title: String
    var divider = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if divider { SectionDivider() }
            SectionHeader(title: title)
        }
        // Alone in a block it would be centered like any narrow block content.
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Ends Color, holds Brightness, opens Connection, whose Input row is its own dropdown block.
struct DetailMiddleBlock: View {
    @ObservedObject var display: DisplayInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Last in Color, just above Extra Brightness: cause before effect (boost on an SDR external
            // switches HDR on).
            HDRToggleView(display: display)

            if BrightnessBoostService.shared.isEligible(display) {
                GroupHeaderBlock(title: "Brightness", divider: true)
                ExtraBrightnessView(display: display)
            }

            GroupHeaderBlock(title: "Connection", divider: true)
        }
    }
}

struct DetailTailBlock: View {
    let display: DisplayInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MainDisplayView(display: display)

            // Always last: it removes the section it's in.
            DisconnectDisplayRow(display: display)
        }
    }
}
