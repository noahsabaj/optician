import Darwin
import Foundation
import os

@MainActor
final class CrispControlServer {
    private typealias Refusal = CrispControlModel.Refusal

    private nonisolated static let requestLimit = 8 * 1_024
    /// Same-user clients only: these bound a runaway script, not an attacker. A connection holds a pool
    /// thread until answered, and the per-recv timeout alone lets a client trickle bytes.
    private nonisolated static let readDeadline: DispatchTimeInterval = .seconds(5)
    private nonisolated static let connectionLimit = 16
    private nonisolated static let openConnections = OSAllocatedUnfairLock(initialState: 0)
    private let displayManager: DisplayManager
    private let acceptQueue = DispatchQueue(label: "com.crisp.app.control", qos: .utility)
    private var listenerFD: Int32 = -1
    /// Connection changes run one at a time: two disconnects for the last two displays both passed the
    /// last-screen guard and blacked out every screen, and two virtual display ons would each create it.
    /// Brightness and HDR stay concurrent, since a reconnect can hold the line for seconds. Not the toggle
    /// service's queue: an operation in this one waits for that one.
    private let connectionQueue = DisplayConnectionQueue()

    init(displayManager: DisplayManager) { self.displayManager = displayManager }

    /// The server AppDelegate started; the Shortcuts actions send the same requests in-process, sharing
    /// crispctl's checks and serialisation.
    private(set) static weak var running: CrispControlServer?

    /// nil is a request that could not be decoded.
    func handle(_ request: CrispControlRequest?) async -> CrispControlResponse {
        guard request?.command.changesConnection == true else { return await reply(to: request) }
        return await connectionQueue.run { await self.reply(to: request) }
    }

