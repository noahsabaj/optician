import Foundation
import IOKit
import IOKit.graphics
import CoreGraphics
import AppKit
import os.log

// DisplayServices private framework, via dlsym: built-in brightness on Apple Silicon (no IODisplayConnect).
private let _DSSetBrightness = privateSymbol(PrivateFramework.displayServices, "DisplayServicesSetBrightness",
    as: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)
private let _DSGetBrightness = privateSymbol(PrivateFramework.displayServices, "DisplayServicesGetBrightness",
    as: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)
private let _DSSetLinearBrightness = privateSymbol(PrivateFramework.displayServices, "DisplayServicesSetLinearBrightness",
    as: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)
private let _DSGetLinearBrightness = privateSymbol(PrivateFramework.displayServices, "DisplayServicesGetLinearBrightness",
    as: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)
private let _DSCanChangeBrightness = privateSymbol(PrivateFramework.displayServices, "DisplayServicesCanChangeBrightness",
    as: (@convention(c) (CGDirectDisplayID) -> Bool).self)

/// Percent, nil when the display does not answer. 0 is an answer: a really dark panel (#288).
func displayServicesBrightness(_ displayID: CGDirectDisplayID) -> Double? {
    var value: Float = 0
    guard _DSGetBrightness?(displayID, &value) == 0 else { return nil }
    return Double(value) * 100.0
}

// DisplayServices change notifications keep the UI live: register(did, passthrough, callback) plus a
// 5-arg callback. The callback gets no value: read it back with DisplayServicesGetBrightness.
private typealias DSBrightnessChangeHandler = @convention(c) (
    UnsafeMutableRawPointer?, CGDirectDisplayID,
    UnsafeMutableRawPointer?, UnsafeRawPointer?, UnsafeRawPointer?
) -> Void

private let _DSRegisterBrightnessChange = privateSymbol(
    PrivateFramework.displayServices, "DisplayServicesRegisterForBrightnessChangeNotifications",
    as: (@convention(c) (CGDirectDisplayID, UInt32, DSBrightnessChangeHandler) -> Int32).self)
private let _DSUnregisterBrightnessChange = privateSymbol(
    PrivateFramework.displayServices, "DisplayServicesUnregisterForBrightnessChangeNotifications",
    as: (@convention(c) (CGDirectDisplayID, UInt32) -> Int32).self)

/// Fires when a display's brightness changes from any source. Must be a capture-free top-level function (@convention(c)).
private func _crispNativeBrightnessChanged(
    _ passthrough: UnsafeMutableRawPointer?,
    _ did: CGDirectDisplayID,
    _ name: UnsafeMutableRawPointer?,
    _ sender: UnsafeRawPointer?,
    _ info: UnsafeRawPointer?
) {
    guard let value = displayServicesBrightness(did) else { return }
    Task { @MainActor in
        guard let display = DisplayManagerAccessor.shared.displays.withID(did) else { return }
        guard display.brightness <= 100.0 else { return }
        // Skip sub-0.5% jitter to avoid redundant @Published churn.
        guard abs(display.brightness - value) >= 0.5 else { return }
        display.brightness = value
        // Drives auto-brightness off this live change, so externals follow the built-in at once (#12). Not while it
        // is mirrored or asleep, as in readBuiltinBrightness.
        guard display.isBuiltin, CGDisplayIsActive(did) == 1 else { return }
        AutoBrightnessService.shared.builtinChanged(to: value / 100.0)
    }
}

// MARK: - BrightnessService

final class BrightnessService: @unchecked Sendable {
    static let shared = BrightnessService()
    private init() {
        forcedSoftwareUUIDs = UserDefaults.standard.savedSet(Self.forcedSoftwareKey)
    }

    private let queue = DispatchQueue(label: "com.crisp.brightness", qos: .userInitiated)

    // MARK: - Per-display Animators (main thread only)

    /// One animator per display. Accessed only on the main thread.
    private var animators: [CGDirectDisplayID: BrightnessAnimator] = [:]

    /// Cancel any running brightness animation for a display.
    /// Call this before starting an instant (non-animated) change.
    @MainActor
    func cancelAnimation(for displayID: CGDirectDisplayID) {
        animators[displayID]?.cancel()
    }

    @MainActor
    func inFlightTarget(for displayID: CGDirectDisplayID) -> Double? {
        animators[displayID]?.pendingTarget
    }

    // MARK: - Manual Adjust Cooldown

    /// The panel's external poll skips for a few seconds after this, so it does not fight a live drag.
    @MainActor private(set) var lastManualAdjustDate: Date?

    // MARK: - Software Brightness Factors

    /// Stores the current software brightness factor per display (0.01–1.0).
    private var softwareBrightnessFactors: [CGDirectDisplayID: Double] = [:]
    private let softwareBrightnessLock = NSLock()

    /// By UUID, like GammaPersistenceKey (#32): a raw ID could hand this dimming factor to another display.
    private static func softBrightnessKey(uuid: String) -> String { "crisp.softBrightness.uuid.\(uuid)" }

