import Foundation
internal import HyphantriaClipper

/// The only conversion between project SI coordinates and engineering integers.
public struct PCBIntegerPoint: Codable, Hashable, Sendable {
    public var x: Int64
    public var y: Int64
    public init(x: Int64, y: Int64) { self.x = x; self.y = y }
    public init(_ point: PCBPoint) throws {
        guard point.isFinite, abs(point.x.siValue) <= 10, abs(point.y.siValue) <= 10 else {
            throw ValidationIssue(.invalidGeometry, object: "polygon", message: "Pour geometry must be finite and within ±10 metres")
        }
        x = Int64((point.x.siValue * 1e9).rounded()); y = Int64((point.y.siValue * 1e9).rounded())
    }
    public var point: PCBPoint { .init(x: .init(siValue: Double(x) / 1e9), y: .init(siValue: Double(y) / 1e9)) }
}

/// Integer bounds of rings, compared exactly.
struct PCBIntegerBounds: Sendable {
    var minX: Int64, minY: Int64, maxX: Int64, maxY: Int64
    init(minX: Int64, minY: Int64, maxX: Int64, maxY: Int64) { self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY }
    init?(_ rings: [[PCBIntegerPoint]]) {
        guard let first = rings.first(where: { !$0.isEmpty })?.first else { return nil }
        minX = first.x; minY = first.y; maxX = first.x; maxY = first.y
        for ring in rings { for p in ring { minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y) } }
    }
    func intersects(_ other: Self) -> Bool { minX <= other.maxX && maxX >= other.minX && minY <= other.maxY && maxY >= other.minY }
}

public struct PCBGeometryBounds: Codable, Hashable, Sendable {
    public var minX: Double, minY: Double, maxX: Double, maxY: Double
    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }
    public func expanded(_ amount: Double) -> Self { .init(minX: minX - amount, minY: minY - amount, maxX: maxX + amount, maxY: maxY + amount) }
    public func intersects(_ other: Self) -> Bool { minX <= other.maxX && maxX >= other.minX && minY <= other.maxY && maxY >= other.minY }
}

/// Tiled narrow-feature cleanup results of one pour, with the input each came from.
struct PCBOpeningTiles: Sendable {
    struct Tile: Hashable, Sendable { var x: Int64; var y: Int64; var radius: Int64 }
    struct Entry: Sendable { var input: PCBPolygonGeometry; var output: PCBPolygonGeometry; var used: Int }
    /// Two per tile: mechanical pads resolve over two passes with different inputs.
    private static let entriesPerTile = 2
    private(set) var entries: [Tile: [Entry]] = [:]
    var generation = 0
    var isEmpty: Bool { entries.isEmpty }
    mutating func record(_ tile: Tile, input: PCBPolygonGeometry, output: PCBPolygonGeometry) {
        var list = entries[tile] ?? []
        list.removeAll { $0.input == input }
        list.insert(.init(input: input, output: output, used: generation), at: 0)
        entries[tile] = Array(list.prefix(Self.entriesPerTile))
    }
    mutating func prune(oldest: Int) {
        entries = entries.mapValues { $0.filter { $0.used >= oldest } }.filter { !$0.value.isEmpty }
    }
}

/// One physically continuous filled region. The first ring is exterior; others are holes.
public struct PCBPolygonRegion: Codable, Hashable, Sendable {
    public var rings: [[PCBIntegerPoint]]
    public init(rings: [[PCBIntegerPoint]]) { self.rings = rings }
    public var geometry: PCBPolygonGeometry { .init(regions: [self]) }
}

public struct PCBPolygonGeometry: Codable, Hashable, Sendable {
    public let regions: [PCBPolygonRegion]
    public let bounds: PCBGeometryBounds
    public init(regions: [PCBPolygonRegion] = []) {
        self.regions = regions
        let p = regions.flatMap { $0.rings.first ?? [] }
        bounds = .init(minX: Double(p.map(\.x).min() ?? 0) / 1e9, minY: Double(p.map(\.y).min() ?? 0) / 1e9,
                       maxX: Double(p.map(\.x).max() ?? 0) / 1e9, maxY: Double(p.map(\.y).max() ?? 0) / 1e9)
    }
    public var isEmpty: Bool { regions.isEmpty }
    public var rings: [[PCBIntegerPoint]] { regions.flatMap(\.rings) }
    public static let curveTolerance = 0.000001
    public static let clearanceAllowance = 0.000004

