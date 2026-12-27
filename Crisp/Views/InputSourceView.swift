import SwiftUI

// The Input row on a display card (#196): which input the monitor shows, and a
// checkmark list to switch it. Switching away disconnects the display, so the way
// back is its Reconnect row (InputSwitchService).

func inputLabel(_ value: UInt16) -> String {
    DDCInputSource.name(for: value) ?? String(localized: "Input \(String(format: "0x%02X", value))")
}

/// Choosing an input, for the list here and the menu in Advanced Settings: marks this Mac's input while that is
/// unknown, else switches the monitor.
@MainActor
final class InputChoice: ObservableObject {
    /// The input the monitor is switching to.
    @Published private(set) var pending: UInt16?
    @Published private(set) var errorMessage: String?

    func choose(_ value: UInt16, on display: DisplayInfo, _ displayManager: DisplayManager) {
        let service = InputSwitchService.shared, current = service.macInput[display.displayUUID]
        guard pending == nil, value != current else { return }
        guard current != nil else {
            service.mark(value, for: display)
            errorMessage = nil
            return
        }
        pending = value
        Task {
            let result = await displayManager.switchInput(display, to: value)
            pending = nil
            if case .failure(let error) = result { showError(error.description, in: Binding(self, \.errorMessage)) }
        }
    }

    func chooseAgain(on display: DisplayInfo) {
        InputSwitchService.shared.forgetMark(for: display)
        errorMessage = nil
    }
}

extension InputSwitchService {
    /// What to say before a choice. Nil in the usual case, where another input disconnects the display: that text
    /// names the place it is reconnected from.
    func note(for display: DisplayInfo) -> LocalizedStringKey? {
        let uuid = display.displayUUID
        if macInput[uuid] == nil {
            return markedByUser.contains(uuid)
                ? "Choose which input this Mac is on."
                : "Crisp could not read which input this Mac is on. Choose it once."
        }
        guard PhysicalDisplayToggleService.shared.wouldLeaveNoActiveDisplay(display.displayID) else { return nil }
        return "This is the only display, so it stays connected while it shows the other input."
    }
}

struct InputHeadBlock: View {
    @ObservedObject var display: DisplayInfo
    let state: PanelSectionState
    @ObservedObject private var service = InputSwitchService.shared
    @ObservedObject private var abilities = DisplayAbilities.shared

    var body: some View {
        Group {
            if service.isAvailable(for: display) {
                ExpandableRow(icon: "cable.connector", label: "Input",
                              subtitle: service.macInput[display.displayUUID].map(inputLabel),
                              section: .input(display.displayID), state: state)
            }
        }
        .task { await service.refreshInput(display) }
        .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in
            Task { await service.refreshInput(display) }
        }
    }
}

struct InputBodyBlock: View {
    @ObservedObject var display: DisplayInfo
    @ObservedObject var state: PanelSectionState
    @EnvironmentObject var displayManager: DisplayManager
    @ObservedObject private var service = InputSwitchService.shared
    @ObservedObject private var abilities = DisplayAbilities.shared
    @StateObject private var choice = InputChoice()

    private var uuid: String { display.displayUUID }
    private var isOpen: Bool { state.isOpen(.input(display.displayID)) }

    var body: some View {
        if service.isAvailable(for: display) { list }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            if service.reading.contains(uuid) {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.5).frame(width: 14, height: 14)
                    Text("Reading the inputs from the monitor…")
                }
                .caption()
            }

            ForEach(service.options(for: display), id: \.self) { value in
                CheckmarkRow(
                    label: inputLabel(value),
                    isSelected: service.macInput[uuid] == value,
                    isPending: choice.pending == value
                ) { choice.choose(value, on: display, displayManager) }
            }

            Text(service.note(for: display) ?? "Another input disconnects this display. Reconnect it here to switch back.").caption()
            if service.offersChoosingAgain(for: display) {
                Button("Choose Again") { choice.chooseAgain(on: display) }
                    .buttonStyle(.link)
                    .font(.caption)
                    .padding(.leading, 24)
                    .padding(.bottom, 4)
            }

            if let error = choice.errorMessage { Text(error).caption(.red) }
        }
        .onChange(of: isOpen) { _, open in
            if open { Task { await service.readListIfNeeded(display) } }
        }
    }
}

private extension View {
    func caption(_ color: Color = .secondary) -> some View {
        font(.caption)
            .foregroundColor(color)
            .fixedSize(horizontal: false, vertical: true)
            .panelListInset()
    }
}
