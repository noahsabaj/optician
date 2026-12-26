import CoreGraphics
import Foundation

/// Gathers the facts for DisplayCheckup and runs its fixes. Every fix is a DisplayTrial, so it undoes itself.
@MainActor
enum DisplayCheckupService {
    /// External monitors: the built-in's modes and signal are Apple's to get right.
    static func displays(in all: [DisplayInfo]) -> [DisplayInfo] {
        all.filter { !$0.isBuiltin && !VirtualDisplayService.shared.isVirtualDisplay($0.displayID) }
    }

    /// Empty until the display's modes have loaded.
    static func findings(for display: DisplayInfo) -> [CheckupFinding] {
        facts(for: display).map(DisplayCheckup.findings) ?? []
    }

    /// nil when the fix no longer applies, for instance after another display change.
    static func run(_ fix: CheckupFinding.Fix, on display: DisplayInfo) async -> DisplayTrialOutcome? {
        switch fix {
        case .format(let format):
            let modes = DisplayColorModeService.shared.snapshot(for: display)?.compatibleModes ?? []
            guard let mode = modes.first(where: format.matches) else { return nil }
            return await DisplayColorModeService.shared.tryMode(mode, for: display)
        case .automaticFormat:
            return await DisplayColorModeService.shared.useAutomaticMode(for: display) == nil ? .failed : .kept
        case .mode(let id):
            guard let mode = display.availableModes.first(where: { $0.id == id }) else { return nil }
            return await ResolutionService.shared.tryMode(mode, for: display)
        }
    }

    private static func facts(for display: DisplayInfo) -> CheckupFacts? {
        let id = display.displayID
        // A size drawn on a hidden virtual display (Smooth Scaling) is not one of the monitor's own modes.
        guard let current = display.currentDisplayMode, !display.availableModes.isEmpty,
              CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay else { return nil }
        let formats = DisplayLinkService.formats(for: id)
        let aspect = display.nativeAspect
        return CheckupFacts(
            current: fact(current),
            modes: display.availableModes
                .filter { DisplayModeGeometry.matchesNativeAspect(width: $0.width, height: $0.height, nativeAspect: aspect) }
                .map(fact),
            nativeWidth: display.nativeResolution.width,
            inchesWide: inchesWide(display),
            format: formats?.current,
            offeredFormats: formats?.offered ?? [],
            choseFormat: DisplayColorModeService.shared.hasSavedMode(for: display),
            hardwareBrightness: hardwareBrightness(display))
    }

    private static func fact(_ mode: DisplayMode) -> CheckupFacts.Mode {
        .init(id: mode.id, width: mode.width, height: mode.height, refreshRate: mode.refreshRate, isHiDPI: mode.isHiDPI)
    }

    /// TVs often report a size of 16 × 9 cm or metres; a turned display's width is its height.
    private static func inchesWide(_ display: DisplayInfo) -> Double {
        let size = CGDisplayScreenSize(display.displayID)
        guard !display.isRotated, size.height > 0,
              abs(size.width / size.height - display.nativeAspect) < 0.15 else { return 0 }
        let inches = size.width / 25.4
        return (10...50).contains(inches) ? inches : 0
    }

    private static func hardwareBrightness(_ display: DisplayInfo) -> Bool? {
        guard !display.ddcOff else { return nil }
        switch BrightnessService.shared.brightnessBackend(for: display) {
        case .builtin, .ddc: return true
        case .software:
            // Dimmed by choice or by HDR says nothing about the monitor.
            let row = BrightnessService.shared.brightnessControlRow(for: display)
            return row.visible && !row.fallback ? nil : false
        case .unknown: return nil
        }
    }
}
