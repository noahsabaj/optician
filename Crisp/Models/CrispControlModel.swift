import Foundation

struct CrispControlResolution: Codable, Equatable {
    let logicalWidth: Int
    let logicalHeight: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double
    let isHiDPI: Bool
    /// Only in a mode list. `isDefault` is the row the Resolution list marks (Default).
    var isVariableRefresh: Bool? = nil, isDefault: Bool? = nil
}
enum CrispControlBrightnessBackend: String, Codable, Equatable {
    case builtin
    case ddc
    case software
    case unknown
}
struct CrispControlDisplay: Codable, Equatable {
    var id: UInt32
    var name: String
    var brightness: Double
    var maxBrightness: Double?
    var isBuiltin: Bool
    var uuid: String?
    var resolution: CrispControlResolution?
    var brightnessBackend: CrispControlBrightnessBackend?
    /// False while Crisp holds the display disconnected: it is absent from macOS display lists, so
    /// `id` is only the last-known value and `uuid` finds it again. Absent from older Crisps' replies.
    var connected: Bool?
    /// Percent; nil when Crisp has no volume control for the display.
    var volume: Double?

    /// As it is once a connection change has landed.
    func settled(connected: Bool) -> Self {
        var display = self
        display.connected = connected
        return display
    }
}
struct CrispControlBrightnessBoostState: Codable, Equatable {
    let displayID: UInt32
    let eligible: Bool
    let enabled: Bool
}
struct CrispControlHDRState: Codable, Equatable {
    let displayID: UInt32
    let enabled: Bool
}
struct CrispControlRequest: Codable, Equatable {
    enum Command: String, Codable {
        case list
        case getBrightness
        case setBrightness
        case getBrightnessBoost
        case setBrightnessBoost
        case getHDR
        case setHDR
        case connectDisplay
        case disconnectDisplay
        case toggleDisplay
        case listPresets
        case applyPreset
        case getImage
        case setImage
        case resetImage
        case listInputs
        case setInput
        case listVirtualDisplays
        case setVirtualDisplay
        case createVirtualDisplay
        case reconfigureVirtualDisplay
        case removeVirtualDisplay
        case getRotation
        case setRotation
        case getVolume, setVolume, setMute
        case listModes, getMode, setMode, checkup

        /// Changes which displays are there, so the server runs these one at a time.
        var changesConnection: Bool {
            switch self {
            case .connectDisplay, .disconnectDisplay, .toggleDisplay, .setInput, .setVirtualDisplay,
                 .createVirtualDisplay, .reconfigureVirtualDisplay, .removeVirtualDisplay: return true
            default: return false
            }
        }
    }

    var command: Command
    var display: UInt32?
    var brightness: Double?
    /// A display as a person typed it: a runtime id or uuid; wins over `display`, which stays for
    /// clients that send the numeric id. For `applyPreset` and `setVirtualDisplay`, the id or name.
    var selector: String?
    var enabled: Bool?
    var setting: CrispControlImageSetting?
    var value: Double?
    var input: String?
    var rotation: Int?
    /// Virtual display create and reconfigure: nil keeps the saved value (create: 60 Hz, HiDPI off,
    /// the default name). `hiDPI` is the editor's Start in HiDPI.
    var name: String?
    var width: Int?, height: Int?
    var refreshRate: Double?, hiDPI: Bool?
    /// `display mode set --refresh variable`: the row the Resolution list marks Variable.
    var variableRefresh: Bool?
}
/// Degrees: 0, 90, 180 or 270 (#258).
struct CrispControlRotationState: Codable, Equatable {
    let displayID: UInt32
    let degrees: Int
}
/// VCP 0x60 value and its connector name (#196).
struct CrispControlInput: Codable, Equatable {
    let value: Int
    let name: String
}
/// `current` is the input this Mac is on, nil when Crisp cannot read it and nobody chose it.
struct CrispControlInputs: Codable, Equatable {
    let displayID: UInt32
    let uuid: String
    let current: Int?
    let inputs: [CrispControlInput]

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(displayID, forKey: .displayID)
        try container.encode(uuid, forKey: .uuid)
        try container.encode(current, forKey: .current)
        try container.encode(inputs, forKey: .inputs)
    }
}
struct CrispControlInputChange: Equatable {
    let displayID: UInt32
    let input: String
}
/// Something a request names by id or by name.
protocol CrispControlNamed {
    static var noun: String { get }
    var id: String { get }
    var name: String { get }
}
/// A saved preset as crispctl lists it. `captures` names what applying it changes (resolution,
/// brightness, arrangement, imageAdjustment, hdr, connection, color); `displays` are the uuids it
/// has settings for; `active` is true for the preset last applied until a manual change.
struct CrispControlPreset: Codable, Equatable, CrispControlNamed {
    static let noun = "preset"
    let id: String
    let name: String
    let captures: [String]
    let displays: [String]
    let active: Bool
}
struct CrispControlVirtualDisplay: Codable, Equatable, CrispControlNamed {
    static let noun = "virtual display"
    let id: String
    let name: String
    let width: Int
    let height: Int
    let hiDPI: Bool
    let active: Bool
    var refreshRate: Double = 60
    var displayID: UInt32? = nil
}
enum CrispControlImageSetting: String, CaseIterable, Codable {
    case contrast, gamma, gain, temperature
    case redGamma = "red-gamma", greenGamma = "green-gamma", blueGamma = "blue-gamma"
    case redGain = "red-gain", greenGain = "green-gain", blueGain = "blue-gain"
    case quantization, invert

    var range: ClosedRange<Double> {
        switch self {
        case .quantization: return 2...256
        case .invert: return 0...1
        default: return -100...100
        }
    }
}
/// `paused` is read-only: Pause in the menu shows the display without the adjustment but
/// keeps the values.
struct CrispControlImageAdjustment: Codable, Equatable {
    let displayID: UInt32
    let uuid: String
    let name: String
    let contrast: Double
    let gamma: Double
    let gain: Double
    let temperature: Double
    let redGamma: Double
    let greenGamma: Double
    let blueGamma: Double
    let redGain: Double
    let greenGain: Double
    let blueGain: Double
    let quantization: Int
    let invert: Bool
    let paused: Bool
}
/// One setting to a value, or a reset (setting nil).
struct CrispControlImageChange: Equatable {
    let displayID: UInt32
    let setting: CrispControlImageSetting?
    let value: Double
}
enum CrispControlFrame {
    enum Result: Equatable {
        case incomplete
        case frame(Data)
        case failure(String)
    }

