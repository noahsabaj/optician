import Foundation

/// Reads a panel's adaptive-sync floor from the IORegistry so the variable-refresh row can show
/// the full range like System Settings ("Variable (48-180Hz)"). Matches the framebuffer node by
/// EDID-derived vendor+product prefix (identical panels share a floor); `TimingElements` gives the
/// range in 16.16 fixed point. nil with no range.
enum VariableRefreshRange {
    static func minimumRate(vendorNumber: UInt32, modelNumber: UInt32) -> Int? {
        // The UUID keeps the EDID's raw byte order: vendor big-endian, product little-endian (CG's
        // modelNumber is decoded, so swap it back).
        let prefix = String(format: "%04X%02X%02X",
                            vendorNumber & 0xFFFF, modelNumber & 0xFF, (modelNumber >> 8) & 0xFF)
        // The superclass covers `AppleCLCD2` (M1, M2) and `IOMobileFramebufferShim` (#339).
        let floors = IORegistry.first(ofClass: "IOMobileFramebuffer") { service -> [Int]? in
            guard let edid: String = IORegistry.property("EDID UUID", of: service),
                  edid.replacingOccurrences(of: "-", with: "").uppercased().hasPrefix(prefix),
                  let timings: [[String: Any]] = IORegistry.property("TimingElements", of: service) else { return nil }
            return timings.compactMap { timing in
                guard let maxRate = timing["MaximumVariableRefreshRate"] as? Int, maxRate > 0,
                      let minRate = timing["MinimumVariableRefreshRate"] as? Int, minRate > 0
                else { return nil }
                return minRate / 65536
            }
        }
        return floors?.min()
    }
}
