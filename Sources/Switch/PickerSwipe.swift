import Foundation

/// One step per 55 points of deliberate horizontal travel. The panel ignores
/// momentum, so lifting your fingers stops the selection immediately.
struct PickerSwipe {
    private var distance: CGFloat = 0

    mutating func steps(x: CGFloat, y: CGFloat, began: Bool, ended: Bool, momentum: Bool) -> Int {
        if began || ended || momentum { distance = 0 }
        guard !ended, !momentum, abs(x) > abs(y) else { return 0 }
        if distance.sign != x.sign { distance = 0 }
        distance += x
        let steps = Int(distance / 55)
        distance -= CGFloat(steps) * 55
        return min(3, max(-3, steps))
    }
}