    static func parse(_ data: Data, maximumBytes: Int, endOfStream: Bool) -> Result {
        if let newline = data.firstIndex(of: 0x0A) {
            guard newline < maximumBytes else { return .failure("frame too large") }
            return .frame(Data(data[...newline]))
        }
        guard data.count < maximumBytes else { return .failure("frame too large") }
        return endOfStream ? .failure("frame must end with newline") : .incomplete
    }
}
struct CrispControlResponse: Codable, Equatable {
    var ok = true
    var displays: [CrispControlDisplay]?
    var display: CrispControlDisplay?
    var brightnessBoost: CrispControlBrightnessBoostState?
    var hdr: CrispControlHDRState?
    var presets: [CrispControlPreset]?
    var preset: CrispControlPreset?
    /// `applyPreset`: uuids of the preset's displays that were not connected, so nothing was applied.
    var skippedDisplays: [String]?
    var image: CrispControlImageAdjustment?
    var inputs: CrispControlInputs?
    var virtualDisplays: [CrispControlVirtualDisplay]?
    var virtualDisplay: CrispControlVirtualDisplay?
    var rotation: CrispControlRotationState?
    var modes: [CrispControlResolution]?
    var checkup: [CrispControlFinding]?
    var error: String?

    static let success = Self()
    static func failure(_ error: String) -> Self { Self(ok: false, error: error) }
}
struct CrispControlBrightnessChange: Equatable {
    let displayID: UInt32
    let brightness: Double
}
struct CrispControlBrightnessBoostChange: Equatable {
    let displayID: UInt32
    let enabled: Bool
}
struct CrispControlHDRChange: Equatable {
    let displayID: UInt32
    let displayUUID: String
    let enabled: Bool
}
/// `toggleDisplay` is collapsed into a concrete direction by `handle`, so the server never
/// re-reads the state.
struct CrispControlConnectionChange: Equatable {
    let uuid: String
    let connect: Bool
}
/// A virtual display to turn on or off, by its config id. Only made when the request
/// asks for the other state, so the server never re-creates one that is on.
struct CrispControlVirtualDisplayChange: Equatable {
    let id: String
    let enabled: Bool
}
/// The model has checked it and filled in every value, so the server only carries it out.
/// A virtual display to create, reconfigure or remove (#297).
struct CrispControlVirtualDisplayEdit: Equatable {
    enum Action: Equatable { case create, reconfigure(id: String), remove(id: String) }
    let action: Action
    var name: String? = nil
    var width = 0, height = 0
    var refreshRate = 60.0
    var hiDPI = false
}
struct CrispControlRotationChange: Equatable {
    let displayID: UInt32
    let degrees: Int
}
/// What `handle` decides: the reply, and at most one change for the server to make before it is sent.
struct CrispControlResult {
    var response = CrispControlResponse.success
    var brightnessChange: CrispControlBrightnessChange?
    var brightnessBoostChange: CrispControlBrightnessBoostChange?
    var hdrChange: CrispControlHDRChange?
    var connectionChange: CrispControlConnectionChange?
    var presetToApply: String?
    var imageChange: CrispControlImageChange?
    var inputListDisplayID: UInt32?
    var inputChange: CrispControlInputChange?
    var virtualDisplayChange: CrispControlVirtualDisplayChange?
    var virtualDisplayEdit: CrispControlVirtualDisplayEdit?
    var rotationChange: CrispControlRotationChange?
    var volumeChange: CrispControlVolumeChange?
    var modeChange: CrispControlModeChange?
    var checkupDisplayID: UInt32?
}
enum CrispControlModel {
    static func brightnessBackend(
        isBuiltin: Bool,
        hdrSoftwareDimming: Bool,
        ddcAvailable: Bool?
    ) -> CrispControlBrightnessBackend {
        if isBuiltin { return .builtin }
        if hdrSoftwareDimming { return .software }
        switch ddcAvailable {
        case true: return .ddc
        case false: return .software
        case nil: return .unknown
        }
    }

