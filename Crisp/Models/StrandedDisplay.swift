import CoreGraphics
import Foundation

/// A display that a soft reconnect turned off. Saved until the display is seen lit again, so that a crash in between
/// can't leave it dark.
///
/// macOS has no UUID for a display that is off, and an ID belongs to a port rather than to a monitor: a closed
/// built-in and every empty port are listed as off too, turning on an empty one can leave a screen with nothing behind
/// it (#91), and at another desk another monitor has the same ID. So what is plugged in decides, and the ID alone only
/// where that can't be read. See docs/display-notes.md (softReconnect).
struct StrandedDisplay: Codable, Equatable {
    let uuid: String
    /// nil in a list saved before 0.2.3.
    var displayID: CGDirectDisplayID?
    /// What its port showed while it was lit; nil for a display on none (DisplayLink). Then the port says nothing later
    /// either.
    var monitor: DDCServiceMatcher.Identity?

    /// `saved`: this list as JSON, or, from before 0.2.3, only the UUIDs.
    static func list(from saved: Any?) -> [StrandedDisplay] {
        if let json = saved as? Data { return (try? JSONDecoder().decode([Self].self, from: json)) ?? [] }
        return (saved as? [String] ?? []).map { Self(uuid: $0) }
    }

    /// A display the window server lists, lit or not.
    struct Listed {
        let id: CGDirectDisplayID
        let uuid: String?
        let isOnline: Bool
    }

    /// A display that is off on purpose, with the last ID known of it.
    typealias Held = (uuid: String, id: CGDirectDisplayID?)

    enum Port: Equatable {
        case unreadable, empty
        case monitor(DDCServiceMatcher.Identity)

        var monitor: DDCServiceMatcher.Identity? {
            if case .monitor(let monitor) = self { monitor } else { nil }
        }
    }

    // MARK: - One display

    enum Step: Equatable {
        /// It is lit again, or the user wants it off: nothing is left to do.
        case forget
        /// It is unplugged, or the ID is another display's by now.
        case wait
        case turnOn(CGDirectDisplayID)
    }

    /// `blinking`: the soft reconnects at work now.
    func step(
        listed: [Listed], disconnected: [Held], blinking: [Held], port: (CGDirectDisplayID) -> Port
    ) -> Step {
        if blinking.contains(where: { $0.uuid == uuid }) { return .wait }
        if disconnected.contains(where: { $0.uuid == uuid }) { return .forget }
        let lit = listed.filter(\.isOnline)
        if lit.contains(where: { $0.uuid == uuid }) { return .forget }
        guard let id = listed.first(where: { $0.uuid == uuid })?.id ?? displayID else { return .forget }
        if lit.contains(where: { $0.id == id }) { return .wait }
        let now = port(id)
        if isUnplugged(now) { return .wait }
        if let monitor, let there = now.monitor {
            guard there == monitor else { return .wait }
            // Without a serial number it can be another one of the same model, so the ID has a say too.
            if there.serial != 0 { return .turnOn(id) }
        }
        return (disconnected + blinking).contains { $0.id == id } ? .wait : .turnOn(id)
    }

    func isUnplugged(_ port: Port) -> Bool { monitor != nil && port == .empty }

    // MARK: - All of them

    struct Target: Equatable {
        let uuid: String
        let id: CGDirectDisplayID
    }

    /// An enable that brings nothing back can cause the very change that asks again.
    static let tryLimit = 3

    /// The next display to turn on, the one with the fewest `tries` so far, and those with nothing left to do.
    static func next(
        in marked: [StrandedDisplay], tries: [String: Int], listed: [Listed], disconnected: [Held], blinking: Set<String>,
        port: (CGDirectDisplayID) -> Port
    ) -> (turnOn: Target?, forget: [String]) {
        let atWork = marked.filter { blinking.contains($0.uuid) }.map { (uuid: $0.uuid, id: $0.displayID) }
        var due: [Target] = []
        var forget: [String] = []
        for display in marked {
            switch display.step(listed: listed, disconnected: disconnected, blinking: atWork, port: port) {
            case .forget: forget.append(display.uuid)
            case .turnOn(let id): due.append(Target(uuid: display.uuid, id: id))
            case .wait: break
            }
        }
        let count = { (target: Target) in tries[target.uuid, default: 0] }
        return (due.filter { count($0) < tryLimit }.min { count($0) < count($1) }, forget)
    }
}
