import SwiftUI
import AppKit

// The panel's content as split-canvas blocks: each renders once at natural size and AppKit animates the clips
// and window. See docs/panel-resize.md.

/// What can be open in the panel, each with canvas blocks of its own (docs/panel-resize.md).
enum PanelSection: Hashable, Sendable {
    case tools, virtualDisplays, arrangement, keepAwakeTimes, settings
    /// A display's detail.
    case display(CGDirectDisplayID)
    // The dropdowns in it.
    case resolution(CGDirectDisplayID), allResolutions(CGDirectDisplayID), refresh(CGDirectDisplayID)
    case rotation(CGDirectDisplayID), profile(CGDirectDisplayID), image(CGDirectDisplayID), input(CGDirectDisplayID)

    var displayID: CGDirectDisplayID? {
        switch self {
        case .tools, .virtualDisplays, .arrangement, .keepAwakeTimes, .settings: nil
        case .display(let id), .resolution(let id), .allResolutions(let id), .refresh(let id), .rotation(let id),
             .profile(let id), .image(let id), .input(let id): id
        }
    }
}

/// Which sections are open, shared by the SwiftUI headers and the AppKit canvas (clip targets).
@MainActor
final class PanelSectionState: ObservableObject {
    @Published private(set) var open: Set<PanelSection> = []
    /// The display whose section is on top (the panel's own screen first); no gap above its header.
    @Published var firstDisplayUUID: String?

    func isOpen(_ section: PanelSection) -> Bool { open.contains(section) }

    func toggle(_ section: PanelSection) { open.formSymmetricDifference([section]) }

    func expand(_ sections: PanelSection...) { set(open.union(sections)) }

    func collapse(_ section: PanelSection) { set(open.subtracting([section])) }

    func collapseAll() { set([]) }

    func retainDisplays(_ valid: Set<CGDirectDisplayID>) {
        set(open.filter { $0.displayID.map(valid.contains) ?? true })
    }

    /// Every write redraws the rows and wakes the canvas, so only for a change.
    private func set(_ sections: Set<PanelSection>) {
        if sections != open { open = sections }
    }
}

/// Fixed panel width, natural-height sizing and the height reporter for the canvas.
struct BlockHost<Content: View>: View {
    let onHeight: (CGFloat) -> Void
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: PanelCanvas.width)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
            // Top-glue: pin to .top so NSHostingView doesn't center a nested curtain's shorter mid-reveal
            // content (the top row drifts). Do not add .fixedSize: it defeats this fill.
            // Measured: see docs/panel-resize.md (hostSlack)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Display name row + inline brightness slider (the always-visible part of a section).
struct DisplayHeaderBlock: View {
    @ObservedObject var display: DisplayInfo
    @ObservedObject var state: PanelSectionState
    @ObservedObject private var settings = SettingsService.shared

    var body: some View {
        VStack(spacing: 0) {
            DisplayRowView(
                display: display,
                isExpanded: state.isOpen(.display(display.displayID)),
                onToggleExpand: { withAnimation(.panelResize) { state.toggle(.display(display.displayID)) } }
            )
            BrightnessSliderView(display: display)
                .padding(.bottom, 4)

            // Speaker volume: only when DDC volume answered (#23) and the setting is on.
            if settings.showVolumeSliders && display.volumeSupported {
                VolumeSliderView(displays: [display], label: "Speaker volume")
                    .padding(.bottom, 4)
            }
        }
        .padding(.top, state.firstDisplayUUID == display.displayUUID ? 0 : 8)
    }
}

/// Keep Awake: a power assertion against idle sleep, session-only. The switch holds it until turned off; the
/// row opens time limits (#274), which close on a pick.
struct KeepAwakeRow: View {
    @ObservedObject private var keepAwake = KeepAwakeService.shared
    @ObservedObject var state: PanelSectionState

    var body: some View {
        PanelRow(icon: "cup.and.saucer.fill", color: .orange, active: keepAwake.isActive) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Keep Awake")
                    .font(.body)
                if let until = keepAwake.until {
                    Text("Until \(until.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundColor(.secondaryReadable)
                }
            }
            // The title, not the row: the switch stays its own element.
            .rowButton(toggleTimes)
            .accessibilityHint("Click to expand or collapse this section")
        } trailing: {
            DisclosureChevron(isExpanded: state.isOpen(.keepAwakeTimes))
            Toggle("Keep Awake", isOn: Binding(
                get: { keepAwake.isActive },
                set: { on in
                    withAnimation(.panelResize) {
                        keepAwake.setActive(on)
                        if !on { state.collapse(.keepAwakeTimes) }
                    }
                }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
        }
        .panelRowPress(toggleTimes)
    }

    private func toggleTimes() {
        withAnimation(.panelResize) { state.toggle(.keepAwakeTimes) }
    }
}

struct KeepAwakeTimesBlock: View {
    @ObservedObject private var keepAwake = KeepAwakeService.shared
    let state: PanelSectionState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(KeepAwakeDuration.allCases) { duration in
                CheckmarkRow(label: duration.label,
                             isSelected: keepAwake.isActive && keepAwake.duration == duration) {
                    withAnimation(.panelResize) {
                        keepAwake.start(duration)
                        state.collapse(.keepAwakeTimes)
                    }
                }
            }
        }
        .padding(.bottom, 2)
    }
}

/// Saved, off by default, unlike Keep Awake; see EdgeCrossingService. Hidden with one display (no shared
/// edge).
struct EdgeCrossingRow: View {
    @ObservedObject private var settings = SettingsService.shared
    @EnvironmentObject private var displayManager: DisplayManager

    var body: some View {
        if displayManager.displays.count > 1 {
            PanelSwitch("Cross Unaligned Edges", icon: "cursorarrow.motionlines", color: .purple,
                        isOn: $settings.crossDisplayGaps) {
                Text("The pointer jumps to the nearest display where edges don't line up")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .panelRowInset()
        }
    }
}

struct PanelFooterBlock: View {
    var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.25).padding(.horizontal, 12)
            HStack {
                Text("Quit Crisp")
                    .font(.body)
                Spacer()
            }
            .panelRowInset()
            .panelRowButton(guarded: false) { NSApplication.shared.terminate(nil) }
            .padding(.top, 4)
        }
        .padding(.bottom, 8)
    }
}