    func start() throws {
        Self.running = self
        guard listenerFD == -1 else { return }
        try CrispControlSocket.checkPath()
        try Self.removeOwnedSocket()
        let listener = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw CrispControlSocket.failed("socket") }
        do {
            guard CrispControlSocket.withAddress({ Darwin.bind(listener, $0, $1) }) == 0 else {
                throw CrispControlSocket.failed("bind")
            }
            guard Darwin.chmod(CrispControlSocket.path, S_IRUSR | S_IWUSR) == 0 else { throw CrispControlSocket.failed("chmod") }
            guard Darwin.listen(listener, 8) == 0 else { throw CrispControlSocket.failed("listen") }
        } catch {
            Darwin.close(listener)
            try? Self.removeOwnedSocket()
            throw error
        }
        listenerFD = listener
        acceptQueue.async { [weak self] in self?.acceptConnections(listener) }
    }

    func stop() {
        guard listenerFD >= 0 else { return }
        Darwin.shutdown(listenerFD, SHUT_RDWR)
        Darwin.close(listenerFD)
        listenerFD = -1
        try? Self.removeOwnedSocket()
    }

    private nonisolated func acceptConnections(_ listener: Int32) {
        while true {
            let client = Darwin.accept(listener, nil, nil)
            if client < 0 {
                switch errno {
                case EINTR, ECONNABORTED: continue
                // Out of descriptors or buffers: wait and retry; returning left the socket dead until
                // relaunch.
                case EMFILE, ENFILE, ENOBUFS, ENOMEM: usleep(100_000); continue
                default: return  // stop() closed the listener
                }
            }
            guard CrispControlSocket.configure(client, receiveTimeout: 2),
                  CrispControlSocket.peerIsCurrentUser(client), Self.admit() else {
                Darwin.close(client)
                continue
            }
            Task.detached { [weak self] in
                defer {
                    Darwin.close(client)
                    Self.openConnections.withLock { $0 -= 1 }
                }
                await self?.serve(client)
            }
        }
    }

    private nonisolated func serve(_ client: Int32) async {
        let deadline = DispatchTime.now() + Self.readDeadline
        let response: CrispControlResponse
        do throws(CrispControlSocket.Failure) {
            let data = try CrispControlSocket.read(from: client, maximumBytes: Self.requestLimit) { error in
                if error != nil { return "request read failed" }
                return DispatchTime.now() >= deadline ? "request read timed out" : nil
            }
            response = await handle(try? JSONDecoder().decode(CrispControlRequest.self, from: data))
        } catch {
            response = .failure(error.message)
        }
        try? CrispControlSocket.write(CrispControlModel.encode(response), to: client)
    }

    private func reply(to request: CrispControlRequest?) async -> CrispControlResponse {
        var response: CrispControlResponse
        do throws(Refusal) { response = try await answer(request) } catch { response = .failure(error.message) }
        response.error = response.error.map(branded)
        return response
    }

    private func online(_ id: UInt32) throws(Refusal) -> DisplayInfo {
        guard let display = displayManager.displays.withID(id) else { throw Refusal("display not found") }
        return display
    }

    private func answer(_ request: CrispControlRequest?) async throws(Refusal) -> CrispControlResponse {
        let managedDisplays = displayManager.displays
        let boostService = BrightnessBoostService.shared
        let displays = managedDisplays.map(Self.listed)
        // Plus the displays Crisp holds disconnected: CGGetOnlineDisplayList omits them, and `connect`
        // could not name its target otherwise.
        let held = PhysicalDisplayToggleService.shared.disconnected
            .filter { record in !managedDisplays.contains { $0.displayUUID == record.uuid } }
            .map { record in
                CrispControlDisplay(
                    id: record.displayID, name: record.name, brightness: 0,
                    isBuiltin: record.isBuiltin ?? false, uuid: record.uuid, connected: false
                )
            }
        let result = CrispControlModel.handle(
            request,
            displays: displays + held,
            hdrState: { id in
                managedDisplays.withID(id).flatMap { boostService.hdrState(for: $0, expectedUUID: $0.displayUUID) }
                    .map { CrispControlHDRState(displayID: id, enabled: $0) }
            },
            hdrMutationUUID: { id in managedDisplays.withID(id).flatMap { boostService.uniqueDisplayUUID(for: $0) } },
            brightnessBoostState: { id in
                managedDisplays.withID(id).map {
                    CrispControlBrightnessBoostState(
                        displayID: id, eligible: boostService.isEligible($0), enabled: boostService.isEnabled(for: $0))
                }
            },
            presets: PresetService.shared.presets.map(Self.listed),
            imageAdjustment: { id in managedDisplays.withID(id).map { Self.listed(Self.savedImage(of: $0), of: $0) } },
            virtualDisplays: VirtualDisplayService.shared.configs.map(Self.listed),
            rotation: { id in
                managedDisplays.withID(id).flatMap {
                    ResolutionService.shared.canRotate($0) ? DisplayRotation.current(of: id).rawValue : nil
                }
            },
            modes: { id in
                managedDisplays.withID(id).map { display in
                    self.modeList(of: display).map { row in
                        var listed = Self.listed(row.mode)
                        listed.isDefault = row.isDefault ? true : nil
                        return listed
                    }
                }
            }
        )
        if let change = result.brightnessChange {
            let display = try online(change.displayID)
            if change.brightness > 100, let maximum = displays.first(where: { $0.id == change.displayID })?.maxBrightness {
                boostService.settleMaximumBrightness(maximum, for: display)
            }
            await BrightnessService.shared.setBrightness(change.brightness, for: display)
        }
        if let change = result.brightnessBoostChange {
            let display = try online(change.displayID)
            guard !change.enabled || boostService.isEligible(display) else {
                throw Refusal("extra brightness is not eligible for this display")
            }
            let accepted = await boostService.setEnabled(change.enabled, for: display)
            return CrispControlModel.brightnessBoostSetResponse(enabled: change.enabled, accepted: accepted)
        }
        if let change = result.hdrChange { return await setHDR(change) }
        if let change = result.connectionChange { try await apply(change) }
        if let id = result.presetToApply { return try await applyPreset(id: id) }
        if let change = result.imageChange {
            let display = try online(change.displayID)
            // A set changes one value and keeps the rest, pause included; a reset is Reset All.
            let adjustment = change.setting.map { Self.savedImage(of: display).setting($0, to: change.value) } ?? GammaAdjustment()
            GammaService.shared.set(adjustment, for: display)
            return .init(image: Self.listed(adjustment, of: display))
        }
        if let id = result.inputListDisplayID { return try await inputList(of: online(id)) }
        if let change = result.inputChange {
            return try await switchInput(of: online(change.displayID), to: change.input)
        }
        return try await displaySettingReply(to: result)
    }

    private func displaySettingReply(to result: CrispControlResult) async throws(Refusal) -> CrispControlResponse {
        if let id = result.checkupDisplayID { return try checkup(of: id) }
        if let change = result.rotationChange { return try await rotate(change) }
        if let change = result.modeChange { return try await switchMode(change) }
        if let change = result.volumeChange, let display = displayManager.displays.withID(change.displayID) {
            if let percent = change.percent {
                VolumeService.shared.setVolume(percent, for: display)
            } else {
                VolumeService.shared.toggleMute(for: display)
            }
        }
        if let edit = result.virtualDisplayEdit { return try await editVirtualDisplay(edit) }
        if let change = result.virtualDisplayChange { return try await switchVirtualDisplay(change) }
        return result.response
    }

    private func checkup(of id: UInt32) throws(Refusal) -> CrispControlResponse {
        guard let display = DisplayCheckupService.displays(in: displayManager.displays).withID(id) else {
            throw Refusal("a checkup is for external monitors")
        }
        return .init(checkup: CheckupMonitor.shared.visible(DisplayCheckupService.findings(for: display), on: display).map {
            CrispControlFinding(topic: $0.topic.rawValue, level: $0.level.rawValue, title: $0.title,
                                detail: $0.detail, technical: $0.technical, fixable: $0.fix != nil)
        })
    }

    private static func listed(_ display: DisplayInfo) -> CrispControlDisplay {
        CrispControlDisplay(
            id: display.displayID,
            name: display.name,
            brightness: display.brightness,
            maxBrightness: BrightnessBoostService.shared.maximumBrightness(for: display),
            isBuiltin: display.isBuiltin,
            uuid: display.displayUUID,
            resolution: display.currentDisplayMode.map(listed),
            brightnessBackend: BrightnessService.shared.brightnessBackend(for: display),
            connected: true,
            // The level is raw / max * 100, which gives 28.999999999999996 for 29.
            volume: display.volumeSupported ? (display.volume * 10).rounded() / 10 : nil
        )
    }

    private static func listed(_ mode: DisplayMode) -> CrispControlResolution {
        CrispControlResolution(
            logicalWidth: mode.width, logicalHeight: mode.height, pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate, isHiDPI: mode.isHiDPI, isVariableRefresh: mode.isVariableRefresh ? true : nil
        )
    }

    private static func savedImage(of display: DisplayInfo) -> GammaAdjustment {
        GammaService.shared.loadSavedState(for: display) ?? GammaAdjustment()
    }

    private static func listed(_ image: GammaAdjustment, of display: DisplayInfo) -> CrispControlImageAdjustment {
        image.controlValues(displayID: display.displayID, uuid: display.displayUUID, name: display.name)
    }

    /// The rows of the panel's Resolution list, each with its refresh rates.
    private func modeList(of display: DisplayInfo) -> [(mode: DisplayMode, isDefault: Bool)] {
        DisplayModeController(display: display, displayManager: displayManager).resolutionGroups
            .flatMap { group in group.modes.map { ($0, group.isDefault) } }
    }

    /// Through the panel's own switch, so a Smooth Scaling size is left first and two changes never overlap.
    private func switchMode(_ change: CrispControlModeChange) async throws(Refusal) -> CrispControlResponse {
        let display = try online(change.displayID)
        let modes = modeList(of: display)
        guard modes.indices.contains(change.index) else { throw Refusal("the display's modes changed; list them again") }
        let mode = modes[change.index].mode
        let controller = DisplayModeController(display: display, displayManager: displayManager)
        await withCheckedContinuation { done in controller.switchTo(mode) { done.resume() } }
        // The switch moves the current mode only when it landed; one that was already running drops this one.
        guard display.currentDisplayMode?.id == mode.id else {
            throw Refusal("the display did not change mode; run 'crispctl display mode get' and try again")
        }
        return .init(display: Self.listed(display))
    }

    private func rotate(_ change: CrispControlRotationChange) async throws(Refusal) -> CrispControlResponse {
        let display = try online(change.displayID)
        guard let rotation = DisplayRotation(rawValue: change.degrees) else { throw Refusal("display not found") }
        guard await displayManager.rotate(display, to: rotation) else {
            throw Refusal("the window server refused the rotation")
        }
        return .init(rotation: .init(displayID: change.displayID, degrees: DisplayRotation.current(of: change.displayID).rawValue))
    }

    private func savedVirtualDisplay(_ id: String) throws(Refusal) -> VirtualDisplayService.VirtualDisplayConfig {
        guard let config = VirtualDisplayService.shared.configs.first(where: { $0.id.uuidString == id }) else {
            throw Refusal("virtual display not found")
        }
        return config
    }

    private func switchVirtualDisplay(
        _ change: CrispControlVirtualDisplayChange
    ) async throws(Refusal) -> CrispControlResponse {
        let service = VirtualDisplayService.shared
        let config = try savedVirtualDisplay(change.id)
        if !change.enabled {
            service.destroy(configID: config.id)
        } else if !service.isActive(config.id), !(await service.create(config: config)) {
            throw Refusal("virtual display could not be turned on")
        }
        return .init(virtualDisplay: Self.listed(config))
    }

    /// The editor's +, its changes and -, through the same service calls (#297).
    private func editVirtualDisplay(_ edit: CrispControlVirtualDisplayEdit) async throws(Refusal) -> CrispControlResponse {
        let service = VirtualDisplayService.shared
        var config: VirtualDisplayService.VirtualDisplayConfig
        switch edit.action {
        case .create:
            config = .init(name: String(localized: "Virtual Display"), width: edit.width, height: edit.height)
        case .reconfigure(let id):
            config = try savedVirtualDisplay(id)
        case .remove(let id):
            service.removeConfig(id: try savedVirtualDisplay(id).id)
            return .success
        }
        config.name = edit.name ?? config.name
        config.width = edit.width
        config.height = edit.height
        config.refreshRate = edit.refreshRate
        config.startsHiDPI = edit.hiDPI
        if case .create = edit.action {
            guard await service.addAndCreate(config) else { throw Refusal("virtual display could not be created") }
        } else {
            guard await service.updateConfig(config) else { throw Refusal("virtual display could not be changed") }
        }
        return .init(virtualDisplay: Self.listed(config))
    }

    private static func listed(_ config: VirtualDisplayService.VirtualDisplayConfig) -> CrispControlVirtualDisplay {
        let service = VirtualDisplayService.shared
        return CrispControlVirtualDisplay(
            id: config.id.uuidString, name: config.name, width: config.width, height: config.height,
            hiDPI: config.startsHiDPI == true, active: service.isActive(config.id),
            refreshRate: config.refreshRate, displayID: service.displayID(of: config.id)
        )
    }

    private func checkInputs(of display: DisplayInfo) throws(Refusal) {
        guard InputSwitchService.shared.isAvailable(for: display) else {
            throw Refusal("this display does not answer DDC, so Crisp cannot read or switch its input")
        }
    }

    private func inputList(of display: DisplayInfo) async throws(Refusal) -> CrispControlResponse {
        let service = InputSwitchService.shared
        try checkInputs(of: display)
        await service.settle(display)
        let inputs = service.options(for: display).map { value in
            CrispControlInput(value: Int(value), name: DDCInputSource.name(for: value) ?? String(format: "Input 0x%02X", value))
        }
        return .init(inputs: CrispControlInputs(
            displayID: display.displayID, uuid: display.displayUUID,
            current: service.macInput[display.displayUUID].map(Int.init), inputs: inputs
        ))
    }

    private func switchInput(of display: DisplayInfo, to input: String) async throws(Refusal) -> CrispControlResponse {
        try checkInputs(of: display)
        guard let value = DDCInputSource.value(from: input) else {
            throw Refusal("unknown input '\(input)'; use a name such as hdmi1 or a number such as 17 or 0x11")
        }
        let before = Self.listed(display)
        let result = await InputSwitchService.shared.switchInput(display, to: value)
        displayManager.refreshDisplays()
        switch result {
        case .failure(let error): throw Refusal(error.description)
        case .success(let disconnected): return .init(display: before.settled(connected: !disconnected))
        }
    }

    private static func listed(_ preset: DisplayPreset) -> CrispControlPreset {
        CrispControlPreset(
            id: preset.id.uuidString,
            name: preset.name,
            captures: PresetCapture.allCases.filter(preset.includes).map(\.rawValue),
            displays: preset.displays.map(\.displayUUID),
            active: PresetService.shared.activePresetID == preset.id
        )
    }

    private func applyPreset(id: String) async throws(Refusal) -> CrispControlResponse {
        let service = PresetService.shared
        guard let preset = service.presets.first(where: { $0.id.uuidString == id }) else { throw Refusal("preset not found") }
        // applyPreset returns at once, having done nothing, while another apply runs.
        guard !service.isApplying else { throw Refusal("another preset is being applied; try again") }
        await service.applyPreset(preset)
        if let failure = service.applyFailure, failure.presetID == preset.id { throw Refusal(failure.controlText) }
        // applyPreset skips an offline display silently; say which. Read after the apply, which can turn
        // displays on and off (#211).
        let online = displayManager.displays.filter(\.isOnline).map(\.presetUUID)
        let skipped = preset.displays
            .filter { entry in entry.connected != false && !online.contains(where: { entry.matchesDisplay(uuid: $0) }) }
            .map(\.displayUUID)
        return .init(preset: Self.listed(preset), skippedDisplays: skipped)
    }

    private func setHDR(_ change: CrispControlHDRChange) async -> CrispControlResponse {
        let service = BrightnessBoostService.shared
        /// The display while it is still the one that was asked for: an id can go to another one.
        func target() -> DisplayInfo? {
            displayManager.displays.withID(change.displayID).flatMap { display in
                service.uniqueDisplayUUID(for: display)?.caseInsensitiveCompare(change.displayUUID) == .orderedSame ? display : nil
            }
        }
        func isOn(_ display: DisplayInfo?) -> Bool? {
            display.flatMap { service.hdrState(for: $0, expectedUUID: change.displayUUID) }
        }
        var accepted = false
        var liveEnabled: Bool?
        if let display = target() {
            accepted = await service.setHDRPreference(change.enabled, for: display, expectedUUID: change.displayUUID)
            liveEnabled = isOn(target())
            if accepted {
                for _ in 0..<20 where liveEnabled != change.enabled {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    // Gone means the outcome stays unknown; one that only doesn't say yet is asked again.
                    guard let current = target() else { liveEnabled = nil; break }
                    liveEnabled = isOn(current)
                }
            }
            if liveEnabled == change.enabled { liveEnabled = isOn(target()) }
        }
        return CrispControlModel.hdrSetResponse(
            displayID: change.displayID, enabled: change.enabled, accepted: accepted, liveEnabled: liveEnabled)
    }

    /// Refused for the last active display, for one, and the caller needs to hear why.
    private func apply(_ change: CrispControlConnectionChange) async throws(Refusal) {
        let outcome: Result<Void, PhysicalDisplayToggleService.ToggleError>
        if change.connect {
            outcome = await InputSwitchService.shared.reconnect(uuid: change.uuid)
        } else if let display = displayManager.displays.withUUID(change.uuid) {
            outcome = await PhysicalDisplayToggleService.shared.disconnect(display)
        } else {
            throw Refusal("display not found")
        }
        displayManager.refreshDisplays()
        if case let .failure(error) = outcome { throw Refusal(error.description) }
    }

    private nonisolated static func admit() -> Bool {
        openConnections.withLock { open in
            guard open < connectionLimit else { return false }
            open += 1
            return true
        }
    }

    private nonisolated static func removeOwnedSocket() throws(CrispControlSocket.Failure) {
        var info = stat()
        guard lstat(CrispControlSocket.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw CrispControlSocket.failed("lstat")
        }
        guard CrispControlSocket.isOurs(info) else {
            throw CrispControlSocket.Failure("control socket path is occupied by another file")
        }
        guard Darwin.unlink(CrispControlSocket.path) == 0 else { throw CrispControlSocket.failed("unlink") }
    }
}
