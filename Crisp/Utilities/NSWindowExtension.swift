import AppKit

extension NSWindow {
    /// Only what the content draws shows, without a WindowServer shadow, and a close leaves the window alive.
    func makeSeeThrough() {
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
    }
}