    static func encode<T: Encodable>(_ value: T, sorted: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        if sorted { encoder.outputFormatting = .sortedKeys }
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }
    static func encode(_ response: CrispControlResponse) -> Data {
        (try? encode(response, sorted: false))
            ?? Data(#"{"ok":false,"error":"response encoding failed"}"#.utf8) + Data([0x0A])
    }
    static func brightnessBoostSetResponse(enabled: Bool, accepted: Bool) -> CrispControlResponse {
        accepted ? .success : .failure("extra brightness could not be \(enabled ? "enabled" : "disabled")")
    }
    static func hdrSetResponse(
        displayID: UInt32, enabled: Bool, accepted: Bool, liveEnabled: Bool?
    ) -> CrispControlResponse {
        guard let liveEnabled else {
            return .failure("HDR live read-back became unavailable; " + hdrUncertainRecovery)
        }
        guard accepted else { return .failure("HDR request was not accepted") }
        guard liveEnabled == enabled else {
            return .failure(
                "HDR request was accepted, but live read-back did not match before timeout; "
                    + hdrUncertainRecovery
            )
        }
        return .init(hdr: .init(displayID: displayID, enabled: enabled))
    }
    static let hdrUncertainRecovery = "outcome is uncertain; do not retry automatically; run "
        + "'crispctl hdr get <display>' before deciding whether to retry"

    static func handle(
        _ request: CrispControlRequest?,
        displays: [CrispControlDisplay],
        hdrState: (UInt32) -> CrispControlHDRState? = { _ in nil },
        hdrMutationUUID: (UInt32) -> String? = { _ in nil },
        brightnessBoostState: (UInt32) -> CrispControlBrightnessBoostState? = { _ in nil },
        presets: @autoclosure () -> [CrispControlPreset] = [],
        imageAdjustment: (UInt32) -> CrispControlImageAdjustment? = { _ in nil },
        virtualDisplays: @autoclosure () -> [CrispControlVirtualDisplay] = [],
        rotation: (UInt32) -> Int? = { _ in nil },
        modes: (UInt32) -> [CrispControlResolution]? = { _ in nil }
    ) -> CrispControlResult {
        do throws(Refusal) {
            guard let request else { throw Refusal("invalid request") }
            switch request.command {
            case .list:
                return .init(response: .init(displays: displays))
            case .getBrightness:
                return .init(response: .init(display: try display(of: request, in: displays)))
            case .setBrightness:
                return try handleSetBrightness(request, displays: displays, brightnessBoostState: brightnessBoostState)
            case .getBrightnessBoost, .setBrightnessBoost:
                return try handleBrightnessBoost(request, displays: displays, brightnessBoostState: brightnessBoostState)
            case .getHDR, .setHDR:
                return try handleHDR(request, displays: displays, hdrState: hdrState, hdrMutationUUID: hdrMutationUUID)
            case .connectDisplay, .disconnectDisplay, .toggleDisplay:
                return try handleConnection(request, displays: displays)
            case .listPresets, .applyPreset:
                return try handlePreset(request, presets: presets())
            case .getImage, .setImage, .resetImage:
                return try handleImage(request, displays: displays, imageAdjustment: imageAdjustment)
            case .listInputs, .setInput:
                return try handleInput(request, displays: displays)
            case .listVirtualDisplays, .setVirtualDisplay:
                return try handleVirtualDisplay(request, virtualDisplays: virtualDisplays())
            case .createVirtualDisplay, .reconfigureVirtualDisplay, .removeVirtualDisplay:
                return try handleVirtualDisplayEdit(request, virtualDisplays: virtualDisplays())
            case .getRotation, .setRotation, .getVolume, .setVolume, .setMute, .listModes, .getMode, .setMode, .checkup:
                return try handleDisplaySetting(request, displays: displays, rotation: rotation, modes: modes)
            }
        } catch {
            return .init(response: .failure(error.message))
        }
    }

    /// Why a request is refused, in the words the client shows.
    struct Refusal: Error {
        let message: String
        init(_ message: String) { self.message = message }

        static let unknownDisplay = Refusal("display not found")
    }

    /// The display a request names. `connected` also refuses one Crisp holds disconnected.
    static func display(
        of request: CrispControlRequest, in displays: [CrispControlDisplay], connected: Bool = false
    ) throws(Refusal) -> CrispControlDisplay {
        guard hasDisplaySelector(request) else { throw Refusal("display is required") }
        guard let display = target(of: request, in: displays) else { throw Refusal.unknownDisplay }
        guard !connected || display.connected ?? true else { throw Refusal("display is not connected") }
        return display
    }

    /// `rotation` is nil where the panel shows no Rotation row (virtual, mirrored, Intel). Asking
    /// for the current rotation succeeds and changes nothing.
    static func handleRotation(
        _ request: CrispControlRequest, displays: [CrispControlDisplay], rotation: (UInt32) -> Int?
    ) throws(Refusal) -> CrispControlResult {
        let display = try display(of: request, in: displays, connected: true)
        guard let current = rotation(display.id) else { throw Refusal("rotation is not available for this display") }
        guard request.command == .setRotation else {
            return .init(response: .init(rotation: .init(displayID: display.id, degrees: current)))
        }
        guard let degrees = request.rotation, rotations.contains(degrees) else {
            throw Refusal("rotation must be 0, 90, 180 or 270")
        }
        return .init(
            response: .init(rotation: .init(displayID: display.id, degrees: degrees)),
            rotationChange: degrees == current ? nil : .init(displayID: display.id, degrees: degrees))
    }

    private static func handleInput(
        _ request: CrispControlRequest, displays: [CrispControlDisplay]
    ) throws(Refusal) -> CrispControlResult {
        let display = try display(of: request, in: displays)
        guard !display.isBuiltin else { throw Refusal("the built-in display has no inputs") }
        guard display.connected ?? true else {
            throw Refusal("display is not connected; 'display connect' switches it back to this Mac")
        }
        guard request.command == .setInput else { return .init(inputListDisplayID: display.id) }
        guard let input = request.input, !input.isEmpty else { throw Refusal("input is required") }
        return .init(inputChange: .init(displayID: display.id, input: input))
    }

    private static func handleBrightnessBoost(
        _ request: CrispControlRequest,
        displays: [CrispControlDisplay],
        brightnessBoostState: (UInt32) -> CrispControlBrightnessBoostState?
    ) throws(Refusal) -> CrispControlResult {
        if request.command == .getBrightnessBoost {
            guard let state = brightnessBoostState(try display(of: request, in: displays).id) else {
                throw Refusal.unknownDisplay
            }
            return .init(response: .init(brightnessBoost: state))
        }
        guard hasDisplaySelector(request), let enabled = request.enabled else {
            throw Refusal("display and state are required")
        }
        return .init(brightnessBoostChange: .init(displayID: try display(of: request, in: displays).id, enabled: enabled))
    }

    /// Image Adjustment lives in the gamma table, so only a connected display has one. Values
    /// outside a setting's range are refused, not clamped.
    private static func handleImage(
        _ request: CrispControlRequest,
        displays: [CrispControlDisplay],
        imageAdjustment: (UInt32) -> CrispControlImageAdjustment?
    ) throws(Refusal) -> CrispControlResult {
        let display = try display(of: request, in: displays, connected: true)
        guard let current = imageAdjustment(display.id) else { throw Refusal("display is not connected") }
        switch request.command {
        case .getImage:
            return .init(response: .init(image: current))
        case .resetImage:
            return .init(imageChange: .init(displayID: display.id, setting: nil, value: 0))
        default:
            guard let setting = request.setting, let value = request.value else {
                throw Refusal("setting and value are required")
            }
            guard value.isFinite, setting.range.contains(value),
                  setting != .quantization || value.rounded() == value else {
                let range = setting == .invert ? "on or off"
                    : "\(Int(setting.range.lowerBound)) to \(Int(setting.range.upperBound))"
                throw Refusal("\(setting.rawValue) must be \(range)")
            }
            return .init(imageChange: .init(displayID: display.id, setting: setting, value: value))
        }
    }

    private static func handlePreset(
        _ request: CrispControlRequest, presets: [CrispControlPreset]
    ) throws(Refusal) -> CrispControlResult {
        guard request.command == .applyPreset else { return .init(response: .init(presets: presets)) }
        return .init(presetToApply: try item(of: request, in: presets).id)
    }

    private static func handleVirtualDisplay(
        _ request: CrispControlRequest, virtualDisplays: [CrispControlVirtualDisplay]
    ) throws(Refusal) -> CrispControlResult {
        guard request.command == .setVirtualDisplay else {
            return .init(response: .init(virtualDisplays: virtualDisplays))
        }
        guard request.selector?.isEmpty == false, let enabled = request.enabled else {
            throw Refusal("virtual display and on|off are required")
        }
        let virtual = try item(of: request, in: virtualDisplays)
        guard virtual.active != enabled else { return .init(response: .init(virtualDisplay: virtual)) }
        return .init(virtualDisplayChange: .init(id: virtual.id, enabled: enabled))
    }

    static let rotations = [0, 90, 180, 270]
    static let virtualWidths = 640...8192
    static let virtualHeights = 480...8192
    static let virtualRefreshRates: [Double] = [50, 60, 75, 120, 144]

    private static func handleVirtualDisplayEdit(
        _ request: CrispControlRequest, virtualDisplays: [CrispControlVirtualDisplay]
    ) throws(Refusal) -> CrispControlResult {
        if request.command == .createVirtualDisplay {
            guard let width = request.width, let height = request.height else { throw Refusal("width and height are required") }
            return try checked(.init(action: .create, name: request.name, width: width, height: height,
                                     refreshRate: request.refreshRate ?? 60, hiDPI: request.hiDPI ?? false))
        }
        let virtual = try item(of: request, in: virtualDisplays)
        if request.command == .removeVirtualDisplay {
            return .init(virtualDisplayEdit: .init(action: .remove(id: virtual.id)))
        }
        let given: [Any?] = [request.name, request.width, request.height, request.refreshRate, request.hiDPI]
        guard given.contains(where: { $0 != nil }) else {
            throw Refusal("nothing to change; give --width, --height, --refresh, --hidpi, --no-hidpi or --name")
        }
        return try checked(.init(
            action: .reconfigure(id: virtual.id), name: request.name ?? virtual.name,
            width: request.width ?? virtual.width, height: request.height ?? virtual.height,
            refreshRate: request.refreshRate ?? virtual.refreshRate, hiDPI: request.hiDPI ?? virtual.hiDPI))
    }

    private static func checked(_ edit: CrispControlVirtualDisplayEdit) throws(Refusal) -> CrispControlResult {
        let even = edit.width.isMultiple(of: 2) && edit.height.isMultiple(of: 2)
        let problems = [
            (!virtualWidths.contains(edit.width) || !virtualHeights.contains(edit.height), "size must be 640 to 8192 by 480 to 8192"),
            (!virtualRefreshRates.contains(edit.refreshRate), "refresh rate must be 50, 60, 75, 120 or 144"),
            (edit.hiDPI && !even, "HiDPI needs an even width and height"),
            (edit.name?.trimmingCharacters(in: .whitespaces).isEmpty == true, "name must not be empty")
        ]
        if let problem = problems.first(where: { $0.0 })?.1 { throw Refusal(problem) }
        return .init(virtualDisplayEdit: edit)
    }

    /// The preset or virtual display a request names: by id, else by name in any case. A name two
    /// share is refused, since either could be wrong.
    private static func item<Item: CrispControlNamed>(
        of request: CrispControlRequest, in items: [Item]
    ) throws(Refusal) -> Item {
        guard let selector = request.selector, !selector.isEmpty else { throw Refusal("\(Item.noun) is required") }
        if let match = items.first(where: { $0.id.caseInsensitiveCompare(selector) == .orderedSame }) { return match }
        let named = items.filter { $0.name.caseInsensitiveCompare(selector) == .orderedSame }
        if named.count == 1 { return named[0] }
        if named.count > 1 {
            let ids = named.map(\.id).joined(separator: ", ")
            throw Refusal("\(named.count) \(Item.noun)s are named '\(selector)'; use an id: \(ids)")
        }
        let names = items.isEmpty ? "none saved" : items.map(\.name).joined(separator: ", ")
        throw Refusal("no \(Item.noun) named '\(selector)'; \(Item.noun)s: \(names)")
    }

    /// Resolves a connection request against the online list plus displays Crisp holds
    /// disconnected. Asking for the state a display is already in succeeds and changes nothing.
    private static func handleConnection(
        _ request: CrispControlRequest, displays: [CrispControlDisplay]
    ) throws(Refusal) -> CrispControlResult {
        let display = try display(of: request, in: displays)
        // A display with no stable uuid can't be found again once gone: refuse rather than hand back a
        // dead handle.
        guard let uuid = display.uuid, !uuid.isEmpty else {
            throw Refusal("display has no stable uuid, so it could not be reconnected")
        }
        let connected = display.connected ?? true
        let connect: Bool
        switch request.command {
        case .connectDisplay: connect = true
        case .disconnectDisplay: connect = false
        default: connect = !connected
        }
        return .init(
            response: .init(display: display.settled(connected: connect)),
            connectionChange: connected == connect ? nil : .init(uuid: uuid, connect: connect))
    }

    private static func handleHDR(
        _ request: CrispControlRequest,
        displays: [CrispControlDisplay],
        hdrState: (UInt32) -> CrispControlHDRState?,
        hdrMutationUUID: (UInt32) -> String?
    ) throws(Refusal) -> CrispControlResult {
        let display = try display(of: request, in: displays)
        guard !display.isBuiltin else {
            throw Refusal("explicit HDR is unsupported for built-in displays; use Extra Brightness "
                + "with 'crispctl brightness boost set <display> on' when eligible")
        }
        guard let state = hdrState(display.id) else {
            throw Refusal("explicit HDR is unsupported for this external display")
        }
        if request.command == .getHDR { return .init(response: .init(hdr: state)) }
        guard let enabled = request.enabled else { throw Refusal("display and state are required") }
        guard let uuid = hdrMutationUUID(display.id), !uuid.isEmpty else {
            throw Refusal("unique live display identity is unavailable")
        }
        if let selector = request.selector, UInt32(selector) == nil,
           selector.caseInsensitiveCompare(uuid) != .orderedSame {
            throw Refusal("unique live display identity does not match selector")
        }
        return .init(hdrChange: .init(displayID: display.id, displayUUID: uuid, enabled: enabled))
    }

    private static func handleSetBrightness(
        _ request: CrispControlRequest,
        displays: [CrispControlDisplay],
        brightnessBoostState: (UInt32) -> CrispControlBrightnessBoostState?
    ) throws(Refusal) -> CrispControlResult {
        guard hasDisplaySelector(request), let value = request.brightness else {
            throw Refusal("display and brightness are required")
        }
        guard value.isFinite, value >= 0 else { throw Refusal("brightness must be finite and nonnegative") }
        let display = try display(of: request, in: displays)
        if value > 100 {
            guard let state = brightnessBoostState(display.id), state.enabled else {
                throw Refusal("extra brightness is disabled for this display")
            }
            guard state.eligible else { throw Refusal("extra brightness is not eligible for this display") }
            guard let maximum = display.maxBrightness else {
                throw Refusal("extra brightness maximum is unavailable for this display")
            }
            guard value <= maximum else { throw Refusal("brightness exceeds the live maximum of \(maximum)") }
        }
        return .init(brightnessChange: .init(displayID: display.id, brightness: value))
    }

    /// Finds a display by runtime id, or uuid in any case. Ids win, so an all-digit uuid still
    /// needs the uuid form.
    static func resolve(selector: String, in displays: [CrispControlDisplay]) -> CrispControlDisplay? {
        if let id = UInt32(selector), let match = displays.first(where: { $0.id == id }) {
            return match
        }
        return displays.first { $0.uuid?.caseInsensitiveCompare(selector) == .orderedSame }
    }
    private static func target(
        of request: CrispControlRequest, in displays: [CrispControlDisplay]
    ) -> CrispControlDisplay? {
        if let selector = request.selector { return resolve(selector: selector, in: displays) }
        return request.display.flatMap { id in displays.first { $0.id == id } }
    }
    private static func hasDisplaySelector(_ request: CrispControlRequest) -> Bool {
        request.selector != nil || request.display != nil
    }
}
enum CrispControlCLIModel {
    enum Group: String, CaseIterable {
        case display, brightness, volume, hdr, image, preset, virtual
        var title: String {
            switch self {
            case .display: return "Display commands"
            case .brightness: return "Brightness commands"
            case .volume: return "Volume commands"
            case .hdr: return "HDR commands"
            case .image: return "Image Adjustment commands"
            case .preset: return "Preset commands"
            case .virtual: return "Virtual display commands"
            }
        }
        var description: String {
            switch self {
            case .display: return "List, connect, disconnect and rotate the displays Crisp controls, and set their input and mode."
            case .brightness: return "Read and set brightness and Extra Brightness."
            case .volume: return "Read and set the volume of a monitor's speakers."
            case .hdr: return "Read and switch HDR on external displays."
            case .image: return "Read and set Image Adjustment: contrast, gamma, color temperature and the other sliders."
            case .preset: return "List and apply the presets saved in Crisp."
            case .virtual: return "Create, change and remove Crisp's virtual displays, and turn them on or off."
            }
        }
    }

