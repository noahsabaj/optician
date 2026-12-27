import Combine
import SwiftUI

// MARK: - Shared Icon Helper

/// Colored circular SF Symbol chip, macOS 26 Control Center style; inactive rows render a bare monochrome
/// glyph.
struct MenuItemIcon: View {
    let systemName: String
    var color: Color = .blue
    var active: Bool = true
    /// Optical size compensation: sparse glyphs read smaller than dense ones.
    var glyphSize: CGFloat = 13

    static let size: CGFloat = 26
    private static var inactiveGlyphs: [String: String] = [:]

    /// Colored chips keep the filled glyph; the inactive chip takes the outline twin when one exists.
    private var glyph: String {
        guard !active else { return systemName }
        if let known = Self.inactiveGlyphs[systemName] { return known }
        let outline = systemName.replacingOccurrences(of: ".fill", with: "")
        let glyph = NSImage(systemSymbolName: outline, accessibilityDescription: nil) != nil ? outline : systemName
        Self.inactiveGlyphs[systemName] = glyph
        return glyph
    }

    var body: some View {
        // One view, not two branches, so active<->inactive cross-fades instead of hard-swapping.
        Image(systemName: glyph)
            .font(.system(size: glyphSize, weight: .regular))
            // Full label strength, not .secondary: color, not glyph dimness, marks inactive.
            .foregroundColor(active ? .white : .primary)
            .frame(width: Self.size, height: Self.size)
            .background(Circle().fill(active ? color : Color.primary.opacity(0.10)))
            // Decoration beside a text that says the same.
            .accessibilityHidden(true)
            // Same curve as the panel's section reveal.
            .animation(.panelResize, value: active)
    }
}

/// Native menus ignore activation briefly after opening, so a fast second status-item click can't hit the row
/// under the cursor. Same rule here.
@MainActor
enum PanelOpenGuard {
    static var openedAt = Date.distantPast
    static var allowsActivation: Bool { Date().timeIntervalSince(openedAt) > 0.25 }
    /// While true, the panel ignores resign-key and outside-click dismissal. Set around system-modal prompts
    /// we raise (e.g. the HiDPI-override admin dialog).
    static var suppressAutoDismiss = false {
        didSet { if suppressAutoDismiss { suppressGeneration &+= 1 } }
    }
    /// Bumped per suppression window so a delayed reset from an older one can't clear a newer one.
    private static var suppressGeneration = 0
    /// Ignore bare resign-key dismissals until this instant: WindowServer steals key focus briefly after some
    /// settle operations.
    static var resignKeyGraceUntil = Date.distantPast

    /// Suppresses auto-dismiss now, and until `seconds` after the returned closure runs: a system dialog gives the
    /// key focus back late. The late reset leaves a window that opened since alone (a caller can wrap a whole soft
    /// reconnect in one).
    static func holdOff(for seconds: Double) -> @MainActor () -> Void {
        suppressAutoDismiss = true
        let generation = suppressGeneration
        return {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if suppressGeneration == generation { suppressAutoDismiss = false }
            }
        }
    }
}

@MainActor
enum PanelMetrics {
    /// Set per screen on open; the viewport scrolls only when content exceeds the screen.
    static var maxContentHeight: CGFloat = 600
}

extension Notification.Name {
    /// Posted once the panel has hidden, so the menu content resets transient UI and reopens fresh.
    static let crispPanelDidClose = Notification.Name("crisp.panelDidClose")

    /// Posted on each open so views mirroring live external state re-read it (the view mounts once, so
    /// .onAppear won't re-fire).
    static let crispPanelDidOpen = Notification.Name("crisp.panelDidOpen")

    /// Stops a shortcut recording in progress; a recorder's onDisappear alone is too late (after the close
    /// animation).
    static let crispStopShortcutRecording = Notification.Name("crisp.stopShortcutRecording")
}

extension Animation {
    /// Shared by the SwiftUI curtains inside blocks and the panel FrameSpring (PanelCanvas); change both
    /// here.
    static let panelResizeDuration: Double = 0.16
    /// The one curve every panel size change shares: the Control Center spring for list expansion.
    static let panelResize = Animation.smooth(duration: panelResizeDuration)
}

/// Native list expansion (Wi-Fi "Other Networks"): content is always laid out at full size; expanding
/// uncovers it downward. No fade, no squash.
struct CurtainReveal: ViewModifier {
    let isExpanded: Bool
    @State private var naturalHeight: CGFloat = 0
    func body(content: Content) -> some View {
        content
            // Natural height even while the frame clamps to 0, so rows never compress during the reveal.
            .fixedSize(horizontal: false, vertical: true)
            // A nested curtain changes this height in one step; re-animate with the shared spring or rows
            // below jump.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                withAnimation(.panelResize) { naturalHeight = newHeight }
            }
            // Numeric endpoints (not nil) so the toggle is always animatable.
            .frame(height: isExpanded ? naturalHeight : 0, alignment: .top)
            .clipped()
            // .clipped() only clips drawing; this also blocks clicks and VoiceOver.
            .allowsHitTesting(isExpanded)
            .accessibilityHidden(!isExpanded)
    }
}

