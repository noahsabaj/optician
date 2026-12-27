import AppKit
import CoreGraphics
import IOKit
import os.log

/// Disconnects / reconnects REAL (physical) displays via the private SkyLight API
/// `SLSConfigureDisplayEnabled`, the way BetterDisplay's "Disconnect Display" works.
/// Apple Silicon only (`isSupported`); on Intel the API doesn't perform a true disconnect.
/// A disabled display drops out of CGGetOnlineDisplayList/CGGetActiveDisplayList but still
/// enumerates via SLSGetDisplayList, so `disconnected` keeps its own snapshot for the UI.
/// See docs/display-notes.md (PhysicalDisplayToggleService).
@MainActor
final class PhysicalDisplayToggleService: ObservableObject {
    static let shared = PhysicalDisplayToggleService()
    private init() {
        loadDesired()
        loadParked()
        observeSleepAndWake()
        retryStrandedWhenTheMenuOpens()
    }

    /// The restore below needs a DisplayInfo to read and put back a display's HDR switch, and this
    /// service otherwise works from CGDirectDisplayIDs.
    var displayManager: DisplayManager? { DisplayManagerAccessor.shared.manager }
    /// Disconnects and the user's reconnects run one at a time: two disconnects that both
    /// passed the last-screen guard while the DDC hold drained turned every screen off.
    private let connectionQueue = DisplayConnectionQueue()

    /// Snapshot of a display we disconnected, kept because a disconnected display no longer
    /// appears in DisplayManager.displays, so we need its metadata to render a Reconnect row.
    struct DisconnectedDisplay: Identifiable, Codable, Sendable, Equatable {
        let uuid: String            // stable identity across CGDirectDisplayID reassignment
        var displayID: CGDirectDisplayID  // last-known ID (used to reconnect)
        var name: String
        var width: Int
        var height: Int
        /// Whether this was the built-in panel, captured at disconnect time. Optional so
        /// records written before this field decode instead of throwing away the whole list.
        var isBuiltin: Bool?
        /// The input to switch the monitor back to on Reconnect, when it left through an
        /// input switch (InputSwitchService). Optional for the same reason as isBuiltin.
        var returnInput: UInt16?
        /// For the built-in: UUIDs of the externals lit when it was disconnected, so a parked
        /// record knows which dock to re-apply on (#202). Optional for the same reason as isBuiltin.
        var companions: [String]?
        var id: String { uuid }
    }

    enum ToggleError: Error, Sendable, CustomStringConvertible {
        case unsupportedPlatform
        case wouldLeaveNoActiveDisplay
        case configurationFailed(CGError)
        case displayNotFound
        /// Not sent: what called for it was over once DDC was idle.
        case noLongerDue
        /// The 10s wrapper only stops waiting; it can't cancel CGCompleteDisplayConfiguration,
        /// so this is not proof the change didn't take.
        case timedOut

        var description: String {
            switch self {
            case .unsupportedPlatform:
                return String(localized: "Physical display disconnect requires Apple Silicon (macOS 13+).")
            case .wouldLeaveNoActiveDisplay:
                return String(localized: "Refusing to disconnect: it would leave no active display.")
            case .configurationFailed(let err):
                return String(localized: "Display configuration failed (CGError \(String(err.rawValue))).")
            case .displayNotFound, .noLongerDue:
                return String(localized: "Display not found.")
            case .timedOut:
                return String(localized: "Display configuration timed out.")
            }
        }
    }

    // MARK: - State

    /// Displays the user has disconnected and can reconnect. Persisted (by UUID) so wake and
    /// relaunch can restore the intended state.
    @Published private(set) var disconnected: [DisconnectedDisplay] = []

    private let desiredKey = "crisp.PhysicalDisconnectedUUIDs"
    /// Dead-man markers for displays softReconnect is (or was, if the app died) mid-toggle on.
    /// A list: two displays can blink at once. See softReconnect / recoverStrandedSoftReconnect.
    private let softReconnectPendingKey = "crisp.PhysicalDisplayToggleService.softReconnectPending"
    /// Displays whose softReconnect is mid-blink right now, so recovery doesn't re-enable one out
    /// from under its own retry loop.
    private var softReconnectInFlight: Set<String> = []
    /// UUIDs mid-reconnect right now. reconcile() must not read `disconnected` for these: a
    /// reconfig callback firing before setEnabled(true) returns would see the record still in
    /// place and switch the display straight back off.
    private var reconnectInFlight: Set<String> = []
    /// UUIDs whose disable or enable timed out and may still land (#33 had WindowServer hold
    /// a commit for 29.5 s). reconcile() leaves them alone until enumeration settles it, so
    /// it does not send a second change into the pending one.
    private var awaitingLateCommit: Set<String> = []