    public static func polygon(_ points: [PCBPoint]) throws -> Self {
        var path = try points.map(PCBIntegerPoint.init)
        if signedArea(path) < 0 { path.reverse() }
        return try operation(0, paths: [path])
    }
    public static func union(_ shapes: [Self]) throws -> Self { try operation(0, paths: shapes.flatMap(\.rings)) }
    public func union(_ other: Self) throws -> Self { try Self.union([self, other]) }
    public func subtracting(_ other: Self) throws -> Self { try subtracting(rings: other.rings) }
    /// One difference against many shapes' rings. Non-zero filling unions them
    /// in the same sweep, so no intermediate union is built.
    func subtracting(rings other: [[PCBIntegerPoint]]) throws -> Self {
        guard let window = integerBounds else { return try Self.operation(2, paths: rings, other: other) }
        return try Self.operation(2, paths: rings, other: Self.windowed(other, to: window))
    }
    public func intersection(_ other: Self) throws -> Self {
        guard let a = integerBounds, let b = other.integerBounds else { return try Self.operation(1, paths: rings, other: other.rings) }
        guard a.intersects(b) else { return .init() }
        let window = PCBIntegerBounds(minX: max(a.minX, b.minX), minY: max(a.minY, b.minY), maxX: min(a.maxX, b.maxX), maxY: min(a.maxY, b.maxY))
        return try Self.operation(1, paths: Self.windowed(rings, to: window), other: Self.windowed(other.rings, to: window))
    }
    public func offset(_ metres: Double) throws -> Self {
        guard metres.isFinite, abs(metres) <= 10 else { throw ValidationIssue(.invalidGeometry, object: "polygon", message: "Invalid polygon offset") }
        return try Self.operation(3, paths: rings, delta: Int64((metres * 1e9).rounded()))
    }
    public static func stroke(_ points: [PCBPoint], width: Double) throws -> Self {
        guard width.isFinite, width > 0, width <= 10 else { throw ValidationIssue(.invalidGeometry, object: "polygon", message: "Invalid copper width") }
        return try operation(4, paths: [points.map(PCBIntegerPoint.init)], delta: Int64((width * 0.5e9).rounded()))
    }
    public static func circle(at p: PCBPoint, radius: Double) throws -> Self {
        guard radius.isFinite, radius > 0, radius <= 10 else { throw ValidationIssue(.invalidGeometry, object: "polygon", message: "Invalid circle radius") }
        let n = max(16, Int(ceil(.pi / acos(max(-1, min(1, 1 - curveTolerance / radius))))))
        return try polygon((0..<n).map { i in
            let angle = Double(i) * 2 * .pi / Double(n)
            return .meters(p.x.siValue + radius * cos(angle), p.y.siValue + radius * sin(angle))
        })
    }
    private static func narrowFeatureRadius(_ minimumWidth: Double) -> Double { minimumWidth / 2 + 0.000002 }
    /// Clipper's offset slows super-linearly on big shapes with dense arcs, so
    /// a shape this large is opened in fixed tiles, in parallel. Opening only looks
    /// within 2r of a point, so each tile is cut with that margin, opened, trimmed
    /// back to the tile and the tiles are unioned. The result matches a whole-shape
    /// opening to within Clipper round-off, plus vertices where the tile edges
    /// cross the outline. The grid is fixed in board coordinates, so after an edit
    /// every tile whose input did not change reuses its result from `tiles`.
    static let openingTile: Int64 = 16_000_000
    static let tiledOpeningVertices = 20_000
    func removingNarrowFeatures(minimumWidth: Double, tiles: inout PCBOpeningTiles) throws -> Self {
        let radius = Self.narrowFeatureRadius(minimumWidth)
        func whole(_ shape: Self) throws -> Self { try shape.offset(-radius).offset(radius).intersection(shape) }
        guard let b = integerBounds, regions.reduce(0, { $0 + $1.rings.reduce(0) { $0 + $1.count } }) >= Self.tiledOpeningVertices else {
            return try whole(self)
        }
        let size = Self.openingTile
        func cell(_ v: Int64) -> Int64 { v >= 0 ? v / size : -((-v + size - 1) / size) }
        let xs = cell(b.minX)...cell(b.maxX), ys = cell(b.minY)...cell(b.maxY)
        guard xs.count > 1 || ys.count > 1 else { return try whole(self) }
        let nanometres = Int64((radius * 1e9).rounded())
        let margin = 2 * nanometres + 10_000
        let cells = ys.flatMap { y in xs.map { x in PCBOpeningTiles.Tile(x: x, y: y, radius: nanometres) } }
        func square(_ tile: PCBOpeningTiles.Tile, _ m: Int64) -> Self {
            let x0 = tile.x * size - m, y0 = tile.y * size - m, x1 = (tile.x + 1) * size + m, y1 = (tile.y + 1) * size + m
            return .init(regions: [.init(rings: [[.init(x: x0, y: y0), .init(x: x1, y: y0), .init(x: x1, y: y1), .init(x: x0, y: y1)]])])
        }
        try Task.checkCancellation()
        let known = tiles, indexed = PCBIndexedGeometry(self)
        let found = concurrentMap(cells.count) { k -> Result<(input: Self, output: Self), Error> in
            Result {
                let piece = try indexed.intersection(square(cells[k], margin))
                if piece.isEmpty { return (piece, piece) }
                if let hit = known.entries[cells[k]]?.first(where: { $0.input == piece }) { return (piece, hit.output) }
                return (piece, try whole(piece).intersection(square(cells[k], 0)))
            }
        }
        try Task.checkCancellation()
        var outputs: [Self] = []
        for (k, result) in found.enumerated() {
            let (input, output) = try result.get()
            if input.isEmpty { continue }
            tiles.record(cells[k], input: input, output: output)
            outputs.append(output)
        }
        return try Self.union(outputs)
    }
    /// `offset(metres)` of a large shape, for use only as clip rings in a non-zero
    /// boolean, so the regions may overlap. Clipper's offset slows super-linearly on a
    /// board-sized fill with dense arcs (seconds on a plane), so the shape is cut on
    /// the fixed opening grid and each piece is grown on its own core. Growing
    /// distributes over a partition: the pieces' offsets cover the whole offset, and
    /// each lies within it, so no union or margin is needed. Cut edges only grow into
    /// the shape's own offset. Matches the whole offset to within Clipper round-off.
    /// Each piece is a pure function of its input, so after an edit every tile whose
    /// piece did not change reuses its result from `tiles`.
    func tiledOffset(_ metres: Double, tiles: inout PCBOpeningTiles) throws -> Self {
        guard let b = integerBounds, regions.reduce(0, { $0 + $1.rings.reduce(0) { $0 + $1.count } }) >= Self.tiledOpeningVertices else {
            return try offset(metres)
        }
        let size = Self.openingTile
        func cell(_ v: Int64) -> Int64 { v >= 0 ? v / size : -((-v + size - 1) / size) }
        let nanometres = Int64((metres * 1e9).rounded())
        let cells = (cell(b.minY)...cell(b.maxY)).flatMap { y in (cell(b.minX)...cell(b.maxX)).map { x in PCBOpeningTiles.Tile(x: x, y: y, radius: nanometres) } }
        guard cells.count > 1 else { return try offset(metres) }
        try Task.checkCancellation()
        let known = tiles, indexed = PCBIndexedGeometry(self)
        let found = concurrentMap(cells.count) { k -> Result<(input: Self, output: Self), Error> in
            Result {
                let x0 = cells[k].x * size, y0 = cells[k].y * size, x1 = x0 + size, y1 = y0 + size
                let square = Self(regions: [.init(rings: [[.init(x: x0, y: y0), .init(x: x1, y: y0), .init(x: x1, y: y1), .init(x: x0, y: y1)]])])
                let piece = try indexed.intersection(square)
                if piece.isEmpty { return (piece, piece) }
                if let hit = known.entries[cells[k]]?.first(where: { $0.input == piece }) { return (piece, hit.output) }
                return (piece, try piece.offset(metres))
            }
        }
        try Task.checkCancellation()
        var pieces: [PCBPolygonRegion] = []
        for (k, result) in found.enumerated() {
            let (input, output) = try result.get()
            if input.isEmpty { continue }
            tiles.record(cells[k], input: input, output: output)
            pieces += output.regions
        }
        return Self(regions: pieces)
    }
    public func overlaps(_ other: Self) throws -> Bool {
        guard !isEmpty, !other.isEmpty, bounds.intersects(other.bounds) else { return false }
        return try !intersection(other).isEmpty
    }
    /// Slightly generous integer bounds; nil when empty.
    var integerBounds: PCBIntegerBounds? {
        guard !regions.isEmpty else { return nil }
        return .init(minX: Int64((bounds.minX * 1e9).rounded()) - 1, minY: Int64((bounds.minY * 1e9).rounded()) - 1,
                     maxX: Int64((bounds.maxX * 1e9).rounded()) + 1, maxY: Int64((bounds.maxY * 1e9).rounded()) + 1)
    }
    /// Rings that behave exactly like `rings` inside `window`, for a boolean whose
    /// result cannot leave it (an intersection, or a difference cut from a subject
    /// inside it). Every edge that reaches the window is kept as it is; each run of
    /// edges that stays outside becomes a detour round a square beyond the window
    /// that turns through the same angle. Winding inside the window and every edge
    /// there are unchanged, so the result is too, but a board-sized outline costs
    /// only its nearby edges. `runs` (see `PCBIndexedGeometry`) lets whole runs of
    /// distant edges be skipped without reading them, and `groups` whole groups of runs:
    /// a distant group is one piece, which a board-sized ring needs for each small test.
    static func windowed(_ rings: [[PCBIntegerPoint]], to window: PCBIntegerBounds, runs: [[PCBEdgeRun]]? = nil,
                         groups: [[PCBEdgeRunGroup]]? = nil) -> [[PCBIntegerPoint]] {
        let cx = (Double(window.minX) + Double(window.maxX)) / 2, cy = (Double(window.minY) + Double(window.maxY)) / 2
        let half = max(Double(window.maxX - window.minX), Double(window.maxY - window.minY)) / 2 + 1000
        func angle(_ p: PCBIntegerPoint) -> Double { atan2(Double(p.y) - cy, Double(p.x) - cx) }
        // Signed angle from a to b round the centre. Exact for one edge, and for
        // any run whose bounds miss the window, since such a run turns under π.
        func sweep(_ a: PCBIntegerPoint, _ b: PCBIntegerPoint) -> Double {
            let ax = Double(a.x) - cx, ay = Double(a.y) - cy, bx = Double(b.x) - cx, by = Double(b.y) - cy
            return atan2(ax * by - ay * bx, ax * bx + ay * by)
        }
        func square(_ theta: Double) -> PCBIntegerPoint {
            let c = cos(theta), s = sin(theta), m = max(abs(c), abs(s))
            return .init(x: Int64((cx + half * c / m).rounded()), y: Int64((cy + half * s / m).rounded()))
        }
        func reaches(_ a: PCBIntegerPoint, _ b: PCBIntegerPoint) -> Bool {
            min(a.x, b.x) <= window.maxX && max(a.x, b.x) >= window.minX && min(a.y, b.y) <= window.maxY && max(a.y, b.y) >= window.minY
        }
        let quarter = Double.pi / 2, corner = Double.pi / 4
        var out: [[PCBIntegerPoint]] = []
        out.reserveCapacity(rings.count)
        for (r, ring) in rings.enumerated() {
            let n = ring.count
            guard n > 32 else { out.append(ring); continue }
            // A ring whose bounds miss the window cannot wind round it, so it adds nothing;
            // with groups this is known without reading the ring (most of a plane's holes).
            if let groups = groups?[r], let first = groups.first {
                var box = first.bounds
                for group in groups.dropFirst() {
                    box.minX = min(box.minX, group.bounds.minX); box.minY = min(box.minY, group.bounds.minY)
                    box.maxX = max(box.maxX, group.bounds.maxX); box.maxY = max(box.maxY, group.bounds.maxY)
                }
                if !box.intersects(window) { continue }
            }
            // Pieces in ring order: a kept edge starting at `from`, or distant edges from `from` to the next piece.
            var from: [Int] = [], near: [Bool] = [], any = false, all = true
            func edge(_ k: Int) {
                let hit = reaches(ring[k], ring[k + 1 == n ? 0 : k + 1])
                from.append(k); near.append(hit); any = any || hit; all = all && hit
            }
            if let runs = runs?[r] {
                // A distant run or group stays in a box clear of the window, so it turns under π
                // and is one piece, exactly like its edges one by one.
                func visit(_ run: PCBEdgeRun) {
                    if run.bounds.intersects(window) { for k in run.lower..<run.upper { edge(k) } }
                    else { from.append(run.lower); near.append(false); all = false }
                }
                if let groups = groups?[r] {
                    for group in groups {
                        if group.bounds.intersects(window) { for q in group.runs { visit(runs[q]) } }
                        else { from.append(runs[group.runs.lowerBound].lower); near.append(false); all = false }
                    }
                } else {
                    for run in runs { visit(run) }
                }
            } else {
                from.reserveCapacity(n); near.reserveCapacity(n)
                for k in 0..<n { edge(k) }
            }
            if all { out.append(ring); continue }
            let count = from.count
            func end(_ piece: Int) -> PCBIntegerPoint { ring[piece + 1 == count ? 0 : from[piece + 1]] }
            if !any {
                // Wholly outside: only how often it winds round the window matters.
                let turns = Int(((0..<count).reduce(0.0) { $0 + sweep(ring[from[$1]], end($1)) } / (2 * .pi)).rounded())
                let corners = (0..<4).map { square(corner + Double($0) * quarter) }
                for _ in 0..<abs(turns) { out.append(turns > 0 ? corners : corners.reversed()) }
                continue
            }
            // Start on a kept edge that follows a dropped one, so every run is whole.
            let first = (0..<count).first { near[$0] && !near[($0 + count - 1) % count] }!
            var result: [PCBIntegerPoint] = [], k = first, done = 0
            while done < count {
                result.append(ring[from[k]])
                if near[k] { k = k + 1 == count ? 0 : k + 1; done += 1; continue }
                var total = 0.0, m = k
                repeat {
                    total += sweep(ring[from[m]], end(m)); m = m + 1 == count ? 0 : m + 1; done += 1
                } while !near[m] && done < count
                // Out along the ray, round the square through the same angle, back in.
                let start = angle(ring[from[k]]), direct = angle(ring[from[m]]) - start
                let finish = start + direct + 2 * .pi * ((total - direct) / (2 * .pi)).rounded()
                result.append(square(start))
                if finish > start {
                    var c = ((start - corner) / quarter).rounded(.down) + 1
                    while corner + c * quarter < finish { result.append(square(corner + c * quarter)); c += 1 }
                } else {
                    var c = ((start - corner) / quarter).rounded(.up) - 1
                    while corner + c * quarter > finish { result.append(square(corner + c * quarter)); c -= 1 }
                }
                result.append(square(finish))
                k = m
            }
            out.append(result)
        }
        return out
    }
    static func signedArea(_ path: [PCBIntegerPoint]) -> Double {
        guard path.count >= 3 else { return 0 }
        return path.indices.reduce(0) { sum, i in
            let a = path[i], b = path[(i + 1) % path.count]
            return sum + Double(a.x) * Double(b.y) - Double(b.x) * Double(a.y)
        } / 2
    }
    fileprivate static func operation(_ op: Int32, paths: [[PCBIntegerPoint]], other: [[PCBIntegerPoint]] = [], delta: Int64 = 0) throws -> Self {
        func encode(_ paths: [[PCBIntegerPoint]]) -> [Int64] {
            var data: [Int64] = []
            data.reserveCapacity(1 + paths.reduce(0) { $0 + 1 + $1.count * 2 })
            data.append(Int64(paths.count))
            for path in paths {
                data.append(Int64(path.count))
                for point in path { data.append(point.x); data.append(point.y) }
            }
            return data
        }
        let a = encode(paths), b = encode(other)
        let result = a.withUnsafeBufferPointer { ap in b.withUnsafeBufferPointer { bp in
            hp_geometry(op, ap.baseAddress, Int64(ap.count), bp.baseAddress, Int64(bp.count), delta)
        } }
        defer { hp_geometry_free(result) }
        guard result.error == 0, let data = result.data, result.count > 0 else {
            throw ValidationIssue(.invalidGeometry, object: "polygon", message: "Clipper2 could not calculate the polygon geometry (\(result.error))")
        }
        var regions: [PCBPolygonRegion] = [], cursor = 1
        for _ in 0..<Int(data[0]) {
            let id = Int(data[cursor]), count = Int(data[cursor + 1]); cursor += 2
            while regions.count <= id { regions.append(.init(rings: [])) }
            var ring = (0..<count).map { i in PCBIntegerPoint(x: data[cursor + i * 2], y: data[cursor + i * 2 + 1]) }
            cursor += count * 2
            if let first = ring.indices.min(by: { ring[$0].x == ring[$1].x ? ring[$0].y < ring[$1].y : ring[$0].x < ring[$1].x }) {
                ring = Array(ring[first...]) + Array(ring[..<first])
            }
            regions[id].rings.append(ring)
        }
        func ordered(_ a: [PCBIntegerPoint], _ b: [PCBIntegerPoint]) -> Bool {
            a.lexicographicallyPrecedes(b) { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        }
        for i in regions.indices where regions[i].rings.count > 1 {
            regions[i].rings = [regions[i].rings[0]] + regions[i].rings.dropFirst().sorted(by: ordered)
        }
        regions.sort { ordered($0.rings.first ?? [], $1.rings.first ?? []) }
        return .init(regions: regions)
    }
}

/// Consecutive ring edges `lower..<upper` and the bounds of the points they join.
struct PCBEdgeRun: Sendable {
    var lower: Int, upper: Int, bounds: PCBIntegerBounds
}

/// Consecutive runs of one ring and the bounds of all their points.
struct PCBEdgeRunGroup: Sendable {
    var runs: Range<Int>, bounds: PCBIntegerBounds
}

/// A shape prepared for many small local tests, such as a board-sized pour against
/// every pad on it: each ring's edges are grouped into runs with their bounds, so a
/// test reads only the runs near it. Results equal the plain shape's.
struct PCBIndexedGeometry: Sendable {
    let shape: PCBPolygonGeometry
    /// `shape.rings`, which `runs` index.
    let rings: [[PCBIntegerPoint]]
    let runs: [[PCBEdgeRun]]
    /// `runs` in groups of 32, so a small test skips a board-sized ring's distant edges in a few steps.
    let groups: [[PCBEdgeRunGroup]]
    init(_ shape: PCBPolygonGeometry) {
        self.shape = shape
        rings = shape.rings
        runs = rings.map { ring in
            stride(from: 0, to: ring.count, by: 32).map { lower in
                let upper = min(lower + 32, ring.count)
                var bounds = PCBIntegerBounds([Array(ring[lower..<upper])])!
                let next = ring[upper == ring.count ? 0 : upper]
                bounds.minX = min(bounds.minX, next.x); bounds.minY = min(bounds.minY, next.y)
                bounds.maxX = max(bounds.maxX, next.x); bounds.maxY = max(bounds.maxY, next.y)
                return PCBEdgeRun(lower: lower, upper: upper, bounds: bounds)
            }
        }
        groups = runs.map { runs in
            stride(from: 0, to: runs.count, by: 32).map { lower in
                let upper = min(lower + 32, runs.count)
                var bounds = runs[lower].bounds
                for run in runs[lower + 1..<upper] {
                    bounds.minX = min(bounds.minX, run.bounds.minX); bounds.minY = min(bounds.minY, run.bounds.minY)
                    bounds.maxX = max(bounds.maxX, run.bounds.maxX); bounds.maxY = max(bounds.maxY, run.bounds.maxY)
                }
                return PCBEdgeRunGroup(runs: lower..<upper, bounds: bounds)
            }
        }
    }
    /// Same as `shape.overlaps(other)`, or `other.overlaps(shape)` when `otherFirst`.
    func overlaps(_ other: PCBPolygonGeometry, otherFirst: Bool = false) throws -> Bool {
        guard !shape.isEmpty, !other.isEmpty, shape.bounds.intersects(other.bounds),
              let a = shape.integerBounds, let b = other.integerBounds, a.intersects(b) else { return false }
        let window = PCBIntegerBounds(minX: max(a.minX, b.minX), minY: max(a.minY, b.minY), maxX: min(a.maxX, b.maxX), maxY: min(a.maxY, b.maxY))
        let mine = PCBPolygonGeometry.windowed(rings, to: window, runs: runs, groups: groups), theirs = PCBPolygonGeometry.windowed(other.rings, to: window)
        return try !PCBPolygonGeometry.operation(1, paths: otherFirst ? theirs : mine, other: otherFirst ? mine : theirs).isEmpty
    }
    /// `shape.intersection(other)`: the same rings reach Clipper, but distant runs are skipped
    /// unread, so cutting many small tiles from a plane reads each tile's edges only.
    func intersection(_ other: PCBPolygonGeometry) throws -> PCBPolygonGeometry {
        guard let a = shape.integerBounds, let b = other.integerBounds else { return try shape.intersection(other) }
        guard a.intersects(b) else { return .init() }
        let window = PCBIntegerBounds(minX: max(a.minX, b.minX), minY: max(a.minY, b.minY), maxX: min(a.maxX, b.maxX), maxY: min(a.maxY, b.maxY))
        return try PCBPolygonGeometry.operation(1, paths: PCBPolygonGeometry.windowed(rings, to: window, runs: runs, groups: groups),
                                                other: PCBPolygonGeometry.windowed(other.rings, to: window))
    }
    /// Worth indexing: enough edges that skipping distant ones pays.
    static func worthwhile(_ shape: PCBPolygonGeometry) -> Bool { shape.regions.reduce(0) { $0 + $1.rings.reduce(0) { $0 + $1.count } } > 256 }

}

/// Polygon edges are straight unless a vertex carries a DXF-style bulge: edge i then
/// runs from vertex i to the next as a circular arc sweeping 4·atan(bulge) radians
/// (counter-clockwise when positive). All geometry downstream of storage works on the
/// flattened ring, so arcs cost the clipper, DRC and pour code nothing.
public enum PCBArcGeometry: Sendable {
    public struct Arc: Sendable {
        public var center: (x: Double, y: Double)
        public var radius: Double
        public var startAngle: Double
        public var sweep: Double
    }

