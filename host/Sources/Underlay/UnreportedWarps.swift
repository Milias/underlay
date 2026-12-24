import CoreGraphics

/// macOS reports a warp of its cursor in the delta of a later mouse event,
/// after any that were already on their way. Linux would take it as motion.
struct UnreportedWarps {
    private static let remembered = 8
    private var warps: [CGVector] = []

    mutating func add(_ warp: CGVector) {
        guard warp != .zero else { return }
        warps = (warps + [warp]).suffix(Self.remembered)
    }

    /// The hand's part of an event's motion: what is left without the run of
    /// warps that explains the most of it. macOS reports warps in order, so
    /// those before the run are not coming any more.
    mutating func removed(from motion: CGVector) -> CGVector {
        var hand = motion
        var reported = 0
        for first in warps.indices {
            var rest = motion
            for last in first..<warps.endIndex {
                rest.dx -= warps[last].dx
                rest.dy -= warps[last].dy
                if hypot(rest.dx, rest.dy) < hypot(hand.dx, hand.dy) {
                    hand = rest
                    reported = last + 1
                }
            }
        }
        warps.removeFirst(reported)
        return hand
    }
}