extension View {
    func curtainReveal(_ isExpanded: Bool) -> some View {
        modifier(CurtainReveal(isExpanded: isExpanded))
    }
}

/// Control Center row hover: a rounded highlight inset from the panel edges.
struct MenuRowHover: ViewModifier {
    let isHovered: Bool
    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
                .padding(.horizontal, 5)
        )
    }
}

extension View {
    func menuRowHover(_ isHovered: Bool) -> some View {
        modifier(MenuRowHover(isHovered: isHovered))
    }

    /// A tap gesture gives VoiceOver, Voice Control and Switch Control nothing to press. This makes the row one
    /// button element whose press runs the same action as the click.
    func rowButton(_ action: @escaping () -> Void) -> some View {
        accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction(.default, action)
    }

    /// The whole row lights up under the pointer and takes the click. For a row with a control of its own;
    /// put `rowButton` on its title.
    func panelRowPress(guarded: Bool = true, _ action: @escaping () -> Void) -> some View {
        modifier(PanelRowPress(guarded: guarded, action: action))
    }

    /// A row that is one button.
    func panelRowButton(guarded: Bool = true, _ action: @escaping () -> Void) -> some View {
        panelRowPress(guarded: guarded, action).rowButton(action)
    }

    /// What VoiceOver says for a row that opens in place. Texts, which are looked up only when it asks.
    func disclosureLabel(_ name: Text, isExpanded: Bool) -> some View {
        accessibilityLabel(isExpanded ? Text("\(name), expanded") : Text("\(name), collapsed"))
    }

    /// The inset of every row of the panel.
    func panelRowInset() -> some View {
        padding(.horizontal, 12).padding(.vertical, 3)
    }

    /// The inset of a line in a list under a row.
    func panelListInset() -> some View {
        padding(.leading, 24).padding(.trailing, 12).padding(.vertical, 3)
    }

    /// Runs `action` once the screens have settled: one change posts several notifications.
    func onScreensSettled(perform action: @escaping () -> Void) -> some View {
        onReceive(screensSettled) { _ in action() }
    }
}

/// One for everything that listens: made in a view's body, a redraw can replace it and lose the event it was holding.
@MainActor let screensSettled =
    NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
        .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
        .share()

/// Observed by the views that show what nothing publishes: what a display can do (DDC, inputs, HDR, Extra Brightness,
/// rotation, volume) and where it is. Draws them again when that can have changed.
@MainActor
final class DisplayFacts: ObservableObject {
    static let shared = DisplayFacts()
    private var changes: AnyCancellable?

    private init() {
        let center = NotificationCenter.default
        changes = center.publisher(for: BrightnessService.routeChanged)
            .merge(with: center.publisher(for: .crispPanelDidOpen), screensSettled)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }
}

private struct PanelRowPress: ViewModifier {
    let guarded: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .menuRowHover(isHovered && isEnabled)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !guarded || PanelOpenGuard.allowsActivation else { return }
                action()
            }
            .onHover { isHovered = $0 }
    }
}

extension Binding {
    /// Whether the set holds `element`; on puts it in, off takes it out.
    func contains<Element: Hashable & Sendable>(_ element: Element) -> Binding<Bool> where Value == Set<Element> {
        Binding<Bool>(
            get: { wrappedValue.contains(element) },
            set: { isIn in if isIn { wrappedValue.insert(element) } else { wrappedValue.remove(element) } }
        )
    }
}

// MARK: - PanelRow

/// A row of the panel: icon chip, title, and what belongs at the trailing edge.
struct PanelRow<Title: View, Trailing: View>: View {
    let icon: String
    var color: Color = .blue
    var active = false
    @ViewBuilder let title: Title
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            MenuItemIcon(systemName: icon, color: color, active: active)
            title
            Spacer()
            trailing
        }
        .panelRowInset()
    }
}

extension PanelRow where Title == Text {
    init(_ title: LocalizedStringKey, icon: String, color: Color = .blue, active: Bool = false,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.init(icon: icon, color: color, active: active, title: { Text(title).font(.body) }, trailing: trailing)
    }
}

/// The chevron of a row that opens in place.
struct DisclosureChevron: View {
    let isExpanded: Bool
    var size: CGFloat = 12

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: size, weight: .regular))
            .foregroundColor(.secondary)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .accessibilityHidden(true)
    }
}

