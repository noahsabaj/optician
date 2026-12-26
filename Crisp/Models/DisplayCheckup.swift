import Foundation

/// What the Checkup looks at on one monitor. Plain values, so the rules below are tested without a monitor.
struct CheckupFacts: Equatable, Sendable {
    struct Mode: Equatable, Sendable {
        let id: Int32
        let width: Int
        let height: Int
        let refreshRate: Double
        let isHiDPI: Bool
    }

    let current: Mode
    /// Every mode in the panel's own shape.
    let modes: [Mode]
    let nativeWidth: Int
    /// 0 when the monitor reports no size, or one that can't be true (many TVs).
    let inchesWide: Double
    var format: DisplayLinkFormat?
    var offeredFormats: [DisplayLinkFormat] = []
    /// The format was kept in this app, so it can be handed back to macOS.
    var choseFormat = false
    /// nil while unknown.
    var hardwareBrightness: Bool?
}

struct CheckupFinding: Identifiable, Equatable, Sendable {
    enum Topic: String, Sendable { case color, sharpness, size, motion, brightness }
    enum Level: String, Sendable { case problem, idea, good }
    enum Fix: Equatable, Sendable {
        case format(DisplayLinkFormat)
        case mode(Int32)
        /// Back to the format macOS picks.
        case automaticFormat
    }

    let topic: Topic
    let level: Level
    let title: String
    var detail: String?
    /// The same fact in expert terms.
    var technical: String?
    var fix: Fix?
    var id: String { topic.rawValue }
}

/// Turns the facts about a monitor into plain sentences, and a fix where there is one. A preference is an idea,
/// not a problem: "problem" is for a picture that is worse than the hardware allows.
enum DisplayCheckup {
    /// Points per inch at which text is about the size Apple's own desktop displays show it.
    private static let comfortable = 110.0
    private static let comfortableRange = 90.0...130.0
    /// From here up a panel has enough pixels for 2x text at a usable size.
    private static let retinaDensity = 140.0

    /// Problems first, then ideas, then what is fine.
    static func findings(for facts: CheckupFacts) -> [CheckupFinding] {
        let all = [color(facts), sharpness(facts), size(facts), motion(facts), brightness(facts)].compactMap { $0 }
        return [.problem, .idea, .good].flatMap { level in all.filter { $0.level == level } }
    }

    static func summary(_ findings: [CheckupFinding]) -> String {
        switch findings.filter({ $0.level != .good }).count {
        case 0: return String(localized: "All good")
        case 1: return String(localized: "1 suggestion")
        case let count: return String(localized: "\(count) suggestions")
        }
    }

    /// nil in HDR, where the right format depends on what is playing.
    private static func color(_ facts: CheckupFacts) -> CheckupFinding? {
        guard let format = facts.format, format.isSDR else { return nil }
        if let better = format.upgrade(in: facts.offeredFormats) {
            let smeared = format.halvesColorDetail
            return CheckupFinding(
                topic: .color, level: smeared ? .problem : .idea,
                title: smeared ? String(localized: "Colored text may look smeared")
                    : String(localized: "The color signal could be more exact"),
                detail: smeared
                    ? String(localized: "To save room on the cable, the signal leaves out color detail. A complete signal is available.")
                    // swiftlint:disable:next line_length - localized literal, splitting would change its catalog key
                    : String(localized: "macOS chose a signal made for TVs. This monitor also takes the one made for computers. The difference can be too small to see."),
                technical: "\(format.label) → \(better.label)", fix: .format(better))
        }
        return CheckupFinding(
            topic: .color, level: .good,
            title: format.isFullRGB ? String(localized: "The color signal is exact")
                : String(localized: "This is the best color signal on offer"),
            technical: format.label, fix: facts.choseFormat ? .automaticFormat : nil)
    }

    private static func sharpness(_ facts: CheckupFacts) -> CheckupFinding? {
        let now = facts.current
        if now.isHiDPI {
            return CheckupFinding(topic: .sharpness, level: .good, title: String(localized: "Text is sharp"),
                                  technical: "\(size(now)), HiDPI")
        }
        if now.width < facts.nativeWidth {
            let better = nearest(facts.modes.filter { $0.isHiDPI && $0.width == now.width && $0.height == now.height }, facts)
                ?? nearest(facts.modes.filter { !$0.isHiDPI && $0.width == facts.nativeWidth }, facts)
            return CheckupFinding(
                topic: .sharpness, level: .problem, title: String(localized: "The picture is blurrier than it needs to be"),
                detail: String(localized: "The Mac is sending fewer pixels than this monitor has."),
                technical: size(now), fix: better.map { .mode($0.id) })
        }
        if facts.inchesWide > 0, Double(facts.nativeWidth) / facts.inchesWide >= retinaDensity,
           let better = comfortableMode(facts, where: { $0.width < now.width }) {
            return CheckupFinding(
                topic: .sharpness, level: .problem, title: String(localized: "Text could be sharper"),
                detail: String(localized: "This monitor has enough pixels for Retina text, but it is turned off."),
                technical: "\(size(now)) → \(size(better)), HiDPI", fix: .mode(better.id))
        }
        return CheckupFinding(topic: .sharpness, level: .good,
                              title: String(localized: "The picture is as sharp as this monitor allows"), technical: size(now))
    }

