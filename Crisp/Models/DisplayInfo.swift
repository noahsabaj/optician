import Foundation
import CoreGraphics
import IOKit
import AppKit

/// What moves at every step of a fade or a drag, up to 125 times a second. Apart from the display, so that only a
/// view that shows a level is drawn again with it.
@MainActor
final class DisplayLevels: ObservableObject {
    @Published fileprivate(set) var brightness: Double
    /// 100 normally; above 100 while Extra Brightness is on, where 100...maxBrightness maps to the EDR
    /// overlay boost.
    @Published fileprivate(set) var maxBrightness = 100.0
    @Published fileprivate(set) var volume: Double

    fileprivate init(brightness: Double, volume: Double) {
        self.brightness = brightness
        self.volume = volume
    }
}

@MainActor
class DisplayInfo: ObservableObject, Identifiable {
    nonisolated var id: CGDirectDisplayID { displayID }
    let displayID: CGDirectDisplayID
    @Published var name: String
    @Published var isBuiltin: Bool
    @Published var isMain: Bool
    @Published var isOnline: Bool
    @Published var bounds: CGRect
    @Published var pixelWidth: Int
    @Published var pixelHeight: Int
    let levels: DisplayLevels
    var brightness: Double {
        get { levels.brightness }
        set {
            levels.brightness = newValue
            persistBrightnessIfNeeded()
        }
    }
    private var persistedBrightness: Double?
    var maxBrightness: Double {
        get { levels.maxBrightness }
        set { levels.maxBrightness = newValue }
    }
    var volume: Double {
        get { levels.volume }
        set {
            levels.volume = newValue
            persistVolumeIfNeeded()
        }
    }
    private var persistedVolume: Double?
    /// True once a DDC read of VCP 0x62 succeeded. Gates the volume slider and key routing.
    @Published var volumeSupported: Bool = false
    /// Hardware Control switch off: Crisp sends this display no DDC (#346).
    @Published var ddcOff: Bool = false
    @Published var availableModes: [DisplayMode] {
        didSet {
            let native = availableModes.filter { !$0.isHiDPI }.max { $0.width * $0.height < $1.width * $1.height }
            nativeResolution = (native?.width ?? pixelWidth, native?.height ?? pixelHeight)
        }
    }
    @Published var currentDisplayMode: DisplayMode?
    let vendorNumber: UInt32
    let modelNumber: UInt32
    let serialNumber: UInt32
    /// The UUID macOS gave this ID: with the numbers above, what tells a swapped ID, which gets a new entry. Kept,
    /// because macOS has none for a display that is off, and read again at each change (refreshKept). nil only until
    /// macOS has one for a display that just came.
    private(set) var uuid: String?
    /// macOS drives this backlight itself (built-in, Studio Display): Crisp follows via
    /// DisplayServices, not DDC.
    let hasNativeBrightness: Bool
    /// Nominal SDR ceiling in nits, only to scale combined brightness across panels. Filled by loadDetails.
    @Published var nominalMaxNits: Double?

    var displayUUID: String {
        if uuid == nil { uuid = CGHelpers.uuidString(for: displayID) }
        return uuid ?? "v\(vendorNumber)-m\(modelNumber)-s\(serialNumber)"
    }

    /// The size in use. The pixel size is from when the entry was made.
    var currentSize: (width: Int, height: Int) {
        (currentDisplayMode?.width ?? pixelWidth, currentDisplayMode?.height ?? pixelHeight)
    }

    /// The highest non-HiDPI resolution, in CG's rotated space (portrait on a 90/270 display, like
    /// availableModes). The pixel size until those are loaded.
    private(set) var nativeResolution: (width: Int, height: Int)

    /// nativeResolution's width over height; 0 when unknown.
    var nativeAspect: Double {
        let (w, h) = nativeResolution
        return h > 0 ? Double(w) / Double(h) : 0
    }

    var isRotated: Bool {
        Int(CGDisplayRotation(displayID).rounded()) % 180 != 0
    }

    /// nativeResolution in the panel's unrotated scanout space: the scale-resolutions override plist
    /// describes the hardware, so plist writes use these dims; mode-list comparisons stay rotated.
    var panelNativeResolution: (width: Int, height: Int) {
        let (w, h) = nativeResolution
        return isRotated ? (h, w) : (w, h)
    }