// MARK: - SectionDivider

/// The one section separator used across the panel.
struct SectionDivider: View {
    var body: some View {
        Divider()
            .opacity(0.5)
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
    }
}

// MARK: - SectionHeader

/// Secondary text that clears WCAG AA on the light popover; system .secondary falls short. Dark mode keeps
/// the system color.
/// Measured: see docs/ui-notes.md (Color.secondaryReadable)
extension Color {
    static let secondaryReadable = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? .secondaryLabelColor
            : NSColor(white: 0.40, alpha: 1.0)
    })
}

extension Color {
    /// Group headers are dimmer than row values, as in the Battery menu (measured in dark mode: header about
    /// 40% white, secondary label 55%). Light mode keeps secondaryReadable.
    static let groupHeader = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(white: 1.0, alpha: 0.40)
            : NSColor(white: 0.40, alpha: 1.0)
    })
}

/// Group label in the native menu idiom ("Known Networks", "Energy Mode"): a small semibold caption above a
/// group of rows.
struct SectionHeader: View {
    let title: LocalizedStringResource
    var body: some View {
        Text(title)
            .font(.callout)
            .fontWeight(.semibold)
            .foregroundStyle(Color.groupHeader)
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 3)
    }
}

// MARK: - ExpandableRow

/// A row that opens a section of the panel in place.
struct ExpandableRow: View {
    let icon: String
    let label: LocalizedStringResource
    var subtitle: String? = nil
    let section: PanelSection
    @ObservedObject var state: PanelSectionState

    var body: some View {
        let isExpanded = state.isOpen(section)
        HStack {
            MenuItemIcon(systemName: icon, active: false)
            Text(label).font(.body)
            Spacer()
            if let sub = subtitle, !sub.isEmpty {
                Text(sub)
                    .font(.caption)
                    .foregroundColor(.secondaryReadable)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            DisclosureChevron(isExpanded: isExpanded)
        }
        .panelRowInset()
        // Hover highlight only; the native "Other Networks" header stays flat when expanded (just the chevron
        // rotates).
        .panelRowButton(toggle)
        .disclosureLabel(Text(label), isExpanded: isExpanded)
        .accessibilityValue(subtitle ?? "")
        .accessibilityHint("Click to expand or collapse this section")
    }

    /// Content and window move as one: SwiftUI interpolates the layout, the panel window tracks it via
    /// onGeometryChange.
    private func toggle() {
        withAnimation(.panelResize) { state.toggle(section) }
    }
}

// MARK: - SettingSwitchRow

extension EnvironmentValues {
    /// In the Advanced Settings window, where a setting is a plain row of a form (no icon chips, docs/DESIGN.md).
    @Entry var inSettingsWindow = false
}

/// A switch row: the panel's icon row, or a plain toggle in Advanced Settings. Bind it to a setter of your own
/// where the switch changes hardware: only a click calls that. An onChange handler also runs for a value that was
/// read again, and switched HDR when the page opened (#384).
struct SettingSwitchRow: View {
    @Environment(\.inSettingsWindow) private var inForm
    let icon: String
    let color: Color
    let label: LocalizedStringKey
    @Binding var isOn: Bool
    var disabled = false

    var body: some View {
        if inForm {
            Toggle(label, isOn: $isOn).disabled(disabled)
        } else {
            PanelRow(label, icon: icon, color: color, active: isOn) {
                Toggle("", isOn: $isOn)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                    .disabled(disabled)
            }
            // One named switch for VoiceOver, not a text and a switch with no name.
            .accessibilityElement(children: .combine)
        }
    }
}

/// A switch of the panel whose label is the row's text, so VoiceOver reads one named switch. The caller adds
/// the inset.
struct PanelSwitch<Detail: View>: View {
    let title: LocalizedStringKey
    let icon: String
    let color: Color
    @Binding var isOn: Bool
    /// Small text under the title.
    @ViewBuilder let detail: Detail

    init(_ title: LocalizedStringKey, icon: String, color: Color, isOn: Binding<Bool>,
         @ViewBuilder detail: () -> Detail = { EmptyView() }) {
        self.title = title
        self.icon = icon
        self.color = color
        _isOn = isOn
        self.detail = detail()
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 8) {
                MenuItemIcon(systemName: icon, color: color, active: isOn)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.body)
                    detail
                }
                Spacer()
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - SettingsView

struct SettingsView: View {
    @ObservedObject private var settings = SettingsService.shared
    // Key access isn't observable; re-read on every open or the section shows stale state after a grant in
    // System Settings.
    @State private var keyAccess = BrightnessKeyService.shared.access
    @EnvironmentObject var displayManager: DisplayManager
    @ObservedObject private var facts = DisplayFacts.shared
    let openAdvancedSettings: () -> Void

