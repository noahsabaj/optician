import Foundation
import CoreGraphics
import os

/// The display's absolute-luminance ceiling, to put built-in and DDC brightness on one scale. Apple publishes
/// SDR nits through CoreDisplay; an external publishes CTA/EDID max luminance in IORegistry as 16.16.
enum DisplayLuminanceService {
    private static let log = Logger("brightness")
    /// Below 40 nits is no display panel; above 10 000 is no nominal peak.
    private static let plausibleNits: ClosedRange<Double> = 40...10_000

    static func maximumSDRNits(displayID: CGDirectDisplayID, isBuiltin: Bool) -> Double? {
        let nits = isBuiltin ? builtinMaximumSDRNits(displayID: displayID) : externalMaximumNits(displayID: displayID)
        log.notice("display \(displayID, privacy: .public): nominal peak \(nits.map { String(Int($0)) } ?? "unknown", privacy: .public) nits, combined brightness \(nits == nil ? "proportional" : "by luminance", privacy: .public)")
        return nits
    }

    private static func builtinMaximumSDRNits(displayID: CGDirectDisplayID) -> Double? {
        guard let dictionary = CGHelpers.coreDisplayInfo(for: displayID) else { return nil }
        // Non-reference is the normal XDR preset; the reference peak is the fallback for fixed-luminance presets.
        for key in ["NonReferencePeakSDRLuminance", "ReferencePeakSDRLuminance"] {
            if let value = number(dictionary[key]), plausibleNits.contains(value) { return value }
        }
        return nil
    }

    /// Pairs the framebuffers with the displays as DDC pairing does (same parser and matcher). By the class that M1 and M2
    /// share with later Macs (#347), not by a walk of the whole registry. The order can then differ from the DDC walk's:
    /// that decides only between identical monitors, and those have the same luminance.
    private static func externalMaximumNits(displayID: CGDirectDisplayID) -> Double? {
        var nodes: [(identity: DDCServiceMatcher.Identity?, nits: Double?)] = []
        IORegistry.forEach(ofClass: "IOMobileFramebuffer") { entry in
            guard let attributes: [String: Any] = IORegistry.property("DisplayAttributes", of: entry),
                  let product = attributes["ProductAttributes"] as? [String: Any] else { return }
            nodes.append((DDCService.displayIdentity(from: product), maximumNits(in: attributes["Luminance"] as? [String: Any])))
        }
        guard !nodes.isEmpty else { return nil }
        let displays = CGHelpers.onlineDisplays().filter { !CGHelpers.isBuiltin($0) }
            .map { (id: $0, identity: DDCServiceMatcher.Identity(displayID: $0)) }
        return DDCServiceMatcher.match(services: nodes.map(\.identity), displays: displays).byDisplayID[displayID]
            .flatMap { nodes[$0].nits }
    }

    /// Unsigned 16.16 fixed point; on an HDR monitor it is the HDR peak, hence the fine-tuning ratio in settings.
    private static func maximumNits(in luminance: [String: Any]?) -> Double? {
        guard let raw = number(luminance?["Max"]), raw > 0 else { return nil }
        let nits = raw > 10_000 ? raw / 65_536.0 : raw
        return plausibleNits.contains(nits) ? nits : nil
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }
}
