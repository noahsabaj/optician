import Foundation

/// Persists shortcut assignments; each key combination belongs to one action.
@MainActor
struct ShortcutSettings {
    enum Action: String, CaseIterable {
        case hidpi, builtinDisplay, brightnessUp, brightnessDown, volumeUp, volumeDown, mute

        var defaultsKey: String { "crisp.\(rawValue)Shortcut" }
    }

    private let defaults: UserDefaults
    private var shortcuts: [Action: KeyboardShortcut] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        for action in Action.allCases {
            shortcuts[action] = defaults.data(forKey: action.defaultsKey)
                .flatMap { try? JSONDecoder().decode(KeyboardShortcut.self, from: $0) }
        }
    }

    subscript(action: Action) -> KeyboardShortcut? { shortcuts[action] }

    /// Last assignment wins across static actions and presets. Returns whether presets changed,
    /// so the caller saves them before rebuilding registrations.
    mutating func assign(_ shortcut: KeyboardShortcut?, to action: Action, presets: inout [DisplayPreset]) -> Bool {
        let changedPresets = clearConflicts(with: shortcut, in: &presets)
        store(shortcut, for: action)
        return changedPresets
    }

    /// False for a deleted preset, without taking its combo from anyone.
    mutating func assign(_ shortcut: KeyboardShortcut?, toPresetID id: UUID, presets: inout [DisplayPreset]) -> Bool {
        guard let index = presets.firstIndex(where: { $0.id == id }) else { return false }
        _ = clearConflicts(with: shortcut, in: &presets)
        presets[index].shortcut = shortcut
        return true
    }

    /// Takes the keys from whoever holds them. Returns whether that was a preset.
    private mutating func clearConflicts(with shortcut: KeyboardShortcut?, in presets: inout [DisplayPreset]) -> Bool {
        guard let shortcut else { return false }
        for action in Action.allCases where shortcuts[action]?.sameKeys(as: shortcut) == true { store(nil, for: action) }
        let holders = presets.indices.filter { presets[$0].shortcut?.sameKeys(as: shortcut) == true }
        for index in holders { presets[index].shortcut = nil }
        return !holders.isEmpty
    }

    private mutating func store(_ shortcut: KeyboardShortcut?, for action: Action) {
        shortcuts[action] = shortcut
        if let shortcut, let data = try? JSONEncoder().encode(shortcut) {
            defaults.set(data, forKey: action.defaultsKey)
        } else {
            defaults.removeObject(forKey: action.defaultsKey)
        }
    }
}
