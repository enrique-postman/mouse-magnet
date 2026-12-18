/// Turns successive `divertedButtonsEvent` CID lists into press/release edges.
public struct ButtonStateTracker: Sendable {
    public enum Edge: Equatable, Sendable {
        case pressed(UInt16)
        case released(UInt16)

        public var cid: UInt16 {
            switch self {
            case .pressed(let cid), .released(let cid): return cid
            }
        }
    }

    /// Currently pressed CIDs, in the order the device reported them.
    public private(set) var pressed: [UInt16] = []

    public init() {}

    /// Feeds the CID list from one event. Releases come before presses. A repeat
    /// of the current state yields no edges.
    public mutating func update(_ cids: [UInt16]) -> [Edge] {
        var now: [UInt16] = []
        for cid in cids where cid != 0 && !now.contains(cid) {
            now.append(cid)
        }
        let released = pressed.filter { !now.contains($0) }.map(Edge.released)
        let newlyPressed = now.filter { !pressed.contains($0) }.map(Edge.pressed)
        pressed = now
        return released + newlyPressed
    }

    /// Forgets all pressed controls (e.g. the device disconnected) and returns
    /// the releases that implies.
    public mutating func reset() -> [Edge] {
        let edges = pressed.map(Edge.released)
        pressed = []
        return edges
    }
}
