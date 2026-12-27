import SwiftUI

/// A status row when this display is already the main one, else the row that makes it that.
struct MainDisplayView: View {
    @ObservedObject var display: DisplayInfo
    @EnvironmentObject var displayManager: DisplayManager
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if display.isMain {
                PanelRow("Current Main Display", icon: "m.circle.fill", active: true)
            } else {
                PanelRow("Set as Main Display", icon: "m.circle.fill").panelRowButton(setAsMain)
            }
            RowError(text: errorMessage)
        }
    }

    private func setAsMain() {
        Task { @MainActor in
            let success = await ArrangementService.shared.setAsMainDisplay(
                display.displayID,
                among: displayManager.displays
            )
            if !success { showError(String(localized: "Failed to set main display"), in: $errorMessage) }
        }
    }
}
