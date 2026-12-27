import Foundation
import CoreGraphics

struct DisplayMode: Identifiable, Equatable {
    let id: Int32
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double
    let isHiDPI: Bool
    /// The variable-refresh member of a duplicate pair (VariableRefreshModes); shown as
    /// "Variable (up to NHz)" like System Settings.
    var isVariableRefresh: Bool = false

    /// A Smooth Scaling stop (MirroredModeService.stopMode): not a real mode, so its ID is its width below zero. The
    /// sign alone does not tell: Apple reserves the IDs from 0x80000000 for real modes, and those are negative here.
    var isMirroredStop: Bool { id == -Int32(width) }

    // MARK: - Display strings

    var resolutionString: String {
        "\(width)×\(height)"
    }

    var refreshRateString: String {
        RefreshRateFormat.label(refreshRate)
    }

    // MARK: - Enumeration helpers

    static func availableModes(for displayID: CGDirectDisplayID) -> [DisplayMode] {
        let rawModes = CGHelpers.allModes(of: displayID)
        guard !rawModes.isEmpty else { return [] }
        let records = cgsModeRecords(for: displayID)
        let variableIDs = variableModeIDs(in: records, of: displayID)

        var seen = Set<Int32>()
        var modes = rawModes
            .filter { seen.insert($0.ioDisplayModeID).inserted && $0.isUsableForDesktopGUI() }
            .map { DisplayMode($0, variableIDs: variableIDs) }

        // Merge in every GPU-scaled HiDPI mode CG hides: CGS carries these with no override plist, as
        // BetterDisplay applies them. Same id space as CG, so ResolutionService applies them via
        // CGSConfigureDisplayMode: no override write, reconnect or blank.
        let nativeAR = DisplayModeGeometry.nativeAspect(from: rawModes.map {
            DisplayModeGeometry(width: $0.width, height: $0.height,
                                pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight)
        })
        let knownIDs = Set(modes.map(\.id))
        modes += records.filter { $0.isHiddenHiDPI(knownIDs: knownIDs, nativeAspect: nativeAR) }
            .map { DisplayMode($0, variableIDs: variableIDs) }

        return modes.sorted {
            ($0.width, $0.height, $0.refreshRate, $0.isVariableRefresh ? 1 : 0, $0.isHiDPI ? 1 : 0)
                > ($1.width, $1.height, $1.refreshRate, $1.isVariableRefresh ? 1 : 0, $1.isHiDPI ? 1 : 0)
        }
    }

    /// WindowServer's own per-mode VRR answer (the one System Settings shows). A private SkyLight
    /// call, absent on some macOS versions.
    private static let isDisplayModeVRR = privateSymbol(
        PrivateFramework.skyLight, "SLSIsDisplayModeVRR", as: (@convention(c) (CGDirectDisplayID, Int32) -> Bool).self)

    private static func variableModeIDs(in records: [VRRModeRecord], of displayID: CGDirectDisplayID) -> Set<Int32> {
        VariableRefreshModes.variableModeIDs(from: records, isVRR: isDisplayModeVRR.map { call in { call(displayID, $0) } })
    }

    private static func cgsModeRecords(for displayID: CGDirectDisplayID) -> [VRRModeRecord] {
        var count: Int32 = 0
        guard CGSGetNumberOfDisplayModes(displayID, &count) == .success, count > 0 else { return [] }
        let length = Int32(MemoryLayout<CGSDisplayModeDescription>.size)
        var out: [VRRModeRecord] = []
        for i in 0..<count {
            var d = CGSDisplayModeDescription()
            guard CGSGetDisplayModeDescriptionOfLength(displayID, i, &d, length) == .success else { continue }
            out.append(VRRModeRecord(id: Int32(bitPattern: d.modeNumber),
                                     width: Int(d.width), height: Int(d.height),
                                     freq: Int(d.freq), density: d.density, flags: d.flags))
        }
        return out
    }

    /// The mode on screen. Whether its rate is a variable one takes a walk of the whole private list, some
    /// milliseconds: without `findingVariable` it says no.
    static func currentMode(for displayID: CGDirectDisplayID, findingVariable: Bool = true) -> DisplayMode? {
        CGDisplayCopyDisplayMode(displayID).map {
            let records = findingVariable ? cgsModeRecords(for: displayID) : []
            return DisplayMode($0, variableIDs: variableModeIDs(in: records, of: displayID))
        }
    }
}

extension CGDisplayMode {
    var isHiDPI: Bool { pixelWidth > width }
}

private extension DisplayMode {
    init(_ mode: CGDisplayMode, variableIDs: Set<Int32>) {
        self.init(id: mode.ioDisplayModeID, width: mode.width, height: mode.height,
                  pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight, refreshRate: mode.refreshRate,
                  isHiDPI: mode.isHiDPI, isVariableRefresh: variableIDs.contains(mode.ioDisplayModeID))
    }

    init(_ record: VRRModeRecord, variableIDs: Set<Int32>) {
        let pixelWidth = Int((Float(record.width) * record.density).rounded())
        self.init(id: record.id, width: record.width, height: record.height, pixelWidth: pixelWidth,
                  pixelHeight: Int((Float(record.height) * record.density).rounded()), refreshRate: Double(record.freq),
                  isHiDPI: pixelWidth > record.width, isVariableRefresh: variableIDs.contains(record.id))
    }
}
