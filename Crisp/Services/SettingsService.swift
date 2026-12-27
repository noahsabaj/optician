import Foundation
import CoreGraphics
import Combine
import os.log

enum BrightnessKeyTarget: String, CaseIterable, Codable {
    case underCursor   // only the display under the pointer (current behaviour)
    case allDisplays   // every connected display
    case selected      // only a user-chosen subset (see brightnessKeySelectedDisplays)
}

@MainActor
final class SettingsService: ObservableObject, @unchecked Sendable {
    private static let log = Logger("settings")
    static let shared = SettingsService()

    private let defaults = UserDefaults.standard
    private let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("Optician", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() {
        // The login state is saved at each launch, so a missing key means a new install: Launch at Login starts on
        // (macOS shows its login item notice). An existing choice never changes.
        if defaults.object(forKey: Keys.launchAtLogin) == nil, !launchAtLogin {
            LaunchService.shared.enable()
            launchAtLogin = LaunchService.shared.isEnabled
        }
        defaults.set(launchAtLogin, forKey: Keys.launchAtLogin)
        EdgeCrossingService.shared.setEnabled(crossDisplayGaps)
    }

    // MARK: - Keys

    private enum Keys {
        static let launchAtLogin          = "crisp.launchAtLogin"
        static let showCombinedBrightness = "crisp.showCombinedBrightness"
        static let combinedBuiltinFactor  = "crisp.combinedBuiltinBrightnessAdjustment"
        static let matchByLuminance       = "crisp.combinedMatchByLuminance"
        static let smoothBrightness       = "crisp.smoothBrightnessChanges"
        static let showVolumeSliders      = "crisp.showVolumeSliders"
        static let showCombinedVolume     = "crisp.showCombinedVolume"
        static let showConnectionSwitches = "crisp.showConnectionSwitches"
        static let showKeepAwakeInMenuBar = "crisp.showKeepAwakeInMenuBar"
        static let keepAwakeDisplaysOn    = "crisp.keepAwakeDisplaysOn"
        static let crossDisplayGaps       = "crisp.crossDisplayGaps"
        static let disconnectBuiltinWhenDocked = "crisp.disconnectBuiltinWhenDocked"
        static let brightnessKeyTarget    = "crisp.brightnessKeyTarget"
        static let brightnessKeySelected  = "crisp.brightnessKeySelectedDisplays"
        static let volumeKeyTarget        = "crisp.volumeKeyTarget"
        static let volumeKeySelected      = "crisp.volumeKeySelectedDisplays"
        static let brightnessPrefix       = "crisp.brightness.uuid."
        static let volumePrefix           = "crisp.volume.uuid."
    }

    // MARK: - Published Settings
    // Each starts as saved, which runs no didSet.

    /// From macOS, not from the saved copy: it can change in System Settings.
    @Published var launchAtLogin = LaunchService.shared.isEnabled {
        didSet { defaults.set(launchAtLogin, forKey: Keys.launchAtLogin) }
    }

    @Published var showCombinedBrightness = UserDefaults.standard.savedBool(Keys.showCombinedBrightness) ?? true {
        didSet { defaults.set(showCombinedBrightness, forKey: Keys.showCombinedBrightness) }
    }

    /// Combined brightness and absolute Auto Brightness match displays by rated nits; off,
    /// every display gets the same percentage.
    @Published var matchBrightnessByLuminance = UserDefaults.standard.savedBool(Keys.matchByLuminance) ?? true {
        didSet { defaults.set(matchBrightnessByLuminance, forKey: Keys.matchByLuminance) }
    }

    /// External displays fade to a new brightness; off, a change lands in one write
    /// (#272). Auto Brightness keeps its fade either way.
    @Published var smoothBrightnessChanges = UserDefaults.standard.savedBool(Keys.smoothBrightness) ?? true {
        didSet { defaults.set(smoothBrightnessChanges, forKey: Keys.smoothBrightness) }
    }

    /// Fine tuning on the absolute-luminance match: 1.0 is equal estimated nits, lower dims the built-in
    /// relative to externals.
    @Published var combinedBuiltinBrightnessFactor = CombinedBrightnessMath.validAdjustment(
        UserDefaults.standard.savedDouble(Keys.combinedBuiltinFactor) ?? CombinedBrightnessMath.defaultBuiltinAdjustment
    ) {
        didSet { defaults.set(combinedBuiltinBrightnessFactor, forKey: Keys.combinedBuiltinFactor) }
    }

    /// Volume sliders for DDC-volume monitors. Hiding them only affects the
    /// panel; the volume keys keep routing to the monitor.
    @Published var showVolumeSliders = UserDefaults.standard.savedBool(Keys.showVolumeSliders) ?? true {
        didSet { defaults.set(showVolumeSliders, forKey: Keys.showVolumeSliders) }
    }

    @Published var showCombinedVolume = UserDefaults.standard.bool(forKey: Keys.showCombinedVolume) {
        didSet { defaults.set(showCombinedVolume, forKey: Keys.showCombinedVolume) }
    }

    /// Off by default: a control that blanks a screen does not belong under a stray click (#103).
    @Published var showConnectionSwitches = UserDefaults.standard.bool(forKey: Keys.showConnectionSwitches) {
        didSet { defaults.set(showConnectionSwitches, forKey: Keys.showConnectionSwitches) }
    }

    /// A cup in the menu bar that turns Keep Awake on and off (#266). Off by default.
    @Published var showKeepAwakeInMenuBar = UserDefaults.standard.bool(forKey: Keys.showKeepAwakeInMenuBar) {
        didSet { defaults.set(showKeepAwakeInMenuBar, forKey: Keys.showKeepAwakeInMenuBar) }
    }

    /// On by default: Keep Awake keeps the displays on too. Off, only the Mac stays awake
    /// and the displays sleep on their timer (#344, `caffeinate -i` against `-d`).
    @Published var keepAwakeDisplaysOn = UserDefaults.standard.savedBool(Keys.keepAwakeDisplaysOn) ?? true {
        didSet {
            defaults.set(keepAwakeDisplaysOn, forKey: Keys.keepAwakeDisplaysOn)
            KeepAwakeService.shared.displaysOnChanged()
        }
    }

    /// Pointer moves past display edges with no display behind them; also starts and stops
    /// EdgeCrossingService (at launch in init).
    @Published var crossDisplayGaps = UserDefaults.standard.bool(forKey: Keys.crossDisplayGaps) {
        didSet {
            defaults.set(crossDisplayGaps, forKey: Keys.crossDisplayGaps)
            EdgeCrossingService.shared.setEnabled(crossDisplayGaps)
        }
    }

    /// Off by default: the built-in goes off while an external is lit. The row starts and
    /// ends it (PhysicalDisplayToggleService), not this didSet.
    @Published var disconnectBuiltinWhenDocked = UserDefaults.standard.bool(forKey: Keys.disconnectBuiltinWhenDocked) {
        didSet { defaults.set(disconnectBuiltinWhenDocked, forKey: Keys.disconnectBuiltinWhenDocked) }
    }

    @Published var brightnessKeyTarget = UserDefaults.standard.string(forKey: Keys.brightnessKeyTarget)
        .flatMap(BrightnessKeyTarget.init(rawValue:)) ?? .underCursor {
        didSet { defaults.set(brightnessKeyTarget.rawValue, forKey: Keys.brightnessKeyTarget) }
    }

    /// Displays for the `.selected` mode, by stable displayUUID (CGDirectDisplayID can change across
    /// reconnects).
    @Published var brightnessKeySelectedDisplayUUIDs = UserDefaults.standard.savedSet(Keys.brightnessKeySelected) {
        didSet { defaults.save(brightnessKeySelectedDisplayUUIDs, forKey: Keys.brightnessKeySelected) }
    }

    /// Which displays the volume and mute keys drive (#276).
    @Published var volumeKeyTarget = UserDefaults.standard.string(forKey: Keys.volumeKeyTarget)
        .flatMap(VolumeKeyTarget.init(rawValue:)) ?? .audioOutput {
        didSet { defaults.set(volumeKeyTarget.rawValue, forKey: Keys.volumeKeyTarget) }
    }

    @Published var volumeKeySelectedDisplayUUIDs = UserDefaults.standard.savedSet(Keys.volumeKeySelected) {
        didSet { defaults.save(volumeKeySelectedDisplayUUIDs, forKey: Keys.volumeKeySelected) }
    }

    // MARK: - Keyboard Shortcuts

    @Published private var shortcutSettings = ShortcutSettings(defaults: .standard)

    func shortcut(for action: ShortcutSettings.Action) -> KeyboardShortcut? {
        shortcutSettings[action]
    }

    func assignStaticShortcut(_ shortcut: KeyboardShortcut?, to action: ShortcutSettings.Action) {
        let presets = PresetService.shared
        if shortcutSettings.assign(shortcut, to: action, presets: &presets.presets) {
            presets.savePresets()
        } else {
            HotkeyService.shared.syncRegistrations()
        }
    }

    func assignPresetShortcut(_ shortcut: KeyboardShortcut?, forPresetID id: UUID, presets: inout [DisplayPreset]) -> Bool {
        shortcutSettings.assign(shortcut, toPresetID: id, presets: &presets)
    }

    // MARK: - Per-Display Settings

    /// Last known brightness, to seed the slider on reconnect until a DDC read lands; nil for a display
    /// never seen.
    func brightness(forDisplayUUID uuid: String) -> Double? {
        defaults.savedDouble(Keys.brightnessPrefix + uuid)
    }

    func setBrightness(_ value: Double, forDisplayUUID uuid: String) {
        defaults.set(value, forKey: Keys.brightnessPrefix + uuid)
    }

    /// Last known speaker volume, the same seed for the volume slider and keys; nil for a display never seen.
    func volume(forDisplayUUID uuid: String) -> Double? {
        defaults.savedDouble(Keys.volumePrefix + uuid)
    }

    func setVolume(_ value: Double, forDisplayUUID uuid: String) {
        defaults.set(value, forKey: Keys.volumePrefix + uuid)
    }

    // MARK: - JSON Persistence Helpers

    func save<T: Encodable>(_ value: T, filename: String) {
        let url = supportDir.appendingPathComponent(filename)
        do {
            let data = try JSONEncoder().encode(value)
            try data.write(to: url, options: .atomic)
        } catch {
            Self.log.error("could not save \(filename, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func data(filename: String) -> Data? {
        try? Data(contentsOf: supportDir.appendingPathComponent(filename))
    }

    /// Copies a file this build could not read to `<name>.bad` before a save replaces it.
    @discardableResult
    func keepCopy(of filename: String) -> Bool {
        let source = supportDir.appendingPathComponent(filename)
        let copy = supportDir.appendingPathComponent(filename + ".bad")
        try? FileManager.default.removeItem(at: copy)
        return (try? FileManager.default.copyItem(at: source, to: copy)) != nil
    }
}
