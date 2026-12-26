import CoreGraphics
import Foundation

/// Reads and sets the signal format in WindowServer's own display transaction. CADisplay's setter changes the
/// link behind WindowServer's back, so its change outlives a crash and is lost at the next reconnect. Here a
/// trial belongs to this process, and macOS takes it back if the app dies; a kept format is saved by macOS
/// itself (measured on 27.4, docs/display-notes.md, "Signal format").
enum DisplayLinkService {
    struct Formats: Equatable, Sendable {
        let current: DisplayLinkFormat
        let offered: [DisplayLinkFormat]
    }

    private typealias CurrentMode = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Int32>) -> CGError
    private typealias FormatCount = @convention(c) (CGDirectDisplayID, Int32, UnsafeMutablePointer<Int32>) -> CGError
    private typealias FormatList = @convention(c) (
        CGDirectDisplayID, Int32, UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>
    ) -> CGError
    private typealias Configure = @convention(c) (CGDisplayConfigRef, CGDirectDisplayID, UInt64, UInt64) -> CGError

    private static let currentMode = privateSymbol(
        PrivateFramework.skyLight, "SLSGetCurrentDisplayMode", as: CurrentMode.self)
    private static let formatCount = privateSymbol(
        PrivateFramework.skyLight, "SLSGetDisplayOutputModeCount", as: FormatCount.self)
    private static let formatList = privateSymbol(
        PrivateFramework.skyLight, "SLSGetDisplayOutputModeLinkDescriptions", as: FormatList.self)
    private static let configure = privateSymbol(
        PrivateFramework.skyLight, "SLSConfigureDisplayOutputMode", as: Configure.self)

    /// The format in use and every one offered at the current size and refresh rate; nil when this macOS lacks
    /// the calls or the display has no list.
    static func formats(for displayID: CGDirectDisplayID) -> Formats? {
        let limit = 64
        var mode: Int32 = -1, count: Int32 = 0, index: Int32 = -1
        guard configure != nil, let currentMode, let formatCount, let formatList,
              currentMode(displayID, &mode) == .success,
              formatCount(displayID, mode, &count) == .success, (1...Int32(limit)).contains(count) else { return nil }
        // Four numbers per format, with room to spare: the call isn't told the buffer's size.
        var raw = [UInt32](repeating: 0, count: limit * 4)
        guard formatList(displayID, mode, &raw, &count, &index) == .success,
              (1...Int32(limit)).contains(count), (0..<count).contains(index) else { return nil }
        let offered = (0..<Int(count)).map {
            DisplayLinkFormat(bits: raw[$0 * 4], range: raw[$0 * 4 + 1], eotf: raw[$0 * 4 + 2], encoding: raw[$0 * 4 + 3])
        }
        return Formats(current: offered[Int(index)], offered: offered)
    }

    /// Blocks while the link retrains, for up to two seconds: call it off the main thread, and only with a
    /// format from `formats(for:)`.
    static func apply(_ format: DisplayLinkFormat, to displayID: CGDirectDisplayID, scope: CGConfigureOption) -> Bool {
        var config: CGDisplayConfigRef?
        guard let configure, CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        let (low, high) = format.registers
        guard configure(config, displayID, low, high) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, scope) == .success
    }

    /// `apply` with the usual cap on a WindowServer call, then a wait until macOS reports the format in use.
    static func set(_ format: DisplayLinkFormat, on displayID: CGDirectDisplayID, scope: CGConfigureOption) async -> Bool {
        guard await CGHelpers.runWithTimeout(seconds: 10, fallback: false, operation: {
            apply(format, to: displayID, scope: scope)
        }) else { return false }
        for _ in 0..<20 {
            if formats(for: displayID)?.current == format { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}
