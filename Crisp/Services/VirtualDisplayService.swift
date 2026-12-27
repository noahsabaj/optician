import CoreGraphics
import Foundation

// ObjC objects without Sendable conformance, used sequentially (create on main, apply in background, result
// on main), so @unchecked is safe.
extension CGVirtualDisplayDescriptor: @unchecked @retroactive Sendable {}
extension CGVirtualDisplay: @unchecked @retroactive Sendable {}
extension CGVirtualDisplaySettings: @unchecked @retroactive Sendable {}

@MainActor
final class VirtualDisplayService: ObservableObject, @unchecked Sendable {
    static let shared = VirtualDisplayService()
    private init() {
        loadConfigs()
    }

    // MARK: - Config Model

    struct VirtualDisplayConfig: Codable, Identifiable, Equatable {
        let id: UUID
        var name: String
        var width: Int
        var height: Int
        var refreshRate: Double
        var hiDPI: Bool
        var autoCreate: Bool
        /// Starts at the 2x mode instead of the native 1x. Optional so older configs decode as off: `hiDPI`
        /// was always saved on and only offers 2x modes.
        var startsHiDPI: Bool?

        var productID: UInt32 {
            let bytes = id.uuid
            return UInt32(bytes.0) << 24 | UInt32(bytes.1) << 16 | UInt32(bytes.2) << 8 | UInt32(bytes.3)
        }

        var serialNumber: UInt32 {
            let bytes = id.uuid
            return UInt32(bytes.4) << 24 | UInt32(bytes.5) << 16 | UInt32(bytes.6) << 8 | UInt32(bytes.7)
        }

        var displayUUID: String {
            CrispVirtualDisplayIdentity.uuid(productID: productID, serialNumber: serialNumber)
        }

        init(id: UUID = UUID(), name: String, width: Int, height: Int,
             refreshRate: Double = 60.0, hiDPI: Bool = true, autoCreate: Bool = true) {
            self.id = id
            self.name = name
            self.width = width
            self.height = height
            self.refreshRate = refreshRate
            self.hiDPI = hiDPI
            self.autoCreate = autoCreate
        }
    }

    static let refreshRateOptions = CrispControlModel.virtualRefreshRates

    static func summary(_ config: VirtualDisplayConfig) -> String {
        "\(config.width) × \(config.height) · \(RefreshRateFormat.label(config.refreshRate))"
            + (config.startsHiDPI == true ? " · HiDPI" : "")
    }

    // MARK: - State

    @Published var configs: [VirtualDisplayConfig] = []

    @Published private(set) var activeConfigIDs: Set<UUID> = []

    private var activeDisplayObjects: [UUID: CGVirtualDisplay] = [:]

    private let configsKey = "crisp.VirtualDisplayConfigs"

    /// Vendor ID stamped on every Crisp virtual display: a race-free signature, live the instant the
    /// display is online.
    static let crispVirtualVendorID = CrispVirtualDisplayIdentity.vendorID

    // MARK: - Queries

    func displayID(of configID: UUID) -> CGDirectDisplayID? {
        activeDisplayObjects[configID]?.displayID
    }

    func isActive(_ configID: UUID) -> Bool {
        activeConfigIDs.contains(configID)
    }

    var inactiveConfigs: [VirtualDisplayConfig] { configs.filter { !isActive($0.id) } }

    /// By vendor, product and serial, never by UUID: WindowServer gives a virtual display a random one on Apple
    /// Silicon.
    private func config(of displayID: CGDirectDisplayID) -> VirtualDisplayConfig? {
        guard CGDisplayVendorNumber(displayID) == Self.crispVirtualVendorID else { return nil }
        let product = CGDisplayModelNumber(displayID), serial = CGDisplaySerialNumber(displayID)
        return configs.first { $0.productID == product && $0.serialNumber == serial }
    }

    /// The UUID a preset stores: a virtual display's comes from its config.
    func presetUUID(of display: DisplayInfo) -> String {
        config(of: display.displayID)?.displayUUID ?? display.displayUUID
    }

    func isVirtualDisplay(_ displayID: CGDirectDisplayID) -> Bool {
        // Vendor ID first (live at once, so a new display is filtered on the first refresh); the object set
        // below is a backstop.
        if CGDisplayVendorNumber(displayID) == Self.crispVirtualVendorID { return true }
        return activeDisplayObjects.values.contains { $0.displayID == displayID }
    }

    func configuredRefreshRate(for displayID: CGDirectDisplayID) -> Double? {
        config(of: displayID)?.refreshRate
    }

