import XCTest

// Shared by the tests. The tested files compile into this target, so no test imports the app.

/// The value after a save and a load.
func roundTrip<T: Codable>(_ value: T) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
}

/// The top object of encoded JSON, for the tests that hold field names still.
func jsonObject(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], file: file, line: line)
}

extension DisplayPreset {
    /// One preset as the presets file holds it: a single display with only the given fields.
    static func savedJSON(_ fields: String = #""displayUUID":"ABC","brightness":0.65"#) -> String {
        """
        {"id":"11111111-2222-3333-4444-555555555555","name":"Work","icon":"display",
         "displays":[{"id":"99999999-8888-7777-6666-555555555555",\(fields)}]}
        """
    }

    static func saved(_ fields: String = #""displayUUID":"ABC","brightness":0.65"#) throws -> DisplayPreset {
        try JSONDecoder().decode(DisplayPreset.self, from: Data(savedJSON(fields).utf8))
    }
}

extension CrispControlDisplay {
    /// A monitor on DDC, and one Crisp holds disconnected: its uuid is the only handle that lasts.
    static let aoc = CrispControlDisplay(
        id: 7, name: "Q27G3XMN", brightness: 56, isBuiltin: false,
        uuid: "37D8832A-2D66-02CA-B9F7-8F30A301B230", brightnessBackend: .ddc)
    static let held = CrispControlDisplay(
        id: 9, name: "M32UC", brightness: 0, isBuiltin: false,
        uuid: "DECC7CEF-5E36-4E9B-8F18-CE11AE5902AD", connected: false)
}

extension CrispControlModel {
    /// One request in the JSON that crispctl sends.
    static func handle(
        _ json: String, displays: [CrispControlDisplay] = [],
        imageAdjustment: (UInt32) -> CrispControlImageAdjustment? = { _ in nil },
        hdrState: (UInt32) -> CrispControlHDRState? = { _ in nil },
        hdrMutationUUID: (UInt32) -> String? = { _ in nil },
        brightnessBoostState: (UInt32) -> CrispControlBrightnessBoostState? = { _ in nil },
        presets: [CrispControlPreset] = [], virtualDisplays: [CrispControlVirtualDisplay] = [],
        rotation: (UInt32) -> Int? = { _ in nil }, modes: (UInt32) -> [CrispControlResolution]? = { _ in nil }
    ) -> CrispControlResult {
        handle(try? JSONDecoder().decode(CrispControlRequest.self, from: Data(json.utf8)), displays: displays,
               hdrState: hdrState, hdrMutationUUID: hdrMutationUUID, brightnessBoostState: brightnessBoostState,
               presets: presets, imageAdjustment: imageAdjustment, virtualDisplays: virtualDisplays,
               rotation: rotation, modes: modes)
    }
}

extension CrispControlResult {
    /// The server has nothing to carry out.
    var changesNothing: Bool {
        let changes: [Any?] = [
            brightnessChange, brightnessBoostChange, hdrChange, connectionChange, presetToApply, imageChange, inputListDisplayID,
            inputChange, virtualDisplayChange, virtualDisplayEdit, rotationChange, volumeChange, modeChange, checkupDisplayID
        ]
        return changes.allSatisfy { $0 == nil }
    }
}

/// Each request is refused with its message, and nothing changes.
func assertRefused(
    _ cases: [(request: String, error: String)], file: StaticString = #filePath, line: UInt = #line,
    by handle: (String) -> CrispControlResult
) {
    for (request, error) in cases {
        let result = handle(request)
        XCTAssertEqual(result.response.error, error, request, file: file, line: line)
        XCTAssertTrue(result.changesNothing, request, file: file, line: line)
    }
}