    /// Reads the words after the display, preset or virtual display into the request; false when they don't fit.
    typealias Reader = @Sendable (inout CrispControlRequest, [String]) -> Bool

    /// One command: how it is typed, the request it makes, a one-line summary and its help page. The parser,
    /// the help and the usage messages all come from this, so they can't drift.
    struct Entry: Equatable, Sendable {
        let usage: String
        let command: CrispControlRequest.Command
        let summary: String
        let detail: String
        let group: Group
        /// The words before the first placeholder, and the rest of the usage.
        let words: [String]
        let arguments: String
        let read: Reader

        init(_ usage: String, _ command: CrispControlRequest.Command, _ summary: String, _ detail: String = "",
             read: @escaping Reader = { $1.isEmpty }) {
            let parts = usage.split(separator: " ").map(String.init)
            self.usage = usage
            self.command = command
            self.summary = summary
            self.detail = detail
            words = Array(parts.prefix { !$0.hasPrefix("<") })
            arguments = parts.dropFirst(words.count).joined(separator: " ")
            group = Group(rawValue: parts[0])!
            self.read = read
        }

        var columns: (command: String, arguments: String) { (words.joined(separator: " "), arguments) }
        static func == (one: Self, other: Self) -> Bool { one.usage == other.usage }
    }