    /// Moves legacy displayID-keyed factors onto the UUID key. Same rules as
    /// GammaService.migrateLegacyStateIfNeeded: idempotent, never overwrites a UUID entry, leaves a legacy
    /// key with no live display alone.
    @MainActor
    func migrateLegacySoftBrightnessIfNeeded(for displays: [DisplayInfo]) {
        let defaults = UserDefaults.standard
        for display in displays {
            let legacyKey = "crisp.softBrightness_\(display.displayID)"
            guard let factor = defaults.savedDouble(legacyKey) else { continue }
            let key = Self.softBrightnessKey(uuid: display.displayUUID)
            if defaults.object(forKey: key) == nil { defaults.set(factor, forKey: key) }
            defaults.removeObject(forKey: legacyKey)
        }
    }

    /// Not for a display that just went offline: it has no UUID then.
    private func saveSoftwareBrightness(factor: Double, for displayID: CGDirectDisplayID) {
        guard let uuid = CGHelpers.uuidString(for: displayID) else { return }
        UserDefaults.standard.set(factor, forKey: Self.softBrightnessKey(uuid: uuid))
    }

    private func loadSoftwareBrightness(for displayID: CGDirectDisplayID) -> Double? {
        CGHelpers.uuidString(for: displayID).flatMap { UserDefaults.standard.savedDouble(Self.softBrightnessKey(uuid: $0)) }
    }

    func currentSoftwareBrightness(for displayID: CGDirectDisplayID) -> Double? {
        softwareBrightnessLock.withLock { softwareBrightnessFactors[displayID] }
    }

    // MARK: - DDC Availability Cache

    private static let log = Logger("brightness")

    /// What a display's DDC has shown since it came online.
    private struct Channel {
        /// nil: not yet known. true: a DDC write succeeded once. false: DDC failed, use the gamma fallback.
        var available: Bool?
        var maxValue: UInt16?
        /// Took a brightness write: tells a monitor that lost DDC from one that never had it (BrightnessControlRoute).
        var answered = false
    }
    private var channels: [CGDirectDisplayID: Channel] = [:]
    /// For `channels` and the sets below. Taken after ddcPumpLock where both are held.
    private let ddcAvailableLock = NSLock()

    /// A monitor's maximum saved by UUID, as VolumeService does (#446): a write can come before the first good read.
    private static let maxPrefix = "crisp.brightnessMax.uuid."

    /// The raw value of 100%: what the monitor said, else what it said last time, else 100, which most use.
    private func maxValue(for displayID: CGDirectDisplayID) -> UInt16 {
        ddcAvailableLock.withLock {
            if let known = channels[displayID]?.maxValue { return known }
            let saved = CGHelpers.uuidString(for: displayID)
                .flatMap { UserDefaults.standard.object(forKey: Self.maxPrefix + $0) as? Int }
            let value = saved.flatMap(UInt16.init(exactly:)) ?? 100
            channels[displayID, default: Channel()].maxValue = value
            return value
        }
    }

    /// UUIDs the user routed onto software brightness for good. A monitor that acks DDC writes but never
    /// applies them can never trip the three-failed-writes latch. The whole 0-100 range takes the gamma path.
    private static let forcedSoftwareKey = "crisp.brightnessForcedSoftware"
    private var forcedSoftwareUUIDs: Set<String> = []
    /// Monitors (by UUID) that took a brightness write this session. Kept across a topology change, which
    /// clears `Channel.answered` with the latch: a monitor that went deaf then latches again, and the panel's
    /// line (Row.lostHardware) must come back.
    private var ddcAnsweredUUIDs: Set<String> = []

    // MARK: - Public API

    /// Both private DisplayServices symbols must resolve, or a linear value fed to the percent API lands wrong.
    static let supportsLinearBrightness = _DSSetLinearBrightness != nil && _DSGetLinearBrightness != nil

    /// Linear luminance; times DisplayInfo.nominalMaxNits gives estimated nits.
    func linearBrightness(for displayID: CGDirectDisplayID) -> Double? {
        guard let get = _DSGetLinearBrightness else { return nil }
        var value: Float = 0
        guard get(displayID, &value) == 0 else { return nil }
        return min(1.0, max(0.0, Double(value)))
    }

