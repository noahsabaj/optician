import Foundation

// crispctl's volume and display mode commands. A file of its own: CrispControlModel.swift is at the lint length limit.

/// The shared text still says Crisp, so that it merges with upstream; people read it through this.
func branded(_ text: String) -> String {
    text.replacingOccurrences(of: "crispctl", with: "opticianctl").replacingOccurrences(of: "Crisp", with: "Optician")
}

/// `index` is the mode's place in the list the server gave the model, the one `display mode list` prints.
struct CrispControlModeChange: Equatable {
    let displayID: UInt32
    let index: Int
}
/// `percent` nil flips mute: Crisp's mute is volume 0 with the level before it remembered.
struct CrispControlVolumeChange: Equatable {
    let displayID: UInt32
    let percent: Double?
}
/// One line of a checkup. `level` is problem, idea or good; `fixable` means the app has a Try It button for it.
struct CrispControlFinding: Codable, Equatable {
    let topic: String
    let level: String
    let title: String
    let detail: String?
    let technical: String?
    let fixable: Bool

    var text: String {
        ([level.uppercased() + "  " + title] + [detail, technical].compactMap { $0 }.map { "         " + $0 }).joined(separator: "\n")
    }
}
extension CrispControlResolution {
    /// The current mode can report 59.94 Hz where the list has 60.
    func isSameMode(as other: CrispControlResolution) -> Bool {
        logicalWidth == other.logicalWidth && logicalHeight == other.logicalHeight && isHiDPI == other.isHiDPI
            && (isVariableRefresh ?? false) == (other.isVariableRefresh ?? false)
            && abs(refreshRate - other.refreshRate) < 1
    }
}
extension CrispControlModel {
    /// One case in `handle`, which is at the lint complexity limit.
    static func handleDisplaySetting(
        _ request: CrispControlRequest, displays: [CrispControlDisplay],
        rotation: (UInt32) -> Int?, modes: (UInt32) -> [CrispControlResolution]?
    ) throws(Refusal) -> CrispControlResult {
        switch request.command {
        case .getRotation, .setRotation: return try handleRotation(request, displays: displays, rotation: rotation)
        case .getVolume, .setVolume, .setMute: return try handleVolume(request, displays: displays)
        case .checkup:
            let display = try display(of: request, in: displays, connected: true)
            return .init(response: .init(display: display), checkupDisplayID: display.id)
        default: return try handleMode(request, displays: displays, modes: modes)
        }
    }

    private static func handleVolume(
        _ request: CrispControlRequest, displays: [CrispControlDisplay]
    ) throws(Refusal) -> CrispControlResult {
        let display = try display(of: request, in: displays, connected: true)
        guard let volume = display.volume else { throw Refusal("volume control is not available for this display") }
        switch request.command {
        case .setVolume:
            guard let percent = request.value, (0...100).contains(percent) else {
                throw Refusal("volume must be between 0 and 100")
            }
            return .init(volumeChange: .init(displayID: display.id, percent: percent))
        case .setMute:
            guard let mute = request.enabled else { throw Refusal("mute must be on or off") }
            return .init(volumeChange: mute == (volume <= 0) ? nil : .init(displayID: display.id, percent: nil))
        default:
            return .init(response: .init(display: display))
        }
    }

    private static func handleMode(
        _ request: CrispControlRequest, displays: [CrispControlDisplay], modes: (UInt32) -> [CrispControlResolution]?
    ) throws(Refusal) -> CrispControlResult {
        let display = try display(of: request, in: displays, connected: true)
        guard let list = modes(display.id), !list.isEmpty else { throw Refusal("this display lists no modes") }
        switch request.command {
        case .listModes: return .init(response: .init(display: display, modes: list))
        case .getMode: return .init(response: .init(display: display))
        default:
            guard let width = request.width, let height = request.height else {
                throw Refusal("a size such as 1920x1080 is required")
            }
            let picked = modeIndex(
                width: width, height: height, refreshRate: request.refreshRate, hiDPI: request.hiDPI,
                variable: request.variableRefresh == true, current: display.resolution, in: list)
            guard let index = picked else {
                throw Refusal("the display has no such mode; 'crispctl display mode list \(display.id)' lists them")
            }
            let same = display.resolution.map(list[index].isSameMode) == true
            return .init(response: .init(display: display), modeChange: same ? nil : .init(displayID: display.id, index: index))
        }
    }

