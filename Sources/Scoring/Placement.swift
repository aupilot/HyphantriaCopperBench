import BoardModel
import Intent

/// Placement: how hard the parts' positions make the routing, judged from the pads alone, before any copper.
///
/// Each object type shares one weight in the rubric: the evaluator gives every object its share of its type (a part
/// gets 1 / parts), and the rubric's importance for the type multiplies that, so a board with 300 parts does not
/// drown its one congestion object.
enum Placement: CategoryEvaluator {
    static let id = "placement"

    static func evaluate(_ index: BoardIndex, rubric: CategoryRubric) throws -> [ObjectEvaluation] {
        let cell = try rubric.parameter("congestion_cell_mm") * 1e6
        let neighbours = Int(try rubric.parameter("cluster_neighbours"))
        let planeCoverage = try rubric.parameter("plane_coverage")
        let lines = ratsnest(index)
        var result: [ObjectEvaluation] = []
        result += crossings(index, lines)
        if let c = congestion(index, cell: cell, planeCoverage: planeCoverage) { result.append(c) }
        result += clustering(index, neighbours: neighbours)
        result += connectors(index)
        result += crystals(index)
        return result
    }

    // MARK: Ratsnest

    /// One connection of the ratsnest: a minimum spanning tree edge between two pads of a net.
    struct Line {
        let net: String
        let a: Point, b: Point
        let parts: [String]
    }

    /// Nets a router has to route as tracks: every net with two or more pads except ground and power rails, which are
    /// planes or pours on most boards.
    static func routedNets(_ index: BoardIndex) -> [String] {
        index.padsByNet.keys.sorted(by: NaturalOrder.less).filter { net in
            (index.padsByNet[net]?.count ?? 0) >= 2 && ![.ground, .powerRail].contains(index.intent.nets[net]?.role)
        }
    }

    static func ratsnest(_ index: BoardIndex) -> [Line] {
        var lines: [Line] = []
        for net in routedNets(index) {
            let pads = index.padsByNet[net]!.map { index.board.pads[$0] }
            for (i, j) in spanningTree(pads.map(\.position)) {
                lines.append(Line(net: net, a: pads[i].position, b: pads[j].position,
                                  parts: Array(Set([pads[i].component, pads[j].component])).sorted(by: NaturalOrder.less)))
            }
        }
        return lines
    }

    /// Euclidean minimum spanning tree (Prim), as pairs of point indices.
    static func spanningTree(_ points: [Point]) -> [(Int, Int)] {
        guard points.count > 1 else { return [] }
        var inTree = [Bool](repeating: false, count: points.count)
        var best = [Double](repeating: .infinity, count: points.count), from = [Int](repeating: 0, count: points.count)
        best[0] = 0
        var edges: [(Int, Int)] = []
        for step in points.indices {
            var next = -1
            for i in points.indices where !inTree[i] && (next < 0 || best[i] < best[next]) { next = i }
            inTree[next] = true
            if step > 0 { edges.append((from[next], next)) }
            for i in points.indices where !inTree[i] {
                let d = distance(points[next], points[i])
                if d < best[i] { best[i] = d; from[i] = next }
            }
        }
        return edges
    }

    /// For each part, the crossings of its ratsnest lines with lines of other nets, per line.
    static func crossings(_ index: BoardIndex, _ lines: [Line]) -> [ObjectEvaluation] {
        var grid = SpatialGrid(cell: 2_000_000)
        for (i, l) in lines.enumerated() { grid.insert(i, Box([l.a, l.b])!) }
        var count = [Int](repeating: 0, count: lines.count)
        for (i, l) in lines.enumerated() {
            for j in grid.query(Box([l.a, l.b])!) where j > i {
                let m = lines[j]
                guard m.net != l.net, !Set([l.a, l.b]).contains(m.a), !Set([l.a, l.b]).contains(m.b),
                      Geometry.segmentsIntersect(l.a, l.b, m.a, m.b) else { continue }
                count[i] += 1; count[j] += 1
            }
        }
        var byPart: [String: [Int]] = [:]
        for (i, l) in lines.enumerated() { for p in l.parts { byPart[p, default: []].append(i) } }
        let parts = byPart.keys.sorted(by: NaturalOrder.less)
        return parts.map { part in
            let mine = byPart[part]!
            let total = mine.reduce(0) { $0 + count[$1] }
            let perLine = Double(total) / Double(mine.count)
            let worst = mine.max { (count[$0], $1) < (count[$1], $0) }!
            let location = index.partBox(part).map { Location(layer: nil, point: $0.centre, box: $0) }
            return ObjectEvaluation(
                kind: "part", name: part, weight: 1 / Double(parts.count),
                measurements: [Measurement(metric: "crossings", value: perLine, reference: plural(mine.count, "connection"),
                                           locations: [Location(layer: nil, point: lines[worst].a, box: Box([lines[worst].a, lines[worst].b]))],
                                           message: "\(part)'s \(plural(mine.count, "connection")) cross other nets' connections \(plural(total, "time")) (\(round2(perLine)) per connection); the worst, on \(lines[worst].net), crosses \(count[worst])")],
                weightKey: "crossings", location: location)
        }
    }

