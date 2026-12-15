// Contact tests between copper shapes and filled regions.
// Orientation tests use exact Int64 arithmetic on coordinate differences
// (|d| ≤ 2^31 nm keeps every cross product inside Int64); distances use Double.

public struct Box: Hashable, Sendable {
    public var minX: Int64, minY: Int64, maxX: Int64, maxY: Int64
    public init(minX: Int64, minY: Int64, maxX: Int64, maxY: Int64) {
        self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }
    public init?(_ points: [Point]) {
        guard let first = points.first else { return nil }
        var box = Box(minX: first.x, minY: first.y, maxX: first.x, maxY: first.y)
        for p in points.dropFirst() {
            box.minX = min(box.minX, p.x); box.maxX = max(box.maxX, p.x)
            box.minY = min(box.minY, p.y); box.maxY = max(box.maxY, p.y)
        }
        self = box
    }
    public func grown(by d: Int64) -> Box { .init(minX: minX - d, minY: minY - d, maxX: maxX + d, maxY: maxY + d) }
    public func intersects(_ o: Box) -> Bool { minX <= o.maxX && o.minX <= maxX && minY <= o.maxY && o.minY <= maxY }
    public var width: Int64 { maxX - minX }
    public var height: Int64 { maxY - minY }
    public func union(_ o: Box) -> Box {
        .init(minX: min(minX, o.minX), minY: min(minY, o.minY), maxX: max(maxX, o.maxX), maxY: max(maxY, o.maxY))
    }
}

public extension Shape {
    var box: Box? { Box(core)?.grown(by: radius) }
}

public extension Region {
    var box: Box? { Box(outer) }
    /// Inside the outer ring and outside every hole. Points on a boundary may count either way.
    func contains(_ p: Point) -> Bool {
        guard Geometry.ringContains(outer, p) else { return false }
        return !holes.contains { Geometry.ringContains($0, p) }
    }
}

public enum Geometry {
    /// Copper of `a` and `b` touches or overlaps, allowing `tolerance` nanometres of gap.
    public static func touches(_ a: Shape, _ b: Shape, tolerance: Int64) -> Bool {
        let reach = Double(a.radius + b.radius + tolerance)
        if a.core.count >= 3, b.core.contains(where: { ringContains(a.core, $0) }) { return true }
        if b.core.count >= 3, a.core.contains(where: { ringContains(b.core, $0) }) { return true }
        return edgesWithin(edges(of: a.core), edges(of: b.core), reach)
    }

    /// The gap between the copper of `a` and `b`, nanometres; 0 when they touch or overlap.
    public static func gap(_ a: Shape, _ b: Shape) -> Double {
        if a.core.count >= 3, b.core.contains(where: { ringContains(a.core, $0) }) { return 0 }
        if b.core.count >= 3, a.core.contains(where: { ringContains(b.core, $0) }) { return 0 }
        var best = Double.infinity
        for ea in edges(of: a.core) { for eb in edges(of: b.core) { best = min(best, segmentDistance(ea.0, ea.1, eb.0, eb.1)) } }
        return max(0, best - Double(a.radius + b.radius))
    }

    /// Copper `shape` touches the filled `region`, allowing `tolerance` nanometres of gap.
    public static func touches(_ shape: Shape, _ region: Region, tolerance: Int64) -> Bool {
        if shape.core.contains(where: region.contains) { return true }
        if shape.core.count >= 3, let p = region.outer.first, ringContains(shape.core, p) { return true }
        let reach = Double(shape.radius + tolerance)
        guard let query = shape.box?.grown(by: tolerance) else { return false }
        let mine = edges(of: shape.core)
        for ring in [region.outer] + region.holes where ringWithin(ring, mine, reach, query) { return true }
        return false
    }

    /// Two filled regions on one layer touch or overlap.
    public static func touches(_ a: Region, _ b: Region, tolerance: Int64) -> Bool {
        if let p = b.outer.first, a.contains(p) { return true }
        if let p = a.outer.first, b.contains(p) { return true }
        guard let boxB = b.box?.grown(by: tolerance) else { return false }
        let reach = Double(tolerance)
        for ringA in [a.outer] + a.holes {
            let edgesA = edges(of: ringA).filter { segmentBox($0).intersects(boxB) }
            guard !edgesA.isEmpty, let q = Box(edgesA.flatMap { [$0.0, $0.1] })?.grown(by: tolerance) else { continue }
            for ringB in [b.outer] + b.holes where ringWithin(ringB, edgesA, reach, q) { return true }
        }
        return false
    }

    // MARK: Primitives

    typealias Edge = (Point, Point)

