import BoardModel
import Foundation

/// One net's copper as a graph of points, for path lengths, loop areas, resistances and currents.
///
/// - Track pieces are chains of edges between their ends and any junction along them (a track ending on
///   another's side, a via on a track).
/// - A via or a plated pad is one node per layer, joined by vertical edges through its barrel.
/// - A pad is entered at its centre; a via at its centre.
/// - A pour joins everything that touches it with straight lines: a geometric estimate that ignores
///   holes and necks in the pour. Those lines are not stored; path searches cross a pour in one hop from
///   any contact to any other.
struct CopperGraph {
    enum Kind: Equatable { case track, barrel, pad, pour, contact }

    struct Edge {
        var to: Int
        var length: Double          // nm
        var resistance: Double      // Ω
        var kind: Kind
        /// Track width, nm; 0 for anything wider than a track.
        var width: Double = 0
        /// The board via an edge goes through, for barrel edges.
        var via: Int? = nil
        /// The pour island an edge crosses, for pour edges: its position in `islands`.
        var island: Int? = nil
    }

    struct Island {
        let layer: String
        let nodes: [Int]
    }

    struct Node {
        var point: Point
        var layer: String
        var pad: Int? = nil
        var via: Int? = nil
    }

    let net: String
    private(set) var nodes: [Node] = []
    private(set) var edges: [[Edge]] = []
    /// Board pad index → its nodes, one per layer.
    private(set) var padNodes: [Int: [Int]] = [:]
    /// Board via index → its nodes, one per layer.
    private(set) var viaNodes: [Int: [Int]] = [:]
    /// Board track index → the nodes along it.
    private(set) var trackNodes: [Int: [Int]] = [:]
    /// Pour islands with the nodes touching them, and the islands each node touches.
    private(set) var islands: [Island] = []
    private(set) var nodeIslands: [[Int]] = []
    /// Pour islands, by layer and position in the index's island list → their position in `islands`.
    private(set) var islandIDs: [NetLayer: [Int: Int]] = [:]
    /// Contact size used for spreading resistance across a pour, nm.
    static let pourContact = 500_000.0

    private mutating func add(_ node: Node) -> Int {
        nodes.append(node); edges.append([])
        return nodes.count - 1
    }

    private mutating func link(_ a: Int, _ b: Int, length: Double, resistance: Double, kind: Kind, width: Double = 0, via: Int? = nil) {
        guard a != b else { return }
        edges[a].append(Edge(to: b, length: length, resistance: resistance, kind: kind, width: width, via: via))
        edges[b].append(Edge(to: a, length: length, resistance: resistance, kind: kind, width: width, via: via))
    }

