import SwiftUI

/// Brightness keys with no permission (BrightnessKeyRemap): a row of the panel, or of Advanced Settings.
struct BrightnessKeyRow: View {
    @Environment(\.inSettingsWindow) private var inForm
    @ObservedObject private var remap = BrightnessKeyRemap.shared

    private var isOn: Binding<Bool> { Binding(get: { remap.isOn }, set: { remap.set($0) }) }

    private var status: Text {
        if remap.conflict { return Text("Another app has already changed these keys.").foregroundColor(.orange) }
        if !remap.isOn { return Text("Lets them control external displays. No permission needed.") }
        return remap.heardPress ? Text("Working").foregroundColor(.green) : Text("Press a brightness key to check it.")
    }

    var body: some View {
        if inForm {
            CenteredToggle(title: "Brightness Keys", detail: status, isOn: isOn)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                PanelSwitch("Brightness Keys", icon: "keyboard", color: .accentColor, isOn: isOn)
                status
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
    }
}
