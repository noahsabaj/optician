import AppKit
import CoreGraphics
import Metal
import QuartzCore

/// One invisible fullscreen, click-through EDR window per display that multiplies the content beneath it
/// into the HDR headroom (CAMetalLayer, multiply filter), torn down with the screen. Renders at 5fps for as
/// long as it exists, not only on factor changes (docs/brightness-notes.md, Extra Brightness).
@MainActor
final class EDROverlayManager {
    static let shared = EDROverlayManager()

    /// Above this a factor is a boost; below it, rounding around 1.0.
    static let boostThreshold = 1.001

    @MainActor
    private final class Overlay {
        let window: NSWindow
        let layer: CAMetalLayer
        var factor = 1.0
        var timer: Timer?
        var revealed = false
        var presentsPending = 0
        var lastPresentActivity = Date()
        var renderPending = false

        init(window: NSWindow, layer: CAMetalLayer) {
            self.window = window
            self.layer = layer
        }
    }

    private var overlays: [CGDirectDisplayID: Overlay] = [:]
    private let device = MTLCreateSystemDefaultDevice()
    private lazy var commandQueue = device?.makeCommandQueue()

    private init() {
        NotificationCenter.default.onMain(NSApplication.didChangeScreenParametersNotification) { [weak self] in
            self?.screenParametersChanged()
        }
    }

    /// Once a window exists it stays at factor 1.0: reopening the EDR surface can flash the display, so crossing
    /// 100% must not churn windows (docs/brightness-notes.md). Teardown is removeOverlay.
    func setFactor(_ factor: Double, for displayID: CGDirectDisplayID) {
        let clamped = max(1.0, factor)
        if overlays[displayID] == nil, clamped > Self.boostThreshold { makeOverlay(for: displayID) }
        guard let overlay = overlays[displayID], abs(overlay.factor - clamped) > 0.005 else { return }
        overlay.factor = clamped
        render(for: displayID)
    }

    func removeOverlay(for displayID: CGDirectDisplayID) {
        guard let overlay = overlays.removeValue(forKey: displayID) else { return }
        overlay.timer?.invalidate()
        overlay.window.close()
    }

    func removeAll() {
        for id in Array(overlays.keys) { removeOverlay(for: id) }
    }

    /// Metal drawables can be lost across sleep.
    func rerenderAll() {
        for displayID in Array(overlays.keys) { render(for: displayID) }
    }

    private func makeOverlay(for displayID: CGDirectDisplayID) {
        guard let screen = NSScreen.screen(for: displayID), let device else { return }

        let window = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        // Shielding level keeps WindowServer's idle-promotion (which drops the compositingFilter) from mattering
        // (docs/brightness-notes.md, Extra Brightness).
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        window.ignoresMouseEvents = true
        window.collectionBehavior = [
            .stationary, .canJoinAllSpaces, .ignoresCycle,
            .canJoinAllApplications, .fullScreenAuxiliary
        ]
        window.hasShadow = false
        window.alphaValue = 0

        let metalLayer = CAMetalLayer()
        metalLayer.device = device
        metalLayer.pixelFormat = .rgba16Float
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        metalLayer.wantsExtendedDynamicRangeContent = true
        metalLayer.isOpaque = false
        metalLayer.frame = CGRect(origin: .zero, size: screen.frame.size)
        metalLayer.drawableSize = CGSize(width: 1, height: 1)
        metalLayer.compositingFilter = "multiply"

        let host = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        host.wantsLayer = true
        host.layer = metalLayer
        window.contentView = host
        window.orderFrontRegardless()

        let overlay = Overlay(window: window, layer: metalLayer)
        overlays[displayID] = overlay

        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.render(for: displayID) }
        }
        RunLoop.main.add(timer, forMode: .common)
        overlay.timer = timer

        // Anti-flash fallback: reveal after a beat in case the first frame's completion handler is slow.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.revealWindow(for: displayID)
        }
    }

    private func align(_ overlay: Overlay, to screen: NSScreen) {
        // Both: AppKit can move the window by itself, and then the layer alone is off.
        guard overlay.window.frame != screen.frame || overlay.layer.frame.size != screen.frame.size else { return }
        overlay.window.setFrame(screen.frame, display: true)
        overlay.layer.frame = CGRect(origin: .zero, size: screen.frame.size)
    }

    private func render(for displayID: CGDirectDisplayID) {
        guard let overlay = overlays[displayID] else { return }
        // Self-heal: a reconfiguration mid-transition can park the overlay over a neighboring display
        // (docs/brightness-notes.md). Re-align on every tick.
        if let screen = NSScreen.screen(for: displayID) { align(overlay, to: screen) }
        // At most two presents outstanding, so nextDrawable() never blocks main (docs/brightness-notes.md). The
        // counter resets after 1s of silence (display asleep mid-flight) so the keep-alive never stalls.
        if overlay.presentsPending >= 2 {
            if Date().timeIntervalSince(overlay.lastPresentActivity) < 1.0 {
                overlay.renderPending = true
                return
            }
            overlay.presentsPending = 0
            overlay.lastPresentActivity = Date()
        }
        guard let commandQueue,
              let drawable = overlay.layer.nextDrawable() else { return }
        overlay.presentsPending += 1
        overlay.renderPending = false
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let f = overlay.factor
        pass.colorAttachments[0].clearColor = MTLClearColor(red: f, green: f, blue: f, alpha: 1.0)
        guard let cmd = commandQueue.makeCommandBuffer(),
              let encoder = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        drawable.addPresentedHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, let done = self.overlays[displayID] else { return }
                done.presentsPending = max(0, done.presentsPending - 1)
                done.lastPresentActivity = Date()
                if done.renderPending { self.render(for: displayID) }
            }
        }
        cmd.present(drawable)
        if !overlay.revealed {
            cmd.addCompletedHandler { [weak self] _ in
                DispatchQueue.main.async {
                    self?.revealWindow(for: displayID)
                }
            }
        }
        cmd.commit()
    }

    /// Visible once the first frame landed (or the fallback fires), so the raw EDR clear color never shows before the filter composites.
    private func revealWindow(for displayID: CGDirectDisplayID) {
        guard let overlay = overlays[displayID], !overlay.revealed else { return }
        overlay.revealed = true
        overlay.window.alphaValue = 1
    }

    private func screenParametersChanged() {
        for (displayID, overlay) in overlays {
            if let screen = NSScreen.screen(for: displayID) {
                align(overlay, to: screen)
            } else {
                removeOverlay(for: displayID)
            }
        }
    }
}
