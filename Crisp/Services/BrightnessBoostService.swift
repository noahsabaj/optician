import AppKit
import CoreGraphics

/// Policy for Extra Brightness: which displays can boost, the overlay factor above 100%, the HDR switch
/// boost needs, and the per-display toggle by displayUUID. Also the explicit per-display HDR toggle
/// (private MonitorPanel.framework, dlopen + KVC like DisplayPresetService).
@MainActor
final class BrightnessBoostService {
    static let shared = BrightnessBoostService()

    /// What is known of one display, in one entry, so that all of it goes when the display does: an ID is reused, and
    /// records kept apart were forgotten before (#412).
    private struct State {
        /// In the disable-collapse (collapseAndDisable); syncOverlay skips it so the poll cannot fight it.
        var isCollapsing = false
        /// Auto-disables only after headroom loss persists 1.5s (wall clock), riding out dips in mode-change
        /// storms (docs/brightness-notes.md, Extra Brightness).
        var headroomLostAt: Date?
        /// The factor is above identity: the first entry into the boost region arms fastPollUntil.
        var isBoosting = false
        /// The latest setEnabled call, so an enable that slept through the HDR settle can tell it is stale.
        var toggle: (id: UUID, enabled: Bool)?
        /// Guards a stale mode switch from firing after a newer request supersedes it mid-wait.
        var hdrRequest: UUID?
        /// Cached: MPDisplay's read is a synchronous WindowServer round trip hit on every HDR-toggle render.
        /// Cleared on reconfiguration (docs/brightness-notes.md, Extra Brightness).
        var supportsHDR: Bool?
        /// HDR at the last sync, to see a flip: an HDR flip fires no setModeFlag, so DisplayManager's Color Mode
        /// restore never sees it (#384).
        var lastHDR: Bool?
    }
    private var states: [CGDirectDisplayID: State] = [:]

    /// Animates DisplayInfo.maxBrightness for the slider range glide and hosts collapseAndDisable, so a rapid
    /// re-enable cancels either.
    private var maxAnimators: [CGDirectDisplayID: BrightnessAnimator] = [:]

    private func animateMaxBrightness(to target: Double, for display: DisplayInfo) {
        maxAnimators.animator(for: display.displayID).animate(
            from: display.maxBrightness, to: target, duration: 0.2
        ) { [weak display] value, _ in
            display?.maxBrightness = value
        }
    }

    /// Re-clamps the overlay factor while boosted: headroom drifts with brightness and thermals with no
    /// notification. Ends when nothing is boosted. See docs/brightness-notes.md (Extra Brightness).
    private var headroomPollTask: Task<Void, Never>?

    /// One pending reconcile: a connect or disconnect storm posts the screen-parameters notification many
    /// times, and each reapplyAll is a full DDC/gamma/overlay pass.
    private var reapplyAfterReconfigTask: Task<Void, Never>?

    /// While in the future the poll runs at 16ms, not 500ms, to track the EDR ramp after entering the boost
    /// region (docs/brightness-notes.md, Extra Brightness).
    private var fastPollUntil: Date?

