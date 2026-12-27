import Foundation

/// One CADisplay color-format variant for an otherwise identical display timing.
struct DisplayColorMode: Identifiable, Equatable, Sendable {
    let id: UInt64
    let width: Int
    let height: Int
    let refreshRate: Double
    let bitDepth: Int
    let colorMode: String
    let hdrMode: String
    /// macOS lists each format twice at a rate with variable refresh, once fixed and once VRR.
    var isVRR = false

    var bitDepthLabel: String { DisplayLinkFormat.label(bitDepth: bitDepth) }

    /// The format names the row: on one timing the rows differ mostly by encoding and range.
    var title: String {
        let format = [colorEncoding, rangeLabel].compactMap { $0 }.filter { !$0.isEmpty }
        return format.isEmpty ? bitDepthLabel : format.joined(separator: ", ")
    }

    private var isYCbCr: Bool { colorMode.localizedCaseInsensitiveContains("YCbCr") }

    /// The numbers first: an HDR name can have them without "YCbCr". nil for a plain YCbCr and an unknown name.
    private var encoding: LinkEncoding? {
        if let sampled = LinkEncoding.allCases.dropFirst().first(where: { colorMode.contains($0.word) }) { return sampled }
        return !isYCbCr && colorMode.localizedCaseInsensitiveContains(LinkEncoding.rgb.word) ? .rgb : nil
    }

    var colorEncoding: String { encoding?.label ?? (isYCbCr ? "YCbCr" : colorMode) }

    var rangeLabel: String? {
        if colorMode.localizedCaseInsensitiveContains("FullRange") { return DisplayLinkFormat.label(fullRange: true) }
        if colorMode.localizedCaseInsensitiveContains("LimitedRange") { return DisplayLinkFormat.label(fullRange: false) }
        return nil
    }

    var detailLabel: String { bitDepthLabel }

    func sameTiming(as other: DisplayColorMode) -> Bool {
        width == other.width && height == other.height
            && abs(refreshRate - other.refreshRate) < 0.02
            && hdrMode.caseInsensitiveCompare(other.hdrMode) == .orderedSame
            && isVRR == other.isVRR
    }

    /// Automatic: the mode at the current timing with the format macOS prefers. CADisplay's
    /// preferred mode can be at another refresh rate, so only its format is used.
    static func automatic(in modes: [DisplayColorMode], preferred: DisplayColorMode) -> DisplayColorMode? {
        modes.first {
            $0.bitDepth == preferred.bitDepth
                && $0.colorMode.caseInsensitiveCompare(preferred.colorMode) == .orderedSame
        }
    }

    var summary: String {
        [bitDepthLabel, colorEncoding, rangeLabel ?? "", hdrMode].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// List order: RGB, then YCbCr least to most subsampled, highest bit depth first, full range before
    /// limited.
    static func menuOrder(_ a: DisplayColorMode, _ b: DisplayColorMode) -> Bool {
        let rank = { (m: DisplayColorMode) in m.encoding?.rawValue ?? (m.isYCbCr ? 4 : 5) }
        if rank(a) != rank(b) { return rank(a) < rank(b) }
        if a.bitDepth != b.bitDepth { return a.bitDepth > b.bitDepth }
        let full = { (m: DisplayColorMode) in m.colorMode.localizedCaseInsensitiveContains("FullRange") }
        return full(a) && !full(b)
    }
}

struct DisplayColorModeSnapshot: Equatable, Sendable {
    let current: DisplayColorMode
    let compatibleModes: [DisplayColorMode]
    var canSet: Bool { compatibleModes.contains { $0.id != current.id } }
}

struct DisplayTiming: Codable, Equatable, Sendable {
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double

    /// The size only: a chosen format holds at every refresh rate of that size (#384).
    func matches(_ other: DisplayTiming) -> Bool {
        width == other.width && height == other.height
            && pixelWidth == other.pixelWidth && pixelHeight == other.pixelHeight
    }
}

struct SavedColorMode: Codable, Sendable {
    let width: Int
    let height: Int
    let refreshRate: Double
    let bitDepth: Int
    let colorMode: String
    let hdrMode: String
    let timing: DisplayTiming?

    init(_ mode: DisplayColorMode, timing: DisplayTiming?) {
        width = mode.width
        height = mode.height
        refreshRate = mode.refreshRate
        bitDepth = mode.bitDepth
        colorMode = mode.colorMode
        hdrMode = mode.hdrMode
        self.timing = timing
    }

    func matchesCurrentTiming(_ current: DisplayTiming?) -> Bool {
        guard let timing else { return true }
        guard let current else { return false }
        return timing.matches(current)
    }

    /// The format at any refresh rate of the saved size: macOS picks its own at a new rate, and
    /// the choice should follow (#384).
    func matches(_ mode: DisplayColorMode) -> Bool {
        width == mode.width && height == mode.height
            && bitDepth == mode.bitDepth
            && colorMode.caseInsensitiveCompare(mode.colorMode) == .orderedSame
            && hdrMode.caseInsensitiveCompare(mode.hdrMode) == .orderedSame
    }
}
