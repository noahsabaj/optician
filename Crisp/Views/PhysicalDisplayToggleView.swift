import SwiftUI
import CoreGraphics

/// Per-display "Disconnect Display" (Apple Silicon only). On the last viewable screen the row stays, dimmed,
/// and says why (it was hidden before, with nothing to say so). The display then appears in
/// ReconnectDisplaysSection.
struct DisconnectDisplayRow: View {
    @ObservedObject var display: DisplayInfo
    @EnvironmentObject var displayManager: DisplayManager
    @ObservedObject private var service = PhysicalDisplayToggleService.shared
    @State private var busy = false
    @State private var errorMessage: String?

    var body: some View {
        let refused = service.wouldLeaveNoActiveDisplay(display.displayID)
        // A virtual display is not the "only active display" the line names, so its row hides as before.
        if service.isSupported, !(refused && VirtualDisplayService.shared.isVirtualDisplay(display.displayID)) {
            VStack(alignment: .leading, spacing: 0) {
                PanelRow("Disconnect Display", icon: "rectangle.slash") {
                    if busy {
                        ProgressView().scaleEffect(0.6).frame(width: 16, height: 16)
                    }
                }
                .panelRowButton(disconnect)
                .disabled(refused)
                .opacity(refused ? 0.4 : 1)

                // Outlives a replug and reboot (PhysicalDisplayToggleService.reconcile); nothing else shows
                // the state, so say it here.
                Text(refused ? "The only active display can't be disconnected." as LocalizedStringKey
                     : "Stays disconnected until you reconnect it here.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)

                RowError(text: errorMessage)
            }
        }
    }

    private func disconnect() {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        Task { @MainActor in
            if case .failure(let err) = await displayManager.disconnect(display) { showError(err.description, in: $errorMessage) }
            busy = false
        }
    }
}

/// "Disconnected" section: disconnected displays still plugged in, each with a Reconnect action.
struct ReconnectDisplaysSection: View {
    /// Read again with the display list.
    @EnvironmentObject private var displayManager: DisplayManager
    @ObservedObject private var service = PhysicalDisplayToggleService.shared
    @ObservedObject private var settings = SettingsService.shared
    /// Bumped on panel open: nothing tells when a disconnected display is unplugged.
    @State private var opened = 0

    var body: some View {
        _ = opened
        let records = service.reconnectable
        return VStack(alignment: .leading, spacing: 0) {
            if settings.showConnectionSwitches {
                ForEach(records) { DisconnectedSwitchRow(record: $0) }
            } else if !records.isEmpty {
                Text("Disconnected")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 2)

                ForEach(records) { DisconnectedDisplayRow(record: $0) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in opened += 1 }
    }
}

/// A disconnected-display row, tappable to reconnect like the Wi-Fi menu, with a "Reconnect" hint always
/// visible.
private struct DisconnectedDisplayRow: View {
    let record: PhysicalDisplayToggleService.DisconnectedDisplay
    @EnvironmentObject var displayManager: DisplayManager
    @ObservedObject private var errors = ConnectionErrors.shared
    @State private var isHovered = false
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row
            RowError(text: errors.messages[record.uuid])
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            // Dim while inactive; brightens on hover to cue that a click reconnects.
            HStack(spacing: 8) {
                MenuItemIcon(systemName: "rectangle.slash", color: .secondary, active: false)
                VStack(alignment: .leading, spacing: 1) {
                    Text(record.name).font(.body).lineLimit(1)
                    Text(verbatim: "\(record.width)×\(record.height)")
                        .font(.caption2).foregroundColor(.secondary)
                }
            }
            .opacity(isHovered ? 1 : 0.6)

            Spacer()

            if busy {
                ProgressView().scaleEffect(0.6).frame(width: 16, height: 16)
            } else {
                // Liquid-Glass accent capsule; the whole row is the tap target.
                Text("Reconnect")
                    .font(.caption).fontWeight(.medium)
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(Color.accentColor.opacity(isHovered ? 0.22 : 0.12))
                    )
            }
        }
        .panelRowInset()
        .panelRowButton(reconnect)
        .onHover { isHovered = $0 }
        .accessibilityLabel("\(record.name), disconnected")
        .accessibilityHint("Reconnect this display")
    }

    private func reconnect() {
        errors.run(for: record.uuid, busy: $busy) { await displayManager.reconnect(uuid: record.uuid) }
    }
}

/// Last failed connection change per display UUID, shown under its row for 3 s. Kept out of the rows' state: the
/// display change a disconnect makes rebuilds the rows and would lose it.
@MainActor
final class ConnectionErrors: ObservableObject {
    static let shared = ConnectionErrors()
    @Published private(set) var messages: [String: String] = [:]

    /// Runs one change at a time per row; `busy` is on while it runs.
    func run(for uuid: String, busy: Binding<Bool>,
             _ change: @escaping () async -> Result<Void, PhysicalDisplayToggleService.ToggleError>) {
        guard !busy.wrappedValue else { return }
        busy.wrappedValue = true
        messages[uuid] = nil
        Task { @MainActor in
            if case .failure(let error) = await change() { show(error.description, for: uuid) }
            busy.wrappedValue = false
        }
    }

    private func show(_ message: String, for uuid: String) {
        messages[uuid] = message
        clearErrorLater { [self] in
            if messages[uuid] == message { messages[uuid] = nil }
        }
    }
}

/// The switch of a display's row with Show Connection Switches on: off disconnects the display, on brings it back.
struct ConnectionSwitch: View {
    let name: String
    let uuid: String
    let isConnected: Bool
    let change: () async -> Result<Void, PhysicalDisplayToggleService.ToggleError>
    @State private var busy = false

    var body: some View {
        // Shows the new state while the change runs.
        Toggle(isOn: Binding(get: { isConnected != busy }, set: { on in
            guard on != isConnected, PanelOpenGuard.allowsActivation else { return }
            ConnectionErrors.shared.run(for: uuid, busy: $busy, change)
        })) {
            Text(verbatim: name)
        }
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.regular)
        .disabled(busy)
    }
}

/// With Show Connection Switches on, a disconnected display gets a dimmed row with its switch off instead of
/// the Reconnect row (#103), after the live displays (it has no arrangement position).
struct DisconnectedSwitchRow: View {
    let record: PhysicalDisplayToggleService.DisconnectedDisplay
    @EnvironmentObject var displayManager: DisplayManager
    @ObservedObject private var errors = ConnectionErrors.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(record.name)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("Disconnected")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .opacity(0.5)
                Spacer()
                ConnectionSwitch(name: record.name, uuid: record.uuid, isConnected: false) {
                    await displayManager.reconnect(uuid: record.uuid)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            RowError(text: errors.messages[record.uuid], inset: 14)
        }
        .padding(.top, 8)
    }
}
