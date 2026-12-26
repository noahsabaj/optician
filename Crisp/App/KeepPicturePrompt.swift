import AppKit
import SwiftUI

/// "Keep this picture?" on the display that just changed. Clicking Keep proves the picture can be seen; Return,
/// Esc and the end of the countdown all go back, as in System Settings.
@MainActor
enum KeepPicturePrompt {
    static func ask(on displayID: CGDirectDisplayID) async -> Bool {
        await withCheckedContinuation { done in
            let panel = KeepPicturePanel(displayID: displayID) { done.resume(returning: $0) }
            panel.show()
        }
    }
}

private final class KeepPicturePanel: NSPanel {
    private let displayID: CGDirectDisplayID
    private var answer: ((Bool) -> Void)?
    private var screenWatch: NSObjectProtocol?

    init(displayID: CGDirectDisplayID, answer: @escaping (Bool) -> Void) {
        self.displayID = displayID
        self.answer = answer
        super.init(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        level = .modalPanel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: KeepPictureView(
            deadline: Date(timeIntervalSinceNow: TimeInterval(DisplayTrial.seconds))
        ) { [weak self] in self?.finish($0) })
        host.safeAreaRegions = []  // the hidden title bar would leave a gap on top
        contentView = host
        setContentSize(host.fittingSize)
        // A new size moves the screen's frame a moment after the change lands.
        screenWatch = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.centerOnDisplay() } }
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { finish(false) }

    func show() {
        centerOnDisplay()
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
    }

    private func centerOnDisplay() {
        guard let area = (NSScreen.screen(for: displayID) ?? NSScreen.main)?.visibleFrame else { return }
        setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2))
    }

    private func finish(_ keep: Bool) {
        guard let answer else { return }
        self.answer = nil
        if let screenWatch { NotificationCenter.default.removeObserver(screenWatch) }
        orderOut(nil)
        contentView = nil  // ends the countdown task
        answer(keep)
    }
}

private struct KeepPictureView: View {
    let deadline: Date
    let answer: (Bool) -> Void
    @State private var remaining = DisplayTrial.seconds

    private var time: String {
        Duration.seconds(remaining).formatted(.units(allowed: [.seconds], width: .wide))
    }

    var body: some View {
        VStack(spacing: 4) {
            Text("Keep this picture?").font(.headline)
            Text("Going back in \(time)")
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Keep") { answer(true) }
                Button("Go Back") { answer(false) }.keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(.top, 14)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(minWidth: 280)
        .task {
            AccessibilityNotification.Announcement(String(localized: "Keep this picture?")).post()
            while !Task.isCancelled {
                let left = Int(deadline.timeIntervalSinceNow.rounded(.up))
                guard left > 0 else { return answer(false) }
                remaining = left
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}