    private var pendingSoftReconnects: [StrandedDisplay] {
        get { StrandedDisplay.list(from: UserDefaults.standard.object(forKey: softReconnectPendingKey)) }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: softReconnectPendingKey)
            } else {
                UserDefaults.standard.encode(newValue, forKey: softReconnectPendingKey)
            }
        }
    }

    private func removePendingSoftReconnect(_ displayUUID: String) {
        pendingSoftReconnects.removeAll { $0.uuid == displayUUID }
        strandedTries[displayUUID] = nil
    }

    // MARK: - Logging

    /// Every step here logs: issue #33 (a whole-machine freeze on reconnect) had only
    /// WindowServer's side of the story. See docs/display-notes.md (PhysicalDisplayToggleService).
    private nonisolated static let log = Logger("display")

    // MARK: - Support gate

    /// True only on Apple Silicon. The disconnect API is a no-op / misbehaves on Intel.
    let isSupported: Bool = {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }()

    // MARK: - Queries

    func isDisconnected(uuid: String) -> Bool {
        disconnected.contains { $0.uuid == uuid }
    }

    /// True if disconnecting `display` now would leave no *viewable* screen. Virtual displays
    /// don't count: a headless virtual left alone still blacks out the physical machine.
    func wouldLeaveNoActiveDisplay(_ displayID: CGDirectDisplayID) -> Bool {
        CGDisplayIsActive(displayID) != 0 && viewableActiveDisplays().count <= 1
    }

    /// Active physical (non-virtual) screens. The Disconnect row and the launch re-apply count
    /// these; the blackout rescue uses phantomAwareActiveDisplayCount instead.
    private func viewableActiveDisplays() -> [CGDirectDisplayID] {
        ScreenCount.viewable(activeEntries()).map(\.id)
    }

    private func activeEntries() -> [ScreenCount.Entry] {
        let virtual = VirtualDisplayService.shared
        return CGHelpers.activeDisplays().map { id in
            ScreenCount.Entry(id: id, isCrispVirtual: virtual.isVirtualDisplay(id), isBuiltin: CGHelpers.isBuiltin(id),
                              vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id))
        }
    }

    /// How many of viewableActiveDisplays, with the #112 phantoms (stale post-wake externals) filtered
    /// by port presence. Read only by restoreIfNoActiveDisplay: a wrong answer here can only
    /// make the rescue fire, never hide a row or refuse a remembered disconnect.
    /// See docs/display-notes.md (phantomAwareActiveDisplayCount).
    private func phantomAwareActiveDisplayCount() -> Int {
        ScreenCount.phantomAwareCount(activeEntries(), portCap: liveDisplayPortCount(), hasProductName: Self.hasProductName)
    }

    /// Whether CoreDisplay still knows the display by name; empty for a #112 phantom or a
    /// display WindowServer is mid-re-enumerating. See docs/display-notes.md
    /// (phantomAwareActiveDisplayCount).
    private static func hasProductName(_ id: CGDirectDisplayID) -> Bool {
        guard let info = CGHelpers.coreDisplayInfo(for: id) else {
            return false
        }
        if let names = info["DisplayProductName"] as? [String: Any] {
            return names.values.contains { ($0 as? String)?.isEmpty == false }
        }
        return (info["DisplayProductName"] as? String)?.isEmpty == false
    }

    /// Reads the port transport nodes; ScreenCount.portCap decides what they say.
    /// See docs/display-notes.md (liveDisplayPortCount).
    private func liveDisplayPortCount() -> Int? {
        var nodes: [ScreenCount.PortNode] = []
        for cls in ["IOPortTransportStateDisplayPort", "IOPortTransportStateCIO", "IOPortTransportStateCC"] {
            IORegistry.forEach(ofClass: cls) { node in
                nodes.append(ScreenCount.PortNode(hpd: IORegistry.property("HPD_StateDescription", of: node),
                                                  sinkCount: IORegistry.property("SinkCount", of: node) ?? 0))
            }
        }
        return ScreenCount.portCap(nodes)
    }

    /// For lists of displays: one without a UUID still gets a name of its own.
    private func uuid(for displayID: CGDirectDisplayID) -> String {
        CGHelpers.uuidString(for: displayID) ?? "id-\(displayID)"
    }

    // MARK: - Disconnect / Reconnect

    /// Refuses to leave no active display; runs in `connectionQueue` so that guard sees every
    /// earlier change. `fromPreset` (#211): no parked record for the built-in, and the restore of
    /// the other displays is awaited so the preset's own settings land after it.
    @discardableResult
    func disconnect(_ display: DisplayInfo, returnInput: UInt16? = nil, fromPreset: Bool = false) async -> Result<Void, ToggleError> {
        await connectionQueue.run { await self.performDisconnect(display, returnInput: returnInput, fromPreset: fromPreset) }
    }

    private func performDisconnect(_ display: DisplayInfo, returnInput: UInt16?, fromPreset: Bool) async -> Result<Void, ToggleError> {
        guard isSupported else { return .failure(.unsupportedPlatform) }
        // The ID can be reassigned while the call waited its turn.
        let displayID = CGHelpers.onlineDisplay(uuid: display.displayUUID) ?? display.displayID
        if wouldLeaveNoActiveDisplay(displayID) {
            Self.log.notice("disconnect refused: \(display.displayUUID, privacy: .public) id \(displayID, privacy: .public) is the last active display")
            return .failure(.wouldLeaveNoActiveDisplay)
        }

        // A new click adds this dock's externals to the ones a parked record already knew.
        var companions: [String]?
        if display.isBuiltin, !fromPreset {
            let externals = viewableActiveDisplays().filter { $0 != displayID }.map { uuid(for: $0) }
            let known = parked?.uuid == display.displayUUID ? parked?.companions ?? [] : []
            companions = Array(Set(externals + known))
        }
        // Snapshot BEFORE disabling, afterwards the display is gone from the normal APIs.
        let snapshot = DisconnectedDisplay(
            uuid: display.displayUUID,
            displayID: displayID,
            name: display.name,
            // The size the panel row shows now.
            width: display.currentSize.width,
            height: display.currentSize.height,
            isBuiltin: display.isBuiltin,
            returnInput: returnInput,
            companions: companions
        )

        Self.log.notice("disconnect requested: \(display.displayUUID, privacy: .public) id \(displayID, privacy: .public)")
        let otherStates = currentStates(excluding: [displayID])
        let result = await setEnabled(false, displayID: displayID)
        switch result {
        case .success:
            remember(snapshot)
            PresetService.shared.noteChange(of: .connection)
            if fromPreset {
                await restoreStates(otherStates)
            } else {
                Task { [weak self] in await self?.restoreStates(otherStates) }
            }
        case .failure(.timedOut):
            // Not proof the change failed (see ToggleError.timedOut). Without the record, a
            // disable that lands late has no Reconnect row and no blackout rescue.
            remember(snapshot)
            watchLateDisconnect(snapshot.uuid, displayID: displayID, otherStates: otherStates)
        default:
            break
        }
        return result
    }

    /// What an arrangement decides for one display: its mode, its rotation, and whether it is
    /// in HDR. `hdr` is nil for a display that has no HDR switch to put back.
    struct DisplayState {
        let id: CGDirectDisplayID
        let mode: CGDisplayMode
        let rotation: Double
        let hdr: Bool?
    }

    /// Every online display's mode/rotation/HDR except the ones about to be taken off, so
    /// they can be restored after WindowServer re-applies its per-arrangement state (issue
    /// #108). See docs/display-notes.md (restoreStates).
    private func currentStates(excluding displayIDs: Set<CGDirectDisplayID> = []) -> [DisplayState] {
        CGHelpers.onlineDisplays().filter { !displayIDs.contains($0) }.compactMap { id in
            CGDisplayCopyDisplayMode(id).map {
                DisplayState(id: id, mode: $0, rotation: CGDisplayRotation(id), hdr: liveHDR(id))
            }
        }
    }

    /// The HDR switch as it stands, or nil if this display has none.
    private func liveHDR(_ displayID: CGDirectDisplayID) -> Bool? {
        displayManager?.displays.withID(displayID).flatMap { BrightnessBoostService.shared.hdrState(for: $0) }
    }

    /// The same mode in the menu's list, hidden HiDPI variants included.
    private static func same(_ mode: CGDisplayMode) -> (DisplayMode) -> Bool {
        { $0.width == mode.width && $0.height == mode.height && $0.pixelWidth == mode.pixelWidth
            && $0.pixelHeight == mode.pixelHeight && abs($0.refreshRate - mode.refreshRate) < 1 }
    }

    private func restoreStates(_ states: [DisplayState]) async {
        // A mirror target's mode is driven by its source (see ResolutionService).
        let moved = {
            states.filter { state in
                guard CGHelpers.onlineDisplays().contains(state.id),
                      !MirroredModeService.shared.isActive(for: state.id) else { return false }
                if let current = CGDisplayCopyDisplayMode(state.id),
                   current.ioDisplayModeID != state.mode.ioDisplayModeID { return true }
                if CGDisplayRotation(state.id) != state.rotation { return true }
                if let hdr = state.hdr, self.liveHDR(state.id) != hdr { return true }
                return false
            }
        }
        // Poll for the re-arrangement (lands ~1s after commit) instead of a fixed sleep, so
        // the user-visible flip stays short.
        var changed = moved()
        for _ in 0..<30 where changed.isEmpty {
            try? await Task.sleep(nanoseconds: 100_000_000)
            changed = moved()
        }
        guard !changed.isEmpty else { return }
        try? await Task.sleep(nanoseconds: 100_000_000)
        for state in moved() {
            let id = state.id
            if let current = CGDisplayCopyDisplayMode(id),
               current.ioDisplayModeID != state.mode.ioDisplayModeID {
                let restored = await ResolutionService.shared.reapply(on: id, where: Self.same(state.mode)) ?? false
                Self.log.notice("display \(id, privacy: .public) moved to \(current.width, privacy: .public)x\(current.height, privacy: .public) after the disconnect, restoring \(state.mode.width, privacy: .public)x\(state.mode.height, privacy: .public) @\(Int(state.mode.refreshRate), privacy: .public): \(restored ? "ok" : "failed", privacy: .public)")
            }
            let rotation = CGDisplayRotation(id)
            if rotation != state.rotation {
                let restored = await ResolutionService.shared.setRotation(DisplayRotation(degrees: state.rotation), on: id)
                Self.log.notice("display \(id, privacy: .public) turned to \(Int(rotation), privacy: .public) degrees after the disconnect, restoring \(Int(state.rotation), privacy: .public): \(restored ? "ok" : "failed", privacy: .public)")
            }
            if let hdr = state.hdr, liveHDR(id) != hdr,
               let display = displayManager?.displays.withID(id) {
                let restored = await BrightnessBoostService.shared.setHDRPreference(hdr, for: display)
                Self.log.notice("display \(id, privacy: .public) switched \(hdr ? "out of" : "into", privacy: .public) HDR after the disconnect, restoring: \(restored ? "ok" : "failed", privacy: .public)")
            }
        }
    }

    /// `byUser` is false only for the blackout rescue, which skips `connectionQueue`: with no
    /// screen lit it must not wait behind a change stuck in the DDC hold. A user's Reconnect of
    /// the built-in holds the Tools switch off until the next undock.
    @discardableResult
    func reconnect(uuid: String, byUser: Bool = true) async -> Result<Void, ToggleError> {
        guard byUser else { return await performReconnect(uuid: uuid, byUser: false) }
        return await connectionQueue.run { await self.performReconnect(uuid: uuid, byUser: true) }
    }

    private func performReconnect(uuid: String, byUser: Bool) async -> Result<Void, ToggleError> {
        guard isSupported else { return .failure(.unsupportedPlatform) }
        guard let record = disconnected.first(where: { $0.uuid == uuid }) else {
            return .failure(.displayNotFound)
        }
        let targetID = currentID(of: record)
        Self.log.notice("reconnect requested: \(uuid, privacy: .public) id \(targetID, privacy: .public)")
        reconnectInFlight.insert(uuid)
        defer { reconnectInFlight.remove(uuid) }
        if byUser, record.isBuiltin == true, SettingsService.shared.disconnectBuiltinWhenDocked {
            standDownUntilUndock = true
        }
        let result = await setEnabled(true, displayID: targetID)
        if case .success = result {
            // Not proof of recovery (see verifyBackOnline); record drops either way, since
            // keeping it would have reconcile switch the display back off the moment it appears.
            if !(await verifyBackOnline(uuid: uuid, timeout: 2.0)) {
                Self.log.notice("reconnect of \(uuid, privacy: .public) reported success but the display is not back online after 2 s, record dropped")
            }
            disconnected.removeAll { $0.uuid == uuid }
            saveDesired()
            PresetService.shared.noteChange(of: .connection)
        } else if case .failure(.timedOut) = result {
            // An enable that lands late would otherwise meet its own record in reconcile and
            // be switched straight back off.
            watchLateReconnect(uuid)
        }
        return result
    }

    /// Prefers the flag captured at disconnect time: in the all-black state, SLSGetDisplayList
    /// has collapsed to a placeholder and CGDisplayIsBuiltin answers garbage for stale IDs.
    private func wasBuiltin(_ record: DisconnectedDisplay, id: CGDirectDisplayID) -> Bool {
        record.isBuiltin ?? CGHelpers.isBuiltin(id)
    }

    /// The CGDirectDisplayID can be reassigned, so it is looked up by UUID. A display that is off has
    /// none, and with every screen off the list shrinks to a placeholder: then the last known ID, which
    /// SLSConfigureDisplayEnabled still honors for attached hardware.
    private func currentID(of record: DisconnectedDisplay) -> CGDirectDisplayID {
        CGHelpers.knownDisplay(uuid: record.uuid) ?? record.displayID
    }

    /// Disables then re-enables a display's framebuffer to force macOS to re-read a freshly
    /// written HiDPI override and re-enumerate modes, without a physical unplug. Leaves
    /// `disconnected` untouched (a re-enumeration blip, not a user disconnect); blinks even
    /// the sole active display, using a throwaway virtual display to block Clamshell Sleep on
    /// portables. See docs/display-notes.md (softReconnect).
    @discardableResult
    func softReconnect(_ display: DisplayInfo) async -> Bool {
        guard isSupported else { return false }
        let blinkUUID = display.displayUUID
        // Two callers can race the same display; a fixed virtual-display identity can't be
        // created twice, so the first blink wins and the rest adopt its result.
        guard !softReconnectInFlight.contains(blinkUUID) else { return false }
        // Not the entry's ID: the caller can have waited minutes for a password, and another monitor can have it now.
        guard let startID = CGHelpers.onlineDisplay(uuid: blinkUUID) else { return false }
        // Captured before the sleep guard exists: re-enumeration can land on macOS's default
        // mode, and the guard's own arrival can itself knock the panel to a lower refresh rate.
        let previousMode = CGDisplayCopyDisplayMode(startID)
        // A lid-closed portable sleeps the instant its sole active display goes away, even
        // under a PreventSystemSleep assertion; a live virtual display blocks it. Desktops and
        // lid-open laptops never need the guard. See docs/display-notes.md (softReconnect).
        var sleepGuard: CGVirtualDisplay?
        if Self.hasBattery && wouldLeaveNoActiveDisplay(startID) {
            sleepGuard = await makeBlinkSleepGuard()
            if sleepGuard == nil { return false }
        }
        // Held (released) at every exit below; releasing it is what removes the display.
        defer { withExtendedLifetime(sleepGuard) {} }
        // Logged so a capture can tell a blink's disable/enable pair from a user's own
        // disconnect and reconnect, which look identical at the transaction level.
        Self.log.notice("soft reconnect blink: \(blinkUUID, privacy: .public) id \(startID, privacy: .public)")
        softReconnectInFlight.insert(blinkUUID)
        defer { softReconnectInFlight.remove(blinkUUID) }
        // Persisted before disabling: if the app dies mid-toggle, recoverStrandedSoftReconnect
        // finds this at the next launch and finishes the job.
        let marker = StrandedDisplay(uuid: blinkUUID, displayID: startID, monitor: port(of: startID).monitor)
        pendingSoftReconnects = [marker] + pendingSoftReconnects.filter { $0.uuid != blinkUUID }
        let disabled = await setEnabled(false, displayID: startID, if: { CGHelpers.onlineDisplay(uuid: blinkUUID) == startID })
        guard await wentOff(startID, after: disabled) else {
            removePendingSoftReconnect(blinkUUID)
            return false
        }
        // Wait for the framebuffer to actually drop before re-enabling (0.9s ceiling if the event never comes),
        // and for this app's display list to show it: while that lags, the display looks like it is back already.
        await ReconfigEvents.shared.next(for: startID, matching: .removeFlag, timeout: 0.9)
        _ = await verifyOffline(displayID: startID, timeout: 4.0)
        var backOnline = false
        for attempt in 0..<3 {
            let targetID = CGHelpers.knownDisplay(uuid: blinkUUID) ?? startID
            // Fired without awaiting: the result is untrustworthy either way (see
            // verifyBackOnline), and the commit can block ~10s after the display is actually
            // back. Enumeration is the only proof. See docs/display-notes.md (softReconnect).
            // The first is sent in any case, unless the user wants the display off by now: what goes off here has
            // to come back, and right after the change nothing that is read can be relied on. A later one can wait
            // behind the commit before it, and then the display can be back or its cable out, or the screens go to
            // sleep (see nextStranded).
            Task {
                _ = await setEnabled(true, displayID: targetID, if: {
                    guard !isDisconnected(uuid: blinkUUID) else { return false }
                    return attempt == 0 || CGHelpers.onlineDisplay(uuid: blinkUUID) == nil
                        && !screensAsleep && !marker.isUnplugged(port(of: startID))
                })
            }
            // Must outlast a display link handshake (2-4s), or re-issuing enable mid-sync restarts it.
            if await verifyBackOnline(uuid: blinkUUID, timeout: 4.0) { backOnline = true; break }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        if !backOnline {
            // The in-flight claim goes first, or the recovery would leave this very display alone. Here, so that a
            // late return still lands in the success path below (mode restore, guard release timing).
            softReconnectInFlight.remove(blinkUUID)
            // One already at work on another display takes this one next.
            while strandedRecoveryInFlight { try? await Task.sleep(nanoseconds: 100_000_000) }
            await recoverStrandedSoftReconnect()
            backOnline = CGHelpers.onlineDisplay(uuid: blinkUUID) != nil
        }
        // The marker stays, for the next wake, launch or look at the menu.
        guard backOnline else { return false }
        removePendingSoftReconnect(blinkUUID)
        if let previousMode, let backID = CGHelpers.knownDisplay(uuid: blinkUUID) {
            await restoreAfterBlink(previousMode, on: backID)
        }
        return true
    }

    /// A reported failure doesn't prove that nothing happened, and a change that timed out can still land (see
    /// ToggleError.timedOut): what went off after all has to come back too.
    private func wentOff(_ displayID: CGDirectDisplayID, after disable: Result<Void, ToggleError>) async -> Bool {
        switch disable {
        case .success: true
        case .failure(.noLongerDue): false
        case .failure(.timedOut): await verifyOffline(displayID: displayID, timeout: Self.lateCommitWindow)
        case .failure: await verifyOffline(displayID: displayID, timeout: 2.0)
        }
    }

    /// Re-enumeration renumbers every mode ID, so the captured mode can't be re-applied directly; re-find
    /// its equivalent by parameters. No match means it no longer enumerates (e.g. smooth scaling was
    /// toggled off); macOS's fallback stands.
    private func restoreAfterBlink(_ mode: CGDisplayMode, on displayID: CGDirectDisplayID) async {
        guard let target = DisplayMode.availableModes(for: displayID).first(where: Self.same(mode)) else { return }
        // A set issued mid-retrain can fail silently; verify and retry briefly.
        for attempt in 0..<4 {
            if CGDisplayCopyDisplayMode(displayID)?.ioDisplayModeID == target.id { return }
            if attempt == 0 {
                _ = await ResolutionService.shared.apply(target, on: displayID)
            } else {
                // Searched again: the IDs can have been renumbered since.
                _ = await ResolutionService.shared.reapply(on: displayID, where: Self.same(mode))
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// Runs SLSConfigureDisplayEnabled inside a CG transaction with `.permanently` (matching
    /// Lunar BlackOut, screen_tune, BetterDisplay), which is what makes the disconnect stick.
    /// `isDue` is asked right before, because the wait for DDC can take seconds.
    private func setEnabled(
        _ enabled: Bool, displayID: CGDirectDisplayID, if isDue: () -> Bool = { true }
    ) async -> Result<Void, ToggleError> {
        let action = enabled ? "enable" : "disable"
        let waited = DispatchTime.now()
        // No DDC traffic while this transaction runs: WindowServer's enable can wait behind an
        // in-flight I2C read and freeze the whole machine with it (issue #33).
        // See docs/display-notes.md (PhysicalDisplayToggleService).
        let releaseDDC = await DDCService.shared.hold()
        let heldMs = DDCService.millisSince(waited)
        if heldMs > DDCService.slowOpThresholdMs {
            Self.log.notice("\(action, privacy: .public) \(displayID, privacy: .public): waited \(Int(heldMs), privacy: .public) ms for DDC to go idle")
        }
        guard isDue() else {
            releaseDDC()
            Self.log.notice("\(action, privacy: .public) \(displayID, privacy: .public): not sent, no longer due")
            return .failure(.noLongerDue)
        }
        let result: Result<Void, ToggleError> = await CGHelpers.runWithTimeout(
            seconds: 10, fallback: .failure(.timedOut)
        ) {
            // Released when the transaction returns, which can be after the wrapper gave up:
            // DDC must stay parked while a late commit is still in WindowServer.
            defer { releaseDDC() }
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else {
                Self.log.error("\(action, privacy: .public) \(displayID, privacy: .public): CGBeginDisplayConfiguration failed")
                return .failure(.configurationFailed(.failure))
            }
            let setErr = SLSConfigureDisplayEnabled(cfg, displayID, enabled)
            guard setErr == .success else {
                CGCancelDisplayConfiguration(cfg)
                Self.log.error("\(action, privacy: .public) \(displayID, privacy: .public): SLSConfigureDisplayEnabled failed \(setErr.rawValue, privacy: .public)")
                return .failure(.configurationFailed(setErr))
            }
            // The call that can block, and WindowServer holding it can stall the whole machine, not
            // just Crisp (issue #33). Timed unconditionally for captures.
            let committing = DispatchTime.now()
            let complete = CGCompleteDisplayConfiguration(cfg, .permanently)
            let commitMs = DDCService.millisSince(committing)
            guard complete == .success else {
                CGCancelDisplayConfiguration(cfg)
                Self.log.error("\(action, privacy: .public) \(displayID, privacy: .public): commit failed \(complete.rawValue, privacy: .public) after \(Int(commitMs), privacy: .public) ms")
                return .failure(.configurationFailed(complete))
            }
            if commitMs > DDCService.slowOpThresholdMs {
                Self.log.notice("slow \(action, privacy: .public) \(displayID, privacy: .public): commit took \(Int(commitMs), privacy: .public) ms")
            }
            return .success(())
        }
        // Not the same as what WindowServer will actually do (see ToggleError.timedOut).
        let waitedMs = DDCService.millisSince(waited)
        if case .failure = result {
            Self.log.notice("\(action, privacy: .public) \(displayID, privacy: .public): reported failure after \(Int(waitedMs), privacy: .public) ms")
        } else {
            Self.log.notice("\(action, privacy: .public) \(displayID, privacy: .public): reported success after \(Int(waitedMs), privacy: .public) ms")
        }
        return result
    }

    /// True once the display is back in the online list, which omits SLS-disabled displays, so "online"
    /// doubles as the enabled check. A successful setEnabled transaction is NOT proof: around sleep
    /// transitions it reports success while still disabled (verified live). Only enumeration counts.
    private func verifyBackOnline(uuid displayUUID: String, timeout: TimeInterval) async -> Bool {
        await CGHelpers.poll(max(Int(timeout * 10), 1)) { CGHelpers.onlineDisplay(uuid: displayUUID) != nil }
    }

    /// The disable half of verifyBackOnline, untrustworthy the same way: the transaction
    /// reports what was asked, not what took.
    private func verifyOffline(displayID: CGDirectDisplayID, timeout: TimeInterval) async -> Bool {
        await CGHelpers.poll(max(Int(timeout * 10), 1)) { !CGHelpers.onlineDisplays().contains(displayID) }
    }

    /// Battery presence is the lid-independent laptop test for Clamshell Sleep: the built-in
    /// panel can vanish from the display list entirely while the lid is closed.
    static let hasBattery = IORegistry.first(ofClass: "AppleSmartBattery") { _ in true } ?? false

    /// Throwaway virtual display held while blinking a portable's sole active display, to
    /// block Clamshell Sleep (see softReconnect). Fixed product/serial so macOS doesn't
    /// re-prompt "what to show" on every blink. nil unless it verifiably comes online.
    private func makeBlinkSleepGuard() async -> CGVirtualDisplay? {
        guard let vd = try? await VirtualDisplayService.build(
            name: "Crisp Blink Guard", width: 1920, height: 1080, productID: 0xB11C, serialNumber: 0xB11C,
            hiDPI: false, modes: [VirtualDisplayService.mode(1920, 1080, rate: 60)]) else { return nil }
        return await CGHelpers.poll(20) { CGHelpers.onlineDisplays().contains(vd.displayID) } ? vd : nil
    }

    // MARK: - Reconcile / Wake restore

    /// Re-applies a remembered disconnect once its display is back online (reboot, replug, or
    /// macOS re-enabling it) so it doesn't have to be redone by hand every boot (issue #93);
    /// drops the record if it can't take, so the list never claims a lit display is
    /// disconnected. See docs/display-notes.md (reconcile).
    func reconcile() {
        guard !disconnected.isEmpty else { return }
        let onlineIDs = CGHelpers.onlineDisplays()
        let onlineUUIDs = Set(onlineIDs.map { uuid(for: $0) })
        let resurfaced = disconnected.filter { onlineUUIDs.contains($0.uuid) }
        guard !resurfaced.isEmpty else {
            // Baseline for restoreStates: a resolution picked in between is what goes back, not a stale one.
            baselineModes = currentStates()
            return
        }
        // Intel has no working disconnect to re-apply; forget the record and keep the UI honest.
        guard isSupported else {
            disconnected.removeAll { onlineUUIDs.contains($0.uuid) }
            saveDesired()
            return
        }
        // A live blink or reconnect is already putting this display back online on purpose.
        let pending = resurfaced.filter {
            !reapplyInFlight.contains($0.uuid)
                && !softReconnectInFlight.contains($0.uuid)
                && !reconnectInFlight.contains($0.uuid)
                && !awaitingLateCommit.contains($0.uuid)
        }
        guard !pending.isEmpty else { return }
        let leaving = Set(onlineIDs.filter { id in
            let displayUUID = uuid(for: id)
            return pending.contains { $0.uuid == displayUUID }
        })
        pendingPassModes = (baselineModes.isEmpty ? currentStates() : baselineModes)
            .filter { !leaving.contains($0.id) }
        for record in pending {
            reapplyInFlight.insert(record.uuid)
            Task { [weak self] in
                guard let self else { return }
                await self.reapplyRemembered(record.uuid)
                self.reapplyInFlight.remove(record.uuid)
            }
        }
    }

    /// Displays whose remembered disconnect is mid-reapply, so a reconfiguration burst can't
    /// stack a second attempt on the same display.
    private var reapplyInFlight: Set<String> = []

    /// The other displays' modes as of the last refresh with no remembered display online:
    /// the arrangement WindowServer puts back once the remembered display goes off again.
    /// Must be captured before the reapply, not live inside it (measured, not reasoned: #101).
    /// See docs/display-notes.md (restoreStates).
    private var baselineModes: [DisplayState] = []

    /// One restore snapshot per reconcile pass, not one per record (two records each taking
    /// their own landed the same restore twice, 19ms apart).
    private var pendingPassModes: [DisplayState]?

    /// Starts this pass's one restore, once a disable has actually moved things (restoreStates'
    /// window is finite).
    private func startPassRestoreIfNeeded() {
        guard let states = pendingPassModes else { return }
        pendingPassModes = nil
        Task { [weak self] in await self?.restoreStates(states) }
    }

    /// One display's half of reconcile: put it back the way the user left it, or forget it.
    private func reapplyRemembered(_ recordUUID: String) async {
        guard !reconnectInFlight.contains(recordUUID) else { return }
        guard let liveID = CGHelpers.onlineDisplay(uuid: recordUUID)
        else { return }  // gone again by itself; the record still stands for next time
        let refused = wouldLeaveNoActiveDisplay(liveID)
        Self.log.notice("remembered disconnect for \(recordUUID, privacy: .public) id \(liveID, privacy: .public): \(refused ? "refused, it is the last active display" : "re-applying", privacy: .public)")
        var stillOnline = true
        var timedOut = false
        if !refused {
            // Same arrangement-move risk as disconnect() (#108); restore targets the modes
            // from before the display resurfaced (baselineModes), not the ones its own enable produced.
            if case .failure(.timedOut) = await setEnabled(false, displayID: liveID) {
                timedOut = true
            }
            // Started before the verify below (which can hold for seconds) so the visible flip
            // stays short; a no-op if nothing actually moved.
            startPassRestoreIfNeeded()
            // Settled by enumeration, not the transaction's result (see verifyBackOnline). 4s
            // window matches softReconnect's, for the same display-link-handshake reason.
            stillOnline = !(await verifyOffline(displayID: liveID, timeout: 4.0))
            if stillOnline {
                // Confirmed with a second, longer look before letting the record go: #33 had
                // WindowServer hold a commit for 29.5s after a reported failure.
                stillOnline = !(await verifyOffline(displayID: liveID, timeout: 2.0))
            }
        }
        guard let idx = disconnected.firstIndex(where: { $0.uuid == recordUUID }) else { return }
        if stillOnline, !timedOut, CGHelpers.onlineDisplays().contains(liveID) {
            // Still lit: forget the record, so the list never claims a display is disconnected
            // while the user is looking at it. Exception: after a timeout (not evidence the
            // change failed, see ToggleError.timedOut) the record stays for the next refresh to
            // decide, since #33 shows a commit can still land 29.5s later.
            Self.log.notice("record dropped for \(recordUUID, privacy: .public) id \(liveID, privacy: .public): still lit")
            if refused { park(disconnected[idx]) }
            disconnected.remove(at: idx)
        } else {
            // Off (regardless of what the transaction reported) is decided the same way:
            // dropping the record here would strand the display with no way back through the UI.
            disconnected[idx].displayID = liveID
        }
        saveDesired()
    }

    /// Guards against overlapping recovery runs from reconfiguration-callback bursts, same
    /// as restoreInFlight below for restoreIfNoActiveDisplay.
    private var strandedRecoveryInFlight = false

    /// How often each marked display was turned on since the launch or the last wake.
    private var strandedTries: [String: Int] = [:]

    /// Turns on what a softReconnect left off: the app died mid-toggle (crash, force-quit), or the
    /// display never came back. Only those: the marker names them, and StrandedDisplay decides
    /// whether its ID still means that display. Cheap no-op unless a marker is set. See
    /// docs/display-notes.md (softReconnect).
    func recoverStrandedSoftReconnect() async {
        guard isSupported, !strandedRecoveryInFlight else { return }
        strandedRecoveryInFlight = true
        defer { strandedRecoveryInFlight = false }
        while let target = nextStranded() {
            let result = await setEnabled(true, displayID: target.id, if: {
                guard nextStranded() == target else { return false }
                strandedTries[target.uuid, default: 0] += 1
                Self.log.notice("a soft reconnect left \(target.uuid, privacy: .public) off, turning on id \(target.id, privacy: .public)")
                return true
            })
            if case .failure(.noLongerDue) = result { continue }
            // Never trust the API result alone. Longer than softReconnect waits between its own tries: each
            // enable restarts the link handshake, and a link slower than those tries never finished one.
            _ = await verifyBackOnline(uuid: target.uuid, timeout: 10.0)
        }
    }

    /// Drops the markers that have nothing left to do and names the next display to turn on.
    private func nextStranded() -> StrandedDisplay.Target? {
        let pending = pendingSoftReconnects
        // Turned on while the screens go to sleep, a display stays off until logout (#246).
        guard !pending.isEmpty, !screensAsleep else { return nil }
        let online = Set(CGHelpers.onlineDisplays())
        let next = StrandedDisplay.next(
            in: pending, tries: strandedTries,
            listed: online.union(CGHelpers.knownDisplays()).map {
                StrandedDisplay.Listed(id: $0, uuid: CGHelpers.uuidString(for: $0), isOnline: online.contains($0))
            },
            disconnected: disconnected.map { ($0.uuid, $0.displayID) }, blinking: softReconnectInFlight, port: port)
        next.forget.forEach(removePendingSoftReconnect)
        return next.turnOn
    }

    /// One more try each time: macOS says nothing when a display that is off is plugged in again (#303), and
    /// someone who looks for a dark one opens the menu.
    private func retryStrandedWhenTheMenuOpens() {
        NotificationCenter.default.onMain(.crispPanelDidOpen) { [weak self] in
            guard let self else { return }
            strandedTries = strandedTries.mapValues { min($0, StrandedDisplay.tryLimit - 1) }
            Task { await self.recoverStrandedSoftReconnect() }
        }
    }

    /// Re-poll count/interval before committing to a restore: the count is per-process and can
    /// trail reality by up to ~150ms (issue #117), so a single sample is unreliable.
    /// See docs/display-notes.md (restoreIfNoActiveDisplay).
    private static let settleRepolls = 10
    private static let settleRepollInterval: UInt64 = 100_000_000

    /// The bound near a wake, and how near counts. A monitor coming out of standby at a
    /// wake can take seconds to enumerate: on #168 a DSC panel over USB-C came online
    /// about 250 ms after the ten re-polls had given up. Forty re-polls give the rescue
    /// about 6 s, the window softReconnect gives a link handshake (4 s and its 2 s last
    /// look). Only near a wake, so an undock while awake keeps its ~4 s of dark; 15 s is
    /// about as long as the wake chain's passes run.
    private static let wakeSettleRepolls = 40
    private static let wakeSettleSpan = 15.0

    /// Stamped on every didWake and screensDidWake.
    private var lastWake: DispatchTime?
    /// Set by willSleep and screensDidSleep, cleared by the next wake. A DarkWake posts
    /// neither wake notification, so the rescue stays down through it too.
    private var screensAsleep = false

    /// Read on every pass rather than once: the wake notification can land after the
    /// first callback of that wake has already started the settle. A soft reconnect or its
    /// recovery gets the same time: enough for its first try, and a rescue before that would turn
    /// on a display the user disconnected and drop its record. If the first try brings nothing
    /// back, a dark desk is worse.
    private func repollLimit(askedAt asked: DispatchTime) -> Int {
        if strandedRecoveryInFlight || !softReconnectInFlight.isEmpty { return Self.wakeSettleRepolls }
        guard let lastWake, lastWake + Self.wakeSettleSpan > asked else { return Self.settleRepolls }
        return Self.wakeSettleRepolls
    }

    /// Guards against overlapping restore attempts from reconfiguration-callback bursts.
    private var restoreInFlight = false

    /// The blackout rescue: a physical unplug bypasses disconnect()'s last-screen guard
    /// entirely (built-in disabled via Crisp + cable pulled = zero active, and macOS won't
    /// re-enable it), so this brings back a still-attached disconnected display, built-in
    /// first. Grew a layer per desk shape (#91, #99, #106, #117, #112).
    /// See docs/display-notes.md (restoreIfNoActiveDisplay).
    func restoreIfNoActiveDisplay() {
        guard isSupported, !disconnected.isEmpty else { return }
        // Every stand-down is logged: a dark-desk capture otherwise can't tell "never asked"
        // from "asked and refused" (issue #92).
        let active = phantomAwareActiveDisplayCount()
        guard !restoreInFlight, active == 0 else {
            Self.log.notice("restore asked with \(self.disconnected.count, privacy: .public) record(s): \(active, privacy: .public) active display(s), in flight \(self.restoreInFlight, privacy: .public), standing down")
            return
        }
        restoreInFlight = true
        let asked = DispatchTime.now()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self else { return }
            defer { self.restoreInFlight = false }
            // Re-polled, not watched: the count trails reality (#117) and is unreliable during a
            // display sleep. Near a wake the bound is wakeSettleRepolls (#168).
            var settled = self.phantomAwareActiveDisplayCount()
            var repolls = 0
            while settled == 0, repolls < self.repollLimit(askedAt: asked) {
                try? await Task.sleep(nanoseconds: Self.settleRepollInterval)
                guard !Task.isCancelled else { return }
                settled = self.phantomAwareActiveDisplayCount()
                repolls += 1
            }
            guard settled == 0 else {
                Self.log.notice("restore settled: \(settled, privacy: .public) active display(s) after 2 s and \(repolls, privacy: .public) re-poll(s), standing down")
                return
            }
            // A lid close takes the built-in away about 5 s before Clamshell Sleep: an enable
            // then reports success and WindowServer keeps the display off until logout (#246).
            guard !self.screensAsleep else {
                Self.log.notice("screens asleep, restore stands down: \(self.disconnected.count, privacy: .public) record(s) kept")
                return
            }
            // Logged because every screen is black here: distinguishes a Crisp restore from
            // macOS re-probing on its own (#91).
            Self.log.notice("no active display, restoring from \(self.disconnected.count, privacy: .public) record(s) after 2 s and \(repolls, privacy: .public) re-poll(s)")
            // Built-in tried first (flag from disconnect time; a live query is unreliable here).
            let candidates = self.disconnected
                .map { record in (record, self.currentID(of: record)) }
                .sorted { self.wasBuiltin($0.0, id: $0.1) && !self.wasBuiltin($1.0, id: $1.1) }
            for (record, _) in candidates {
                // macOS re-probes on its own and often wins the race; stop as soon as anything's back.
                guard !self.screensAsleep, self.phantomAwareActiveDisplayCount() == 0 else { return }
                guard case .success = await self.reconnect(uuid: record.uuid, byUser: false) else { continue }
                self.park(record)
                // Not proof of recovery (see verifyBackOnline): only enumeration ends the
                // restore; otherwise move to the next record.
                if await CGHelpers.poll(20, until: { self.phantomAwareActiveDisplayCount() > 0 }) { return }
            }
        }
    }

    // MARK: - Parked record and the Tools switch (#202)

    /// A built-in Disconnect the rescue (or a refused re-apply) had to undo, kept so the next
    /// dock with one of its externals switches the built-in off again. Reconnect on the
    /// built-in ends it, because a fresh disconnect replaces it and a user reconnect never
    /// parks. See docs/display-notes.md (parked record).
    private var parked: DisconnectedDisplay?
    private let parkedKey = "crisp.PhysicalParkedDisconnect"
    private var parkedReapplyInFlight = false
    /// Set by a Reconnect of the built-in while the Tools switch is on, so the switch leaves it
    /// lit until the next undock. ponytail: memory only, so a relaunch while docked turns it
    /// off again; persist it if that bites.
    private var standDownUntilUndock = false

    private func park(_ record: DisconnectedDisplay) {
        guard record.isBuiltin == true, record.companions?.isEmpty == false else { return }
        Self.log.notice("parked disconnect for \(record.uuid, privacy: .public), re-applies with \(record.companions?.count ?? 0, privacy: .public) external(s)")
        setParked(record)
    }

    /// Turning the Tools switch off also ends what it set up.
    func clearParked() {
        setParked(nil)
        standDownUntilUndock = false
    }

    /// Called on every refresh and when the Tools switch turns on. Waits 4 s (a display link
    /// handshake runs 2 to 4 s) and looks again before acting, so a dock that is still
    /// settling does not count.
    func reapplyParkedIfDocked() {
        if standDownUntilUndock, viewableActiveDisplays().allSatisfy(CGHelpers.isBuiltin) {
            standDownUntilUndock = false
        }
        guard isSupported, !parkedReapplyInFlight, let target = dockTarget(),
              dockedExternal(builtinUUID: target.uuid, companions: target.companions) != nil else { return }
        parkedReapplyInFlight = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self else { return }
            defer { self.parkedReapplyInFlight = false }
            guard let now = self.dockTarget(), now.uuid == target.uuid,
                  let external = self.dockedExternal(builtinUUID: now.uuid, companions: now.companions),
                  let display = self.displayManager?.displays.withUUID(now.uuid)
            else { return }
            let source = now.companions == nil ? "the switch" : "the parked record"
            Self.log.notice("built-in \(now.uuid, privacy: .public) off again by \(source, privacy: .public): \(external, privacy: .public) is active")
            if case .failure(let error) = await self.disconnect(display) {
                Self.log.notice("built-in \(now.uuid, privacy: .public) off again refused: \(error.description, privacy: .public)")
            }
        }
    }

    /// The built-in to switch off and which externals count: any (nil) with the Tools switch
    /// on, otherwise the parked record's own.
    private func dockTarget() -> (uuid: String, companions: Set<String>?)? {
        if SettingsService.shared.disconnectBuiltinWhenDocked {
            guard !standDownUntilUndock,
                  let builtin = displayManager?.displays.first(where: { $0.isBuiltin }) else { return nil }
            return (builtin.displayUUID, nil)
        }
        guard let parked else { return nil }
        return (parked.uuid, Set(parked.companions ?? []))
    }

    /// An external that counts, when the built-in is lit and the rescue's own phantom-aware
    /// count sees at least one display besides it: a #112 phantom at wake carries a real
    /// external's UUID and must not switch the built-in off.
    private func dockedExternal(builtinUUID: String, companions: Set<String>?) -> String? {
        guard let builtinID = CGHelpers.onlineDisplay(uuid: builtinUUID),
              CGDisplayIsActive(builtinID) != 0,
              phantomAwareActiveDisplayCount() >= 2 else { return nil }
        return viewableActiveDisplays().filter { $0 != builtinID }.map { uuid(for: $0) }
            .first { companions?.contains($0) ?? true }
    }

    private func setParked(_ record: DisconnectedDisplay?) {
        parked = record
        if let record {
            UserDefaults.standard.encode(record, forKey: parkedKey)
        } else {
            UserDefaults.standard.removeObject(forKey: parkedKey)
        }
    }

    private func loadParked() {
        parked = UserDefaults.standard.decoded(parkedKey)
    }

    // MARK: - Persistence

    private func saveDesired() {
        UserDefaults.standard.encode(disconnected, forKey: desiredKey)
    }

    private func loadDesired() {
        guard let saved: [DisconnectedDisplay] = UserDefaults.standard.decoded(desiredKey) else { return }
        disconnected = saved
        // Nothing is disconnected yet; this only seeds the "Disconnected" UI. The first
        // refresh after launch re-applies it through reconcile(), where the safety rails are.
    }
}

// MARK: - Built-in display shortcut

extension PhysicalDisplayToggleService {
    var canToggleBuiltin: Bool {
        BuiltinDisplayToggle.isAvailable(in: builtinToggleState, hasBattery: Self.hasBattery)
    }

    private var builtinToggleState: BuiltinDisplayToggle.State {
        .init(
            isSupported: isSupported,
            connected: displayManager?.displays.map { .init(uuid: $0.displayUUID, isBuiltin: $0.isBuiltin) } ?? [],
            disconnected: disconnected.map { .init(uuid: $0.uuid, isBuiltin: $0.isBuiltin) }
        )
    }

    /// Toggles the built-in panel even when it is absent from the live display list.
    /// Decide inside the queue so earlier connection changes have finished first.
    /// A reconnect is a user action, so Auto-Disconnect stays off until the next undock.
    @discardableResult
    func toggleBuiltin() async -> Result<Void, ToggleError> {
        await connectionQueue.run {
            switch BuiltinDisplayToggle.action(for: self.builtinToggleState) {
            case .unsupported: return .failure(.unsupportedPlatform)
            case .notFound: return .failure(.displayNotFound)
            case .reconnect(let uuid): return await self.performReconnect(uuid: uuid, byUser: true)
            case .disconnect(let uuid):
                guard let display = self.displayManager?.displays.withUUID(uuid) else {
                    return .failure(.displayNotFound)
                }
                return await self.performDisconnect(display, returnInput: nil, fromPreset: false)
            }
        }
    }
}

// MARK: - Late commits

extension PhysicalDisplayToggleService {
    /// How long a timed-out change is watched before the record is left as it is.
    private static let lateCommitWindow: TimeInterval = 30

    private func remember(_ snapshot: DisconnectedDisplay) {
        disconnected.removeAll { $0.uuid == snapshot.uuid }
        disconnected.append(snapshot)
        saveDesired()
        if parked?.uuid == snapshot.uuid { setParked(nil) }
    }

    /// A timed-out disconnect: decided by enumeration. If it never lands, reconcile re-applies
    /// the record, or drops it if the display stays lit.
    private func watchLateDisconnect(_ uuid: String, displayID: CGDirectDisplayID, otherStates: [DisplayState]) {
        awaitingLateCommit.insert(uuid)
        Task { [weak self] in
            guard let self else { return }
            let landed = await verifyOffline(displayID: displayID, timeout: Self.lateCommitWindow)
            awaitingLateCommit.remove(uuid)
            Self.log.notice("timed-out disconnect of \(uuid, privacy: .public): \(landed ? "landed late" : "not landed after the late-commit window", privacy: .public)")
            if landed { await restoreStates(otherStates) }
            displayManager?.refreshDisplays()
        }
    }

    /// A timed-out reconnect: the record drops once the display is back online. The input is
    /// not written back after a late landing.
    private func watchLateReconnect(_ uuid: String) {
        awaitingLateCommit.insert(uuid)
        Task { [weak self] in
            guard let self else { return }
            let landed = await verifyBackOnline(uuid: uuid, timeout: Self.lateCommitWindow)
            if landed {
                disconnected.removeAll { $0.uuid == uuid }
                saveDesired()
            }
            awaitingLateCommit.remove(uuid)
            Self.log.notice("timed-out reconnect of \(uuid, privacy: .public): \(landed ? "landed late, record dropped" : "not landed after the late-commit window", privacy: .public)")
            displayManager?.refreshDisplays()
        }
    }
}

// MARK: - Sleep and wake

extension PhysicalDisplayToggleService {
    /// didWake and screensDidWake both: the blackout restore waits longer near a wake (#168).
    /// willSleep and screensDidSleep: a display enabled while macOS takes the screens down
    /// stays off until logout, so the restore stands down until the next wake (#246).
    private func observeSleepAndWake() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in NSWorkspace.wakeNotifications { workspace.onMain(name) { [weak self] in self?.noteWake() } }
        for name in NSWorkspace.sleepNotifications { workspace.onMain(name) { [weak self] in self?.screensAsleep = true } }
        // Started while the screens sleep (an update or a relaunch at night), Crisp gets no
        // sleep notification and would rescue a display the user disconnected. Every online
        // display reports asleep then, so start as if the notification had come.
        let online = CGHelpers.onlineDisplays()
        screensAsleep = !online.isEmpty && online.allSatisfy { CGDisplayIsAsleep($0) != 0 }
        if screensAsleep { Self.log.notice("started with the screens asleep: the restore waits for the wake") }
    }

    private func noteWake() {
        lastWake = .now()
        screensAsleep = false
        strandedTries = [:]
        Self.log.notice("wake noted: the blackout restore allows \(Self.wakeSettleRepolls, privacy: .public) re-polls for \(Int(Self.wakeSettleSpan), privacy: .public) s")
        // A rescue that stood down while the screens were asleep gets no callback to re-ask it
        // when only the screens wake (a display sleep, or a keyboard wake in clamshell).
        restoreIfNoActiveDisplay()
    }
}