    private var physicalDisplays: [DisplayInfo] {
        displayManager.displays.physical
    }

    var body: some View {
        // spacing 0: each row pads itself.
        VStack(alignment: .leading, spacing: 0) {
            // Behavior preference, not a display feature: outside the Tools group, shown with no external
            // connected.
            AutoBrightnessView()

            // Hidden unless more than one brightness slider exists.
            if physicalDisplays.count > 1 {
                PanelSwitch("Show Combined Brightness", icon: "sun.min.fill", color: .yellow,
                            isOn: $settings.showCombinedBrightness.animation(.panelResize))
                    .panelRowInset()
            }

            if CombinedVolumeBlock.isPossible(physicalDisplays) {
                PanelSwitch("Show Combined Volume", icon: "hifispeaker.2.fill", color: .blue,
                            isOn: $settings.showCombinedVolume.animation(.panelResize))
                    .panelRowInset()
            }

            // With full access the keys are set up in Advanced Settings > Keyboard, volume keys included.
            if keyAccess != .full { BrightnessKeyRow() }

            // An action, not a disclosure, so no chevron (docs/DESIGN.md).
            PanelRow("Advanced Settings…", icon: "slider.horizontal.3").panelRowButton(openAdvancedSettings)

            SectionDivider()

            Text("Crisp v\(AppVersion.current)")
                .font(.caption)
                .foregroundColor(.secondaryReadable)
                .padding(.horizontal, 12)
        }
        .padding(.vertical, 6)
        .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in
            keyAccess = BrightnessKeyService.shared.access
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Also refresh on reactivate, so the notice goes away after a grant.
            keyAccess = BrightnessKeyService.shared.access
        }
    }
}

// MARK: - DisplayRowView

/// A display's name with a line about it.
struct DisplayTitle: View {
    let name: String
    let detail: Text?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name)
                .fontWeight(.semibold)
                .lineLimit(1)
                .truncationMode(.tail)
            detail?
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }
}

struct DisplayRowView: View {
    @ObservedObject var display: DisplayInfo
    @EnvironmentObject var displayManager: DisplayManager
    @ObservedObject private var settings = SettingsService.shared
    @ObservedObject private var toggleService = PhysicalDisplayToggleService.shared
    @ObservedObject private var errors = ConnectionErrors.shared

    let isExpanded: Bool
    let onToggleExpand: () -> Void

    /// Same rule as the Disconnect row: never offered for the last viewable screen.
    private var showsSwitch: Bool {
        settings.showConnectionSwitches && toggleService.isSupported
            && !toggleService.wouldLeaveNoActiveDisplay(display.displayID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row
            RowError(text: errors.messages[display.displayUUID], inset: 14)
        }
    }

    /// The size, plus "HiDPI" when on and the size also has a 1x mode (#369; same twin rule as the HiDPI
    /// shortcut). Off gets no word: the 1x mode is often native.
    private static func subtitle(_ mode: DisplayMode, in modes: [DisplayMode]) -> String {
        guard mode.isHiDPI, HotkeyService.hiDPITwin(of: mode, in: modes) != nil else { return mode.resolutionString }
        return String(localized: "\(mode.resolutionString) HiDPI")
    }

    private var row: some View {
        let subtitle = display.currentDisplayMode.map { Self.subtitle($0, in: display.availableModes) }
        let showsSwitch = showsSwitch
        return HStack {
            DisplayTitle(name: display.name, detail: subtitle.map { Text($0) })
            Spacer()
            if showsSwitch {
                connectionSwitch.hidden()
            } else {
                DisclosureChevron(isExpanded: isExpanded)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .panelRowPress(onToggleExpand)
        .contextMenu {
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label("Open in System Settings", systemImage: "display")
            }

            Divider()

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(display.name, forType: .string)
            } label: {
                Label("Copy Display Name", systemImage: "doc.on.doc")
            }
        }
        .rowButton(onToggleExpand)
        .disclosureLabel(display.isMain ? Text("Display: \(display.name)") + Text(", main display") : Text("Display: \(display.name)"),
                         isExpanded: isExpanded)
        .accessibilityValue(subtitle ?? "")
        .accessibilityHint("Click to expand the control panel")
        // Laid over the row so the row's tap and VoiceOver label don't reach the switch.
        .overlay(alignment: .trailing) {
            if showsSwitch { connectionSwitch.padding(.trailing, 14) }
        }
    }

    private var connectionSwitch: some View {
        ConnectionSwitch(name: display.name, uuid: display.displayUUID, isConnected: true) {
            await displayManager.disconnect(display)
        }
    }
}