    init(net: String, index: BoardIndex, physical: Physical, tolerance: Int64 = Connectivity.defaultTolerance) {
        self.net = net
        self.physical = physical
        let board = index.board
        let order = Dictionary(uniqueKeysWithValues: board.copperLayers.enumerated().map { ($1, $0) })
        func stacked(_ layers: [String]) -> [String] {
            Array(Set(layers)).sorted { (order[$0] ?? 99, $0) < (order[$1] ?? 99, $1) }
        }

        // Pads: one node per layer; a plated hole joins its layers.
        for p in index.padsByNet[net] ?? [] {
            let pad = board.pads[p]
            let layers = stacked(pad.shapes.flatMap(\.layers))
            let ids = layers.map { add(Node(point: pad.position, layer: $0, pad: p)) }
            padNodes[p] = ids
            if pad.joinsLayers {
                for (a, b) in zip(ids, ids.dropFirst()) {
                    let span = physical.span(nodes[a].layer, nodes[b].layer)
                    let r = pad.drill.map { physical.barrelResistance(span: span, drill: $0) } ?? 0
                    link(a, b, length: span, resistance: r.isFinite ? r : 0, kind: .barrel)
                }
            }
        }
        // Vias: one node per layer, chained through the barrel.
        for v in index.viasByNet[net] ?? [] {
            let via = board.vias[v]
            let ids = stacked(via.layers).map { add(Node(point: via.position, layer: $0, via: v)) }
            viaNodes[v] = ids
            for (a, b) in zip(ids, ids.dropFirst()) {
                let span = physical.span(nodes[a].layer, nodes[b].layer)
                link(a, b, length: span, resistance: physical.barrelResistance(span: span, drill: via.drill), kind: .barrel, via: v)
            }
        }
        // Track ends, merged where pieces meet end to end.
        struct Key: Hashable { let point: Point; let layer: String }
        var ends: [Key: Int] = [:]
        let tracks = index.segmentsByNet[net] ?? []
        for t in tracks {
            let s = board.tracks[t]
            for p in [s.start, s.end] where ends[Key(point: p, layer: s.layer)] == nil {
                ends[Key(point: p, layer: s.layer)] = add(Node(point: p, layer: s.layer))
            }
        }

        // A grid of nodes per layer for neighbourhood queries.
        let cell: Int64 = 1_000_000
        struct CellKey: Hashable { let layer: String; let x: Int64; let y: Int64 }
        var grid: [CellKey: [Int]] = [:]
        func cellOf(_ v: Int64) -> Int64 { v >= 0 ? v / cell : (v - cell + 1) / cell }
        for (i, n) in nodes.enumerated() { grid[CellKey(layer: n.layer, x: cellOf(n.point.x), y: cellOf(n.point.y)), default: []].append(i) }
        /// Nodes in the cells within `reach` of a point, in index order.
        func near(_ p: Point, _ layer: String, _ reach: Int64) -> [Int] {
            var found: [Int] = []
            for cx in cellOf(p.x - reach)...cellOf(p.x + reach) {
                for cy in cellOf(p.y - reach)...cellOf(p.y + reach) { found += grid[CellKey(layer: layer, x: cx, y: cy)] ?? [] }
            }
            return found.sorted()
        }

        // Track chains: each piece runs through its ends and every track end or via lying along it.
        for t in tracks {
            let s = board.tracks[t]
            let a = ends[Key(point: s.start, layer: s.layer)]!, b = ends[Key(point: s.end, layer: s.layer)]!
            let dx = Double(s.end.x - s.start.x), dy = Double(s.end.y - s.start.y)
            let length2 = dx * dx + dy * dy
            var stops: [(t: Double, node: Int)] = [(0, a), (1, b)]
            if length2 > 0 {
                let reachAlong = Double(s.width) / 2 + Double(tolerance)
                let box = Box(minX: min(s.start.x, s.end.x), minY: min(s.start.y, s.end.y), maxX: max(s.start.x, s.end.x), maxY: max(s.start.y, s.end.y))
                let mid = Point((box.minX + box.maxX) / 2, (box.minY + box.maxY) / 2)
                let half = max(box.width, box.height) / 2 + Int64(reachAlong)
                for other in near(mid, s.layer, half) where other != a && other != b {
                    let n = nodes[other]
                    guard n.pad == nil else { continue }
                    let reach = n.via.map { reachAlong + Double(board.vias[$0].diameter) / 2 } ?? reachAlong
                    guard Geometry.pointSegmentDistance(n.point, s.start, s.end) <= reach else { continue }
                    let u = (Double(n.point.x - s.start.x) * dx + Double(n.point.y - s.start.y) * dy) / length2
                    guard u > 0, u < 1 else { continue }
                    stops.append((u, other))
                }
            }
            stops.sort { ($0.t, $0.node) < ($1.t, $1.node) }
            trackNodes[t] = stops.map(\.node)
            let total = length2.squareRoot()
            for (p, q) in zip(stops, stops.dropFirst()) {
                let length = (q.t - p.t) * total
                link(p.node, q.node, length: length, resistance: physical.trackResistance(length: length, width: Double(s.width), layer: s.layer),
                     kind: .track, width: Double(s.width))
            }
        }

        // Contacts on one layer: track ends, vias and pads that touch without sharing a node.
        let rs = Dictionary(uniqueKeysWithValues: board.copperLayers.map { ($0, physical.sheetResistance($0)) })
        func contactResistance(_ distance: Double, across width: Double, layer: String) -> Double {
            (rs[layer] ?? 0) * distance / max(width, 1)
        }
        let halfWidth: [Int: Int64] = {
            var m: [Int: Int64] = [:]
            for t in tracks { let s = board.tracks[t]; for k in [s.start, s.end] { let n = ends[Key(point: k, layer: s.layer)]!; m[n] = max(m[n] ?? 0, s.width / 2) } }
            return m
        }()
        func reachOf(_ i: Int) -> Int64 {
            if let v = nodes[i].via { return board.vias[v].diameter / 2 }
            return halfWidth[i] ?? 0
        }
        // Pads by layer with their shapes.
        for layer in board.copperLayers {
            let key = NetLayer(net: net, layer: layer)
            for entry in index.padShapes[key] ?? [] {
                guard let padNode = padNodes[entry.pad]?.first(where: { nodes[$0].layer == key.layer }) else { continue }
                let pad = board.pads[entry.pad]
                let across = Double(min(entry.box.width, entry.box.height))
                let centre = Point((entry.box.minX + entry.box.maxX) / 2, (entry.box.minY + entry.box.maxY) / 2)
                let radius = max(entry.box.width, entry.box.height) / 2 + 1_000_000
                for other in near(centre, key.layer, radius) where nodes[other].pad == nil {
                    let n = nodes[other]
                    let probe = Shape(core: [n.point], radius: reachOf(other))
                    guard Geometry.touches(probe, entry.shape, tolerance: tolerance) else { continue }
                    let d = distance(n.point, pad.position)
                    link(other, padNode, length: d, resistance: contactResistance(d, across: across, layer: key.layer), kind: .pad)
                }
                // Pads touching pads of the same net.
                for other in near(centre, key.layer, radius) where nodes[other].pad != nil && nodes[other].pad! > entry.pad {
                    let otherPad = nodes[other].pad!
                    guard let otherShape = index.padShapes[key]?.first(where: { $0.pad == otherPad }),
                          Geometry.touches(entry.shape, otherShape.shape, tolerance: tolerance) else { continue }
                    let d = distance(pad.position, board.pads[otherPad].position)
                    link(other, padNode, length: d, resistance: contactResistance(d, across: across, layer: key.layer), kind: .pad)
                }
            }
        }
        // Track ends on vias or on other track ends they overlap.
        for (i, n) in nodes.enumerated() where n.pad == nil && n.via == nil {
            let r = reachOf(i)
            for other in near(n.point, n.layer, r + 1_000_000) where other > i || nodes[other].via != nil {
                let m = nodes[other]
                guard m.pad == nil, other != i else { continue }
                let d = distance(n.point, m.point)
                guard d <= Double(r + reachOf(other) + tolerance), !edges[i].contains(where: { $0.to == other }) else { continue }
                link(i, other, length: d, resistance: contactResistance(d, across: Double(2 * max(r, reachOf(other))), layer: n.layer), kind: .contact)
            }
        }

        // Pours: everything touching an island is joined to everything else touching it.
        for layer in board.copperLayers {
            let key = NetLayer(net: net, layer: layer)
            for (k, island) in (index.islandIndexes[key] ?? []).enumerated() {
                var touching: [Int] = []
                for (i, n) in nodes.enumerated() where n.layer == key.layer {
                    if let p = n.pad {
                        guard let shape = index.padShapes[key]?.first(where: { $0.pad == p }) else { continue }
                        if island.touches(shape.shape, tolerance: tolerance) { touching.append(i) }
                    } else if island.touches(Shape(core: [n.point], radius: reachOf(i)), tolerance: tolerance) {
                        touching.append(i)
                    }
                }
                guard !touching.isEmpty else { continue }
                islandIDs[key, default: [:]][k] = islands.count
                islands.append(Island(layer: key.layer, nodes: touching))
            }
        }
        nodeIslands = [[Int]](repeating: [], count: nodes.count)
        for (id, island) in islands.enumerated() { for n in island.nodes { nodeIslands[n].append(id) } }
    }

