import CoreGraphics
import Foundation

final class MirrorService: @unchecked Sendable {
    static let shared = MirrorService()
    private init() {}

    // MARK: - Query

    func mirrorSource(for displayID: CGDirectDisplayID) -> CGDirectDisplayID? {
        let source = CGDisplayMirrorsDisplay(displayID)
        guard source != kCGNullDirectDisplay else { return nil }
        return source
    }

    // MARK: - Enable

    @discardableResult
    func enableMirror(source: CGDirectDisplayID, target: CGDirectDisplayID) async -> Bool {
        // Mirroring a display onto itself is invalid and causes undefined CG behaviour.
        guard source != target else {
            return false
        }
        return await setMirror(of: target, to: source)
    }

    // MARK: - Query (source perspective)

    func mirrorTargets(of sourceID: CGDirectDisplayID) -> CGDirectDisplayID? {
        CGHelpers.onlineDisplays().first { $0 != sourceID && CGDisplayMirrorsDisplay($0) == sourceID }
    }

    // MARK: - Disable

    @discardableResult
    func disableMirror(displayID: CGDirectDisplayID) async -> Bool {
        await setMirror(of: displayID, to: kCGNullDirectDisplay)
    }

    private func setMirror(of target: CGDirectDisplayID, to source: CGDirectDisplayID) async -> Bool {
        await CGHelpers.configureDisplays(.forSession) { config in
            CGConfigureDisplayMirrorOfDisplay(config, target, source)
            return true
        }
    }
}
