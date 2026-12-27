// What decides how a display's picture looks right now: its mode, HDR switches, EDR headroom and gamma table, and every
// window that covers it or sits very high, with its owner. For a washed-out or dark display, or to see how another app
// boosts one. Run: scripts/probe.sh picture [seconds to repeat]
// uses: Crisp/Utilities/PrivateSymbol.swift Crisp/Utilities/NSScreenExtension.swift Crisp/Services/MonitorPanelManager.swift
import AppKit

@MainActor func picture() {
    for screen in NSScreen.screens {
        let id = screen.displayID
        let mode = CGDisplayCopyDisplayMode(id).map {
            "\($0.width)x\($0.height) (px \($0.pixelWidth)x\($0.pixelHeight)) @\(Int($0.refreshRate))Hz"
        }
        let panel = MonitorPanelManager.display(for: id)
        let hdr = ["hasHDRModes", "preferHDRModes"].map { "\($0)=\(panel?.value(forKey: $0) ?? "?")" }.joined(separator: " ")
        let edr = [("current", screen.maximumExtendedDynamicRangeColorComponentValue),
                   ("potential", screen.maximumPotentialExtendedDynamicRangeColorComponentValue),
                   ("reference", screen.maximumReferenceExtendedDynamicRangeColorComponentValue)]
            .map { String(format: "%@ %.3f", $0.0, $0.1) }.joined(separator: ", ")
        var red = [CGGammaValue](repeating: 0, count: 256), green = red, blue = red, count: UInt32 = 0
        // Not 0 to 1 means software dimming, an image adjustment or a leftover.
        let gamma = CGGetDisplayTransferByTable(id, 256, &red, &green, &blue, &count) == .success
            ? String(format: "second %.4f, last %.4f %.4f %.4f, highest %.4f", min(red[1], green[1], blue[1]),
                     red[255], green[255], blue[255], (red + green + blue).max() ?? 0)
            : "could not be read"
        print("\(id) \(screen.localizedName): \(mode ?? "no mode"), \(hdr)\n   EDR \(edr)\n   gamma \(gamma)")
    }
}

func windows() {
    let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    print("Windows over a display (owner, level, bounds):")
    for window in info {
        guard let b = window[kCGWindowBounds as String] as? [String: CGFloat],
              let width = b["Width"], let height = b["Height"], let x = b["X"], let y = b["Y"] else { continue }
        let level = window[kCGWindowLayer as String] as? Int ?? 0
        let covers = NSScreen.screens.contains { width * height > $0.frame.width * $0.frame.height * 0.8 }
        guard covers || level > 1000 else { continue }
        print("   \(window[kCGWindowOwnerName as String] ?? "?")  \(level)  \(Int(width))x\(Int(height)) at \(Int(x)),\(Int(y))")
    }
}

picture()
windows()
for second in 0..<(CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 0) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))
    print("--- after \(second + 1) s")
    picture()
}