    private func startHeadroomPollIfNeeded() {
        guard headroomPollTask == nil else { return }
        headroomPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let fast = self.flatMap { s in s.fastPollUntil.map { Date() < $0 } } ?? false
                try? await Task.sleep(nanoseconds: fast ? 16_000_000 : 500_000_000)
                guard let self else { return }
                var anyBoosted = false
                // Also visits enabled displays with no capability now, so the debounced auto-disable can resolve them.
                for display in DisplayManagerAccessor.shared.displays
                where display.maxBrightness > 100 || self.isEnabled(for: display) {
                    anyBoosted = true
                    self.syncOverlay(for: display)
                    guard !display.isBuiltin else { continue }
                    let id = display.displayID
                    guard self.isEnabled(for: display), !self.hasHeadroom(id) else {
                        self.states[id]?.headroomLostAt = nil
                        continue
                    }
                    let since = self.states[id]?.headroomLostAt ?? Date()
                    self.states[id, default: State()].headroomLostAt = since
                    if Date().timeIntervalSince(since) >= 1.5 {
                        self.states[id]?.headroomLostAt = nil
                        await self.setEnabled(false, for: display)
                    }
                }
                if !anyBoosted {
                    self.headroomPollTask = nil
                    return
                }
            }
        }
    }

    private init() {
        NotificationCenter.default.onMain(NSApplication.didChangeScreenParametersNotification) { [weak self] in
            self?.screenParametersChanged()
        }
    }

    // MARK: - Persistence (displayUUID keyed, survives displayID reassignment)

    private func enabledKey(_ uuid: String) -> String { "crisp.BoostEnabled.\(uuid)" }
    /// Set when boost itself switched an external into HDR, so disabling reverts it; untouched if the user had HDR on.
    private func switchedHDRKey(_ uuid: String) -> String { "crisp.BoostSwitchedHDR.\(uuid)" }

    func isEnabled(for display: DisplayInfo) -> Bool {
        UserDefaults.standard.bool(forKey: enabledKey(display.displayUUID))
    }

    // MARK: - Headroom

    /// What the display could do: the slider ceiling. 1.0 on SDR-only displays.
    private func potentialHeadroom(for displayID: CGDirectDisplayID) -> Double {
        NSScreen.screen(for: displayID).map { Double($0.maximumPotentialExtendedDynamicRangeColorComponentValue) } ?? 1.0
    }

    private func hasHeadroom(_ displayID: CGDirectDisplayID) -> Bool {
        potentialHeadroom(for: displayID) > BrightnessBoostMath.hdrReadyThreshold
    }

    // MARK: - Eligibility

    /// Boostable: usable EDR headroom (built-in XDR, or an external in HDR), or an external we can switch to HDR.
    func isEligible(_ display: DisplayInfo) -> Bool {
        guard display.isOnline, !VirtualDisplayService.shared.isVirtualDisplay(display.displayID) else { return false }
        return hasHeadroom(display.displayID) || (!display.isBuiltin && supportsHDRMode(display.displayID))
    }

    /// Live ceiling for automation; unlike DisplayInfo.maxBrightness it is not lowered mid range animation.
    func maximumBrightness(for display: DisplayInfo) -> Double {
        guard isEnabled(for: display), isEligible(display) else { return 100 }
        return BrightnessBoostMath.sliderMax(potentialHeadroom: potentialHeadroom(for: display.displayID))
    }

    /// An accepted CLI set must not be clamped by the remaining range animation.
    func settleMaximumBrightness(_ maximum: Double, for display: DisplayInfo) {
        maxAnimators[display.displayID]?.cancel()
        display.maxBrightness = maximum
    }

    // MARK: - Toggle

    /// Async: switching an external into HDR needs time to settle. False when enabling failed. `revertOwnHDR`
    /// false skips the HDR revert on disable (the explicit HDR-off path switches modes itself).
    @discardableResult
    func setEnabled(_ enabled: Bool, for display: DisplayInfo, revertOwnHDR: Bool = true) async -> Bool {
        let id = display.displayID
        let uuid = display.displayUUID
        let request = UUID()
        states[id, default: State()].toggle = (request, enabled)
        if enabled {
            // Cancel a disable-collapse from a rapid off/on flip and clear its marker.
            BrightnessService.shared.cancelAnimation(for: id)
            maxAnimators[id]?.cancel()
            states[id]?.isCollapsing = false
            var switchedHDRForThisAttempt: (uuid: String, token: UUID)?
            if !display.isBuiltin, !hasHeadroom(id) {
                guard let targetUUID = CGHelpers.uuidString(for: id), supportsHDRMode(id) else { return false }
                let requestToken = UUID()
                states[id, default: State()].hdrRequest = requestToken
                guard setHDRMode(
                    true, for: display, expectedUUID: targetUUID,
                    requestToken: requestToken
                ) else { return false }
                switchedHDRForThisAttempt = (targetUUID, requestToken)
                // Let WindowServer re-sync the display in HDR mode.
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                // Switched again during the settle: this attempt is stale. An off undoes its HDR switch,
                // unless a newer HDR request owns the mode (setHDRMode checks the token).
                if let latest = states[id]?.toggle, latest.id != request {
                    if !latest.enabled {
                        _ = setHDRMode(false, for: display, expectedUUID: targetUUID, requestToken: requestToken)
                    }
                    return latest.enabled
                }
            }
            let newMax = BrightnessBoostMath.sliderMax(potentialHeadroom: potentialHeadroom(for: id))
            guard newMax > 100 else {
                // No usable headroom: fail quietly and roll back an HDR switch made by THIS attempt (a half-engaged switch
                // leaves HDR rendering into an SDR link). A user-set HDR mode stays.
                if let request = switchedHDRForThisAttempt {
                    _ = setHDRMode(
                        false, for: display, expectedUUID: request.uuid,
                        requestToken: request.token
                    )
                }
                return false
            }
            UserDefaults.standard.set(true, forKey: enabledKey(uuid))
            if switchedHDRForThisAttempt != nil {
                UserDefaults.standard.set(true, forKey: switchedHDRKey(uuid))
            }
            animateMaxBrightness(to: newMax, for: display)
            syncOverlay(for: display)
            return true
        } else {
            let switchedHDR = UserDefaults.standard.bool(forKey: switchedHDRKey(uuid))
            UserDefaults.standard.removeObject(forKey: switchedHDRKey(uuid))
            UserDefaults.standard.set(false, forKey: enabledKey(uuid))
            collapseAndDisable(for: display)
            if revertOwnHDR, switchedHDR, !display.isBuiltin, isHDREnabled(for: display) {
                _ = await setHDRPreference(false, for: display)
            }
            return true
        }
    }

    /// Brightness and maxBrightness glide to 100 from one progress animator (two phases made the thumb drop
    /// then rise; docs/brightness-notes.md). The overlay factor uses the frozen starting max (max0) so it
    /// tracks the thumb.
    private func collapseAndDisable(for display: DisplayInfo) {
        let displayID = display.displayID
        let v0 = display.brightness
        let max0 = display.maxBrightness
        guard abs(v0 - 100) > 0.001 || abs(max0 - 100) > 0.001 else {
            finishDisable(for: display)
            return
        }
        states[displayID, default: State()].isCollapsing = true
        maxAnimators.animator(for: displayID).animate(from: 1.0, to: 0.0, duration: 0.35) { [weak self, weak display] p, isLast in
            guard let self else { return }
            guard let display else {
                // Deallocated mid-collapse (disconnect): drop the marker so a reused ID is not stuck muted.
                self.states[displayID]?.isCollapsing = false
                self.maxAnimators[displayID]?.cancel()
                return
            }
            // At or below 100 is native range and stays put; only the excess collapses.
            let vEnd = min(v0, 100)
            display.brightness = vEnd + p * (v0 - vEnd)
            display.maxBrightness = 100 + p * (max0 - 100)
            self.applyBoost(for: display, sliderMax: max0)
            if isLast {
                self.states[displayID]?.isCollapsing = false
                self.finishDisable(for: display)
            }
        }
    }

    private func finishDisable(for display: DisplayInfo) {
        // Close the EDR surface only when everything is static: closing exits EDR mode, and doing it mid-motion flashed.
        let displayID = display.displayID
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !self.isEnabled(for: display) else { return }
            EDROverlayManager.shared.removeOverlay(for: displayID)
        }
    }

    // MARK: - Overlay sync (called on every brightness change)

    /// Applies the boost for the current brightness. While the collapse drives it, running alongside (the poll)
    /// would fight it.
    func syncOverlay(for display: DisplayInfo) {
        let id = display.displayID
        guard display.maxBrightness > 100, states[id]?.isCollapsing != true else { return }
        let factor = applyBoost(for: display, sliderMax: display.maxBrightness)
        if display.isBuiltin {
            let isBoosting = factor > EDROverlayManager.boostThreshold
            // First entry into the boost region arms the fast-poll window for the EDR ramp.
            if isBoosting, states[id]?.isBoosting != true { fastPollUntil = Date().addingTimeInterval(3.0) }
            states[id, default: State()].isBoosting = isBoosting
        }
        startHeadroomPollIfNeeded()
    }

    /// Sends the factor for the display's brightness to the built-in's overlay or an external's transfer table.
    @discardableResult
    private func applyBoost(for display: DisplayInfo, sliderMax: Double) -> Double {
        guard display.isBuiltin else {
            // Externals boost through the transfer table, not an EDR overlay (BrightnessBoostMath.externalBoostCeilingLuminance).
            // Written unconditionally so the poll re-heals the table after an ICC-restore clobber.
            let factor = BrightnessBoostMath.externalBoostFactor(brightness: display.brightness, sliderMax: sliderMax)
            BrightnessService.shared.setBoostFactor(factor, for: display.displayID)
            return factor
        }
        // Clamped to what the display can do now: macOS moves it with brightness and thermals (docs/brightness-notes.md).
        let screen = NSScreen.screen(for: display.displayID)
        let factor = BrightnessBoostMath.overlayFactor(
            brightness: display.brightness,
            sliderMax: sliderMax,
            currentEDR: Double(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0),
            potentialHeadroom: Double(screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0)
        )
        EDROverlayManager.shared.setFactor(factor, for: display.displayID)
        return factor
    }

    // MARK: - Lifecycle

    /// Runs at launch, after wake and on reconfiguration.
    func reapplyAll() {
        syncHDRRouting()
        var anyEnabled = false
        for display in DisplayManagerAccessor.shared.displays where isEnabled(for: display) {
            anyEnabled = true
            let maximum = maximumBrightness(for: display)
            // No usable headroom: leave it to the poll's debounced auto-disable; wake and reconfig reads are
            // unreliable single samples.
            guard maximum > 100 else { continue }
            display.maxBrightness = maximum
            syncOverlay(for: display)
        }
        if anyEnabled { startHeadroomPollIfNeeded() }
        EDROverlayManager.shared.rerenderAll()
    }

    /// Quit: HDR mode stays as the user set it (an explicit toggle, see HDRToggleView).
    func prepareForTermination() {
        EDROverlayManager.shared.removeAll()
    }

    /// The display is gone (DisplayManager).
    func invalidate(for displayID: CGDirectDisplayID) {
        maxAnimators.removeValue(forKey: displayID)?.cancel()
        states.removeValue(forKey: displayID)
    }

    private func screenParametersChanged() {
        // IDs can be reassigned across a reconfiguration.
        for id in states.keys { states[id]?.supportsHDR = nil }
        // Reconcile once after connect/disconnect storms settle (mid-reconfig geometry and headroom reads are
        // garbage); cancel any earlier scheduled one.
        reapplyAfterReconfigTask?.cancel()
        reapplyAfterReconfigTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self.reapplyAll()
        }
    }

    // MARK: - HDR toggle (explicit, per-display)

    /// Externals only (the built-in never shows the HDR row, as in System Settings) that MonitorPanel reports HDR-capable.
    func isEligibleForHDRToggle(_ display: DisplayInfo) -> Bool {
        let displayID = display.displayID
        return CGHelpers.isOnline(displayID) && !CGHelpers.isBuiltin(displayID) && supportsHDRMode(displayID)
    }

    /// The HDR switch, read live: the OS remembers it, so Crisp does not. nil for a display without one.
    func hdrState(for display: DisplayInfo) -> Bool? {
        guard isEligibleForHDRToggle(display) else { return nil }
        return MonitorPanelManager.display(for: display.displayID)?.value(forKey: "preferHDRModes") as? Bool
    }

    func isHDREnabled(for display: DisplayInfo) -> Bool { hdrState(for: display) == true }

    /// Whether `displayID` still is the display with this UUID: macOS can hand an ID to another one during a wait.
    static func isDisplay(_ uuid: String, _ displayID: CGDirectDisplayID) -> Bool {
        CGHelpers.uuidString(for: displayID)?.caseInsensitiveCompare(uuid) == .orderedSame
    }

    /// Turning off while boost is on first runs the disable-collapse to completion, so brightness is at 100
    /// before the mode switch.
    @discardableResult
    func setHDRPreference(
        _ on: Bool, for display: DisplayInfo, expectedUUID: String? = nil
    ) async -> Bool {
        let displayID = display.displayID
        guard let targetUUID = expectedUUID ?? CGHelpers.uuidString(for: displayID),
              Self.isDisplay(targetUUID, displayID), hdrState(for: display) != nil else { return false }
        let requestToken = UUID()
        states[displayID, default: State()].hdrRequest = requestToken
        if on {
            return setHDRMode(
                true, for: display, expectedUUID: targetUUID,
                requestToken: requestToken
            )
        }
        if isEnabled(for: display) {
            _ = await setEnabled(false, for: display, revertOwnHDR: false)
        }
        // Wait on the live collapse set, not isEnabled (a collapse may run with the flag cleared). Capped at 2s.
        var waited = 0
        while states[displayID]?.isCollapsing == true, waited < 40 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 1
        }
        // Let the collapse's last brightness write land before the mode switch.
        try? await Task.sleep(nanoseconds: 200_000_000)
        return setHDRMode(
            false, for: display, expectedUUID: targetUUID,
            requestToken: requestToken
        )
    }

    // MARK: - MonitorPanel HDR mode (private API)

    private func supportsHDRMode(_ displayID: CGDirectDisplayID) -> Bool {
        if let cached = states[displayID]?.supportsHDR { return cached }
        guard let display = MonitorPanelManager.display(for: displayID) else { return false }
        let supported = (display.value(forKey: "hasHDRModes") as? Bool) == true
        states[displayID, default: State()].supportsHDR = supported
        return supported
    }

    @discardableResult
    private func setHDRMode(
        _ on: Bool,
        for display: DisplayInfo,
        expectedUUID: String,
        requestToken: UUID
    ) -> Bool {
        let displayID = display.displayID
        guard isEligibleForHDRToggle(display), let target = MonitorPanelManager.display(for: displayID),
              states[displayID]?.hdrRequest == requestToken, Self.isDisplay(expectedUUID, displayID),
              target.setPrivateBool("setPreferHDRModes:", on) else { return false }
        BrightnessService.shared.setHDRSoftwareDimming(on, for: displayID)
        return true
    }

    /// Keeps BrightnessService.hdrDimmedDisplays in step with live HDR, including flips outside Crisp
    /// (every HDR change fires a reconfiguration, which lands here via reapplyAll).
    private func syncHDRRouting() {
        // Every external gets an explicit answer, so a reused ID does not inherit a disconnected display's HDR routing.
        for display in DisplayManagerAccessor.shared.displays where !display.isBuiltin {
            let dimmed = isHDREnabled(for: display)
            BrightnessService.shared.setHDRSoftwareDimming(dimmed, for: display.displayID)
            let was = states[display.displayID]?.lastHDR
            states[display.displayID, default: State()].lastHDR = dimmed
            if let was, was != dimmed { DisplayColorModeService.shared.restoreAfterDisplayChangeIfNeeded(for: display) }
        }
    }
}
