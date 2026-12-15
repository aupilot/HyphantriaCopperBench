import Foundation

extension PCBPoint {
    public static func meters(_ x: Double, _ y: Double) -> Self { .init(x: .init(siValue: x), y: .init(siValue: y)) }
    func distance(to other: Self) -> Double { hypot(x.siValue - other.x.siValue, y.siValue - other.y.siValue) }
    func near(_ other: Self) -> Bool { distance(to: other) < 1e-10 }
}
