import AppIntents

// Crisp's actions in Shortcuts (#188). Each sends the request crispctl would, through
// CrispControlServer.handle, so checks, errors and connection serialisation are crispctl's.
// Xcode writes the metadata Shortcuts reads.

/// Sends one crispctl request in-process; a refusal becomes the action's error.
@MainActor
private func send(_ request: CrispControlRequest) async throws -> CrispControlResponse {
    guard let server = CrispControlServer.running else { throw ShortcutsActionError.notReady }
    let response = await server.handle(request)
    guard response.ok else { throw ShortcutsActionError.refused(response.error ?? "") }
    return response
}

enum ShortcutsActionError: Error, CustomLocalizedStringResourceConvertible {
    case notReady
    case refused(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "Crisp is still starting. Try again."
        case .refused(let reason): "Crisp refused: \(reason)"
        }
    }
}

/// An action that is one crispctl request and returns nothing.
protocol ControlIntent: AppIntent {
    @MainActor var request: CrispControlRequest { get }
}
extension ControlIntent {
    @MainActor
    func perform() async throws -> some IntentResult {
        _ = try await send(request)
        return .result()
    }
}

// MARK: - Entities

/// A saved preset as Shortcuts lists it.
struct PresetEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Crisp Preset"
    static let defaultQuery = PresetQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct PresetQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [PresetEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PresetEntity] {
        try await send(.init(command: .listPresets)).presets?.compactMap { preset in
            UUID(uuidString: preset.id).map { PresetEntity(id: $0, name: preset.name) }
        } ?? []
    }
}

/// A display as Shortcuts lists it, by uuid, which survives an unplug or wake. Displays held
/// disconnected are listed too, so Reconnect can name them.
struct DisplayEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Crisp Display"
    static let defaultQuery = DisplayQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct DisplayQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [DisplayEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [DisplayEntity] {
        try await send(.init(command: .list)).displays?.compactMap { display in
            display.uuid.map { DisplayEntity(id: $0, name: display.name) }
        } ?? []
    }
}

/// The Image Adjustment sliders, named as in the menu. Invert stays in crispctl: a switch
/// doesn't fit the action's number.
enum ImageSettingEntity: String, AppEnum {
    case contrast, gamma, gain, temperature
    case redGamma = "red-gamma", greenGamma = "green-gamma", blueGamma = "blue-gamma"
    case redGain = "red-gain", greenGain = "green-gain", blueGain = "blue-gain"
    case quantization

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Image Adjustment Setting"
    static let caseDisplayRepresentations: [ImageSettingEntity: DisplayRepresentation] = [
        .contrast: "Contrast",
        .gamma: "Gamma",
        .gain: "Gain",
        .temperature: "Color Temp",
        .redGamma: "Gamma R",
        .greenGamma: "Gamma G",
        .blueGamma: "Gamma B",
        .redGain: "Gain R",
        .greenGain: "Gain G",
        .blueGain: "Gain B",
        .quantization: "Quantization"
    ]
}

// MARK: - Actions

/// The action behind scheduled presets: a Time of Day automation runs it.
struct ApplyPresetIntent: ControlIntent {
    static let title: LocalizedStringResource = "Apply Crisp Preset"
    static let description = IntentDescription("Applies a preset saved in Crisp, the same as clicking it in the menu.")

    @Parameter(title: "Preset")
    var preset: PresetEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Apply \(\.$preset)")
    }

    var request: CrispControlRequest { .init(command: .applyPreset, selector: preset.id.uuidString) }
}

struct SetBrightnessIntent: ControlIntent {
    static let title: LocalizedStringResource = "Set Display Brightness"
    static let description = IntentDescription("Sets a display's brightness in percent. Above 100 needs Extra Brightness on.")

    @Parameter(title: "Display")
    var display: DisplayEntity

    @Parameter(title: "Brightness")
    var brightness: Double

    static var parameterSummary: some ParameterSummary {
        Summary("Set \(\.$display) to \(\.$brightness) %")
    }

    var request: CrispControlRequest { .init(command: .setBrightness, brightness: brightness, selector: display.id) }
}

struct GetBrightnessIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Display Brightness"
    static let description = IntentDescription("Returns a display's brightness in percent.")

    @Parameter(title: "Display")
    var display: DisplayEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Get the brightness of \(\.$display)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Double> {
        let response = try await send(.init(command: .getBrightness, selector: display.id))
        return .result(value: response.display?.brightness ?? 0)
    }
}

struct SetExtraBrightnessIntent: ControlIntent {
    static let title: LocalizedStringResource = "Set Extra Brightness"
    static let description = IntentDescription("Turns Extra Brightness on or off for a display that supports it.")

    @Parameter(title: "Display")
    var display: DisplayEntity