    // MARK: Congestion

    /// Routing demand against capacity in square cells: each net's estimated wire length spread evenly over the box
    /// of its pads, against the track length the routing layers can hold at the board's preferred width and
    /// clearance. The 95th percentile of the cells inside the outline is scored.
    static func congestion(_ index: BoardIndex, cell: Double, planeCoverage: Double) -> ObjectEvaluation? {
        let board = index.board
        guard let outline = board.outline, let box = outline.box else { return nil }
        let boardArea = abs(Geometry.signedArea(outline.outer)) - outline.holes.reduce(0) { $0 + abs(Geometry.signedArea($1)) }
        guard boardArea > 0 else { return nil }

        // Routing layers: every copper layer but planes, a plane being a layer mostly covered by pours that carries
        // little track.
        var poured: [String: Double] = [:], tracked: [String: Double] = [:]
        for zone in board.zones { for r in zone.fill { poured[zone.layer, default: 0] += abs(Geometry.signedArea(r.outer)) } }
        for t in board.tracks { tracked[t.layer, default: 0] += index.segmentLength(t) }
        let totalTrack = tracked.values.reduce(0, +)
        let routing = board.copperLayers.filter { l in
            !((poured[l] ?? 0) / boardArea >= planeCoverage && (totalTrack == 0 || (tracked[l] ?? 0) / totalTrack < 0.1))
        }
        guard !routing.isEmpty else { return nil }
        let rules = index.fabRules
        let pitch = (rules.trackWidth.preferred ?? rules.trackWidth.minimum) + (rules.clearance.preferred ?? rules.clearance.minimum)

        let nx = max(1, Int((Double(box.width) / cell).rounded(.up))), ny = max(1, Int((Double(box.height) / cell).rounded(.up)))
        var demand = [Double](repeating: 0, count: nx * ny)
        for net in routedNets(index) {
            let points = index.padsByNet[net]!.map { board.pads[$0].position }
            let length = RoutingEconomy.octilinearMST(points)
            guard length > 0, let b = Box(points) else { continue }
            // A box thinner than a cell still needs a cell's width of room.
            let w = max(Double(b.width), cell), h = max(Double(b.height), cell)
            let x0 = Double(b.minX + b.maxX) / 2 - w / 2, y0 = Double(b.minY + b.maxY) / 2 - h / 2
            let density = length / (w * h)
            let i0 = max(0, Int((x0 - Double(box.minX)) / cell)), i1 = min(nx - 1, Int((x0 + w - Double(box.minX)) / cell))
            let j0 = max(0, Int((y0 - Double(box.minY)) / cell)), j1 = min(ny - 1, Int((y0 + h - Double(box.minY)) / cell))
            guard i0 <= i1, j0 <= j1 else { continue }
            for i in i0...i1 {
                let cx = Double(box.minX) + Double(i) * cell
                let ox = min(cx + cell, x0 + w) - max(cx, x0)
                guard ox > 0 else { continue }
                for j in j0...j1 {
                    let cy = Double(box.minY) + Double(j) * cell
                    let oy = min(cy + cell, y0 + h) - max(cy, y0)
                    if oy > 0 { demand[j * nx + i] += density * ox * oy }
                }
            }
        }
        let capacity = Double(routing.count) * cell * cell / pitch
        var cells: [(ratio: Double, centre: Point)] = []
        for j in 0..<ny {
            for i in 0..<nx {
                let centre = Point(box.minX + Int64((Double(i) + 0.5) * cell), box.minY + Int64((Double(j) + 0.5) * cell))
                guard outline.contains(centre) else { continue }
                cells.append((demand[j * nx + i] / capacity, centre))
            }
        }
        guard !cells.isEmpty else { return nil }
        let sorted = cells.enumerated().sorted { a, b in (a.element.ratio, a.offset) < (b.element.ratio, b.offset) }.map(\.element)
        let p95 = sorted[min(sorted.count - 1, Int((0.95 * Double(sorted.count)).rounded(.down)))].ratio
        let hottest = sorted.last!
        let half = Int64(cell / 2)
        return ObjectEvaluation(
            kind: "board", name: "routing_demand", weight: 1,
            measurements: [Measurement(
                metric: "congestion", value: p95,
                reference: "\(routing.count) routing layers, \(formatMM(pitch, 3)) mm track pitch, \(formatMM(cell, 1)) mm cells",
                locations: [Location(layer: nil, point: hottest.centre, box: Box(minX: hottest.centre.x - half, minY: hottest.centre.y - half,
                                                                                    maxX: hottest.centre.x + half, maxY: hottest.centre.y + half))],
                message: "The busiest 5% of the board needs \(Int((p95 * 100).rounded()))% or more of its routing capacity; the busiest cell needs \(Int((hottest.ratio * 100).rounded()))%")],
            weightKey: "congestion")
    }