    private let physical: Physical

    /// The straight line across pour island `id` from node `a` to node `b`.
    func pourEdge(_ id: Int, from a: Int, to b: Int) -> Edge {
        let d = distance(nodes[a].point, nodes[b].point)
        let r = physical.pourResistance(distance: d, contact: Self.pourContact, layer: islands[id].layer)
        return Edge(to: b, length: d, resistance: r, kind: .pour, island: id)
    }

    /// Every node joined to `starts` by copper.
    func connected(to starts: [Int]) -> Set<Int> {
        var reached = Set(starts), queue = starts, islandDone = Set<Int>()
        while let n = queue.popLast() {
            for e in edges[n] where reached.insert(e.to).inserted { queue.append(e.to) }
            for id in nodeIslands[n] where islandDone.insert(id).inserted {
                for m in islands[id].nodes where reached.insert(m).inserted { queue.append(m) }
            }
        }
        return reached
    }

    // MARK: Paths

    struct Paths {
        var distance: [Double]
        /// For each reached node, the node it was reached from and the edge used.
        var previous: [(node: Int, edge: Edge)?]
        /// Reached nodes in the order they were settled: every node comes after the node it was reached from.
        var order: [Int]
    }

    /// Dijkstra from a set of start nodes; `cost` weighs each edge and must not shrink when a straight line across a
    /// pour is split in two (length and spreading resistance both qualify).
    ///
    /// A node reached across a pour does not cross that pour again: going straight from where it was entered is never
    /// longer. That keeps a pour with thousands of contacts from costing thousands squared per search.
    func shortest(from starts: [Int], cost: (Edge) -> Double) -> Paths {
        var distance = [Double](repeating: .infinity, count: nodes.count)
        var previous = [(node: Int, edge: Edge)?](repeating: nil, count: nodes.count)
        var heap = MinHeap()
        var settled = [Bool](repeating: false, count: nodes.count), order: [Int] = []
        for s in starts { distance[s] = 0; heap.push(0, s) }
        func relax(_ n: Int, _ d: Double, _ e: Edge) {
            let nd = d + cost(e)
            if nd < distance[e.to] { distance[e.to] = nd; previous[e.to] = (n, e); heap.push(nd, e.to) }
        }
        while let (d, n) = heap.pop() {
            guard !settled[n], d <= distance[n] else { continue }
            settled[n] = true; order.append(n)
            for e in edges[n] where !settled[e.to] { relax(n, d, e) }
            let arrivedBy = previous[n]?.edge.island
            for id in nodeIslands[n] where id != arrivedBy {
                for m in islands[id].nodes where !settled[m] && distance[m] > d { relax(n, d, pourEdge(id, from: n, to: m)) }
            }
        }
        return Paths(distance: distance, previous: previous, order: order)
    }