    @Parameter(title: "On")
    var enabled: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Set Extra Brightness of \(\.$display) to \(\.$enabled)")
    }

    var request: CrispControlRequest { .init(command: .setBrightnessBoost, selector: display.id, enabled: enabled) }
}

struct SetHDRIntent: ControlIntent {
    static let title: LocalizedStringResource = "Set Display HDR"
    static let description = IntentDescription("Turns HDR on or off for an external display that supports it.")

    @Parameter(title: "Display")
    var display: DisplayEntity

    @Parameter(title: "On")
    var enabled: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Set HDR of \(\.$display) to \(\.$enabled)")
    }

    var request: CrispControlRequest { .init(command: .setHDR, selector: display.id, enabled: enabled) }
}

struct SetVolumeIntent: ControlIntent {
    static let title: LocalizedStringResource = "Set Display Volume"
    // swiftlint:disable:next line_length
    static let description = IntentDescription("Sets the volume of a monitor's speakers in percent, the same as the Volume slider in the menu.")

    @Parameter(title: "Display")
    var display: DisplayEntity

    @Parameter(title: "Volume")
    var volume: Double

    static var parameterSummary: some ParameterSummary {
        Summary("Set the volume of \(\.$display) to \(\.$volume) %")
    }

    var request: CrispControlRequest { .init(command: .setVolume, selector: display.id, value: volume) }
}

struct SetResolutionIntent: ControlIntent {
    static let title: LocalizedStringResource = "Set Display Resolution"
    // swiftlint:disable:next line_length
    static let description = IntentDescription("Sets a display's resolution, the same as choosing it in the Resolution list in the menu. The refresh rate stays when the size has it, and HiDPI is used when the size has it.")

    @Parameter(title: "Display")
    var display: DisplayEntity

    @Parameter(title: "Width")
    var width: Int

    @Parameter(title: "Height")
    var height: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Set \(\.$display) to \(\.$width) × \(\.$height)")
    }

    var request: CrispControlRequest { .init(command: .setMode, selector: display.id, width: width, height: height) }
}

struct DisconnectDisplayIntent: ControlIntent {
    static let title: LocalizedStringResource = "Disconnect Display"
    static let description = IntentDescription("Takes a display out of the layout, the same as Disconnect Display in the menu.")

    @Parameter(title: "Display")
    var display: DisplayEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Disconnect \(\.$display)")
    }

    var request: CrispControlRequest { .init(command: .disconnectDisplay, selector: display.id) }
}

struct ReconnectDisplayIntent: ControlIntent {
    static let title: LocalizedStringResource = "Reconnect Display"
    static let description = IntentDescription("Puts a display that Crisp disconnected back in the layout.")

    @Parameter(title: "Display")
    var display: DisplayEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Reconnect \(\.$display)")
    }

    var request: CrispControlRequest { .init(command: .connectDisplay, selector: display.id) }
}

struct SetDisplayInputIntent: ControlIntent {
    static let title: LocalizedStringResource = "Set Display Input"
    // swiftlint:disable:next line_length
    static let description = IntentDescription("Switches a monitor to another input, such as HDMI 1 or 0x11, the same as choosing it in the menu. Reconnect Display switches it back to this Mac.")

    @Parameter(title: "Display")
    var display: DisplayEntity

    @Parameter(title: "Input")
    var input: String

    static var parameterSummary: some ParameterSummary {
        Summary("Switch \(\.$display) to \(\.$input)")
    }

    var request: CrispControlRequest { .init(command: .setInput, selector: display.id, input: input) }
}

struct SetImageAdjustmentIntent: ControlIntent {
    static let title: LocalizedStringResource = "Set Image Adjustment"
    // swiftlint:disable:next line_length
    static let description = IntentDescription("Sets one Image Adjustment slider, the same as moving it in the menu. Most run from -100 to 100 with 0 as neutral; Quantization runs from 2 to 256.")

    @Parameter(title: "Display")
    var display: DisplayEntity

    @Parameter(title: "Setting")
    var setting: ImageSettingEntity

    @Parameter(title: "Value")
    var value: Double

    static var parameterSummary: some ParameterSummary {
        Summary("Set \(\.$setting) of \(\.$display) to \(\.$value)")
    }

    var request: CrispControlRequest {
        .init(command: .setImage, selector: display.id,
              setting: CrispControlImageSetting(rawValue: setting.rawValue), value: value)
    }
}

struct ResetImageAdjustmentIntent: ControlIntent {
    static let title: LocalizedStringResource = "Reset Image Adjustment"
    static let description = IntentDescription("Sets every Image Adjustment slider back to neutral, the same as Reset All in the menu.")

    @Parameter(title: "Display")
    var display: DisplayEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Reset Image Adjustment of \(\.$display)")
    }

    var request: CrispControlRequest { .init(command: .resetImage, selector: display.id) }
}
