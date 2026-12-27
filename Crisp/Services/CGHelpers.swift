import Foundation
import CoreGraphics
import ColorSync // CGDisplayCreateUUIDFromDisplayID
import IOKit

@_silgen_name("CGDisplayIOServicePort")
private func CGDisplayIOServicePort(_ display: CGDirectDisplayID) -> io_service_t

private let coreDisplayInfoDictionary = privateSymbol(
    PrivateFramework.coreDisplay, "CoreDisplay_DisplayCreateInfoDictionary",
    as: (@convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?).self)

enum CGHelpers {

    /// Online displays, in CoreGraphics order; empty when the call fails.
    static func onlineDisplays() -> [CGDirectDisplayID] {
        displayList(CGGetOnlineDisplayList)
    }

    /// Active displays, in CoreGraphics order; empty when the call fails.
    static func activeDisplays() -> [CGDirectDisplayID] {
        displayList(CGGetActiveDisplayList)
    }

    /// Every display the window server knows, those that are off included. Those have no UUID: find them by ID.
    static func knownDisplays() -> [CGDirectDisplayID] {
        displayList(SLSGetDisplayList)
    }

    static func onlineDisplay(uuid: String) -> CGDirectDisplayID? {
        onlineDisplays().first { uuidString(for: $0) == uuid }
    }

    static func knownDisplay(uuid: String) -> CGDirectDisplayID? {
        knownDisplays().first { uuidString(for: $0) == uuid }
    }

    private static func displayList(
        _ get: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError
    ) -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard get(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard get(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// nil while the display is offline or disabled: CoreGraphics has no UUID for it then.
    static func uuidString(for displayID: CGDirectDisplayID) -> String? {
        guard let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID) else { return nil }
        return CFUUIDCreateString(nil, cfUUID.takeRetainedValue()) as String?
    }

    /// CoreGraphics answers -1, not 0, for an ID it doesn't know.
    static func isBuiltin(_ displayID: CGDirectDisplayID) -> Bool { CGDisplayIsBuiltin(displayID) == 1 }
    static func isOnline(_ displayID: CGDirectDisplayID) -> Bool { CGDisplayIsOnline(displayID) == 1 }

    /// Every mode CoreGraphics lists, the duplicates at low resolution included.
    static func allModes(of displayID: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        return CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] ?? []
    }

    /// CoreDisplay's facts about a display.
    static func coreDisplayInfo(for displayID: CGDirectDisplayID) -> [String: Any]? {
        coreDisplayInfoDictionary?(displayID)?.takeRetainedValue() as? [String: Any]
    }

    /// Not retained, so don't release it.
    static func ioServicePort(for displayID: CGDirectDisplayID) -> io_service_t? {
        let port = CGDisplayIOServicePort(displayID)
        return port == 0 ? nil : port
    }

    /// One display transaction. False when it could not begin, `change` refused or the commit failed. Blocks on
    /// the window server.
    static func transaction(_ scope: CGConfigureOption, _ change: (CGDisplayConfigRef) -> Bool) -> Bool {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        if change(config), CGCompleteDisplayConfiguration(config, scope) == .success { return true }
        // Frees the config, which Complete does only when it succeeds.
        CGCancelDisplayConfiguration(config)
        return false
    }

    /// `transaction` off the main thread, waited for up to 10 s.
    static func configureDisplays(
        _ scope: CGConfigureOption, _ change: @escaping @Sendable (CGDisplayConfigRef) -> Bool
    ) async -> Bool {
        await runWithTimeout(seconds: 10, fallback: false) { transaction(scope, change) }
    }

    /// Looks every 100 ms, `tries` times at most. False when `condition` never held.
    static func poll(
        _ tries: Int, isolation: isolated (any Actor)? = #isolation, until condition: () async -> Bool
    ) async -> Bool {
        for _ in 0..<tries {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    /// Runs a blocking call with a timeout, returning `fallback`; for CoreGraphics/WindowServer IPC that
    /// can hang.
    static func runWithTimeout<T: Sendable>(
        seconds: Double,
        fallback: T,
        operation: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { cont in
            let once = ResumeOnce()

            DispatchQueue.global(qos: .userInitiated).async {
                let result = operation()
                if once.claim() { cont.resume(returning: result) }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                if once.claim() { cont.resume(returning: fallback) }
            }
        }
    }
}

/// Hands the continuation to whichever of the two closures gets there first. A captured
/// `var` reads as a race to the compiler even when a lock guards it, so it lives in here.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !resumed else { return false }
        resumed = true
        return true
    }
}