    public static func arc(from a: PCBPoint, to b: PCBPoint, bulge: Double) -> Arc? {
        let ax = a.x.siValue, ay = a.y.siValue, dx = b.x.siValue - ax, dy = b.y.siValue - ay
        let chord = hypot(dx, dy)
        guard bulge != 0, bulge.isFinite, chord > 0 else { return nil }
        let sweep = 4 * atan(bulge), tangent = tan(sweep / 2)
        let offset = chord / 2 / tangent
        // The centre lies on the chord's left for a counter-clockwise arc under 180°.
        let cx = ax + dx / 2 - dy / chord * offset, cy = ay + dy / 2 + dx / chord * offset
        return Arc(center: (cx, cy), radius: chord / 2 / abs(sin(sweep / 2)), startAngle: atan2(ay - cy, ax - cx), sweep: sweep)
    }

    /// Chord sag never exceeds `tolerance`; arc end points are the vertices themselves.
    public static func flatten(_ boundary: [PCBPoint], bulges: [Double]?, tolerance: Double = PCBPolygonGeometry.curveTolerance) -> [PCBPoint] {
        guard let bulges, bulges.count == boundary.count, bulges.contains(where: { $0 != 0 }) else { return boundary }
        var result: [PCBPoint] = []
        for i in boundary.indices {
            result.append(boundary[i])
            guard let arc = arc(from: boundary[i], to: boundary[(i + 1) % boundary.count], bulge: bulges[i]) else { continue }
            let step = 2 * acos(max(-1, min(1, 1 - tolerance / arc.radius)))
            let count = max(2, Int(ceil(abs(arc.sweep) / max(step, 1e-6))))
            for k in 1..<count {
                let angle = arc.startAngle + arc.sweep * Double(k) / Double(count)
                result.append(.meters(arc.center.x + arc.radius * cos(angle), arc.center.y + arc.radius * sin(angle)))
            }
        }
        return result
    }
}