    @MainActor
    func refreshBrightness(for display: DisplayInfo) async {
        // Boosted above 100 the hardware reads back ~100: adopting it would snap the slider out of the boost region.
        if display.brightness > 100.0 { return }
        let displayID = display.displayID

        if display.hasNativeBrightness || isHDRNative(displayID) {
            let brightness = await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: self.nativeBrightness(for: displayID)) }
            }
            if let brightness { display.brightness = brightness }
            return
        }
        // In software the slider is the gamma level: nothing reads back from a table, and the monitor's 0x10 says
        // nothing about it (#380).
        guard isDDCAvailable(for: displayID) != false, !dimsInSoftware(display) else { return }

        let readToken = ddcPumpLock.withLock { ddcOperationGeneration.currentToken(for: displayID) }
        DDCService.shared.readAsync(displayID: displayID, command: DDCService.brightnessVCP) { result in
            // A failed read does not mean DDC is unavailable: many monitors accept writes but never answer reads
            // (docs/ddc-notes.md). Leave availability undetermined so the write path decides.
            guard let result, result.max > 0 else { return }
            let known: (firstRead: Bool, maxValue: UInt16?)? = self.ddcPumpLock.withLock {
                guard self.ddcOperationGeneration.isCurrentTopology(readToken, for: displayID) else { return nil }
                return self.ddcAvailableLock.withLock {
                    let was = self.channels[displayID] ?? Channel()
                    self.channels[displayID, default: Channel()].available = true
                    self.channels[displayID]?.maxValue = result.max
                    return (was.available != true, was.maxValue)
                }
            }
            guard let (firstRead, knownMax) = known else { return }
            if knownMax != result.max, let uuid = CGHelpers.uuidString(for: displayID) {
                UserDefaults.standard.set(Int(result.max), forKey: Self.maxPrefix + uuid)
            }
            if firstRead {
                Self.log.notice("display \(displayID, privacy: .public): DDC brightness read ok \(result.current, privacy: .public)/\(result.max, privacy: .public), brightness over DDC")
            }
            let brightness = DDCService.percent(raw: result.current, max: result.max)
            Task { @MainActor in
                // DDC reads quantize: adopt one only on first seed or a change large enough to be a real external move.
                self.ddcPumpLock.withLock {
                    guard self.ddcOperationGeneration.isLatestRequest(readToken, for: displayID) else { return }
                    if firstRead || abs(brightness - display.brightness) > 3.0 { display.brightness = brightness }
                }
            }
        }
    }

    private var observedNativeIDs: Set<CGDirectDisplayID> = []

    /// Subscribes to change notifications for every display macOS dims itself. Idempotent.
    @MainActor
    func startObservingNativeBrightness(for displays: [DisplayInfo]) {
        guard let register = _DSRegisterBrightnessChange,
              let unregister = _DSUnregisterBrightnessChange else { return }
        let wanted = Set(displays.filter(\.hasNativeBrightness).map(\.displayID))
            .union(ddcAvailableLock.withLock { hdrNativeDisplays })
        for id in observedNativeIDs.subtracting(wanted) { _ = unregister(id, id) }
        for id in wanted.subtracting(observedNativeIDs) { _ = register(id, id, _crispNativeBrightnessChanged) }
        observedNativeIDs = wanted
    }

    @MainActor
    func setBrightness(_ brightness: Double, for display: DisplayInfo) {
        // A direct write wins over any in-flight glide, which would keep writing stale values against a drag.
        cancelAnimation(for: display.displayID)
        let level = max(0.0, min(display.maxBrightness, brightness))
        noteManualBrightnessChange(display, value: level)
        write(level, for: display)
    }

    /// One level to macOS, the gamma table or DDC. The route is read per level: when DDC fails in the middle of a
    /// fade, its other steps go to software at once.
    @MainActor
    private func write(_ level: Double, for display: DisplayInfo) {
        let displayID = display.displayID
        display.brightness = level
        if display.hasNativeBrightness {
            // macOS takes 0...100 only; above that is the EDR overlay's.
            let value = Float(min(level, 100.0) / 100.0)
            queue.async { self.setNativeBrightness(value, for: displayID) }
        } else if level > 100 {
            // The transfer table belongs to the boost sync up here (BrightnessBoostService.syncOverlay).
            holdNativeAtFullUnderBoost(for: displayID)
        } else if isDDCAvailable(for: displayID) == false {
            applyLatestSoftwareBrightness(level, for: displayID)
        } else {
            writeDDCBrightnessCoalesced(percent: level, for: display)
        }
        BrightnessBoostService.shared.syncOverlay(for: display)
    }

    /// Before the write of every change made in Crisp: auto-brightness must have the new offset first.
    @MainActor
    private func noteManualBrightnessChange(_ display: DisplayInfo, value: Double) {
        lastManualAdjustDate = Date()
        PresetService.shared.noteManualChange()
        AutoBrightnessService.shared.noteManualChange(of: display, to: value)
    }

    /// Sets the built-in in linear luminance, then reads back the native slider value. A no-op without
    /// `supportsLinearBrightness`, which callers check first.
    @MainActor
    func setBuiltinLinearBrightness(_ linearBrightness: Double, for display: DisplayInfo) async {
        guard display.isBuiltin, let set = _DSSetLinearBrightness else { return }
        let displayID = display.displayID
        let target = min(1.0, max(0.0, linearBrightness))
        cancelAnimation(for: displayID)
        noteManualBrightnessChange(display, value: display.brightness)

        let userBrightness: Double? = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: set(displayID, Float(target)) == 0 ? displayServicesBrightness(displayID) : nil)
            }
        }
        if let userBrightness { display.brightness = userBrightness }
        BrightnessBoostService.shared.syncOverlay(for: display)
    }

    /// Smooth version. The animation is linear in nits; macOS maps each tick to its nonlinear curve.
    @MainActor
    func setBuiltinLinearBrightnessSmooth(
        _ linearBrightness: Double,
        for display: DisplayInfo,
        duration: TimeInterval = 0.20,
        onSettled: (@MainActor @Sendable (Double) -> Void)? = nil
    ) {
        guard display.isBuiltin, let set = _DSSetLinearBrightness else { return }
        let displayID = display.displayID
        let target = min(1.0, max(0.0, linearBrightness))
        let from = self.linearBrightness(for: displayID) ?? target
        noteManualBrightnessChange(display, value: display.brightness)

        let anim = animators.animator(for: displayID)
        let estimatedTarget = CombinedBrightnessMath.estimatedBuiltinPercent(forLinear: target)
        let steppingUp = target >= from
        // Keep pendingTarget in 0...100 percent, not 0...1 linear: a handoff to per-display keys must step from
        // ~80% to 81.25%, not treat 0.602 linear as 0.602% and slam to 6.25%.
        let initialReported = steppingUp
            ? max(display.brightness, estimatedTarget)
            : min(display.brightness, estimatedTarget)
        anim.animate(
            from: from,
            to: target,
            reportedTarget: initialReported,
            duration: duration,
            interval: 0.016
        ) { [weak self, weak display, weak anim] value, isLast in
            guard let anim else { return }
            let animGen = anim.currentGeneration
            // DisplayServices calls are IPC: off main, publish the read-back on main.
            self?.queue.async {
                guard set(displayID, Float(value)) == 0, let brightness = displayServicesBrightness(displayID) else { return }
                DispatchQueue.main.async {
                    guard let display, anim.currentGeneration == animGen else { return }
                    display.brightness = brightness
                    if let pending = anim.pendingTarget,
                       (steppingUp && brightness > pending) || (!steppingUp && brightness < pending) {
                        anim.updatePendingTarget(brightness, generation: animGen)
                    }
                    BrightnessBoostService.shared.syncOverlay(for: display)
                    if isLast { onSettled?(brightness) }
                }
            }
        }
    }

    // MARK: - Coalescing DDC Writer

    private struct PendingDDCTarget {
        let percent: Double
        let token: DDCOperationGeneration.Token
    }

    /// A display's writer.
    private struct Pump {
        /// The latest target only: one DDC write in flight, intermediate targets dropped, so a fast drag never
        /// queues stale writes behind the slow I2C bus.
        var pending: PendingDDCTarget?
        var isActive = false
        /// Consecutive failed writes, so one dropped command cannot latch software gamma (see ddcWriteFailed).
        var failStreak = 0
        var lastWrite: DispatchTime?
    }
    private var pumps: [CGDirectDisplayID: Pump] = [:]
    private var ddcOperationGeneration = DDCOperationGeneration()
    /// For both of these.
    private let ddcPumpLock = NSLock()

    /// Externals in HDR: the whole 0-100 range dims in software (docs/brightness-notes.md). Set by
    /// BrightnessBoostService. Guarded by ddcAvailableLock.
    private var hdrDimmedDisplays: Set<CGDirectDisplayID> = []
    /// HDR externals whose brightness macOS sets itself (#380): Crisp writes that, not the gamma dim. Same lock.
    private var hdrNativeDisplays: Set<CGDirectDisplayID> = []

    private func isHDRNative(_ displayID: CGDirectDisplayID) -> Bool {
        ddcAvailableLock.withLock { hdrNativeDisplays.contains(displayID) }
    }

    /// HDR, the user's Software choice, or DDC turned off for the display (#346).
    @MainActor
    private func dimsInSoftware(_ display: DisplayInfo) -> Bool {
        display.ddcOff || ddcAvailableLock.withLock {
            hdrDimmedDisplays.contains(display.displayID) || forcedSoftwareUUIDs.contains(display.displayUUID)
        }
    }

    /// Runs `work` on the queue, unless a newer request or a reconnect came first.
    private func onQueue(
        ifLatest token: DDCOperationGeneration.Token, for displayID: CGDirectDisplayID, _ work: @escaping @Sendable () -> Void
    ) {
        queue.async {
            if self.ddcPumpLock.withLock({ self.ddcOperationGeneration.isLatestRequest(token, for: displayID) }) { work() }
        }
    }

    /// On the queue: the table write is a synchronous WindowServer call, which on main would stall a glide.
    private func applyLatestSoftwareBrightness(_ percent: Double, for displayID: CGDirectDisplayID) {
        let token = ddcPumpLock.withLock { ddcOperationGeneration.nextRequest(for: displayID) }
        let native = isHDRNative(displayID)
        onQueue(ifLatest: token, for: displayID) {
            if native {
                self.setNativeBrightness(Float(percent / 100.0), for: displayID)
            } else {
                self.setSoftwareBrightness(percent, for: displayID)
            }
        }
    }

    @MainActor
    private func writeDDCBrightnessCoalesced(percent: Double, for display: DisplayInfo) {
        let displayID = display.displayID
        // Single choke point for DDC brightness writes: HDR or a forced software route sends the full range to
        // gamma. DDC resumes when HDR goes off; the forced route stays until the row is set back to Hardware.
        if dimsInSoftware(display) {
            applyLatestSoftwareBrightness(percent, for: displayID)
            return
        }
        let (token, wasIdle) = ddcPumpLock.withLock {
            let token = ddcOperationGeneration.nextRequest(for: displayID)
            let wasIdle = pumps[displayID]?.isActive != true
            pumps[displayID, default: Pump()].pending = PendingDDCTarget(percent: percent, token: token)
            pumps[displayID]?.isActive = true
            return (token, wasIdle)
        }

        let ddcStatus = isDDCAvailable(for: displayID)
        onQueue(ifLatest: token, for: displayID) {
            if ddcStatus == nil {
                self.setSoftwareBrightness(percent, for: displayID)
            } else if ddcStatus == true {
                let share = CombinedBrightnessMath.gammaShare(ofDDC: percent)
                if share < 100 || (self.currentSoftwareBrightness(for: displayID) ?? 1) < 1 {
                    self.setSoftwareBrightness(share, for: displayID)
                }
            }
        }
        // Queue the visible preview before hardware work can complete and clear it.
        if wasIdle { pumpDDCWrite(for: displayID, topology: token) }
    }

    private func pumpDDCWrite(for displayID: CGDirectDisplayID, topology: DDCOperationGeneration.Token) {
        // Held until the write is enqueued: topology invalidation stays behind it, so a reconnect cannot put an old
        // request after the new display's first one.
        ddcPumpLock.lock()
        defer { ddcPumpLock.unlock() }
        guard ddcOperationGeneration.isCurrentTopology(topology, for: displayID) else { return }
        // Peek, do not consume: a newer drag value that arrives during the pacing wait must supersede this one.
        guard let target = pumps[displayID]?.pending else {
            pumps[displayID]?.isActive = false
            return
        }
        // Pace writes: back-to-back writes flood the DDC/CI bus.
        if let last = pumps[displayID]?.lastWrite, last + DDCService.writeSpacing > .now() {
            queue.asyncAfter(deadline: last + DDCService.writeSpacing) { self.pumpDDCWrite(for: displayID, topology: topology) }
            return
        }
        pumps[displayID]?.pending = nil
        pumps[displayID]?.lastWrite = .now()

        DDCService.shared.writeAsync(
            displayID: displayID,
            command: DDCService.brightnessVCP,
            value: DDCService.raw(percent: target.percent, max: maxValue(for: displayID))
        ) { success in
            if success {
                self.ddcWriteSucceeded(target, for: displayID)
            } else {
                self.ddcWriteFailed(target, for: displayID)
            }
        }
    }

    /// The write landed: settle the software preview this target left (a stale gamma dim would stack on the
    /// hardware value) and hand the pump the next target.
    private func ddcWriteSucceeded(_ target: PendingDDCTarget, for displayID: CGDirectDisplayID) {
        let settled: (firstSuccess: Bool, hasNewerTarget: Bool)? = ddcPumpLock.withLock {
            guard ddcOperationGeneration.isCurrentTopology(target.token, for: displayID) else { return nil }
            let firstSuccess = ddcAvailableLock.withLock { () -> Bool in
                let was = channels[displayID] ?? Channel()
                channels[displayID, default: Channel()].available = true
                channels[displayID]?.answered = true
                // Not `was.available != true`: a good read sets that before the first write does.
                if !was.answered, let uuid = CGHelpers.uuidString(for: displayID) { ddcAnsweredUUIDs.insert(uuid) }
                return was.available != true
            }
            pumps[displayID]?.failStreak = 0
            return (firstSuccess, pumps[displayID]?.pending != nil)
        }
        guard let settled else { return }
        if settled.firstSuccess {
            Self.brightnessRouteChanged()
            Self.log.notice("display \(displayID, privacy: .public): DDC brightness write acknowledged, brightness over DDC")
        }
        if settled.hasNewerTarget {
            pumpDDCWrite(for: displayID, topology: target.token)
            return
        }
        queue.async {
            // Decide under the lock, write outside it: setSoftwareBrightness is a WindowServer IPC plus a defaults
            // write, and the refresh path takes this lock on main.
            let settle = self.ddcPumpLock.withLock {
                self.ddcOperationGeneration.isLatestRequest(target.token, for: displayID)
                    && self.pumps[displayID]?.pending == nil
            }
            let share = CombinedBrightnessMath.gammaShare(ofDDC: target.percent)
            // Mostly the preview left nothing: the table is the identity, and no image adjustment owns it.
            let isSettled = share == 100 && self.currentSoftwareBrightness(for: displayID) == 1
                && !GammaService.shared.hasActiveAdjustment(for: displayID)
            if settle, !isSettled { self.setSoftwareBrightness(share, for: displayID) }
            self.pumpDDCWrite(for: displayID, topology: target.token)
        }
    }

    /// Latches to software only after three consecutive failures (docs/ddc-notes.md).
    private func ddcWriteFailed(_ target: PendingDDCTarget, for displayID: CGDirectDisplayID) {
        let outcome: (streak: Int, fallback: PendingDDCTarget?)? = ddcPumpLock.withLock {
            guard ddcOperationGeneration.isCurrentTopology(target.token, for: displayID), var pump = pumps[displayID] else {
                return nil
            }
            defer { pumps[displayID] = pump }
            pump.failStreak += 1
            guard pump.failStreak >= 3 else { return (pump.failStreak, nil) }
            ddcAvailableLock.withLock { channels[displayID, default: Channel()].available = false }
            let latest = pump.pending ?? target
            pump.pending = nil
            pump.isActive = false
            return (pump.failStreak, latest)
        }
        guard let outcome else { return }
        guard let fallback = outcome.fallback else {
            // Still inside the grace window: keep DDC, let the pump take the
            // next target (or stand down if there is none).
            pumpDDCWrite(for: displayID, topology: target.token)
            return
        }
        if outcome.streak == 3 {
            Self.brightnessRouteChanged()
            Self.log.notice("display \(displayID, privacy: .public): 3 consecutive DDC brightness writes failed, brightness now software gamma until reconnect")
        }
        onQueue(ifLatest: fallback.token, for: displayID) { self.setSoftwareBrightness(fallback.percent, for: displayID) }
    }

    // MARK: - Smooth Brightness Transitions

    /// Animates to `targetBrightness`. DDC writes go through the coalescing pump, which drops the steps that outpace
    /// the I2C bus; gamma and macOS take every step. Cancels any earlier animation for the display.
    @MainActor
    func setBrightnessSmooth(
        _ targetBrightness: Double,
        for display: DisplayInfo,
        isAutoAdjust: Bool = false,
        duration: TimeInterval = 0.20
    ) {
        let target = max(0.0, min(display.maxBrightness, targetBrightness))
        if !isAutoAdjust { noteManualBrightnessChange(display, value: target) }

        // At once when the user turned smooth changes off (#272).
        let instant = !isAutoAdjust && !display.isBuiltin && !SettingsService.shared.smoothBrightnessChanges
        animators.animator(for: display.displayID).animate(
            from: display.brightness, to: target, duration: instant ? 0 : duration
        ) { [weak display] level, _ in
            if let display { self.write(level, for: display) }
        }
    }

    /// See Channel.available for what nil/true/false mean.
    func isDDCAvailable(for displayID: CGDirectDisplayID) -> Bool? {
        ddcAvailableLock.withLock { channels[displayID]?.available }
    }

    @MainActor
    func brightnessBackend(for display: DisplayInfo) -> CrispControlBrightnessBackend {
        CrispControlModel.brightnessBackend(
            // `builtin` is the route through macOS, shared by Apple externals. Every software route folds into
            // hdrSoftwareDimming: no consumer needs the reason.
            isBuiltin: display.hasNativeBrightness,
            hdrSoftwareDimming: brightnessControlRow(for: display).shown == .software,
            ddcAvailable: isDDCAvailable(for: display.displayID)
        )
    }

    /// Invalidates transport state, keeping saved software settings. Runs for every online external ID on a
    /// topology change, since IDs can swap physical panels.
    @MainActor
    func invalidateDDCTopology(for displayIDs: Set<CGDirectDisplayID>) {
        for displayID in displayIDs {
            animators[displayID]?.cancel()
        }
        ddcPumpLock.withLock {
            for displayID in displayIDs {
                ddcOperationGeneration.invalidate(displayID: displayID)
                pumps[displayID] = nil
            }
            ddcAvailableLock.withLock {
                for displayID in displayIDs { channels[displayID] = nil }
            }
        }
    }

    /// The display is gone (DisplayManager): everything about its ID goes, or the next display with that ID would
    /// inherit the dim and the HDR routing.
    @MainActor
    func invalidateDDCState(for displayID: CGDirectDisplayID) {
        invalidateDDCTopology(for: [displayID])
        ddcAvailableLock.withLock {
            _ = hdrDimmedDisplays.remove(displayID)
            _ = hdrNativeDisplays.remove(displayID)
        }
        animators[displayID] = nil
        softwareBrightnessLock.withLock { softwareBrightnessFactors[displayID] = nil }
    }

    /// Re-applies software brightness after wake or hot-plug; no-op without a saved factor < 1.0.
    func reapplySoftwareBrightnessIfNeeded(for display: DisplayInfo) {
        // Skip Apple externals (#169): a saved gamma dim from an old fallback would stack on the real backlight.
        guard !display.hasNativeBrightness else { return }
        let displayID = display.displayID
        guard let factor = currentSoftwareBrightness(for: displayID) ?? loadSoftwareBrightness(for: displayID),
              factor < 1.0 else { return }
        setSoftwareBrightness(factor * 100.0, for: displayID)
    }
}