    /// Exactly one more word.
    static func word(_ read: @escaping @Sendable (inout CrispControlRequest, String) -> Bool) -> Reader {
        { $1.count == 1 && read(&$0, $1[0]) }
    }
    static let onOff = ["on": true, "off": false]
    static let enabledWord = word { $0.enabled = onOff[$1]; return $0.enabled != nil }

    private static func imageWords(_ request: inout CrispControlRequest, _ words: [String]) -> Bool {
        guard words.count == 2, let setting = CrispControlImageSetting(rawValue: words[0]) else { return false }
        request.setting = setting
        request.value = setting == .invert ? onOff[words[1]].map { $0 ? 1 : 0 } : Double(words[1])
        return request.value?.isFinite == true
    }

    private static func virtualOptions(_ request: inout CrispControlRequest, _ words: [String]) -> Bool {
        var rest = words[...]
        while let flag = rest.popFirst() {
            switch flag {
            case "--hidpi": request.hiDPI = true; continue
            case "--no-hidpi": request.hiDPI = false; continue
            default: break
            }
            guard let value = rest.popFirst() else { return false }
            switch flag {
            case "--width": guard let number = Int(value) else { return false }; request.width = number
            case "--height": guard let number = Int(value) else { return false }; request.height = number
            case "--refresh": guard let rate = Double(value), rate.isFinite else { return false }; request.refreshRate = rate
            case "--name": guard !value.isEmpty else { return false }; request.name = value
            default: return false
            }
        }
        return true
    }

