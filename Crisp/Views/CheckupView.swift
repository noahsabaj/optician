import AppKit
import Combine
import SwiftUI

/// The Checkup tab: what is right and what could be better on each external monitor, in plain words, each with
/// a fix that undoes itself unless it is kept.
struct CheckupTab: View {
    @EnvironmentObject var displayManager: DisplayManager
    @State private var others = OtherDisplayApps.running
    /// What had got worse when the tab opened; opening it counts as having seen it.
    @State private var news: [String: Set<CheckupFinding.Topic>] = [:]

    var body: some View {
        let displays = DisplayCheckupService.displays(in: displayManager.displays)
        Form {
            if !others.isEmpty {
                Section { ForEach(others, id: \.processIdentifier, content: otherApp) }
            }
            if displays.isEmpty {
                Section {
                    Text("Connect a monitor to check it.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
            }
            ForEach(displays) { CheckupSection(display: $0, news: news[$0.displayUUID] ?? []) }
            if !displays.isEmpty {
                Section("Eye Chart") { EyeChart().padding(.vertical, 6) }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)  // the window's scroll view scrolls
        .frame(maxWidth: .infinity)
        .onAppear {
            news = CheckupMonitor.shared.worse
            CheckupMonitor.shared.markSeen()
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
                .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification))
        ) { _ in others = OtherDisplayApps.running }
    }

    private func otherApp(_ app: NSRunningApplication) -> some View {
        let name = app.localizedName ?? app.bundleIdentifier ?? "?"
        return HStack(spacing: 12) {
            LevelIcon(level: .problem)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(name) is running too")
                Text("Two apps controlling the same monitor get in each other's way.").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Quit \(name)") { app.terminate() }
        }
        .padding(.vertical, 2)
    }
}

private struct CheckupSection: View {
    // Not observed: brightness and volume publish on every step, and would redraw the whole window with them.
    let display: DisplayInfo
    let news: Set<CheckupFinding.Topic>
    @ObservedObject private var monitor = CheckupMonitor.shared
    @State private var all: [CheckupFinding] = []
    @State private var trying: String?
    @State private var error: String?

    var body: some View {
        let findings = monitor.visible(all, on: display)
        Section {
            ForEach(findings) { finding in
                CheckupRowView(
                    finding: finding, isNew: news.contains(finding.topic), isTrying: trying == finding.id, isBusy: trying != nil,
                    run: { run(finding) }, dismiss: { monitor.dismiss(finding, on: display) })
            }
            if findings.count < all.count {
                Button("Show Hidden Suggestions") { monitor.restoreDismissed(on: display) }
                    .buttonStyle(.link)
                    .frame(maxWidth: .infinity)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        } header: {
            HStack {
                Text(verbatim: display.name)
                Spacer()
                Text(verbatim: DisplayCheckup.summary(findings)).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: refresh)
        .onReceive(
            Publishers.Merge3(
                display.$currentDisplayMode.dropFirst().map { _ in },
                display.$availableModes.dropFirst().map { _ in },
                display.$ddcOff.dropFirst().map { _ in }
            ).receive(on: RunLoop.main)  // the new value is in place only after it is published
        ) { _ in refresh() }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .merge(with: NotificationCenter.default.publisher(for: .crispDisplayColorModeNeedsRefresh))
                .merge(with: NotificationCenter.default.publisher(for: BrightnessService.routeChanged))
                .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
                .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
        ) { _ in refresh() }
    }

    private func refresh() {
        let findings = DisplayCheckupService.findings(for: display)
        if findings != all { all = findings }
    }

    private func run(_ finding: CheckupFinding) {
        guard let fix = finding.fix, trying == nil else { return }
        trying = finding.id
        error = nil
        Task {
            let outcome = await DisplayCheckupService.run(fix, on: display)
            trying = nil
            refresh()
            guard outcome == nil || outcome == .failed else { return }
            error = String(localized: "The monitor did not take the change.")
            clearErrorLater { error = nil }
        }
    }
}

private struct LevelIcon: View {
    let level: CheckupFinding.Level

    private var symbol: (name: String, color: Color) {
        switch level {
        case .problem: return ("exclamationmark.triangle.fill", .orange)
        case .idea: return ("lightbulb.fill", .yellow)
        case .good: return ("checkmark.circle.fill", .green)
        }
    }

    var body: some View {
        Image(systemName: symbol.name)
            .foregroundStyle(symbol.color)
            .font(.title3)
            .frame(width: 24)
            .accessibilityHidden(true)
    }
}

private struct CheckupRowView: View {
    let finding: CheckupFinding
    let isNew: Bool
    let isTrying: Bool
    let isBusy: Bool
    let run: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            LevelIcon(level: finding.level)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: finding.title)
                    if isNew {
                        Text("New")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.red, in: Capsule())
                    }
                }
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
            if finding.level == .idea {
                Button(action: dismiss) { Image(systemName: "xmark").font(.caption.weight(.semibold)) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Hide this suggestion")
                    .accessibilityLabel("Hide this suggestion")
                    .disabled(isBusy)
            }
        }
        .padding(.vertical, 2)
    }
}

/// The panel's way in: how many suggestions there are, one click from the details.
struct CheckupRow: View {
    @EnvironmentObject var displayManager: DisplayManager
    let action: () -> Void
    @ObservedObject private var monitor = CheckupMonitor.shared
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
            if monitor.worse.isEmpty {
                Text(verbatim: summary).font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Something got worse").font(.callout).foregroundStyle(.red)
            }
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
        summary = DisplayCheckup.summary(DisplayCheckupService.displays(in: displayManager.displays).flatMap {
            monitor.visible(DisplayCheckupService.findings(for: $0), on: $0)
        })
    }
}