// MARK: - Software Brightness Route

/// The forced software route and its gamma fallback, in an extension for swiftlint's type_body_length.
extension BrightnessService {

    // MARK: - Forced Software Route (user-set, uuid-persisted)

    /// DDC turned off or on: moves brightness between hardware and software like the Brightness Control row,
    /// unless the user chose Software.
    @MainActor
    func ddcOffChanged(_ off: Bool, for display: DisplayInfo) {
        invalidateDDCTopology(for: [display.displayID])
        let choseSoftware = ddcAvailableLock.withLock { forcedSoftwareUUIDs.contains(display.displayUUID) }
        if choseSoftware {
            display.objectWillChange.send()
            Self.brightnessRouteChanged()
        } else {
            applyRoute(software: off, for: display)
        }
    }

    @MainActor
    func setSoftwareBrightnessForced(_ on: Bool, for display: DisplayInfo) {
        let uuids = ddcAvailableLock.withLock {
            if on {
                forcedSoftwareUUIDs.insert(display.displayUUID)
            } else {
                forcedSoftwareUUIDs.remove(display.displayUUID)
            }
            return forcedSoftwareUUIDs
        }
        UserDefaults.standard.save(uuids, forKey: Self.forcedSoftwareKey)
        Self.log.notice("display \(display.displayID, privacy: .public): software brightness forced \(on ? "on" : "off", privacy: .public)")
        // DDC off keeps the display on software whatever the row says (#346).
        guard !display.ddcOff else { return }
        applyRoute(software: on, for: display)
    }

