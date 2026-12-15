import BoardModel
import Foundation

/// A point in KiCad's file units: millimetres, y down.
struct MM: Equatable {
    var x: Double
    var y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    init(_ p: (x: Double, y: Double)) { self.x = p.x; self.y = p.y }
    static func + (a: MM, b: MM) -> MM { MM(a.x + b.x, a.y + b.y) }
    static func - (a: MM, b: MM) -> MM { MM(a.x - b.x, a.y - b.y) }
    var nm: Point { Point(BoardModel.nm(mm: x), BoardModel.nm(mm: y)) }

    /// Rotated by a KiCad angle: degrees, counter-clockwise on screen, with y down.
    func rotated(_ degrees: Double) -> MM {
        guard degrees != 0 else { return self }
        let a = degrees * .pi / 180, c = cos(a), s = sin(a)
        return MM(x * c + y * s, -x * s + y * c)
    }
}

enum KiCadGeometry {
    /// The largest distance a chord may stray from its arc, mm: KiCad's default `max_error`.
    static let maxError = 0.005

    /// An arc through three points, as points from `start` to `end`.
    static func arc(_ start: MM, _ mid: MM, _ end: MM) -> [MM] {
        let ax = start.x, ay = start.y, bx = mid.x, by = mid.y, cx = end.x, cy = end.y
        let d = 2 * (ax * (by - cy) + bx * (cy - ay) + cx * (ay - by))
        guard abs(d) > 1e-12 else { return [start, end] }
        let a2 = ax * ax + ay * ay, b2 = bx * bx + by * by, c2 = cx * cx + cy * cy
        let centre = MM((a2 * (by - cy) + b2 * (cy - ay) + c2 * (ay - by)) / d, (a2 * (cx - bx) + b2 * (ax - cx) + c2 * (bx - ax)) / d)
        let r = hypot(ax - centre.x, ay - centre.y)
        func angle(_ p: MM) -> Double { atan2(p.y - centre.y, p.x - centre.x) }
        func positive(_ a: Double) -> Double { let m = a.truncatingRemainder(dividingBy: 2 * .pi); return m < 0 ? m + 2 * .pi : m }
        let a0 = angle(start), sweepToEnd = positive(angle(end) - a0), sweepToMid = positive(angle(mid) - a0)
        let sweep = sweepToMid < sweepToEnd ? sweepToEnd : sweepToEnd - 2 * .pi
        let n = segments(radius: r, sweep: abs(sweep))
        var points = [start]
        for i in 1..<n {
            let a = a0 + sweep * Double(i) / Double(n)
            points.append(MM(centre.x + r * cos(a), centre.y + r * sin(a)))
        }
        points.append(end)
        return points
    }

    /// A full circle as a closed ring (first point not repeated).
    static func circle(_ centre: MM, _ r: Double) -> [MM] {
        let n = max(16, segments(radius: r, sweep: 2 * .pi))
        return (0..<n).map { i in
            let a = 2 * .pi * Double(i) / Double(n)
            return MM(centre.x + r * cos(a), centre.y + r * sin(a))
        }
    }

    static func segments(radius r: Double, sweep: Double) -> Int {
        guard r > maxError else { return 1 }
        let step = 2 * acos(1 - maxError / r)
        return min(360, max(1, Int((sweep / step).rounded(.up))))
    }

    /// Twice the signed area of a ring, nm².
    static func signedArea(_ ring: [Point]) -> Double {
        var sum = 0.0
        for i in ring.indices {
            let a = ring[i], b = ring[(i + 1) % ring.count]
            sum += Double(a.x) * Double(b.y) - Double(b.x) * Double(a.y)
        }
        return sum
    }