    /// Only for a sharp picture on a panel of known size: until then sharpness is the thing to fix.
    private static func size(_ facts: CheckupFacts) -> CheckupFinding? {
        let now = facts.current
        guard facts.inchesWide > 0, now.isHiDPI else { return nil }
        let density = Double(now.width) / facts.inchesWide
        if density < comfortableRange.lowerBound, let better = comfortableMode(facts, where: { $0.width > now.width }) {
            let more = percent(Double(better.width * better.height) / Double(now.width * now.height))
            let shown = size(better)
            return CheckupFinding(
                topic: .size, level: .idea, title: String(localized: "There is room for more"),
                detail: better.width * 2 == facts.nativeWidth
                    ? String(localized: "Text and windows are larger than usual on a screen this size. \(shown) fits \(more)% more.")
                    : String(localized: "Text and windows are larger than usual on a screen this size. \(shown) fits \(more)% more. Text gets slightly softer."),
                technical: "\(size(now)) → \(shown)", fix: .mode(better.id))
        }
        if density > comfortableRange.upperBound, let better = comfortableMode(facts, where: { $0.width < now.width }) {
            let larger = percent(Double(now.width) / Double(better.width))
            let shown = size(better)
            return CheckupFinding(
                topic: .size, level: .idea, title: String(localized: "Everything is rather small"),
                detail: String(localized: "\(shown) makes text and windows \(larger)% larger."),
                technical: "\(size(now)) → \(shown)", fix: .mode(better.id))
        }
        return CheckupFinding(topic: .size, level: .good, title: String(localized: "Text is a comfortable size"),
                              technical: size(now))
    }

    private static func motion(_ facts: CheckupFacts) -> CheckupFinding? {
        let now = facts.current
        guard now.refreshRate > 0 else { return nil }
        let best = facts.modes
            .filter { $0.width == now.width && $0.height == now.height && $0.isHiDPI == now.isHiDPI }
            .max { $0.refreshRate < $1.refreshRate }
        // macOS reports 59.94 for a listed 60.
        if let best, best.refreshRate - now.refreshRate > 1.5 {
            let top = RefreshRateFormat.label(best.refreshRate), rate = RefreshRateFormat.label(now.refreshRate)
            return CheckupFinding(
                topic: .motion, level: .idea, title: String(localized: "Movement could be smoother"),
                detail: String(localized: "This monitor can run at \(top). It is set to \(rate)."),
                technical: "\(rate) → \(top)", fix: .mode(best.id))
        }
        return CheckupFinding(topic: .motion, level: .good, title: String(localized: "The refresh rate is at its highest"),
                              technical: RefreshRateFormat.label(now.refreshRate))
    }

    private static func brightness(_ facts: CheckupFacts) -> CheckupFinding? {
        guard let works = facts.hardwareBrightness else { return nil }
        if works {
            return CheckupFinding(topic: .brightness, level: .good, title: String(localized: "Brightness control works"),
                                  technical: "DDC/CI")
        }
        return CheckupFinding(
            topic: .brightness, level: .idea, title: String(localized: "This monitor ignores brightness commands"),
            // swiftlint:disable:next line_length - localized literal, splitting would change its catalog key
            detail: String(localized: "The picture is dimmed instead of the backlight. Another cable or port may help, or turning on DDC/CI in the monitor's own menu."),
            technical: "DDC/CI")
    }

    // MARK: - Choosing a size

    /// The HiDPI size closest to `comfortable`; nil when none lands in the comfortable range.
    private static func comfortableMode(_ facts: CheckupFacts, where fits: (CheckupFacts.Mode) -> Bool) -> CheckupFacts.Mode? {
        let density = { (mode: CheckupFacts.Mode) in Double(mode.width) / facts.inchesWide }
        let candidates = facts.modes.filter { $0.isHiDPI && fits($0) && comfortableRange.contains(density($0)) }
        guard let best = candidates.min(by: { abs(density($0) - comfortable) < abs(density($1) - comfortable) }) else { return nil }
        return nearest(candidates.filter { $0.width == best.width && $0.height == best.height }, facts)
    }

    /// The mode that keeps the refresh rate in use, or comes closest.
    private static func nearest(_ modes: [CheckupFacts.Mode], _ facts: CheckupFacts) -> CheckupFacts.Mode? {
        modes.min { abs($0.refreshRate - facts.current.refreshRate) < abs($1.refreshRate - facts.current.refreshRate) }
    }

    private static func size(_ mode: CheckupFacts.Mode) -> String { "\(mode.width) × \(mode.height)" }
    private static func percent(_ ratio: Double) -> Int { Int(((ratio - 1) * 100).rounded()) }
}