    func applyConfiguredRefreshRate(for displayID: CGDirectDisplayID) async {
        guard let rate = configuredRefreshRate(for: displayID),
              let current = CGDisplayCopyDisplayMode(displayID) else { return }
        var config = VirtualDisplayConfig(
            name: "", width: current.pixelWidth, height: current.pixelHeight,
            refreshRate: rate, autoCreate: false
        )
        config.startsHiDPI = current.pixelWidth > current.width
        await applyConfiguredResolution(displayID, config: config)
    }

    // MARK: - Create / Destroy

    @discardableResult
    func create(config: VirtualDisplayConfig) async -> Bool {
        // A stored size comes from defaults; a negative or huge one trapped here at every launch.
        guard UInt32(exactly: config.width) ?? 0 > 0, UInt32(exactly: config.height) ?? 0 > 0 else { return false }
        // Registration pops macOS's own "what to show" picker, which steals key focus and
        // would trip the panel's auto-dismiss; harmless at launch since the panel isn't open then.
        let release = PanelOpenGuard.holdOff(for: 1.5)
        defer { release() }

        let rates = [config.refreshRate] + Self.refreshRateOptions.filter { $0 != config.refreshRate }
        let modes = (config.hiDPI ? [1, 2, 4] : [1])
            .map { (width: config.width / $0, height: config.height / $0) }
            .filter { $0.width >= 1 && $0.height >= 1 }
            .flatMap { size in rates.map { Self.mode(size.width, size.height, rate: $0) } }
        guard let virtualDisplay = try? await Self.build(
            name: config.name.isEmpty ? String(localized: "Crisp Virtual") : config.name,
            width: config.width, height: config.height,
            // Unique per config and stable across recreations: macOS keys per-display settings (including "what
            // to show") on this identity.
            productID: config.productID, serialNumber: config.serialNumber,
            hiDPI: config.hiDPI, modes: modes) else { return false }

        activeDisplayObjects[config.id] = virtualDisplay
        activeConfigIDs.insert(config.id)

        await applyConfiguredResolution(virtualDisplay.displayID, config: config)
        return true
    }

    struct BuildFailure: Error { let reason: String }

    /// Descriptor build and CGVirtualDisplay init run on the main actor (the API requires it); only `apply`
    /// runs off-main, since it can block on WindowServer IPC. See docs/display-notes.md
    /// (VirtualDisplayService.create).
    static func build(
        name: String, width: Int, height: Int, millimeters: CGSize? = nil,
        productID: UInt32, serialNumber: UInt32, hiDPI: Bool, modes: [CGVirtualDisplayMode]
    ) async throws(BuildFailure) -> CGVirtualDisplay {
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.sizeInMillimeters = millimeters ?? Self.millimeters(width, height)
        descriptor.maxPixelsWide = UInt32(width)
        descriptor.maxPixelsHigh = UInt32(height)
        descriptor.name = name
        descriptor.vendorID = crispVirtualVendorID  // must be non-zero or init returns nil
        descriptor.productID = productID
        descriptor.serialNum = serialNumber
        // DO NOT set queue or color primaries: not needed, and may interfere with creation.
        guard let virtualDisplay = CGVirtualDisplay(descriptor: descriptor) else {
            throw BuildFailure(reason: "CGVirtualDisplay init returned nil")
        }

        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = hiDPI
        settings.modes = modes
        let applied = await CGHelpers.runWithTimeout(seconds: 10, fallback: false) { virtualDisplay.apply(settings) }
        guard applied, virtualDisplay.displayID != kCGNullDirectDisplay else {
            throw BuildFailure(reason: "applySettings \(applied ? "ok but null displayID" : "failed") (\(modes.count) modes)")
        }
        return virtualDisplay
    }

    static func mode(_ width: Int, _ height: Int, rate: Double) -> CGVirtualDisplayMode {
        CGVirtualDisplayMode(width: UInt(width), height: UInt(height), refreshRate: rate)
    }

    /// The physical size of a real panel of that resolution, at 110 PPI.
    static func millimeters(_ width: Int, _ height: Int) -> CGSize {
        CGSize(width: Double(width) / 110 * 25.4, height: Double(height) / 110 * 25.4)
    }

    /// Sets the configured start mode (macOS gives a high-resolution virtual display a scaled default).
    /// Returns once the mode holds 0.3 s: on Intel WindowServer replaced a mode that had held once during
    /// registration (#284).
    private func applyConfiguredResolution(_ displayID: CGDirectDisplayID, config: VirtualDisplayConfig) async {
        let scale = config.startsHiDPI == true ? 2 : 1
        let isConfigured = { (mode: CGDisplayMode) in
            mode.pixelWidth == config.width && mode.pixelHeight == config.height
                && mode.width == config.width / scale && mode.height == config.height / scale
                && abs(mode.refreshRate - config.refreshRate) < 0.5
        }
        for _ in 0..<10 {
            if let cur = CGDisplayCopyDisplayMode(displayID), isConfigured(cur) {
                guard await ReconfigEvents.shared.next(for: displayID, matching: .setModeFlag, timeout: 0.3) else {
                    return
                }
                continue
            }
            guard let target = CGHelpers.allModes(of: displayID).first(where: isConfigured) else {
                await ReconfigEvents.shared.next(for: displayID, matching: .setModeFlag, timeout: 0.3)
                continue
            }
            _ = await ResolutionService.applyModeSync(target, on: displayID)
        }
    }