    static func contains(_ ring: [Point], _ p: Point) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in ring.indices {
            let a = ring[i], b = ring[j]
            if (a.y > p.y) != (b.y > p.y) {
                let x = Double(b.x - a.x) * Double(p.y - a.y) / Double(b.y - a.y) + Double(a.x)
                if Double(p.x) < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// KiCad saves a filled zone as "fractured" outlines: each hole is joined to the outer ring by a cut that runs
    /// there and back over the same points. Splits such a ring into its outer ring(s) and holes. A ring that
    /// touches itself where nothing is cut becomes two outer rings, which is the same copper.
    static func unfracture(_ ring: [Point]) -> [Region] {
        var current: [Point] = []
        var position: [Point: Int] = [:]
        var loops: [[Point]] = []
        for p in ring {
            if let j = position[p] {
                let loop = Array(current[j...])
                for q in current[(j + 1)...] where position[q] != nil && position[q]! > j { position[q] = nil }
                current.removeSubrange((j + 1)...)
                if loop.count >= 3 { loops.append(loop) }
            } else {
                position[p] = current.count
                current.append(p)
            }
        }
        if current.count >= 3 { loops.append(current) }
        guard loops.count > 1 else { return loops.map { Region(outer: $0) } }

        let areas = loops.map(signedArea)
        guard let biggest = areas.indices.max(by: { abs(areas[$0]) < abs(areas[$1]) }) else { return [] }
        let sign = areas[biggest] >= 0
        var outers: [Int] = [], holes: [Int] = []
        for i in loops.indices where areas[i] != 0 {
            if (areas[i] >= 0) == sign { outers.append(i) } else { holes.append(i) }
        }
        var regions = outers.map { Region(outer: loops[$0]) }
        if outers.count == 1 { regions[0].holes = holes.map { loops[$0] }; return regions }
        for h in holes {
            // A hole belongs to the outer ring holding most of its points (some sit on the cut).
            let owner = outers.indices.max { a, b in
                loops[h].filter { contains(loops[outers[a]], $0) }.count < loops[h].filter { contains(loops[outers[b]], $0) }.count
            } ?? 0
            regions[owner].holes.append(loops[h])
        }
        return regions
    }

    /// Moves every edge of a ring away from its inside by `distance` nm (inward when negative), with mitred corners
    /// bevelled where a mitre would reach past twice the distance. Returns nil when a ring shrinks to nothing or turns
    /// inside out.
    static func offset(_ ring: [Point], by distance: Double) -> [Point]? {
        let n = ring.count
        guard n >= 3, distance != 0 else { return ring }
        let area = signedArea(ring)
        guard area != 0 else { return nil }
        // Outward normal of edge i (from ring[i] to ring[i+1]) for a ring of this orientation.
        let sign = area > 0 ? 1.0 : -1.0
        var normals: [(x: Double, y: Double)] = []
        for i in 0..<n {
            let a = ring[i], b = ring[(i + 1) % n]
            let dx = Double(b.x - a.x), dy = Double(b.y - a.y), len = hypot(dx, dy)
            normals.append(len > 0 ? (sign * dy / len, -sign * dx / len) : (0, 0))
        }
        var result: [Point] = []
        for i in 0..<n {
            let p = ring[i], n1 = normals[(i + n - 1) % n], n2 = normals[i]
            let dot = n1.x * n2.x + n1.y * n2.y
            func at(_ x: Double, _ y: Double) -> Point { Point(p.x + Int64((x * distance).rounded()), p.y + Int64((y * distance).rounded())) }
            if 1 + dot > 0.5 {
                // Mitre: within twice the distance (corners up to about 120°).
                let k = 1 / (1 + dot)
                result.append(at((n1.x + n2.x) * k, (n1.y + n2.y) * k))
            } else {
                result.append(at(n1.x, n1.y))
                result.append(at(n2.x, n2.y))
            }
        }
        let grown = signedArea(result)
        guard grown != 0, (grown > 0) == (area > 0), abs(grown) > 0 else { return nil }
        return result
    }

    /// Joins open pieces end to end into closed rings. Returns the rings and how many chains stayed open.
    static func rings(_ pieces: [[Point]], tolerance: Int64 = 1000) -> (rings: [[Point]], open: Int) {
        func near(_ a: Point, _ b: Point) -> Bool { abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance }
        var unused = Set(pieces.indices.filter { pieces[$0].count >= 2 })
        var rings: [[Point]] = [], open = 0
        while let start = unused.min() {
            unused.remove(start)
            var points = pieces[start]
            var closed = near(points.first!, points.last!) && points.count > 2
            while !closed {
                let end = points.last!
                guard let next = unused.sorted().first(where: { near(pieces[$0].first!, end) || near(pieces[$0].last!, end) }) else { break }
                unused.remove(next)
                let piece = near(pieces[next].first!, end) ? pieces[next] : pieces[next].reversed()
                points += piece.dropFirst()
                closed = near(points.first!, points.last!)
            }
            if closed && points.count > 3 { points.removeLast(); rings.append(points) } else { open += 1 }
        }
        return (rings, open)
    }
}
