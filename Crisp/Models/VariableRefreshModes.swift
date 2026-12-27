import Foundation

/// One raw CGS mode table row (`CGSDisplayModeDescription`: modeNumber, flags at offset 4,
/// logical size, freq, backing density), reduced to what the VRR detector and the mode list need.
struct VRRModeRecord: Equatable {
    let id: Int32
    let width: Int
    let height: Int
    let freq: Int
    let density: Float
    let flags: UInt32

    /// A usable HiDPI (2x backing) mode that CG does not list (`knownIDs`). Panel aspect only: CGS also
    /// lists off-aspect HiDPI modes (4:3 on 16:9) that render pillar-boxed; drop them, like the
    /// built-in notch filter. With no known aspect (0) none is dropped for its shape.
    func isHiddenHiDPI(knownIDs: Set<Int32>, nativeAspect: Double) -> Bool {
        flags & VariableRefreshModes.unusableFlag == 0 && density >= 1.5 && !knownIDs.contains(id)
            && (nativeAspect <= 0 || DisplayModeGeometry.matchesNativeAspect(width: width, height: height, nativeAspect: nativeAspect))
    }
}

/// Detects the variable-refresh member of duplicate mode pairs (#31): a VRR external's mode
/// table has two identical usable entries per rate, one fixed, one variable, and no public API
/// tells them apart.
///
/// SkyLight's SLSIsDisplayModeVRR (passed as `isVRR`) settles a pair when it marks exactly one
/// twin. Enumeration order does not: on an SDM27U9M2 the 3008x1692 HiDPI pair at 160Hz lists
/// the fixed twin first, the 1920x1080 pair the variable one. The fallback guess: the twin
/// without the IOKit safe|default flag bits (0x2|0x4) is variable, else the lower modeNumber.
/// Non-VRR panels expose no duplicate pairs, so it can't false-positive.
enum VariableRefreshModes {
    static let unusableFlag: UInt32 = 0x4000_0000
    static let defaultFlag: UInt32 = 0x0000_0004

    /// IDs of the variable member of every usable exact-duplicate pair (same size, rate, density).
    /// `isVRR` is WindowServer's per-mode answer; a pair it doesn't split falls back to the guess.
    static func variableModeIDs(from records: [VRRModeRecord],
                                isVRR: ((Int32) -> Bool)? = nil) -> Set<Int32> {
        var groups: [String: [VRRModeRecord]] = [:]
        for record in records where record.flags & unusableFlag == 0 {
            let key = "\(record.width)x\(record.height)@\(record.freq)@\(String(format: "%.2f", record.density))"
            groups[key, default: []].append(record)
        }
        var variable = Set<Int32>()
        // ponytail: only exact pairs are classified; >2 identical usable modes was
        // never observed on real hardware, guess nothing there.
        for pair in groups.values where pair.count == 2 {
            if let isVRR {
                let marked = pair.filter { isVRR($0.id) }
                if marked.count == 1 {
                    variable.insert(marked[0].id)
                    continue
                }
            }
            let defaulted = pair.filter { $0.flags & defaultFlag != 0 }
            if defaulted.count == 1 {
                variable.insert(pair.first { $0.flags & defaultFlag == 0 }!.id)
            } else {
                // Scaled pairs are flag-identical; the variable twin enumerates first.
                variable.insert(pair.min { $0.id < $1.id }!.id)
            }
        }
        return variable
    }
}
