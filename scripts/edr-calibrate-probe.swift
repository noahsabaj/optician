// Finds the highest Extra Brightness factor the built-in panel shows clean, through the app's own overlay:
//   scripts/probe.sh edr-calibrate
// One BEEP per step, 4 s each; note the beep after which it gets no brighter or whites clip. DOUBLE beep: done.
// uses: Crisp/Utilities/NSScreenExtension.swift Crisp/Utilities/NSWindowExtension.swift
// uses: Crisp/Utilities/MainActorObserver.swift Crisp/Services/EDROverlayManager.swift
import AppKit

let steps: [Double] = [1.6, 2.0, 2.4, 2.8, 3.2, 3.6, 4.0]
let stepSeconds = 4

@MainActor func edr(of id: CGDirectDisplayID) -> Double {
    Double(NSScreen.screen(for: id)?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
}

guard let id = NSScreen.screens.first(where: { CGDisplayIsBuiltin($0.displayID) != 0 })?.displayID else {
    print("no built-in screen found"); exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    print("Before overlay: currentEDR=\(edr(of: id))")
    print("\(steps.count) beeps, \(stepSeconds) s apart. Note the beep number where it stops getting brighter or whites clip.")
    for (index, factor) in steps.enumerated() {
        NSSound.beep()
        EDROverlayManager.shared.setFactor(factor, for: id)
        print("BEEP \(index + 1): factor \(factor)")
        // If currentEDR sinks below the factor (the panel's own limiter), that step is not honest.
        for _ in 0..<stepSeconds {
            try? await Task.sleep(for: .seconds(1))
            print("  currentEDR=\(edr(of: id))")
        }
    }
    NSSound.beep()
    try? await Task.sleep(for: .milliseconds(250))
    NSSound.beep()
    EDROverlayManager.shared.removeAll()
    print("Done. Report the beep number where brightness plateaued or whites clipped.")
    exit(0)
}
app.run()
