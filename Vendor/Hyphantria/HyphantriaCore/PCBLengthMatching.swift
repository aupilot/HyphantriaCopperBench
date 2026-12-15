import Foundation


public struct PCBLengthPattern: Codable, Hashable, Sendable {
    public enum Style: String, CaseIterable, Codable, Sendable {
        case accordion, trombone
    }
    public var basePoints: [PCBPoint]
    public var segmentIndex: Int
    public var style: Style
    public var amplitude: Length
    public var pitch: Length
    public var side: Int
    public var requestedAddition: Length
    public var coupledTrackID: TrackID?
    /// Optional fractions of the original straight segment. Nil uses its full span.
    public var startFraction: Double?
    public var endFraction: Double?
    public var regionStart: PCBPoint { regionPoint(startFraction ?? 0) }
    public var regionEnd: PCBPoint { regionPoint(endFraction ?? 1) }
    private func regionPoint(_ fraction: Double) -> PCBPoint {
        let a = basePoints[segmentIndex], b = basePoints[segmentIndex + 1]
        if fraction == 0 { return a }
        if fraction == 1 { return b }
        return .meters(a.x.siValue + (b.x.siValue - a.x.siValue) * fraction,
                       a.y.siValue + (b.y.siValue - a.y.siValue) * fraction)
    }
    /// Earlier patterns remain editable when a group pattern is added after member matching.
    public var precedingPatterns: [PCBLengthPattern]?
}
public enum PCBLengthMatching {
    public struct Geometry: Sendable {
        public var points: [PCBPoint]
        public var height: Double
        public var pitch: Double
        public var folds: Int
    }

    public static func points(for pattern: PCBLengthPattern) throws -> [PCBPoint] {
        try geometry(for: pattern).points
    }

    /// Dimensions of the generated pattern, rather than its requested envelope.
    public static func geometry(for pattern: PCBLengthPattern) throws -> Geometry {
        guard pattern.segmentIndex >= 0, pattern.segmentIndex + 1 < pattern.basePoints.count,
              pattern.basePoints.allSatisfy(\.isFinite), pattern.amplitude.siValue.isFinite, pattern.amplitude.siValue > 0, pattern.amplitude.siValue <= 10,
              pattern.pitch.siValue.isFinite, pattern.pitch.siValue > 0, pattern.pitch.siValue <= 10,
              pattern.requestedAddition.siValue.isFinite, pattern.requestedAddition.siValue >= 0,
              (pattern.startFraction ?? 0).isFinite, (pattern.endFraction ?? 1).isFinite,
              (pattern.startFraction ?? 0) >= 0, (pattern.endFraction ?? 1) <= 1,
              (pattern.startFraction ?? 0) < (pattern.endFraction ?? 1),
              pattern.side == -1 || pattern.side == 1 else { throw EngineeringIntentError("Invalid length pattern dimensions.") }
        let index = pattern.segmentIndex, a = pattern.regionStart, b = pattern.regionEnd
        let length = a.distance(to: b)
        guard length.isFinite, length > 1e-10 else { throw EngineeringIntentError("Choose a nonzero straight segment.") }
        let ux = (b.x.siValue - a.x.siValue) / length, uy = (b.y.siValue - a.y.siValue) / length
        func point(_ x: Double, _ y: Double) -> PCBPoint { .meters(a.x.siValue + x * ux - y * uy * Double(pattern.side), a.y.siValue + x * uy + y * ux * Double(pattern.side)) }
        // Straight entries preserve the pair's offset at its fixed anchors.
        let lead = min(pattern.pitch.siValue / 4, length / 8)
        let usable = length - 2 * lead
        let count = pattern.style == .trombone ? 1 : min(100, max(1, Int(min(100, floor(usable / pattern.pitch.siValue)))))
        let pitch = usable / Double(count)
        func lobe(_ x: Double, _ amplitude: Double) -> [PCBPoint] {
            let bevel = min(pitch / 8, amplitude / 3)
            // Half-height crossings are half a pitch apart. This makes the
            // raised and baseline flats equal while retaining 45° corners.
            let span = pattern.style == .accordion ? pitch / 2 + 2 * bevel : pitch * 0.75
            // Every turn is 45°. Equal positive/negative turns keep the
            // parallel member's added length equal, including miter offsets.
            return [point(x, 0), point(x + bevel, bevel), point(x + bevel, amplitude - bevel),
                    point(x + 2 * bevel, amplitude), point(x + span - 2 * bevel, amplitude),
                    point(x + span - bevel, amplitude - bevel), point(x + span - bevel, bevel),
                    point(x + span, 0), point(x + pitch, 0)].removingRepeatedPoints()
        }
        func added(_ amplitude: Double) -> Double {
            let points = lobe(0, amplitude)
            return Double(count) * (zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) } - pitch)
        }
        var low = 0.0, high = pattern.amplitude.siValue
        for _ in 0..<45 {
            let mid = (low + high) / 2
            if added(mid) < pattern.requestedAddition.siValue { low = mid } else { high = mid }
        }
        let amplitude = min(pattern.amplitude.siValue, (low + high) / 2)
        var replacement: [PCBPoint] = [pattern.basePoints[index], a, point(lead, 0)]
        for i in 0..<count { replacement += lobe(lead + Double(i) * pitch, amplitude) }
        replacement.append(b)
        replacement.append(pattern.basePoints[index + 1])
        return Geometry(points: (Array(pattern.basePoints.prefix(index)) + replacement + Array(pattern.basePoints.dropFirst(index + 2))).removingRepeatedPoints(),
                        height: amplitude, pitch: pitch, folds: pattern.requestedAddition.siValue > 1e-10 ? count : 0)
    }


}
