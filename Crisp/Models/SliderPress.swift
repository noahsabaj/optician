import Foundation

/// Tells a click on a slider from a drag. A click changes the value once, and the level then fades there; a drag
/// changes it in a stream, and each change is written live. So the first change of a press waits.
struct SliderPress {
    /// How long the thumb waits for a fade that never seems to land.
    static let glideLimit: Duration = .milliseconds(600)

    private(set) var isDragging = false
    /// After a click, while the level fades to where the thumb already is.
    private(set) var isGliding = false
    private var isDrag = false
    private var hasChanged = false

    mutating func began() {
        isDragging = true
        isDrag = false
        hasChanged = false
    }

    /// Whether this change is written now.
    mutating func changed() -> Bool {
        guard isDragging else { return false }
        if hasChanged { isDrag = true }
        hasChanged = true
        return isDrag
    }

    /// True for a click, whose fade starts now.
    mutating func ended() -> Bool {
        isDragging = false
        if !isDrag { isGliding = true }
        return !isDrag
    }

    mutating func glideEnded() { isGliding = false }

    /// Whether the thumb, now at `thumb`, moves to a level that changed by itself.
    mutating func follows(_ level: Double, thumb: Double) -> Bool {
        if isGliding {
            if abs(level - thumb) < 0.75 { isGliding = false }
            return false
        }
        return !isDragging
    }
}
