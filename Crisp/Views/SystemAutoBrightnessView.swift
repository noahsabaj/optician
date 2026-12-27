import SwiftUI
import CoreGraphics

// macOS "Automatically adjust brightness" through the DisplayServices private framework (same dlopen as
// BrightnessService).
private let _DSAmbientEnabled = privateSymbol(PrivateFramework.displayServices, "DisplayServicesAmbientLightCompensationEnabled",
    as: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<UInt8>) -> Int32).self)
private let _DSAmbientSet = privateSymbol(PrivateFramework.displayServices, "DisplayServicesEnableAmbientLightCompensation",
    as: (@convention(c) (CGDirectDisplayID, UInt8) -> Int32).self)

enum SystemAutoBrightness {
    /// Nil where the OS has no ambient-light setting: it answers for the built-in and for panels with a sensor
    /// like the Studio Display, and gives an error on other externals.
    static func isEnabled(_ id: CGDirectDisplayID) -> Bool? {
        var on: UInt8 = 0
        guard _DSAmbientEnabled?(id, &on) == 0 else { return nil }
        return on != 0
    }
    static func setEnabled(_ id: CGDirectDisplayID, _ on: Bool) {
        _ = _DSAmbientSet?(id, on ? 1 : 0)
    }
}

/// Toggle for macOS "Automatically adjust brightness" in Advanced Settings, under its display as in System
/// Settings. Absent on sensor-less externals.
struct SystemAutoBrightnessView: View {
    let display: DisplayInfo
    @State private var isOn = false

    // Read the live value on appear and when Crisp comes to the front: the user can flip it in System
    // Settings.
    private func sync() { isOn = SystemAutoBrightness.isEnabled(display.displayID) == true }

    var body: some View {
        if SystemAutoBrightness.isEnabled(display.displayID) != nil {
            // Custom binding so a programmatic sync() only moves the switch; the setter writes to the OS on
            // user interaction only.
            Toggle("Automatically adjust brightness", isOn: Binding(
                get: { isOn },
                set: { newValue in
                    isOn = newValue
                    SystemAutoBrightness.setEnabled(display.displayID, newValue)
                }))
            .onAppear { sync() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in sync() }
        }
    }
}
