import BoardModel

/// A filled region with its edges bucketed into horizontal strips, so containment and contact tests
/// look only at edges near the query instead of every edge of a pour that may have thousands.
struct RegionIndex {
    let region: Region
    let box: Box
    private let edges: [(Point, Point)]
    private let strips: [[Int]]
    private let stripHeight: Int64

    init?(_ region: Region) {
        guard let box = region.box, box.height >= 0 else { return nil }
        self.region = region
        self.box = box
        var edges: [(Point, Point)] = []
        for ring in [region.outer] + region.holes where ring.count >= 2 {
            for i in ring.indices { edges.append((ring[i], ring[(i + 1) % ring.count])) }
        }
        self.edges = edges
        let count = max(1, min(1024, edges.count / 8))
        stripHeight = max(1, (box.height + Int64(count)) / Int64(count))
        var strips = [[Int]](repeating: [], count: count)
        for (i, e) in edges.enumerated() {
            let lo = Int((min(e.0.y, e.1.y) - box.minY) / stripHeight), hi = Int((max(e.0.y, e.1.y) - box.minY) / stripHeight)
            // A hole reaching outside the outer ring has edges beyond the strips; they cannot meet a query inside it.
            guard max(0, lo) <= min(count - 1, hi) else { continue }
            for s in max(0, lo)...min(count - 1, hi) { strips[s].append(i) }
        }
        self.strips = strips
    }

    private func stripRange(_ y0: Int64, _ y1: Int64) -> ClosedRange<Int>? {
        let lo = Int((y0 - box.minY) / stripHeight), hi = Int((y1 - box.minY) / stripHeight)
        let first = max(0, lo), last = min(strips.count - 1, hi)
        return first <= last ? first...last : nil
    }

    /// Even-odd containment, holes excluded.
    func contains(_ p: Point) -> Bool {
        guard p.x >= box.minX, p.x <= box.maxX, p.y >= box.minY, p.y <= box.maxY, let r = stripRange(p.y, p.y) else { return false }
        var inside = false
        for i in strips[r.lowerBound] {
            let (a, b) = edges[i]
            if (a.y > p.y) != (b.y > p.y) {
                let dy = b.y - a.y
                let lhs = (p.x - a.x) * dy, rhs = (b.x - a.x) * (p.y - a.y)
                if dy > 0 ? lhs < rhs : lhs > rhs { inside.toggle() }
            }
        }
        return inside
    }

    /// Whether copper `shape` touches or overlaps the region, allowing `tolerance` of gap.
    func touches(_ shape: Shape, tolerance: Int64) -> Bool {
        guard let sb = shape.box?.grown(by: tolerance), sb.intersects(box) else { return false }
        if shape.core.contains(where: contains) { return true }
        if shape.core.count >= 3, let p = region.outer.first, Geometry.ringContains(shape.core, p) { return true }
        let reach = Double(shape.radius + tolerance)
        let mine: [(Point, Point)] = shape.core.count == 1 ? [(shape.core[0], shape.core[0])]
            : shape.core.count == 2 ? [(shape.core[0], shape.core[1])]
            : shape.core.indices.map { (shape.core[$0], shape.core[($0 + 1) % shape.core.count]) }
        guard let r = stripRange(sb.minY, sb.maxY) else { return false }
        var seen = Set<Int>()
        for s in r {
            for i in strips[s] where seen.insert(i).inserted {
                let (a, b) = edges[i]
                if max(a.x, b.x) < sb.minX || min(a.x, b.x) > sb.maxX { continue }
                for e in mine where Geometry.segmentDistance(a, b, e.0, e.1) <= reach { return true }
            }
        }
        return false
    }

    /// The gap between copper `shape` and the region, nanometres: 0 when they touch, nil when it is wider than `limit`.
    func gap(_ shape: Shape, within limit: Double) -> Double? {
        let reach = Int64(limit.rounded(.up))
        guard let sb = shape.box?.grown(by: reach), sb.intersects(box) else { return nil }
        if shape.core.contains(where: contains) { return 0 }
        if shape.core.count >= 3, let p = region.outer.first, Geometry.ringContains(shape.core, p) { return 0 }
        let mine: [(Point, Point)] = shape.core.count == 1 ? [(shape.core[0], shape.core[0])]
            : shape.core.count == 2 ? [(shape.core[0], shape.core[1])]
            : shape.core.indices.map { (shape.core[$0], shape.core[($0 + 1) % shape.core.count]) }
        guard let r = stripRange(sb.minY, sb.maxY) else { return nil }
        // An edge in several strips is measured more than once; the minimum does not mind, and skipping a set of
        // seen edges is faster.
        var best = Double.infinity
        for s in r {
            for i in strips[s] {
                let (a, b) = edges[i]
                if max(a.x, b.x) < sb.minX || min(a.x, b.x) > sb.maxX { continue }
                for e in mine { best = min(best, Geometry.segmentDistance(a, b, e.0, e.1)) }
            }
        }
        let g = max(0, best - Double(shape.radius))
        return g <= limit ? g : nil
    }
}

/// Items bucketed by the square cells their boxes cover, for neighbourhood queries.
struct SpatialGrid {
    let cell: Int64
    private var buckets: [Key: [Int]] = [:]
    private struct Key: Hashable { let x: Int64, y: Int64 }

    init(cell: Int64) { self.cell = max(1, cell) }

    private func index(_ v: Int64) -> Int64 { v >= 0 ? v / cell : (v - cell + 1) / cell }

    mutating func insert(_ id: Int, _ box: Box) {
        for x in index(box.minX)...index(box.maxX) { for y in index(box.minY)...index(box.maxY) { buckets[Key(x: x, y: y), default: []].append(id) } }
    }

    /// Ids whose cells meet `box`, each once, in increasing order.
    func query(_ box: Box) -> [Int] {
        var found: [Int] = []
        for x in index(box.minX)...index(box.maxX) { for y in index(box.minY)...index(box.maxY) { found += buckets[Key(x: x, y: y)] ?? [] } }
        found.sort()
        var out: [Int] = []
        for id in found where out.last != id { out.append(id) }
        return out
    }
}
