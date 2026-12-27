import Foundation
import CoreGraphics

/// Reads and switches the XDR reference-mode presets (System Settings > Preset), through the private
/// MonitorPanel framework via dlopen and the ObjC runtime.
@MainActor
final class DisplayPresetService {
    static let shared = DisplayPresetService()

    struct Preset: Identifiable, Equatable {
        let index: Int
        let name: String
        var id: Int { index }
    }

    private init() {}

    /// Valid presets in system order and the index of the one in use; none without presets (externals, older
    /// built-ins).
    func state(of displayID: CGDirectDisplayID) -> (presets: [Preset], active: Int?) {
        guard let d = MonitorPanelManager.display(for: displayID),
              d.value(forKey: "hasPresets") as? Bool == true,
              let list = d.value(forKey: "presets") as? [NSObject] else { return ([], nil) }
        let presets = list.compactMap { p -> Preset? in
            guard p.value(forKey: "isValid") as? Bool == true,
                  let name = p.value(forKey: "presetName") as? String,
                  let index = p.value(forKey: "presetIndex") as? Int else { return nil }
            return Preset(index: index, name: name)
        }
        return (presets, (d.value(forKey: "activePreset") as? NSObject)?.value(forKey: "presetIndex") as? Int)
    }

    @discardableResult
    func setActivePreset(index: Int, for displayID: CGDirectDisplayID) -> Bool {
        guard let d = MonitorPanelManager.display(for: displayID),
              let list = d.value(forKey: "presets") as? [NSObject],
              let preset = list.first(where: { ($0.value(forKey: "presetIndex") as? Int) == index })
        else { return false }
        _ = d.perform(NSSelectorFromString("setActivePreset:"), with: preset)
        return true
    }
}
