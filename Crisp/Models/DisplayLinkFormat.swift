import Foundation

/// How a pixel's color is sent: WindowServer's numbers, from the most color detail to the least.
enum LinkEncoding: UInt32, CaseIterable {
    case rgb, ycbcr444, ycbcr422, ycbcr420

    /// In the Color Mode menu, and what CADisplay's own name for it contains.
    private var names: (label: String, word: String) {
        switch self {
        case .rgb: ("RGB", "rgb")
        case .ycbcr444: ("YCbCr 4:4:4", "444")
        case .ycbcr422: ("YCbCr 4:2:2", "422")
        case .ycbcr420: ("YCbCr 4:2:0", "420")
        }
    }
    var label: String { names.label }
    var word: String { names.word }
}

/// How a picture travels over the cable: WindowServer's link description, field for field, so a value read
/// from macOS goes back unchanged.
struct DisplayLinkFormat: Equatable, Hashable, Sendable {
    let bits: UInt32
    let range: UInt32     // 1 full, 0 limited
    let eotf: UInt32      // 0 SDR
    let encoding: UInt32  // LinkEncoding's number

    var isSDR: Bool { eotf == 0 }
    var isFullRGB: Bool { encoding == 0 && range == 1 }
    /// 4:2:2 and 4:2:0 carry color at half the resolution or less, which smears colored text.
    var halvesColorDetail: Bool { encoding >= 2 }

    /// The 16 bytes go to WindowServer by value, in two registers.
    var registers: (UInt64, UInt64) {
        (UInt64(bits) | UInt64(range) << 32, UInt64(eotf) | UInt64(encoding) << 32)
    }

    /// "RGB, Full Range, 8-bit", in the words of the Color Mode menu.
    var label: String {
        [LinkEncoding(rawValue: encoding)?.label ?? "?", Self.label(fullRange: range == 1), Self.label(bitDepth: Int(bits))]
            .joined(separator: ", ")
    }

    static func label(fullRange: Bool) -> String {
        fullRange ? String(localized: "Full Range") : String(localized: "Limited Range")
    }

    static func label(bitDepth: Int) -> String {
        String(format: NSLocalizedString("%d-bit", comment: "Display color mode bit depth"), bitDepth)
    }

    /// The full-range RGB format worth suggesting instead; nil when there is nothing to gain. Bit depth is not
    /// traded away, except to get color detail back: text suffers more from that than gradients do from 8-bit.
    func upgrade(in offered: [DisplayLinkFormat]) -> DisplayLinkFormat? {
        guard isSDR, !isFullRGB else { return nil }
        let least = halvesColorDetail ? 8 : bits
        return offered.filter { $0.isSDR && $0.isFullRGB && $0.bits >= least }.max { $0.bits < $1.bits }
    }

    /// CADisplay names the same format in words.
    func matches(_ mode: DisplayColorMode) -> Bool {
        let name = mode.colorMode.lowercased()
        guard let encoding = LinkEncoding(rawValue: encoding), name.contains(encoding.word) else { return false }
        return Int(bits) == mode.bitDepth
            && (range == 1) == name.contains("fullrange")
            && isSDR == (mode.hdrMode.caseInsensitiveCompare("SDR") == .orderedSame)
    }
}
