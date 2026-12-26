import AppKit
import XCTest

@MainActor
final class KeepPicturePromptTests: XCTestCase {
    /// With the hosting view as its content view, this window grew until AppKit ended the app (see its init). That
    /// takes a running SwiftUI app, so this checks the setup that prevents it.
    func testTheHostingViewIsNotTheContentView() throws {
        _ = NSApplication.shared
        for chart in [false, true] {
            let panel = KeepPicturePanel(displayID: CGMainDisplayID(), chart: chart) { _ in }
            let content = try XCTUnwrap(panel.contentView)
            XCTAssertTrue(type(of: content) == NSView.self)
            XCTAssertEqual(content.subviews.first?.frame.size, panel.frame.size)
            XCTAssertGreaterThan(panel.frame.height, chart ? 200 : 100)
        }
    }
}