    static let entries: [Entry] = [
        Entry("display list", .list, "List displays", """
            Each display carries id, uuid, name, resolution, brightness, maxBrightness,
            brightnessBackend and connected, which is false while Crisp holds it off.
            """),
        Entry("display connect <display>", .connectDisplay, "Put a disconnected display back", """
            Asking for the state a display is already in succeeds and changes nothing.
            The reply comes after the window server has answered.
            """),
        Entry("display disconnect <display>", .disconnectDisplay, "Take a display out of the layout", """
            The same as Disconnect Display in the menu; refused if it would leave no
            active display. Apple Silicon only. Asking for the state a display is
            already in succeeds and changes nothing. The reply comes after the window
            server has answered.
            """),
        Entry("display toggle <display>", .toggleDisplay, "Disconnect if connected, connect if not", """
            The reply comes after the window server has answered. If it is lost, run
            'display list' before retrying: the display may already have changed state.
            """),
        Entry("display input list <display>", .listInputs, "List a monitor's inputs", """
            Each input carries value and name, from the list the monitor reports, or a
            standard list when it reports none. current is the input this Mac is on, or
            null when Crisp cannot read it. The first call for a monitor reads its list,
            which can take half a minute.
            """),
        Entry("display input set <display> <input>", .setInput, "Switch a monitor to another input", """
            <input> is a name (HDMI 1, hdmi1, dp2, usb-c) or a number, decimal (17) or
            hex (0x11). The same as choosing it in the menu: the display is then
            disconnected, and 'display connect' switches it back to this Mac. On the last
            active display it switches without the disconnect. The reply comes after the
            window server has answered.
            """, read: word { $0.input = $1; return !$1.isEmpty }),
        Entry("display rotation get <display>", .getRotation, "Read a display's rotation",
              "The rotation in degrees: 0, 90, 180 or 270."),
        Entry("display rotation set <display> 0|90|180|270", .setRotation, "Rotate a display", """
            The same as the Rotation row in the menu: only this display turns, and the
            ones beside it move to stay beside it. Asking for the rotation it is already
            at succeeds and changes nothing. The reply comes after the window server has
            answered.
            """, read: word { $0.rotation = Int($1); return $0.rotation.map(CrispControlModel.rotations.contains) == true }),
        Entry("brightness get <display>", .getBrightness, "Read brightness and its live maximum"),
        Entry("brightness set <display> <percent>", .setBrightness, "Set brightness", """
            <percent> is 0-100, or up to maxBrightness while Extra Brightness is enabled
            and eligible; boosted values past the live maximum are refused, not clamped.
            A set is a manual change like the slider and clears the active preset. The
            reply means Crisp accepted the request, not that the panel was read back.
            """, read: word { $0.brightness = Double($1); return $0.brightness.map { $0.isFinite && $0 >= 0 } == true }),
        Entry("brightness boost get <display>", .getBrightnessBoost, "Read Extra Brightness state",
              "Whether the display is eligible for Extra Brightness and whether it is on."),
        Entry("brightness boost set <display> on|off", .setBrightnessBoost, "Switch Extra Brightness", read: enabledWord),
        Entry("hdr get <display>", .getHDR, "Read HDR state", "The live state of an eligible external display."),
        Entry("hdr set <display> on|off", .setHDR, "Switch HDR on an eligible external", """
            Verified against the live state after the switch. If the reply is lost, do not
            retry automatically: run 'hdr get' first.
            """, read: enabledWord),
        Entry("image get <display>", .getImage, "Read Image Adjustment", """
            The display's id, uuid and name, the values of every setting 'image set' takes,
            and paused, which is true while Pause in the menu shows the display without its
            adjustment. 'image set' and 'image reset' reply with the same object.
            """),
        Entry("image set <display> <setting> <value>", .setImage, "Set one Image Adjustment value", """
            The same as moving that slider in the menu: applied, saved, and it clears the
            active preset. <setting> is contrast, gamma, gain, temperature, red-gamma,
            green-gamma, blue-gamma, red-gain, green-gain or blue-gain (-100 to 100, 0 is
            neutral; temperature -100 is 2000 K, 100 is 12000 K), quantization (2 to 256,
            256 is off) or invert (on or off). Values out of range are refused, not
            clamped. The display must be connected.
            """, read: imageWords),
        Entry("image reset <display>", .resetImage, "Reset Image Adjustment to neutral", "The same as Reset All in the menu."),
        Entry("preset list", .listPresets, "List presets", """
            Each preset carries id, name, captures (what applying it changes: resolution,
            brightness, arrangement, imageAdjustment, hdr, connection, color, nightShift),
            displays (the uuids it has settings for) and active, which is true for the preset
            last applied until a manual change.
            """),
        Entry("preset apply <preset>", .applyPreset, "Apply a preset", """
            <preset> is an id or a name from 'preset list'. Names match in any case; a name
            two presets share is refused, so use the id. The same as clicking the preset in
            the menu. The reply comes after it is applied; skippedDisplays lists the
            preset's displays that were not connected. A connected display that does not
            take the preset's size makes the command fail and is named; the rest is
            applied. Refused while another preset is being applied.
            """),
        Entry("virtual list", .listVirtualDisplays, "List virtual displays", """
            Each virtual display carries id, name, width, height, refreshRate, hiDPI (Start
            in HiDPI) and active, which is true while it is on, and displayID while it is on.
            """),
        Entry("virtual create <options>", .createVirtualDisplay, "Create a virtual display", """
            Options: --width and --height in pixels (required, 640 to 8192 by 480 to 8192),
            --refresh 50|60|75|120|144 (60), --hidpi or --no-hidpi (start at half size, even
            sizes only; off), --name <name>. The same as + in Advanced Settings > Virtual
            Displays: saved and turned on. The reply carries its id and displayID.
            """, read: virtualOptions),
        Entry("virtual reconfigure <virtual> <options>", .reconfigureVirtualDisplay, "Change a virtual display", """
            The options of 'virtual create'; what you leave out stays. It keeps its identity,
            so macOS keeps its arrangement. One that is on is created again at the new size.
            """, read: virtualOptions),
        Entry("virtual remove <virtual>", .removeVirtualDisplay, "Delete a virtual display", """
            The same as - in Advanced Settings > Virtual Displays: the screen goes away and
            its settings are deleted.
            """),
        Entry("virtual on <virtual>", .setVirtualDisplay, "Turn a virtual display on", """
            <virtual> is an id or a name from 'virtual list', matched as 'preset apply'
            matches. The same as Activate in the menu. Asking for the state it is already
            in succeeds and changes nothing. The reply comes after the window server has
            answered.
            """, read: { $0.enabled = true; return $1.isEmpty }),
        Entry("virtual off <virtual>", .setVirtualDisplay, "Turn a virtual display off", """
            The same as Deactivate in the menu: the screen goes away and its settings stay
            saved. Asking for the state it is already in succeeds and changes nothing.
            """, read: { $0.enabled = false; return $1.isEmpty })
    ] + volumeAndModeEntries
    static let otherRows: [(usage: String, arguments: String, summary: String)] = [
        ("help", "", "Show this help (also -h, --help)"),
        ("version", "", "Show the Crisp version this tool ships with (also --version)"),
        ("skill show", "", "Print the agent skill for crispctl"),
        ("skill install", "claude|codex", "Install that skill for Claude Code or Codex")
    ]

    static let intro = """
        Control a running Crisp from the command line. Crisp must be running for the
        same user; crispctl talks to it over a local socket and never launches it.
        """
    static let displayNote = """
        <display> is a runtime id or a uuid from 'display list'. Ids can change after
        an unplug or a wake; uuids do not. A disconnected display is gone from every
        macOS display list, so use its uuid.
        """
    static let contract = """
        Output is text for people and can change between releases. Scripts and agents
        add --json to any command: one JSON object per call, {"ok":true,...} or
        {"ok":false,"error":"..."}, which is what the field names in each command's help
        describe.
        Exit codes: 0 ok, 1 Crisp unreachable, 2 bad arguments, 3 Crisp refused.
        """

    static let help: String = {
        var lines = [intro, "", "Usage:  crispctl <command> <subcommand> [<args>]", ""]
        let widths = columnWidths(entries.map(\.columns) + otherRows.map { ($0.usage, $0.arguments) })
        for group in Group.allCases {
            lines.append(group.title + ":")
            for entry in entries where entry.group == group { lines.append(row(entry.columns, entry.summary, widths)) }
            lines.append("")
        }
        lines.append("Other commands:")
        for other in otherRows { lines.append(row((other.usage, other.arguments), other.summary, widths)) }
        lines += ["", displayNote, "", contract, "", "Run 'crispctl <command> --help' for more information on a command."]
        return lines.joined(separator: "\n")
    }()