    @MainActor
    private func applyRoute(software on: Bool, for display: DisplayInfo) {
        // Invalidate any in-flight DDC write so a stale one cannot land after the route flip.
        ddcPumpLock.withLock { _ = ddcOperationGeneration.nextRequest(for: display.displayID) }
        if on {
            // Apply the level through gamma at once, off main (the table write can stall behind a wedged DCP).
            applyLatestSoftwareBrightness(display.brightness, for: display.displayID)
        } else {
            // Hand the level back to hardware: resetting gamma alone would leave the backlight where DDC last set it.
            let displayID = display.displayID
            queue.async { self.setSoftwareBrightness(100, for: displayID) }
            writeDDCBrightnessCoalesced(percent: min(display.brightness, 100.0), for: display)
        }
        // Keep the boost overlay in step with the route change, as setBrightness does.
        BrightnessBoostService.shared.syncOverlay(for: display)
        display.objectWillChange.send()
        Self.brightnessRouteChanged()
    }

    // MARK: - Brightness Control row

    /// Posted on main when HDR, a fallback or a first good write changes what the Brightness Control row shows.
    static let routeChanged = Notification.Name("crisp.brightnessRouteChanged")

    private static func brightnessRouteChanged() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: routeChanged, object: nil) }
    }

    @MainActor
    func brightnessControlRow(for display: DisplayInfo) -> BrightnessControlRoute.Row {
        let id = display.displayID
        // Intel has no channel cache, so there the row comes with the first good write.
        #if arch(arm64)
        let hasChannel = DDCService.shared.hasKnownChannel(for: id)
        #else
        let hasChannel = false
        #endif
        return ddcAvailableLock.withLock {
            let channel = channels[id] ?? Channel()
            return BrightnessControlRoute.row(
                choseSoftware: forcedSoftwareUUIDs.contains(display.displayUUID),
                ddcOff: display.ddcOff,
                hdr: hdrDimmedDisplays.contains(id),
                ddcAvailable: channel.available,
                ddcReachable: hasChannel || channel.answered,
                ddcAnswered: channel.answered || ddcAnsweredUUIDs.contains(display.displayUUID)
            )
        }
    }

    /// Hardware also clears a fallback latch, so the next write tries the monitor again. After a latch one more
    /// failure latches it back (the monitor already failed three), so the panel's line returns at once.
    @MainActor
    func setBrightnessControl(_ route: BrightnessControlRoute, for display: DisplayInfo) {
        if route == .hardware {
            let id = display.displayID
            DDCService.shared.clearDeafWrites(for: id)
            InputSwitchService.shared.invalidate(for: id)
            let latched = ddcAvailableLock.withLock { () -> Bool in
                guard channels[id]?.available == false else { return false }
                channels[id]?.available = nil
                return true
            }
            ddcPumpLock.withLock { pumps[id, default: Pump()].failStreak = latched ? 2 : 0 }
        }
        setSoftwareBrightnessForced(route == .software, for: display)
    }

    // MARK: - Software Brightness (Gamma Table Fallback)

    /// Brightness via the gamma table when DDC is unavailable: a linear ramp from 0 to `factor` (5% floor),
    /// past 1.0 above 100% for the boost region (docs/brightness-notes.md). Delegates to GammaService when it
    /// has an active adjustment, so the two do not overwrite each other's table.
    func setSoftwareBrightness(_ brightness: Double, for displayID: CGDirectDisplayID) {
        let factor = max(0.05, brightness / 100.0)
        softwareBrightnessLock.withLock { softwareBrightnessFactors[displayID] = factor }
        saveSoftwareBrightness(factor: factor, for: displayID)

        if !GammaService.shared.reapply(for: displayID) { GammaService.setRamp(top: Float(factor), for: displayID) }
    }

    /// BrightnessBoostService drives the transfer table above 1.0 through here, on the same serial queue as
    /// the dim path: one writer, one table.
    func setBoostFactor(_ factor: Double, for displayID: CGDirectDisplayID) {
        // On the macOS-brightness route (#380) the table is the boost's alone: written past the request
        // token, so it neither becomes a macOS brightness write nor cancels one.
        guard isHDRNative(displayID) else {
            applyLatestSoftwareBrightness(factor * 100.0, for: displayID)
            return
        }
        queue.async { [weak self] in self?.setSoftwareBrightness(factor * 100.0, for: displayID) }
    }

    /// Above 100 on the macOS-brightness route the boost table sits on macOS's own brightness: hold that at full.
    private func holdNativeAtFullUnderBoost(for displayID: CGDirectDisplayID) {
        guard isHDRNative(displayID) else { return }
        applyLatestSoftwareBrightness(100, for: displayID)
    }

    /// Puts a software dim back after macOS reset the table (a profile change, an HDR switch). Dim only: a
    /// boost table is BrightnessBoostService's to restore. On the queue, so the table keeps one writer.
    func reapplySoftwareDim(for displayID: CGDirectDisplayID) {
        queue.async { [weak self] in
            guard let self, let factor = self.currentSoftwareBrightness(for: displayID), factor < 1.0 else { return }
            self.setSoftwareBrightness(factor * 100.0, for: displayID)
        }
    }
}