extension PhysicalDisplayToggleService {
    /// The disconnected displays that are still plugged in, which the panel offers to
    /// reconnect. An unplugged one keeps its record, so a re-plug turns it off again (#101),
    /// but gets no row: Reconnect cannot bring it back.
    var reconnectable: [DisconnectedDisplay] {
        guard !disconnected.isEmpty else { return [] }
        let attached = attachedProductNames()
        return disconnected.filter { record in
            ReconnectableDisplays.isReconnectable(
                name: record.name,
                isBuiltin: record.isBuiltin,
                attachedProductNames: attached
            )
        }
    }

    /// The product names of the externals plugged in, lit or turned off, or nil when no
    /// framebuffer services exist at all (signal unavailable). A display Crisp turned off
    /// has no CoreGraphics UUID, and SkyLight keeps listing an unplugged one's ID, so
    /// neither tells; the framebuffer's EDID attributes go away at the unplug (measured
    /// 2026-11-20 on IOMobileFramebufferShim, 2026-12-09 on AppleCLCD2). Matching the
    /// `IOMobileFramebuffer` superclass covers both `AppleCLCD2` (M1/M2) and
    /// `IOMobileFramebufferShim` (#339). ponytail: by name, so of two identical monitors
    /// one plugged in shows both rows; match the EDID serial if that comes up.
    private func attachedProductNames() -> Set<String>? {
        var nodes: [ReconnectableDisplays.FramebufferNode] = []
        IORegistry.forEach(ofClass: "IOMobileFramebuffer") { entry in
            nodes.append(ReconnectableDisplays.FramebufferNode(
                productName: Self.productAttributes(of: entry)?["ProductName"] as? String))
        }
        return ReconnectableDisplays.attachedProductNames(from: nodes)
    }

    private static func productAttributes(of framebuffer: io_service_t) -> [String: Any]? {
        let attributes: [String: Any]? = IORegistry.property("DisplayAttributes", of: framebuffer)
        return attributes?["ProductAttributes"] as? [String: Any]
    }

    /// What is plugged in at a display's port, lit or turned off, by the same EDID attributes: CoreDisplay names the
    /// framebuffer of an ID also while the display is off (measured 2026-12-27).
    private func port(of displayID: CGDirectDisplayID) -> StrandedDisplay.Port {
        guard let location = DDCService.shared.channelLocation(for: displayID) else { return .unreadable }
        return IORegistry.first(ofClass: "IOMobileFramebuffer") { entry -> StrandedDisplay.Port? in
            guard IORegistry.path(of: entry) == location else { return nil }
            guard let product = Self.productAttributes(of: entry) else { return .empty }
            return DDCService.displayIdentity(from: product).map { .monitor($0) } ?? .unreadable
        } ?? .unreadable
    }
}