    static func help(for group: Group) -> String {
        let inGroup = entries.filter { $0.group == group }
        let rows = inGroup.map { entry -> (command: String, arguments: String) in
            let columns = entry.columns
            return (String(columns.command.dropFirst(group.rawValue.count + 1)), columns.arguments)
        }
        let widths = columnWidths(rows)
        var lines = [group.description, "", "Usage:  crispctl \(group.rawValue) <subcommand> [<args>]", "", "Commands:"]
        lines += zip(rows, inGroup).map { row($0, $1.summary, widths) }
        lines += ["", "Run 'crispctl \(group.rawValue) <subcommand> --help' for more information on a command."]
        return lines.joined(separator: "\n")
    }

    static func help(for entry: Entry) -> String {
        var lines = ["Usage:  crispctl \(entry.usage)", "", entry.summary + "."]
        if !entry.detail.isEmpty { lines += ["", entry.detail] }
        return lines.joined(separator: "\n")
    }

    private static func columnWidths(_ rows: [(command: String, arguments: String)]) -> (Int, Int) {
        let arguments = rows.map(\.arguments.count).max()!
        return (1 + rows.map(\.command.count).max()!, arguments == 0 ? 0 : 2 + arguments)
    }
    private static func row(_ columns: (command: String, arguments: String), _ summary: String, _ widths: (Int, Int)) -> String {
        "  " + columns.command.padding(toLength: widths.0, withPad: " ", startingAt: 0)
            + columns.arguments.padding(toLength: widths.1, withPad: " ", startingAt: 0) + summary
    }

    enum HelpTopic: Equatable {
        case all
        case group(Group)
        case command(Entry)
    }
    enum ParseResult: Equatable {
        case request(CrispControlRequest)
        case help(HelpTopic)
        case version
        case showSkill
        case installSkill(agent: String)
        case failure(String)
    }
    enum ResponseResult: Equatable { case success, serverFailure, invalid }
    static func receiveTimeoutSeconds(for command: CrispControlRequest.Command) -> Int {
        switch command {
        case .setBrightnessBoost: return 5
        case .setHDR: return 6
        // The window server answers inside the app's 10 s wrapper, but the DDC hold ahead of the
        // transaction can wait 15 s and the mode restore after it 3 s.
        case .connectDisplay, .disconnectDisplay, .toggleDisplay, .setInput: return 30
        // The first list for a monitor reads its capabilities chunk by chunk.
        case .listInputs: return 60
        // A resolution or arrangement change waits for the reconfiguration to land.
        case .applyPreset: return 30
        // Creation waits up to 10 s for the window server, then for the native mode.
        case .setVirtualDisplay, .createVirtualDisplay, .removeVirtualDisplay: return 15
        // The display on before is taken down first, then created again.
        case .reconfigureVirtualDisplay: return 20
        // The window server takes up to 2 s, then the mode list is read again.
        case .setRotation: return 10
        // Leaving a Smooth Scaling size comes first, then the mode set and one retry, 10 s each at most.
        case .setMode: return 30
        default: return 2
        }
    }
    static func parse(arguments: [String]) -> ParseResult {
        if let help = helpRequest(arguments) { return help }
        if let skill = skillRequest(arguments) { return skill }
        if let request = request(arguments) { return .request(request) }
        return .failure(usageMessage(for: arguments))
    }
    /// The longest command whose words open the invocation.
    private static func entry(opening arguments: [String]) -> Entry? {
        entries.filter { arguments.starts(with: $0.words) }.max { $0.words.count < $1.words.count }
    }
    private static func request(_ arguments: [String]) -> CrispControlRequest? {
        guard let entry = entry(opening: arguments) else { return nil }
        var request = CrispControlRequest(command: entry.command)
        var rest = Array(arguments.dropFirst(entry.words.count))
        if entry.arguments.hasPrefix("<"), !entry.arguments.hasPrefix("<options>") {
            guard let selector = rest.first, !selector.isEmpty else { return nil }
            request.selector = selector
            rest.removeFirst()
        }
        return entry.read(&request, rest) ? request : nil
    }
    private static func helpRequest(_ arguments: [String]) -> ParseResult? {
        let helpWords: Set<String> = ["help", "--help", "-h"]
        if arguments.isEmpty || (arguments.count == 1 && helpWords.contains(arguments[0])) { return .help(.all) }
        if arguments == ["version"] || arguments == ["--version"] { return .version }
        if arguments.count == 2, arguments[0] == "help", let group = Group(rawValue: arguments[1]) { return .help(.group(group)) }
        guard let group = Group(rawValue: arguments[0]) else { return nil }
        if arguments.count == 1 || (arguments.count == 2 && helpWords.contains(arguments[1])) { return .help(.group(group)) }
        guard let last = arguments.last, last == "--help" || last == "-h" else { return nil }
        return .help(entry(opening: arguments).map(HelpTopic.command) ?? .group(group))
    }
    private static func skillRequest(_ arguments: [String]) -> ParseResult? {
        guard arguments.first == "skill" else { return nil }
        if arguments == ["skill", "show"] { return .showSkill }
        if arguments.count == 3, arguments[1] == "install", skillFolders[arguments[2]] != nil {
            return .installSkill(agent: arguments[2])
        }
        return .failure("usage: crispctl skill show or crispctl skill install claude|codex")
    }
    static let skillFolders = ["claude": ".claude/skills", "codex": ".agents/skills"]
    /// A wrong invocation gets the usage of the closest command, or for a word that is no
    /// command, where the commands are listed.
    static func usageMessage(for arguments: [String]) -> String {
        guard let first = arguments.first, let group = Group(rawValue: first) else {
            let word = arguments.first.map { "unknown command '\($0)'; " } ?? ""
            return word + "run 'crispctl help' for the commands"
        }
        // Or every command the words are a prefix of ("brightness boost" names two).
        let matches = entry(opening: arguments).map { [$0] } ?? entries.filter { $0.words.starts(with: arguments) }
        guard !matches.isEmpty else {
            let name = arguments.prefix(2).joined(separator: " ")
            return "unknown command '\(name)'; run 'crispctl \(group.rawValue)' for the \(group.rawValue) commands"
        }
        return "usage: " + matches.map { "crispctl " + $0.usage }.joined(separator: " or ")
    }
    /// `response` is nil when the reply could not be decoded.
    static func classify(_ response: CrispControlResponse?) -> ResponseResult {
        guard let response else { return .invalid }
        if response.ok { return .success }
        return response.error != nil ? .serverFailure : .invalid
    }
}
/// What crispctl prints without --json (#227): text for people that can change between
/// releases; scripts read --json. A read prints a table or value. A change prints nothing, except
/// a connection or virtual display change (the state it ended in) and a preset that skipped displays.
enum CrispControlText {
    static func render(_ response: CrispControlResponse, for command: CrispControlRequest.Command) -> String {
        switch command {
        case .list: return displayTable(response.displays ?? [])
        case .getBrightness: return displayTable(response.display.map { [$0] } ?? [])
        case .getBrightnessBoost:
            guard let boost = response.brightnessBoost else { return "" }
            return boost.eligible ? onOff(boost.enabled) : "off (not eligible)"
        case .getHDR, .getRotation, .getVolume, .getMode, .listModes, .checkup: return valueText(response, for: command)
        case .connectDisplay, .disconnectDisplay, .toggleDisplay, .setInput:
            guard let display = response.display else { return "" }
            return printable(display.name) + ((display.connected ?? true) ? " connected" : " disconnected")
        case .listInputs:
            guard let inputs = response.inputs else { return "" }
            return table(inputs.inputs.map { [$0.value == inputs.current ? "*" : "", $0.name, String($0.value)] })
        case .getImage: return response.image.map(imageTable) ?? ""
        case .listPresets:
            guard let presets = response.presets, !presets.isEmpty else { return "no presets" }
            return table([["", "NAME", "CAPTURES", "ID"]]
                + presets.map { [$0.active ? "*" : "", $0.name, $0.captures.joined(separator: ","), $0.id] })
        case .applyPreset: return (response.skippedDisplays ?? []).map { "skipped \(printable($0)): not connected" }.joined(separator: "\n")
        case .listVirtualDisplays, .setVirtualDisplay, .createVirtualDisplay, .reconfigureVirtualDisplay, .removeVirtualDisplay:
            return virtualText(response, for: command)
        case .setBrightness, .setBrightnessBoost, .setHDR, .setImage, .resetImage, .setRotation, .setVolume, .setMute, .setMode:
            return ""
        }
    }
    private static func valueText(_ response: CrispControlResponse, for command: CrispControlRequest.Command) -> String {
        switch command {
        case .getVolume: return response.display?.volume.map(percent) ?? ""
        case .getMode: return response.display?.resolution.map(modeText) ?? ""
        case .checkup: return (response.checkup ?? []).map(\.text).joined(separator: "\n")
        case .listModes:
            let current = response.display?.resolution
            return table((response.modes ?? []).map { [current.map($0.isSameMode) == true ? "*" : "", modeText($0)] })
        default: return response.hdr.map { onOff($0.enabled) } ?? response.rotation.map { String($0.degrees) } ?? ""
        }
    }
    private static func modeText(_ mode: CrispControlResolution) -> String {
        "\(mode.logicalWidth)x\(mode.logicalHeight)" + (mode.refreshRate > 0 ? " \(number(mode.refreshRate))Hz" : "")
            + (mode.isHiDPI ? " HiDPI" : "")
            + (mode.isVariableRefresh == true ? " variable" : "") + (mode.isDefault == true ? " (default)" : "")
    }