    // MARK: Sheets

    /// How tightly the parts of each schematic sheet sit together: for each part, the share of its nearest parts that
    /// are on its own sheet, averaged over the sheet. Connectors, test points, decoupling capacitors (which belong
    /// beside the IC they serve) and parts without electrical pads are left out.
    static func clustering(_ index: BoardIndex, neighbours k: Int) -> [ObjectEvaluation] {
        var parts: [(ref: String, sheet: String, centre: Point, box: Box)] = []
        for c in index.board.components {
            guard let sheet = c.sheet, let box = index.partBox(c.refdes), !(index.padsByPart[c.refdes] ?? []).isEmpty,
                  ![.connector, .decouplingCapacitor].contains(index.intent.parts[c.refdes]?.role),
                  ![.connector, .testPoint, .mechanical, .netTie].contains(c.kind) else { continue }
            parts.append((c.refdes, sheet, box.centre, box))
        }
        let bySheet = Dictionary(grouping: parts.indices, by: { parts[$0].sheet })
        let sheets = bySheet.keys.sorted(by: NaturalOrder.less).filter { bySheet[$0]!.count >= 3 }
        guard sheets.count >= 2 else { return [] }
        let total = sheets.reduce(0) { $0 + bySheet[$1]!.count }
        return sheets.map { sheet in
            let members = bySheet[sheet]!
            let n = min(k, members.count - 1)
            var shares: [(share: Double, part: Int)] = []
            for i in members {
                let nearest = parts.indices.filter { $0 != i }
                    .map { (d: distance(parts[i].centre, parts[$0].centre), j: $0) }
                    .sorted { ($0.d, $0.j) < ($1.d, $1.j) }.prefix(n)
                shares.append((Double(nearest.filter { parts[$0.j].sheet == sheet }.count) / Double(n), i))
            }
            let value = 100 * shares.reduce(0) { $0 + $1.share } / Double(shares.count)
            let strays = shares.sorted { ($0.share, $0.part) < ($1.share, $1.part) }.prefix { $0.share < 0.5 }
            let box = members.dropFirst().reduce(parts[members[0]].box) { $0.union(parts[$1].box) }
            let strayText = strays.isEmpty ? "" : "; mostly among other sheets' parts: " + strays.prefix(5).map { parts[$0.part].ref }.joined(separator: ", ")
            return ObjectEvaluation(
                kind: "sheet", name: sheet, weight: Double(members.count) / Double(total),
                measurements: [Measurement(metric: "clustering", value: value, reference: "\(plural(members.count, "part")), \(n) nearest each",
                                           locations: strays.prefix(10).map { Location(layer: nil, point: parts[$0.part].centre, box: parts[$0.part].box) },
                                           message: "On average \(Int(value.rounded()))% of the \(n) parts nearest each part of sheet \(sheet) are on the same sheet\(strayText)")],
                weightKey: "sheet", location: Location(layer: nil, point: box.centre, box: box))
        }
    }

    // MARK: Connectors and crystals

