// Phantom display probe: what the system knows about a display whose cable is
// gone while CoreGraphics still lists it (issue #112). Run: scripts/probe.sh phantom [ms between samples]
// Samples every 200 ms and prints a line whenever anything changes, plus a "." every
// 2 s so a gap in the output means the sampler was frozen, not that nothing happened.
// Per line: the CG online list with vendor/model, A for active, B for built-in, and
// COUNTED (those the app takes for a real screen); the framebuffer
// nodes' attached product id and height; the Thunderbolt switch count; and every
// IOAccessoryManager display transport node (dp: DisplayPort alt mode, tb: Thunderbolt)
// with its port, HPD state, sink count and driver status. Start it, do the undock or
// cable pull, wait for the screens to come back, then Ctrl-C and attach the output.
// uses: Crisp/Models/ScreenCount.swift Crisp/Utilities/IORegistry.swift
import CoreGraphics
import Foundation
import IOKit
let fmt = DateFormatter(); fmt.dateFormat = "HH:mm:ss.SSS"
func cgState() -> String {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16); var n: UInt32 = 0
    CGGetOnlineDisplayList(16, &ids, &n)
    var active = 0, counted = 0, parts: [String] = []
    for d in ids.prefix(Int(n)) {
        let a = CGDisplayIsActive(d) == 1
        let v = CGDisplayVendorNumber(d), m = CGDisplayModelNumber(d)
        if a { active += 1 }; if a && ScreenCount.hasPanel(vendor: v, model: m) { counted += 1 }
        parts.append("\(d)[\(String(v, radix: 16))/\(String(m, radix: 16)) \(a ? "A" : "-")\(CGDisplayIsBuiltin(d) == 1 ? "B" : "")]")
    }
    return "online=\(n) active=\(active) COUNTED=\(counted) | " + parts.joined(separator: " ")
}
func fbState() -> String {
    var parts: [String] = []
    IORegistry.forEach(ofClass: "IOMobileFramebuffer") { s in
        let name = IORegistry.path(of: s)?.split(separator: "/").last.map(String.init) ?? "?"
        let product = IORegistry.property("DisplayAttributes", of: s, as: [String: Any].self)?["ProductAttributes"] as? [String: Any]
        let pid = (product?["ProductID"] as? Int).map { "pid=\(String($0 & 0xFFFF, radix: 16))" } ?? "empty"
        parts.append("\(name):\(pid),h=\(IORegistry.property("DisplayHeight", of: s) ?? 0)")
    }
    return "fb " + parts.sorted().joined(separator: " ")
}
func tbState() -> String {
    var n = 0
    IORegistry.forEach(ofClass: "IOThunderboltSwitch") { _ in n += 1 }
    return "tbSwitches=\(n)"
}
func portState() -> String {
    var parts: [String] = []
    for (tag, cls) in [("dp", "IOPortTransportStateDisplayPort"), ("tb", "IOPortTransportStateCIO")] {
        IORegistry.forEach(ofClass: cls) { s in
            func prop(_ key: String) -> String { IORegistry.property(key, of: s, as: AnyObject.self).map { "\($0)" } ?? "?" }
            parts.append("\(tag):\(prop("ParentPortTypeDescription"))\(prop("ParentPortNumber")) hpd=\(prop("HPD_StateDescription"))"
                + " sink=\(prop("SinkCount")) drv=\(prop("DriverStatusDescription"))")
        }
    }
    return "ports[" + parts.sorted().joined(separator: "; ") + "]"
}

let pause = CommandLine.arguments.dropFirst().first.flatMap(UInt32.init) ?? 200
var last = ""; var beat = Date()
while true {
    let s = cgState() + " || " + fbState() + " || " + tbState() + " || " + portState()
    let now = Date()
    if s != last { print("\(fmt.string(from: now)) * \(s)"); last = s; beat = now; fflush(stdout) }
    else if now.timeIntervalSince(beat) >= 2 { print("\(fmt.string(from: now)) ."); beat = now; fflush(stdout) }
    usleep(pause * 1000)
}