    init(displayID: CGDirectDisplayID) {
        self.displayID = displayID
        let builtin = CGDisplayIsBuiltin(displayID) != 0
        self.isBuiltin = builtin
        self.isMain = CGDisplayIsMain(displayID) != 0
        self.isOnline = CGDisplayIsOnline(displayID) != 0
        self.ddcOff = DDCService.isOff(displayID)
        self.bounds = CGDisplayBounds(displayID)
        let size = (width: CGDisplayPixelsWide(displayID), height: CGDisplayPixelsHigh(displayID))
        self.pixelWidth = size.width
        self.pixelHeight = size.height
        self.nativeResolution = size
        // Seed from the last brightness seen: a reconnect or displayID reshuffle must not park the
        // slider on a fictional 50 that the next click would write; BrightnessService corrects it once
        // DDC lands.
        let uuid = CGHelpers.uuidString(for: displayID)
        self.uuid = uuid
        let seed = uuid.flatMap { SettingsService.shared.brightness(forDisplayUUID: $0) }
        self.persistedBrightness = seed
        // Same for volume: a monitor whose first reads fail must not sit at 0, where Volume Up would write 6.
        let volumeSeed = builtin ? nil : uuid.flatMap { SettingsService.shared.volume(forDisplayUUID: $0) }
        self.persistedVolume = volumeSeed
        self.levels = DisplayLevels(brightness: seed ?? 50.0, volume: volumeSeed ?? 0)
        self.availableModes = []
        self.currentDisplayMode = DisplayMode.currentMode(for: displayID, findingVariable: false)  // see loadDetails
        let vendor = CGDisplayVendorNumber(displayID)
        let model = CGDisplayModelNumber(displayID)
        self.vendorNumber = vendor
        self.modelNumber = model
        self.serialNumber = CGDisplaySerialNumber(displayID)
        self.hasNativeBrightness = BrightnessService.hasNativeBrightness(displayID)

        if builtin {
            self.name = String(localized: "Built-in Display")
        } else {
            // String(displayID), not the raw UInt32: numeric interpolation makes a key that never
            // matches the catalog's "Display %@" entry.
            self.name = NSScreen.screen(for: displayID)?.localizedName ?? String(localized: "Display \(String(displayID))")
        }

    }

    /// Records this display's brightness for next time. Externals only: the built-in reports its
    /// real level at once and its auto-adjust would write every step. Boost values (>100) are skipped.
    private func persistBrightnessIfNeeded() {
        guard !isBuiltin, brightness <= 100.0 else { return }
        guard abs(brightness - (persistedBrightness ?? -1)) >= 1.0 else { return }
        persistedBrightness = brightness
        SettingsService.shared.setBrightness(brightness, forDisplayUUID: displayUUID)
    }

    private func persistVolumeIfNeeded() {
        guard !isBuiltin else { return }
        guard abs(volume - (persistedVolume ?? -1)) >= 1.0 else { return }
        persistedVolume = volume
        SettingsService.shared.setVolume(volume, forDisplayUUID: displayUUID)
    }

    /// What changes while the entry stays: position, main flag, and the UUID of a monitor that first showed a
    /// placeholder identity (#91), not of one that shows it for a moment. As in reloadCurrentMode, only a value that
    /// changed is published: each publish redraws every view of the display.
    func refreshKept() {
        if ScreenCount.hasPanel(vendor: CGDisplayVendorNumber(displayID), model: CGDisplayModelNumber(displayID)),
           let live = CGHelpers.uuidString(for: displayID) { uuid = live }
        let bounds = CGDisplayBounds(displayID)
        if bounds != self.bounds { self.bounds = bounds }
        refreshMainFlag()
    }

    func refreshMainFlag() {
        let isMain = CGDisplayIsMain(displayID) != 0
        if isMain != self.isMain { self.isMain = isMain }
    }

    /// The mode on screen, read off the main thread. A mirrored display answers with its Smooth Scaling stop (#434).
    func reloadCurrentMode() async {
        let displayID = self.displayID
        let own = await Task.detached(priority: .userInitiated) { DisplayMode.currentMode(for: displayID) }.value
        let mode = MirroredModeService.shared.stopMode(for: displayID) ?? own
        if mode != currentDisplayMode { currentDisplayMode = mode }
    }

    func loadDetails() async {
        let displayID = self.displayID

        let modes = await Task.detached(priority: .userInitiated) {
            DisplayMode.availableModes(for: displayID)
        }.value

        self.availableModes = modes
        // The mode was first read on the main thread, without knowing this.
        if modes.first(where: { $0.id == currentDisplayMode?.id })?.isVariableRefresh == true,
           currentDisplayMode?.isVariableRefresh == false {
            currentDisplayMode?.isVariableRefresh = true
        }

        let builtin = self.isBuiltin
        self.nominalMaxNits = await Task.detached(priority: .userInitiated) {
            DisplayLuminanceService.maximumSDRNits(displayID: displayID, isBuiltin: builtin)
        }.value
    }
}

extension Sequence<DisplayInfo> {
    func withID(_ id: CGDirectDisplayID) -> DisplayInfo? { first { $0.displayID == id } }
    @MainActor func withUUID(_ uuid: String) -> DisplayInfo? { first { $0.displayUUID == uuid } }
}