    func destroyAll() {
        for uuid in activeConfigIDs {
            activeDisplayObjects.removeValue(forKey: uuid)
        }
        activeConfigIDs.removeAll()
    }

    func setActive(_ enabled: Bool, configID: UUID) async -> Bool {
        guard let config = configs.first(where: { $0.id == configID }) else { return false }
        if enabled {
            if !isActive(configID), !(await create(config: config)) { return false }
            guard let displayID = activeDisplayObjects[configID]?.displayID else { return false }
            return await CGHelpers.poll(30) { CGDisplayIsOnline(displayID) != 0 }
        }
        guard let displayID = activeDisplayObjects[configID]?.displayID else { return true }
        // Another lit display must stay: an active one, or one mirroring this virtual (online but not
        // active). Not every online display: a #91 zero-EDID stub is online and shows nothing.
        guard CGHelpers.onlineDisplays().contains(where: {
            $0 != displayID && (CGDisplayIsActive($0) != 0 || CGDisplayMirrorsDisplay($0) == displayID)
        }) else { return false }
        destroy(configID: configID)
        return await ReconfigEvents.shared.waitUntilOffline(displayID)
    }

    @discardableResult
    func destroy(configID: UUID) -> Bool {
        guard activeDisplayObjects[configID] != nil else {
            return false
        }

        activeDisplayObjects.removeValue(forKey: configID)
        activeConfigIDs.remove(configID)

        return true
    }

    // MARK: - Config Management

    @discardableResult
    func addAndCreate(_ config: VirtualDisplayConfig) async -> Bool {
        guard !configs.contains(where: { $0.id == config.id }) else {
            return await create(config: config)
        }
        // Create first; only persist on success to avoid stale config if process crashes.
        if await create(config: config) {
            configs.append(config)
            saveConfigs()
            return true
        }
        return false
    }

    func removeConfig(id: UUID) {
        destroy(configID: id)
        configs.removeAll { $0.id == id }
        saveConfigs()
    }

    /// Name/autoCreate update in place; resolution, HiDPI and refresh-rate changes recreate the live display.
    @discardableResult
    func updateConfig(_ updated: VirtualDisplayConfig) async -> Bool {
        guard let idx = configs.firstIndex(where: { $0.id == updated.id }) else { return false }
        let old = configs[idx]
        configs[idx] = updated
        saveConfigs()

        let modeChanged = old.width != updated.width
            || old.height != updated.height
            || old.hiDPI != updated.hiDPI
            || old.refreshRate != updated.refreshRate
        if modeChanged && isActive(updated.id) {
            // Identity is stable, so wait for the old display to leave the online list, or the recreate
            // races WindowServer's async teardown.
            let oldDisplayID = activeDisplayObjects[updated.id]?.displayID
            destroy(configID: updated.id)
            if let oldDisplayID { await ReconfigEvents.shared.waitUntilOffline(oldDisplayID) }
            return await create(config: updated)
        }
        if old.startsHiDPI != updated.startsHiDPI, let displayID = activeDisplayObjects[updated.id]?.displayID {
            await applyConfiguredResolution(displayID, config: updated)
        }
        return true
    }

    // MARK: - Persistence

    private func loadConfigs() {
        guard let saved: [VirtualDisplayConfig] = UserDefaults.standard.decoded(configsKey) else { return }
        configs = saved

        // Delay lets WindowServer stabilise before re-creating autoCreate virtual displays.
        let autoCreateConfigs = configs.filter { $0.autoCreate }
        if !autoCreateConfigs.isEmpty {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 800_000_000)
                for config in autoCreateConfigs {
                    // A virtual display from a crashed previous session may still be registered.
                    guard !CGHelpers.onlineDisplays().contains(where: { self.config(of: $0)?.id == config.id }) else {
                        continue
                    }
                    _ = await create(config: config)
                }
            }
        }
    }

    private func saveConfigs() {
        UserDefaults.standard.encode(configs, forKey: configsKey)
    }
}

extension DisplayInfo {
    var presetUUID: String { VirtualDisplayService.shared.presetUUID(of: self) }
}

extension [DisplayInfo] {
    /// All but the virtual displays made here.
    @MainActor var physical: [DisplayInfo] { filter { !VirtualDisplayService.shared.isVirtualDisplay($0.displayID) } }
}
