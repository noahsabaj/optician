import AppKit

extension CATransaction {
    /// Layer changes that show at once: outside a view's own layer each one would animate for 0.25 s.
    static func withoutActions(_ changes: () -> Void) {
        begin()
        setDisableActions(true)
        changes()
        commit()
    }
}

extension NSAnimationContext {
    static func animate(_ duration: TimeInterval, _ curve: CAMediaTimingFunction, _ changes: () -> Void,
                        completion: (@Sendable () -> Void)? = nil) {
        runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = curve
            changes()
        }, completionHandler: completion)
    }
}
