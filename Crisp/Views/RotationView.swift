import SwiftUI
import CoreGraphics

// The Rotation row (#258): a checkmark list under Refresh Rate, split into a head and a
// body block like the other dropdowns (docs/panel-resize.md).

/// Shared by the head (subtitle) and body (list) blocks of one display.
@MainActor
final class RotationController: ObservableObject {
    let display: DisplayInfo
    private let displayManager: DisplayManager
    @Published private(set) var current: DisplayRotation
    @Published private(set) var pending: DisplayRotation?
    /// The resolution list's failure line, for 3 s.
    @Published private(set) var errorMessage: String?

    init(display: DisplayInfo, displayManager: DisplayManager) {
        self.display = display
        self.displayManager = displayManager
        current = DisplayRotation(degrees: CGDisplayRotation(display.displayID))
    }

    var isAvailable: Bool { ResolutionService.shared.canRotate(display) }

    /// Re-read on panel open: System Settings or a disconnect's arrangement change turns it too.
    func reload() {
        current = DisplayRotation(degrees: CGDisplayRotation(display.displayID))
    }

    func select(_ rotation: DisplayRotation) {
        guard pending == nil else { return }
        pending = rotation
        Task {
            let ok = await displayManager.rotate(display, to: rotation)
            reload()
            pending = nil
            guard !ok else { return }
            showError(String(localized: "Unable to rotate to \(rotation.label), please try again"),
                      in: Binding(self, \.errorMessage), animation: .default)
        }
    }
}

struct RotationHeadBlock: View {
    @ObservedObject var controller: RotationController
    @ObservedObject private var facts = DisplayFacts.shared
    let state: PanelSectionState

    var body: some View {
        if controller.isAvailable {
            ExpandableRow(icon: "rotate.right", label: "Rotation", subtitle: controller.current.label,
                          section: .rotation(controller.display.displayID), state: state)
            .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in
                controller.reload()
            }
        }
    }
}

struct RotationListBlock: View {
    @ObservedObject var controller: RotationController
    @ObservedObject private var facts = DisplayFacts.shared

    var body: some View {
        if controller.isAvailable {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(DisplayRotation.allCases) { rotation in
                    CheckmarkRow(
                        label: rotation.label,
                        isSelected: rotation == controller.current,
                        isPending: rotation == controller.pending
                    ) {
                        controller.select(rotation)
                    }
                }
                if let msg = controller.errorMessage {
                    NoticeLine(symbol: "exclamationmark.triangle.fill", text: msg, color: .red)
                }
            }
        }
    }
}
