import Foundation

/// The one aggregation rule for objects, categories and the board: a weighted power mean
/// with p < 0, so one weak part pulls the total down in proportion to its weight.
public enum Aggregate {
    /// M = (Σ wᵢ·max(xᵢ, floor)^p / Σ wᵢ)^(1/p). Nil when no item has positive weight.
    public static func powerMean(_ items: [(score: Double, weight: Double)], p: Double, floor: Double) -> Double? {
        let used = items.filter { $0.weight > 0 }
        let total = used.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        if p == -0.5 {
            // x^-0.5 and s^-2 through sqrt and multiplication, which IEEE 754 rounds the same
            // on every platform; pow() may differ in the last bit between C libraries.
            let s = used.reduce(0) { $0 + $1.weight / max($1.score, floor).squareRoot() } / total
            return 1 / (s * s)
        }
        let s = used.reduce(0) { $0 + $1.weight * pow(max($1.score, floor), p) } / total
        return pow(s, 1 / p)
    }

    /// How much the mean rises when item `index` scores 10 instead.
    public static func gain(_ items: [(score: Double, weight: Double)], at index: Int, p: Double, floor: Double) -> Double {
        guard let base = powerMean(items, p: p, floor: floor) else { return 0 }
        var fixed = items
        fixed[index].score = 10
        return max(0, (powerMean(fixed, p: p, floor: floor) ?? base) - base)
    }
}
