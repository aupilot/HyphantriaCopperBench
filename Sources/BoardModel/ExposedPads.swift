import Foundation

public extension Pad {
    /// Marks a part's exposed (thermal) pad when the source does not: a large SMD pad at the middle of a part with
    /// at least five pads. `pads` are one part's pads; nothing changes when one is already marked.
    static func markingExposed(_ pads: [Pad]) -> [Pad] {
        let smd = pads.indices.filter { pads[$0].kind == .smd && !pads[$0].shapes.isEmpty }
        guard pads.filter({ $0.kind != .mechanical }).count >= 5, smd.count >= 5, !smd.contains(where: { pads[$0].exposed }) else { return pads }
        func area(_ i: Int) -> Double { pads[i].shapes[0].shape.area }
        let areas = smd.map(area).sorted()
        guard let big = smd.max(by: { area($0) < area($1) }), area(big) >= 4 * areas[areas.count / 2] else { return pads }
        let xs = pads.map { Double($0.position.x) }, ys = pads.map { Double($0.position.y) }
        let centre = ((xs.min()! + xs.max()!) / 2, (ys.min()! + ys.max()!) / 2)
        let span = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
        guard hypot(Double(pads[big].position.x) - centre.0, Double(pads[big].position.y) - centre.1) <= 0.1 * span else { return pads }
        var result = pads
        result[big].exposed = true
        return result
    }
}

public extension Shape {
    /// The area of the core grown by the radius, nm². A two-point core's perimeter runs there and back.
    var area: Double {
        let r = Double(radius)
        func length(_ a: Point, _ b: Point) -> Double {
            let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
            return (dx * dx + dy * dy).squareRoot()
        }
        switch core.count {
        case 0: return 0
        case 1: return Double.pi * r * r
        case 2: return 2 * r * length(core[0], core[1]) + Double.pi * r * r
        default:
            var perimeter = 0.0
            for i in core.indices { perimeter += length(core[i], core[(i + 1) % core.count]) }
            return abs(Geometry.signedArea(core)) + perimeter * r + Double.pi * r * r
        }
    }
}