    /// Distance from each connector's pads to the nearest board edge.
    static func connectors(_ index: BoardIndex) -> [ObjectEvaluation] {
        guard let outline = index.board.outline else { return [] }
        let refs = index.board.components.filter { c in
            (index.intent.parts[c.refdes]?.role == .connector || c.kind == .connector) && !(index.padsByPart[c.refdes] ?? []).isEmpty
        }.map(\.refdes).sorted(by: NaturalOrder.less)
        var result: [ObjectEvaluation] = []
        for ref in refs {
            guard let box = index.partBox(ref) else { continue }
            let corners = [Point(box.minX, box.minY), Point(box.maxX, box.minY), Point(box.maxX, box.maxY), Point(box.minX, box.maxY)]
            var best = Double.infinity
            for ring in [outline.outer] + outline.holes where ring.count >= 2 {
                for i in ring.indices {
                    let a = ring[i], b = ring[(i + 1) % ring.count]
                    for k in corners.indices { best = min(best, Geometry.segmentDistance(a, b, corners[k], corners[(k + 1) % 4])) }
                }
            }
            // Pads over or past the edge count as at the edge.
            if !corners.allSatisfy(outline.contains) { best = 0 }
            result.append(ObjectEvaluation(
                kind: "connector", name: ref, weight: 1 / Double(refs.count),
                measurements: [Measurement(metric: "edge_distance", value: best / 1e6, reference: nil,
                                           locations: [Location(layer: nil, point: box.centre, box: box)],
                                           message: "\(ref)'s pads are \(formatMM(best, 2)) mm from the board edge")],
                weightKey: "connector"))
        }
        return result.map { var e = $0; e.weight = 1 / Double(result.count); return e }
    }

    /// For each crystal or oscillator, the straight distance from its signal pads to the IC pins they connect to; the
    /// farther pad counts.
    static func crystals(_ index: BoardIndex) -> [ObjectEvaluation] {
        let board = index.board
        let refs = board.components.filter { c in
            index.intent.parts[c.refdes]?.role == .crystal || [.crystal, .resonator, .oscillator].contains(c.kind)
        }.map(\.refdes).sorted(by: NaturalOrder.less)
        var result: [ObjectEvaluation] = []
        func isIC(_ ref: String) -> Bool { index.component(ref)?.kind == .ic || (index.component(ref)?.kind == nil && ref.uppercased().hasPrefix("U")) }
        /// IC pads on the net, or across a two-pad resistor or ferrite bead on it.
        func icPads(_ net: String, from ref: String) -> [Int] {
            let direct = (index.padsByNet[net] ?? []).filter { board.pads[$0].component != ref && isIC(board.pads[$0].component) }
            if !direct.isEmpty { return direct }
            var across: [Int] = []
            for j in index.padsByNet[net] ?? [] {
                let other = board.pads[j].component
                guard other != ref, [.resistor, .ferriteBead].contains(index.component(other)?.kind), (index.padsByPart[other] ?? []).count == 2,
                      let far = (index.padsByPart[other] ?? []).first(where: { $0 != j }), let farNet = board.pads[far].net else { continue }
                across += (index.padsByNet[farNet] ?? []).filter { isIC(board.pads[$0].component) }
            }
            return across
        }
        let outputs: Set<String> = ["OUT", "OUTPUT", "CLKOUT", "CLK_OUT", "FOUT", "F_OUT", "CLK"]
        for ref in refs {
            var worst: (d: Double, pad: Int, to: Int)?
            let own = index.padsByPart[ref] ?? []
            // An oscillator's output is the pin that matters; a crystal's two pins both do.
            let driven = own.filter { outputs.contains((board.pads[$0].pin ?? "").uppercased()) }
            for i in driven.isEmpty ? own : driven {
                guard let net = board.pads[i].net, ![.ground, .powerRail].contains(index.intent.nets[net]?.role) else { continue }
                let ic = icPads(net, from: ref)
                guard let nearest = ic.min(by: { (distance(board.pads[i].position, board.pads[$0].position), $0)
                                                  < (distance(board.pads[i].position, board.pads[$1].position), $1) }) else { continue }
                let d = distance(board.pads[i].position, board.pads[nearest].position)
                if worst == nil || d > worst!.d { worst = (d, i, nearest) }
            }
            guard let worst else { continue }
            let a = board.pads[worst.pad], b = board.pads[worst.to]
            result.append(ObjectEvaluation(
                kind: "crystal", name: ref, weight: 1,
                measurements: [Measurement(metric: "crystal_distance", value: worst.d / 1e6, reference: "to \(b.name)",
                                           locations: [Location(layer: nil, point: a.position, box: Box([a.position, b.position]))],
                                           message: "\(a.name) is \(formatMM(worst.d, 2)) mm from \(b.name), the IC pin it drives")],
                weightKey: "crystal"))
        }
        return result.map { var e = $0; e.weight = 1 / Double(result.count); return e }
    }
}

extension Box {
    var centre: Point { Point(minX + (maxX - minX) / 2, minY + (maxY - minY) / 2) }
}
