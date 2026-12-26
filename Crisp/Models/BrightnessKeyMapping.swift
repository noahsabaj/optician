import Foundation

/// The entries that make macOS turn the brightness keys into F19 and F20 (its UserKeyMapping property). Plain
/// values, so that leaving other people's remaps alone is tested.
enum BrightnessKeyMapping {
    typealias Entry = [String: UInt64]
    static let source = "HIDKeyboardModifierMappingSrc"
    static let destination = "HIDKeyboardModifierMappingDst"

    // A key is its HID usage page and usage: the built-in keyboard's, Apple's external keyboards', everyone else's.
    private static let down: [UInt64] = [0xFF_0000_0005, 0xFF01_0000_0021, 0x0C_0000_0070]
    private static let up: [UInt64] = [0xFF_0000_0004, 0xFF01_0000_0020, 0x0C_0000_006F]
    private static let f19: UInt64 = 0x07_0000_006E
    private static let f20: UInt64 = 0x07_0000_006F

    static let entries: [Entry] = down.map { [source: $0, destination: f19] } + up.map { [source: $0, destination: f20] }

    /// nil when something else remaps a brightness key: that stays as it is.
    static func adding(to existing: [Entry]) -> [Entry]? {
        let others = removing(from: existing)
        let keys = Set(entries.compactMap { $0[source] })
        guard !others.contains(where: { $0[source].map(keys.contains) == true }) else { return nil }
        return others + entries
    }

    static func removing(from existing: [Entry]) -> [Entry] {
        existing.filter { !entries.contains($0) }
    }
}
