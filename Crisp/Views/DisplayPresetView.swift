import SwiftUI

/// Reference-mode preset picker, mirroring the System Settings "Preset" menu
/// for displays that have presets (XDR builtin panels). A native checkmarked
/// list (same style as the resolution list), not a nested popup.
struct DisplayPresetView: View {
    @ObservedObject var controller: DisplayProfileController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(controller.presets) { preset in
                CheckmarkRow(
                    label: preset.name,
                    isSelected: preset.index == controller.activePresetIndex
                ) {
                    controller.select(presetIndex: preset.index)
                }
            }
        }
    }
}