    /// A polygon's closed ring of edges; a polyline's edges; a point as one degenerate edge.
    static func edges(of core: [Point]) -> [Edge] {
        switch core.count {
        case 0: return []
        case 1: return [(core[0], core[0])]
        case 2: return [(core[0], core[1])]
        default: return core.indices.map { (core[$0], core[($0 + 1) % core.count]) }
        }
    }

    static func segmentBox(_ e: Edge) -> Box {
        .init(minX: min(e.0.x, e.1.x), minY: min(e.0.y, e.1.y), maxX: max(e.0.x, e.1.x), maxY: max(e.0.y, e.1.y))
    }

    /// Any edge of `ring` within `reach` of any of `edges`, skipping ring edges outside `query`.
    static func ringWithin(_ ring: [Point], _ edges: [Edge], _ reach: Double, _ query: Box) -> Bool {
        let n = ring.count
        guard n >= 2 else { return false }
        for i in 0..<n {
            let a = ring[i], b = ring[(i + 1) % n]
            if max(a.x, b.x) < query.minX || min(a.x, b.x) > query.maxX || max(a.y, b.y) < query.minY || min(a.y, b.y) > query.maxY { continue }
            for e in edges where segmentDistance(a, b, e.0, e.1) <= reach { return true }
        }
        return false
    }

    static func edgesWithin(_ a: [Edge], _ b: [Edge], _ reach: Double) -> Bool {
        for ea in a { for eb in b where segmentDistance(ea.0, ea.1, eb.0, eb.1) <= reach { return true } }
        return false
    }

    /// Even-odd test: whether `p` lies inside the closed ring.
    public static func ringContains(_ ring: [Point], _ p: Point) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in ring.indices {
            let a = ring[i], b = ring[j]
            if (a.y > p.y) != (b.y > p.y) {
                // p.x < x-intercept of edge a→b at p.y, compared exactly with integers.
                let dy = b.y - a.y
                let lhs = (p.x - a.x) * dy
                let rhs = (b.x - a.x) * (p.y - a.y)
                if dy > 0 ? lhs < rhs : lhs > rhs { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    @inline(__always) static func cross(_ o: Point, _ a: Point, _ b: Point) -> Int64 {
        (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }

    @inline(__always) static func onSegment(_ a: Point, _ b: Point, _ p: Point) -> Bool {
        min(a.x, b.x) <= p.x && p.x <= max(a.x, b.x) && min(a.y, b.y) <= p.y && p.y <= max(a.y, b.y)
    }

    public static func segmentsIntersect(_ p1: Point, _ p2: Point, _ q1: Point, _ q2: Point) -> Bool {
        let d1 = cross(q1, q2, p1).signum(), d2 = cross(q1, q2, p2).signum()
        let d3 = cross(p1, p2, q1).signum(), d4 = cross(p1, p2, q2).signum()
        if d1 * d2 < 0 && d3 * d4 < 0 { return true }
        if d1 == 0 && onSegment(q1, q2, p1) { return true }
        if d2 == 0 && onSegment(q1, q2, p2) { return true }
        if d3 == 0 && onSegment(p1, p2, q1) { return true }
        if d4 == 0 && onSegment(p1, p2, q2) { return true }
        return false
    }

    public static func pointSegmentDistance(_ p: Point, _ a: Point, _ b: Point) -> Double {
        let abx = Double(b.x - a.x), aby = Double(b.y - a.y)
        let apx = Double(p.x - a.x), apy = Double(p.y - a.y)
        let len2 = abx * abx + aby * aby
        guard len2 > 0 else { return (apx * apx + apy * apy).squareRoot() }
        let t = max(0, min(1, (apx * abx + apy * aby) / len2))
        let dx = apx - t * abx, dy = apy - t * aby
        return (dx * dx + dy * dy).squareRoot()
    }

    public static func segmentDistance(_ p1: Point, _ p2: Point, _ q1: Point, _ q2: Point) -> Double {
        if segmentsIntersect(p1, p2, q1, q2) { return 0 }
        return min(pointSegmentDistance(p1, q1, q2), pointSegmentDistance(p2, q1, q2),
                   pointSegmentDistance(q1, p1, p2), pointSegmentDistance(q2, p1, p2))
    }

    /// Area of a closed ring, positive when counter-clockwise, in square nanometres.
    public static func signedArea(_ ring: [Point]) -> Double {
        guard ring.count >= 3 else { return 0 }
        var sum = 0.0
        var j = ring.count - 1
        for i in ring.indices {
            sum += Double(ring[j].x) * Double(ring[i].y) - Double(ring[i].x) * Double(ring[j].y)
            j = i
        }
        return sum / 2
    }
}
