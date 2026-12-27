import CoreGraphics
import Foundation

// MARK: - BrightnessAnimator

/// Smooth brightness transitions for one display. A new animation cancels the running one. Main thread only.
final class BrightnessAnimator: @unchecked Sendable {
    private var timer: Timer?
    private var currentStep: Int = 0
    private var totalSteps: Int = 0
    private var startValue: Double = 0
    private var targetValue: Double = 0
    private var reportedTargetValue: Double = 0
    private var generation: UInt64 = 0
    private var stepHandler: ((Double, Bool) -> Void)?

    func cancel() {
        generation &+= 1
        timer?.invalidate()
        timer = nil
    }

    /// Bumped on every cancel or new animation, so read-backs from a superseded fade are ignored.
    var currentGeneration: UInt64 { generation }

    /// The value a running fade is heading for (nil when idle). A key repeat steps from this, not the mid-fade
    /// value, or a press partway through computes the same stop again (BrightnessKeyService).
    var pendingTarget: Double? { timer == nil ? nil : reportedTargetValue }

    /// Refines the target when an async read-back reveals a truer endpoint (macOS's nonlinear curve on a linear
    /// built-in fade). Ignored once the animation ended or was replaced.
    func updatePendingTarget(_ value: Double, generation expected: UInt64) {
        guard timer != nil, generation == expected else { return }
        reportedTargetValue = value
    }

    /// `handler(value, isLast)` runs once per step on main. A duration of 0 applies `to` at once.
    /// ~125 Hz unless a step costs more: NSSlider renders discretely, so the step rate is the knob's frame rate.
    func animate(
        from: Double,
        to: Double,
        reportedTarget: Double? = nil,
        duration: TimeInterval,
        interval: TimeInterval = 0.008,
        handler: @escaping (Double, Bool) -> Void
    ) {
        cancel()

        guard abs(to - from) > 0.001, duration > 0 else {
            handler(to, true)
            return
        }

        currentStep = 0
        totalSteps = max(8, Int(duration / interval))
        startValue = from
        targetValue = to
        reportedTargetValue = reportedTarget ?? to
        stepHandler = handler

        // .common mode keeps the timer firing during event tracking (menu panel
        // open, scrolling); in .default mode it stalls and the fade looks ~10fps.
        let t = Timer(timeInterval: duration / Double(totalSteps), repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            self.currentStep += 1
            let progress = Double(self.currentStep) / Double(self.totalSteps)
            let eased = 1.0 - pow(1.0 - progress, 2.0)
            let value = self.startValue + (self.targetValue - self.startValue) * eased
            let isLast = self.currentStep >= self.totalSteps
            if isLast {
                t.invalidate()
                self.timer = nil
            }
            // The last step passes the exact target, avoiding float drift.
            self.stepHandler?(isLast ? self.targetValue : value, isLast)
            if isLast { self.stepHandler = nil }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }
}

extension [CGDirectDisplayID: BrightnessAnimator] {
    /// The display's own, made at its first use.
    mutating func animator(for displayID: CGDirectDisplayID) -> BrightnessAnimator {
        if let existing = self[displayID] { return existing }
        let animator = BrightnessAnimator()
        self[displayID] = animator
        return animator
    }
}