// MARK: - Apple displays (#169)

extension BrightnessService {
    /// Apple's EDID vendor ID ("APP"), which the built-in panel reports too.
    private static let appleVendorID: UInt32 = 0x0610

    /// Whether macOS sets the backlight itself: the built-in and Apple externals (Studio Display, Pro Display
    /// XDR), whose brightness Crisp's DDC route did not change (#169). The vendor check keeps other monitors on DDC.
    static func hasNativeBrightness(_ displayID: CGDirectDisplayID) -> Bool {
        if CGHelpers.isBuiltin(displayID) { return true }
        guard CGDisplayVendorNumber(displayID) == appleVendorID,
              _DSCanChangeBrightness?(displayID) == true else { return false }
        log.notice("display \(displayID, privacy: .public): Apple display, brightness over DisplayServices")
        return true
    }

    func setHDRSoftwareDimming(_ on: Bool, for displayID: CGDirectDisplayID) {
        // Asked at each reconfiguration: macOS may accept the call only once the HDR mode landed.
        let native = on && _DSCanChangeBrightness?(displayID) == true
        let (changed, nativeChanged) = ddcAvailableLock.withLock {
            (on ? hdrDimmedDisplays.insert(displayID).inserted : hdrDimmedDisplays.remove(displayID) != nil,
             native ? hdrNativeDisplays.insert(displayID).inserted : hdrNativeDisplays.remove(displayID) != nil)
        }
        if changed || nativeChanged {
            Self.brightnessRouteChanged()
            let route = native ? "macOS brightness" : on ? "software gamma" : "DDC"
            Self.log.notice("display \(displayID, privacy: .public): HDR mode \(on ? "on" : "off", privacy: .public), brightness on \(route, privacy: .public)")
        }
        guard nativeChanged else { return }
        // Drop Crisp's own gamma dim so the screen is not dimmed twice, then follow macOS's slider.
        if native { queue.async { self.setSoftwareBrightness(100, for: displayID) } }
        Task { @MainActor in
            let displays = DisplayManagerAccessor.shared.displays
            self.startObservingNativeBrightness(for: displays)
            if native, let display = displays.first(where: { $0.displayID == displayID }) {
                await self.refreshBrightness(for: display)
            }
        }
    }

