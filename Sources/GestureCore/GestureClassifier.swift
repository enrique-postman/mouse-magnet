/// Hold-and-swipe gestures on the gesture button.
public enum Gesture: String, CaseIterable, Sendable {
    case tap, up, down, left, right
}

/// Accumulates rawXY deltas while the button is held and classifies on release.
///
/// Screen coordinates: negative dy is up, negative dx is left.
public struct GestureClassifier: Sendable {
    public var threshold: Int
    public private(set) var dx = 0
    public private(set) var dy = 0
    public private(set) var isTracking = false

    public init(threshold: Int = 50) {
        self.threshold = threshold
    }

    public mutating func begin() {
        dx = 0
        dy = 0
        isTracking = true
    }

    public mutating func add(dx: Int16, dy: Int16) {
        guard isTracking else { return }
        self.dx += Int(dx)
        self.dy += Int(dy)
    }

    public mutating func end() -> Gesture {
        isTracking = false
        return Self.classify(dx: dx, dy: dy, threshold: threshold)
    }

    public mutating func cancel() {
        isTracking = false
        dx = 0
        dy = 0
    }

    /// Below the threshold (|dx| + |dy|) it's a tap; otherwise the dominant axis
    /// wins. An exact diagonal counts as vertical.
    public static func classify(dx: Int, dy: Int, threshold: Int) -> Gesture {
        if abs(dx) + abs(dy) < threshold { return .tap }
        if abs(dx) > abs(dy) { return dx < 0 ? .left : .right }
        return dy < 0 ? .up : .down
    }
}
