import AppKit
import SwiftUI

/// What the system draws where macOS 27 changed it. Crisp follows the look of the release it
/// runs on: anything fitted against macOS 26 stays there, and the newer fit applies from 27.
enum SystemLook {
    static let isMacOS27OrLater = isAtLeast(27, 0)
    /// 27.2 redrew the brightness and volume HUD (one glyph, a segmented bar).
    static let isMacOS27Point2OrLater = isAtLeast(27, 2)
    /// The brightness and volume sliders' size, as Control Center's (docs/ui-notes.md, control size by OS).
    static let sliderSize: ControlSize = isMacOS27OrLater ? .regular : .small

    private static func isAtLeast(_ major: Int, _ minor: Int) -> Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: major, minorVersion: minor, patchVersion: 0))
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension Notification.Name {
    /// Distributed: the system switched between light and dark.
    static let systemThemeChanged = Notification.Name("AppleInterfaceThemeChangedNotification")
}
