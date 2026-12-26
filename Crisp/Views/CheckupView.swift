import AppKit
import SwiftUI

/// The Checkup tab: what is right and what could be better on each external monitor, in plain words, each with
/// a fix that undoes itself unless it is kept.
struct CheckupTab: View {
    @EnvironmentObject var displayManager: DisplayManager

    var body: some View {
        let displays = DisplayCheckupService.displays(in: displayManager.displays)
        Form {
            if displays.isEmpty {
                Section {
                    Text("Connect a monitor to check it.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
            }
            ForEach(displays) { CheckupSection(display: $0) }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)  // the window's scroll view scrolls
        .frame(maxWidth: .infinity)
    }
}

private struct CheckupSection: View {
    @ObservedObject var display: DisplayInfo
    /// Bumped by changes the display entry does not publish: signal format, brightness route.
    @State private var changes = 0
    @State private var trying: String?
    @State private var error: String?

    var body: some View {
        let findings = DisplayCheckupService.findings(for: display)
        Section {
            ForEach(findings) { finding in
                CheckupRowView(finding: finding, isTrying: trying == finding.id, isBusy: trying != nil) { run(finding) }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        } header: {
            HStack {
                Text(verbatim: display.name)
                Spacer()
                Text(verbatim: DisplayCheckup.summary(findings)).foregroundStyle(.secondary)
            }
        }
        .id(changes)
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .merge(with: NotificationCenter.default.publisher(for: .crispDisplayColorModeNeedsRefresh))
                .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
                .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
        ) { _ in changes += 1 }
    }

    private func run(_ finding: CheckupFinding) {
        guard let fix = finding.fix, trying == nil else { return }
        trying = finding.id
        error = nil
        Task {
            let outcome = await DisplayCheckupService.run(fix, on: display)
            trying = nil
            changes += 1
            guard outcome == nil || outcome == .failed else { return }
            error = String(localized: "The monitor did not take the change.")
            clearErrorLater { error = nil }
        }
    }
}

private struct CheckupRowView: View {
    let finding: CheckupFinding
    let isTrying: Bool
    let isBusy: Bool
    let run: () -> Void

    private var icon: (name: String, color: Color) {
        switch finding.level {
        case .problem: return ("exclamationmark.triangle.fill", .orange)
        case .idea: return ("lightbulb.fill", .yellow)
        case .good: return ("checkmark.circle.fill", .green)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon.name)
                .foregroundStyle(icon.color)
                .font(.title3)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: finding.title)
                if let detail = finding.detail {
                    Text(verbatim: detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let technical = finding.technical {
                    Text(verbatim: technical).font(.caption).foregroundStyle(.tertiary).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            if isTrying {
                ProgressView().controlSize(.small)
            } else if let fix = finding.fix {
                Button(fix == .automaticFormat ? "Undo" : "Try It", action: run).disabled(isBusy)
            }
        }
        .padding(.vertical, 2)
    }
}

/// The panel's way in: how many suggestions there are, one click from the details.
struct CheckupRow: View {
    @EnvironmentObject var displayManager: DisplayManager
    let action: () -> Void
    @State private var isHovered = false
    @State private var summary = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionDivider()
            row
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in refresh() }
    }

    private var row: some View {
        HStack(spacing: 8) {
            MenuItemIcon(systemName: "eyeglasses", active: false).accessibilityHidden(true)
            Text("Checkup").font(.body)
            Spacer()
            Text(verbatim: summary).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .menuRowHover(isHovered)
        .contentShape(Rectangle())
        .onTapGesture {
            guard PanelOpenGuard.allowsActivation else { return }
            action()
        }
        .onHover { isHovered = $0 }
        .rowButton(action)
    }

    private func refresh() {
        summary = DisplayCheckup.summary(
            DisplayCheckupService.displays(in: displayManager.displays).flatMap(DisplayCheckupService.findings))
    }
}
