import AppKit
import os

/// Notices when a monitor comes back from sleep or a replug with a worse picture than it had, and logs the signal
/// each time. Event driven: nothing runs between display changes.
@MainActor
final class CheckupMonitor: ObservableObject {
    static let shared = CheckupMonitor()
    private static let log = Logger(subsystem: "com.crisp.app", category: "checkup")
    private static let defaultsKey = "optician.checkupHistory"
    /// After a wake the app and macOS keep putting modes and formats back for about 15 s.
    static let settleTime = Duration.seconds(20)

    /// Per display UUID, what got worse and has not been looked at.
    @Published private(set) var worse: [String: Set<CheckupFinding.Topic>] = [:]
    @Published private var history: CheckupHistory {
        didSet {
            guard history != oldValue else { return }
            if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
        }
    }

    private weak var displayManager: DisplayManager?
    private var pending: Task<Void, Never>?
    private var cameBack = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        history = UserDefaults.standard.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(CheckupHistory.self, from: $0) } ?? CheckupHistory()
    }

    func start(_ displayManager: DisplayManager) {
        self.displayManager = displayManager
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.look(cameBack: true) }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.look(cameBack: false) } })
        look(cameBack: true)
    }

    /// Looks once things have settled. `cameBack`: macOS chose what the monitor shows now, so worse is news. Any
    /// other change was made by a person, and becomes what is normal.
    func look(cameBack: Bool, after delay: Duration = settleTime) {
        self.cameBack = self.cameBack || cameBack
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let isNews = self.cameBack
            self.cameBack = false
            for display in DisplayCheckupService.displays(in: displayManager?.displays ?? []) { look(at: display, isNews: isNews) }
        }
    }

    private func look(at display: DisplayInfo, isNews: Bool) {
        let uuid = display.displayUUID, findings = DisplayCheckupService.findings(for: display)
        guard !findings.isEmpty else { return }
        let signal = findings.first { $0.topic == .color }?.technical ?? "unknown"
        let mode = display.currentDisplayMode.map { "\($0.width)x\($0.height) \($0.refreshRateString)" } ?? "?"
        let kept = DisplayColorModeService.shared.hasSavedMode(for: display)
        // Measures what a kept format lives through (docs/display-notes.md, "Signal format").
        Self.log.notice("display \(display.displayID, privacy: .public) \(isNews ? "came back" : "changed", privacy: .public): \(mode, privacy: .public), signal \(signal, privacy: .public), kept format: \(kept, privacy: .public)")
        let topics = isNews ? history.worse(findings, on: uuid) : []
        if worse[uuid] ?? [] != topics { worse[uuid] = topics.isEmpty ? nil : topics }
        if topics.isEmpty { record(findings, on: uuid) }
    }

    /// Assigning `history` redraws the Checkup, so only when there is something new.
    private func record(_ findings: [CheckupFinding], on uuid: String) {
        var updated = history
        updated.record(findings, on: uuid)
        if updated != history { history = updated }
    }

    // MARK: - What the user does with it

    func visible(_ findings: [CheckupFinding], on display: DisplayInfo) -> [CheckupFinding] {
        history.visible(findings, on: display.displayUUID)
    }

    func dismiss(_ finding: CheckupFinding, on display: DisplayInfo) {
        history.dismiss(finding, on: display.displayUUID)
    }

    func restoreDismissed(on display: DisplayInfo) {
        history.restoreDismissed(on: display.displayUUID)
    }

    /// The Checkup was open, so what it shows is known now.
    func markSeen() {
        for display in DisplayCheckupService.displays(in: displayManager?.displays ?? []) {
            record(DisplayCheckupService.findings(for: display), on: display.displayUUID)
        }
        if !worse.isEmpty { worse = [:] }
    }
}

/// Other apps that control the same monitors.
@MainActor
enum OtherDisplayApps {
    private static let identifiers = [
        "com.crisp.app", "pro.betterdisplay.BetterDisplay", "me.guillaumeb.MonitorControl", "fyi.lunar.Lunar", "com.sids.DisplayBuddy"
    ]

    static var running: [NSRunningApplication] {
        identifiers.flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:))
    }
}
