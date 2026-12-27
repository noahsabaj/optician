import SwiftUI

/// Color profile selection as a checkmarked list scoped to this display, like macOS's display color dropdown.
struct ColorProfileView: View {
    @ObservedObject var controller: DisplayProfileController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if controller.isLoadingProfiles {
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 14, height: 14)
                    Text("Loading profiles…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.leading, 24)
                .padding(.vertical, 6)
            } else {
                ForEach(controller.profiles) { profile in
                    CheckmarkRow(label: profile.name, isSelected: profile.path == controller.profilePath) {
                        controller.select(profile)
                    }
                }
            }

            if controller.errorMessage != nil {
                ErrorText(text: controller.errorMessage)
                    .padding(.leading, 24)
                    .padding(.bottom, 4)
            }
        }
        .task { await controller.loadProfiles() }
        // HDR switches (and System Settings) change the active profile while the list is expanded.
        .onScreensSettled { Task { await controller.loadProfiles() } }
    }
}