    private static func virtualText(_ response: CrispControlResponse, for command: CrispControlRequest.Command) -> String {
        if command == .removeVirtualDisplay { return "" }
        if let virtual = response.virtualDisplay {
            return command == .setVirtualDisplay ? printable(virtual.name) + " " + onOff(virtual.active)
                : virtualText(.init(virtualDisplays: [virtual]), for: .listVirtualDisplays)
        }
        guard let virtuals = response.virtualDisplays, !virtuals.isEmpty else { return "no virtual displays" }
        return table([["NAME", "RESOLUTION", "STATE", "ID"]] + virtuals.map {
            [$0.name, "\($0.width)x\($0.height)" + ($0.hiDPI ? " HiDPI" : ""), onOff($0.active), $0.id]
        })
    }

    private static func displayTable(_ displays: [CrispControlDisplay]) -> String {
        table([["ID", "NAME", "BRIGHTNESS", "RESOLUTION", "BACKEND", "UUID"]] + displays.map { display in
            let connected = display.connected ?? true
            var brightness = percent(display.brightness)
            if let maximum = display.maxBrightness, maximum > 100 { brightness += " of " + percent(maximum) }
            let resolution = display.resolution.map(modeText)
            return [
                String(display.id), display.name, connected ? brightness : "-",
                connected ? resolution ?? "-" : "disconnected", display.brightnessBackend?.rawValue ?? "-", display.uuid ?? "-"
            ]
        })
    }

    private static func imageTable(_ image: CrispControlImageAdjustment) -> String {
        let rows = CrispControlImageSetting.allCases.map { setting -> [String] in
            let value: String
            switch setting {
            case .contrast: value = number(image.contrast)
            case .gamma: value = number(image.gamma)
            case .gain: value = number(image.gain)
            case .temperature: value = number(image.temperature)
            case .redGamma: value = number(image.redGamma)
            case .greenGamma: value = number(image.greenGamma)
            case .blueGamma: value = number(image.blueGamma)
            case .redGain: value = number(image.redGain)
            case .greenGain: value = number(image.greenGain)
            case .blueGain: value = number(image.blueGain)
            case .quantization: value = String(image.quantization)
            case .invert: value = onOff(image.invert)
            }
            return [setting.rawValue, value]
        }
        return "\(printable(image.name)) (\(image.displayID))\n" + table(rows + [["paused", image.paused ? "yes" : "no"]])
    }

    /// A monitor sets its own name (EDID): a control character such as ESC would reach the
    /// terminal as an escape sequence, so each prints as "?".
    private static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.generalCategory == .control ? "?" : $0 }))
    }

    private static func table(_ rows: [[String]]) -> String {
        let rows = rows.map { $0.map(printable) }
        let widths = (0..<(rows.first?.count ?? 0)).map { column in rows.map { $0[column].count }.max() ?? 0 }
        return rows.map { row in
            zip(row, widths).map { cell, width in cell + String(repeating: " ", count: width - cell.count) }
                .joined(separator: "  ").replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        }.joined(separator: "\n")
    }
    private static func onOff(_ value: Bool) -> String { value ? "on" : "off" }
    private static func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }
    private static func number(_ value: Double) -> String { String(format: "%g", value) }
}