    /// Percent; nil when the display does not answer. DisplayServices, then IOKit for a built-in it does not reach (Intel).
    fileprivate func nativeBrightness(for displayID: CGDirectDisplayID) -> Double? {
        if let percent = displayServicesBrightness(displayID) { return percent }
        var value: Float = 0
        let answered = Self.tryBuiltinServices(displayID) {
            IODisplayGetFloatParameter($0, 0, kIODisplayBrightnessKey as CFString, &value) == KERN_SUCCESS
        }
        return answered ? Double(value) * 100.0 : nil
    }

    // ponytail: one DisplayServices write per call, as the built-in always had; if a
    // Studio Display lags behind a slider drag, coalesce like the DDC pump does.
    fileprivate func setNativeBrightness(_ value: Float, for displayID: CGDirectDisplayID) {
        guard _DSSetBrightness?(displayID, value) != 0 else { return }
        _ = Self.tryBuiltinServices(displayID) {
            IODisplaySetFloatParameter($0, 0, kIODisplayBrightnessKey as CFString, value) == KERN_SUCCESS
        }
    }

    /// Tries the services that can be the built-in's until one works: its own, then every IODisplayConnect that is
    /// no known external's.
    private static func tryBuiltinServices(_ displayID: CGDirectDisplayID, _ works: (io_service_t) -> Bool) -> Bool {
        guard CGHelpers.isBuiltin(displayID) else { return false }
        if let port = CGHelpers.ioServicePort(for: displayID), works(port) { return true }
        let externals = Set(CGHelpers.onlineDisplays().filter { !CGHelpers.isBuiltin($0) }.compactMap(CGHelpers.ioServicePort))
        return IORegistry.first(ofClass: "IODisplayConnect") { !externals.contains($0) && works($0) ? true : nil } ?? false
    }
}