    /// The nodes and edges from the start set to `target`, start first.
    func path(to target: Int, in paths: Paths) -> (nodes: [Int], edges: [Edge]) {
        guard paths.distance[target].isFinite else { return ([], []) }
        var nodeList = [target], edgeList: [Edge] = []
        var n = target
        while let step = paths.previous[n] { edgeList.append(step.edge); nodeList.append(step.node); n = step.node }
        return (nodeList.reversed(), edgeList.reversed())
    }

    /// Nodes of the pads of a part on this net.
    func nodes(ofPads pads: [Int]) -> [Int] { pads.flatMap { padNodes[$0] ?? [] } }
}

func distance(_ a: Point, _ b: Point) -> Double {
    let dx = Double(a.x - b.x), dy = Double(a.y - b.y)
    return (dx * dx + dy * dy).squareRoot()
}

/// A binary heap of (key, value), smallest key first; ties by value so runs are deterministic.
struct MinHeap {
    private var items: [(Double, Int)] = []
    mutating func push(_ key: Double, _ value: Int) {
        items.append((key, value))
        var i = items.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            guard less(items[i], items[parent]) else { break }
            items.swapAt(i, parent); i = parent
        }
    }
    mutating func pop() -> (Double, Int)? {
        guard let top = items.first else { return nil }
        let last = items.removeLast()
        if !items.isEmpty {
            items[0] = last
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var m = i
                if l < items.count, less(items[l], items[m]) { m = l }
                if r < items.count, less(items[r], items[m]) { m = r }
                if m == i { break }
                items.swapAt(i, m); i = m
            }
        }
        return top
    }
    private func less(_ a: (Double, Int), _ b: (Double, Int)) -> Bool { a.0 != b.0 ? a.0 < b.0 : a.1 < b.1 }
}
