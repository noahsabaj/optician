import CoreGraphics
import Foundation
import IOKit
import os

/// GPU dithering per display on Apple Silicon (#381): the `enableDither` property on the display's
/// `IOMobileFramebufferAP` entry, settable by a non-root app. macOS turns it back on at restart, reconnect
/// and sometimes wake, so Crisp rewrites the choice. Setting one entry leaves the others alone (measured
/// 2026-12-20 on macOS 27.3). Intel has no such entry.
@MainActor
final class DitherService {
    static let shared = DitherService()
    private static let log = Logger("display")

    private static let offKey = "crisp.ditherOffUUIDs"
    private static let property = "enableDither"

    private var offUUIDs: Set<String> {
        get { UserDefaults.standard.savedSet(Self.offKey) }
        set { UserDefaults.standard.save(newValue, forKey: Self.offKey) }
    }

    /// The user's choice, or nil when the display has no dithering entry (Intel, DisplayLink).
    func isOn(for display: DisplayInfo) -> Bool? {
        guard let entry = entry(for: display.displayID) else { return nil }
        IOObjectRelease(entry)
        return !offUUIDs.contains(display.displayUUID)
    }

    func set(_ on: Bool, for display: DisplayInfo) {
        if on { offUUIDs.remove(display.displayUUID) } else { offUUIDs.insert(display.displayUUID) }
        write(on, displayID: display.displayID)
    }

    /// Writes "off" again for each display the user turned it off for: at launch, after a display is added
    /// (a second later, when its entry has its attributes) and at wake.
    func reapply(after delay: TimeInterval = 0) {
        let off = offUUIDs
        guard !off.isEmpty else { return }
        Task { @MainActor in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            for display in DisplayManagerAccessor.shared.displays where off.contains(display.displayUUID) {
                self.write(false, displayID: display.displayID)
            }
        }
    }

    private func write(_ on: Bool, displayID: CGDirectDisplayID) {
        guard let entry = entry(for: displayID) else { return }
        defer { IOObjectRelease(entry) }
        guard IORegistry.property(Self.property, of: entry) != on else { return }
        let result = IORegistryEntrySetCFProperty(entry, Self.property as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
        Self.log.notice("display \(displayID, privacy: .public): GPU dithering \(on ? "on" : "off", privacy: .public), result \(result, privacy: .public)")
    }

    /// The display's framebuffer entry, retained (the caller releases it). Externals pair
    /// the way DDC channels do (DDCServiceMatcher); the built-in is the entry not marked external.
    private func entry(for displayID: CGDirectDisplayID) -> io_service_t? {
        var builtin: io_service_t?
        var externals: [(entry: io_service_t, identity: DDCServiceMatcher.Identity)] = []
        IORegistry.forEach(ofClass: "IOMobileFramebufferAP") { entry in
            // Only entries with a display on them: an unused output could take a display by order.
            guard let attributes: [String: Any] = IORegistry.property("DisplayAttributes", of: entry) else { return }
            if IORegistry.property("external", of: entry) != true {
                guard builtin == nil else { return }
                builtin = entry
            } else if let product = attributes["ProductAttributes"] as? [String: Any],
                      let identity = DDCService.displayIdentity(from: product) {
                externals.append((entry, identity))
            } else {
                return
            }
            IOObjectRetain(entry)
        }
        var found = builtin
        if !CGHelpers.isBuiltin(displayID) {
            let displays = DisplayManagerAccessor.shared.displays.filter { !$0.isBuiltin }
                .map { (id: $0.displayID, identity: DDCServiceMatcher.Identity(displayID: $0.displayID)) }
            let match = DDCServiceMatcher.match(services: externals.map(\.identity), displays: displays)
            found = match.ambiguous ? nil : match.byDisplayID[displayID].map { externals[$0].entry }
        }
        for entry in externals.map(\.entry) + [builtin].compactMap({ $0 }) where entry != found { IOObjectRelease(entry) }
        return found
    }
}