    /// Unless `hiDPI` says which: the default mode at the display's own size, else HiDPI when the size has it,
    /// so never a row the Resolution list calls low resolution. With no rate given: the current rate when the
    /// size has it, else the highest. A rate means the fixed mode, not its Variable twin; `variable` asks
    /// for the Variable row, and a display that is on a Variable mode stays on one.
    static func modeIndex(
        width: Int, height: Int, refreshRate: Double?, hiDPI: Bool?, variable: Bool = false,
        current: CrispControlResolution?, in list: [CrispControlResolution]
    ) -> Int? {
        let sized = list.indices.filter { list[$0].logicalWidth == width && list[$0].logicalHeight == height }
        let wantsHiDPI = hiDPI ?? (!sized.contains { list[$0].isDefault == true } && sized.contains { list[$0].isHiDPI })
        let scaled = sized.filter { list[$0].isHiDPI == wantsHiDPI }
        let fixed = scaled.filter { list[$0].isVariableRefresh != true }
        if variable {
            return scaled.filter { list[$0].isVariableRefresh == true }.max { list[$0].refreshRate < list[$1].refreshRate }
        }
        if let refreshRate { return fixed.first { abs(list[$0].refreshRate - refreshRate) < 1 } }
        let candidates = current?.isVariableRefresh == true ? scaled : fixed
        let kept = current.flatMap { now in candidates.first { abs(list[$0].refreshRate - now.refreshRate) < 1 } }
        return kept ?? fixed.max { list[$0].refreshRate < list[$1].refreshRate }
    }
}
extension CrispControlCLIModel {
    private static func modeWords(_ request: inout CrispControlRequest, _ words: [String]) -> Bool {
        guard [1, 3, 5].contains(words.count) else { return false }
        let size = words[0].lowercased().split(separator: "x", omittingEmptySubsequences: false).map { Int($0) }
        guard size.count == 2, let width = size[0], let height = size[1], width > 0, height > 0 else { return false }
        request.width = width
        request.height = height
        for option in stride(from: 1, to: words.count, by: 2) {
            let value = words[option + 1]
            switch words[option] {
            case "--refresh" where request.refreshRate == nil && request.variableRefresh == nil:
                if value == "variable" { request.variableRefresh = true; continue }
                guard let rate = Double(value), rate > 0 else { return false }
                request.refreshRate = rate
            case "--hidpi" where request.hiDPI == nil:
                guard let on = onOff[value] else { return false }
                request.hiDPI = on
            default: return false
            }
        }
        return true
    }

    static let volumeAndModeEntries: [Entry] = [
        Entry("display checkup <display>", .checkup, "Say what could look better, and what is fine", """
            The Checkup tab in Advanced Settings, as text. Each finding carries topic
            (color, sharpness, size, motion or brightness), level (problem, idea or
            good), title, detail, technical, and fixable, which is true when the tab
            has a button for it. It only reads: fixes are tried from the app, where
            they undo themselves unless they are kept. External displays only.
            """),
        Entry("display mode list <display>", .listModes, "List a display's modes", """
            The sizes and refresh rates of the Resolution list in the menu, one per line,
            with * at the current one. The sizes of the Smooth Scaling slider that need
            a mirror are not in the list.
            """),
        Entry("display mode get <display>", .getMode, "Read a display's mode",
              "The current size, refresh rate and whether it is HiDPI."),
        Entry("display mode set <display> <width>x<height> [--refresh <hz>|variable] [--hidpi on|off]", .setMode,
              "Set a display's resolution and refresh rate", """
            The same as choosing a row in the Resolution list. Without --hidpi the
            display's default mode is used at its own size, and at another size the
            HiDPI mode when there is one. Without --refresh the current rate stays when
            the size has it, else the highest. --refresh with a rate picks the fixed
            mode; '--refresh variable' picks the row the list marks variable. A mode
            that is not in 'display mode list' is refused. Asking for the mode it is already in succeeds and changes nothing.
            The reply comes after the display has changed.
            """, read: modeWords),
        Entry("volume get <display>", .getVolume, "Read a monitor's volume",
              "The volume in percent, for a monitor that shows the Volume slider in the menu."),
        Entry("volume set <display> <percent>", .setVolume, "Set a monitor's volume",
              "0 to 100, the same as the Volume slider in the menu. It goes to the monitor's own speakers over DDC.",
              read: word { $0.value = Double($1); return $0.value.map((0...100).contains) == true }),
        Entry("volume mute <display> on|off", .setMute, "Mute or unmute a monitor", """
            Mute sets the volume to 0 and remembers the level; off puts that level back.
            Asking for the state it is already in succeeds and changes nothing.
            """, read: enabledWord)
    ]
}
