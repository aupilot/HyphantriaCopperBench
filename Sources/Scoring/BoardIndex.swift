import BoardModel
import Foundation
import Intent

/// Where a finding points: a layer and a point, and the box around everything involved.
public struct Location: Sendable, Equatable {
    public var layer: String?
    public var point: Point
    public var box: Box?
    public init(layer: String?, point: Point, box: Box? = nil) { self.layer = layer; self.point = point; self.box = box }
}

public enum ViaClass: String, Sendable, CaseIterable {
    /// Joins a heat source's hot pad to copper on another layer: it sits in the pad or within the rubric's reach
    /// of it, on its net. A via inside any large pad of its own net counts too.
    case thermal
    /// Joins a pad or track only to a pour or plane: stitching and plane fan-out.
    case plane
    /// Every other via: a layer change in a route.
    case routing
}

struct NetLayer: Hashable {
    let net: String
    let layer: String
}

/// Copper graphs built on first use and shared by every category of one run.
final class GraphCache: @unchecked Sendable {
    private var graphs: [String: CopperGraph] = [:]
    private var flows: [String: CurrentFlow?] = [:]
    func graph(_ net: String, _ make: () -> CopperGraph) -> CopperGraph {
        if let g = graphs[net] { return g }
        let g = make()
        graphs[net] = g
        return g
    }
    func flow(_ net: String, _ make: () -> CurrentFlow?) -> CurrentFlow? {
        if let f = flows[net] { return f }
        let f = make()
        flows[net] = .some(f)
        return f
    }
}

/// Lookups the metrics share, built once per board.
struct BoardIndex {
    let board: Board
    let intent: DesignIntent
    let physical: Physical
    let components: [String: Component]
    /// Representative current of each class, A.
    let classCurrents: [CurrentClass: Double]
    /// How far from a hot pad a via still counts as its thermal via, nm.
    let thermalViaReach: Int64
    /// Pad indices by part, electrical pads only.
    let padsByPart: [String: [Int]]
    /// Hot pads of each heat source: pads marked exposed, or pads at least the rubric's thermal pad area.
    let hotPads: [String: [Int]]
    private let graphs = GraphCache()
    let unrouted: [String: Int]
    let padCount: [String: Int]
    let padsByNet: [String: [Int]]
    let segmentsByNet: [String: [Int]]
    let viasByNet: [String: [Int]]
    let padShapes: [NetLayer: [(pad: Int, shape: Shape, box: Box)]]
    let islands: [NetLayer: [(region: Region, box: Box)]]
    /// The same islands, indexed for fast containment and contact tests.
    let islandIndexes: [NetLayer: [RegionIndex]]
    let netsWithPours: Set<String>
    let viaClasses: [ViaClass]
    /// The fab rules DFM margin measures against.
    let fabRules: FabRules

    init(board: Board, connectivity: ConnectivityResult, rubric: Rubric, intent: DesignIntent) {
        self.board = board
        self.intent = intent
        physical = Physical(board: board, defaults: rubric.physical)
        fabRules = FabRules(board: board, profile: rubric.fabProfile)
        components = Dictionary(board.components.map { ($0.refdes, $0) }, uniquingKeysWith: { a, _ in a })
        classCurrents = rubric.classCurrents
        let thermalPadMinArea = rubric.thermalPadMinArea
        unrouted = Dictionary(connectivity.nets.map { ($0.net, $0.unrouted) }, uniquingKeysWith: { a, _ in a })
        padCount = Dictionary(connectivity.nets.map { ($0.net, $0.pads) }, uniquingKeysWith: { a, _ in a })

        var pads: [String: [Int]] = [:], segments: [String: [Int]] = [:], vias: [String: [Int]] = [:]
        var shapes: [NetLayer: [(pad: Int, shape: Shape, box: Box)]] = [:]
        for (i, pad) in board.pads.enumerated() {
            guard let net = pad.net else { continue }
            pads[net, default: []].append(i)
            for s in pad.shapes {
                guard let box = s.shape.box else { continue }
                for layer in s.layers { shapes[NetLayer(net: net, layer: layer), default: []].append((i, s.shape, box)) }
            }
        }
        for (i, s) in board.tracks.enumerated() { if let net = s.net { segments[net, default: []].append(i) } }
        for (i, v) in board.vias.enumerated() { if let net = v.net { vias[net, default: []].append(i) } }
        var islands: [NetLayer: [(region: Region, box: Box)]] = [:]
        for zone in board.zones {
            guard let net = zone.net else { continue }
            for region in zone.fill { if let box = region.box { islands[NetLayer(net: net, layer: zone.layer), default: []].append((region, box)) } }
        }
        padsByNet = pads; segmentsByNet = segments; viasByNet = vias; padShapes = shapes; self.islands = islands
        islandIndexes = islands.mapValues { list in list.compactMap { RegionIndex($0.region) } }
        netsWithPours = Set(islands.keys.map(\.net))

        // Parts and their hot pads.
        let minArea = thermalPadMinArea * 1e12   // mm² → nm²
        var byPart: [String: [Int]] = [:]
        for (i, pad) in board.pads.enumerated() where pad.kind != .mechanical && pad.net != nil { byPart[pad.component, default: []].append(i) }
        padsByPart = byPart
        var hot: [String: [Int]] = [:]
        for (ref, part) in intent.parts where part.heat == .source {
            let pads = (byPart[ref] ?? []).filter { i in
                board.pads[i].exposed || board.pads[i].shapes.contains { Self.area($0.shape) >= minArea }
            }
            if !pads.isEmpty { hot[ref] = pads.sorted() }
        }
        hotPads = hot

        // Via classes.
        let reach = nm(mm: rubric.thermalViaReach)
        thermalViaReach = reach
        var hotShapes: [String: [(shape: Shape, layers: [String])]] = [:]
        for pads in hot.values {
            for i in pads { for s in board.pads[i].shapes { hotShapes[board.pads[i].net!, default: []].append((s.shape, s.layers)) } }
        }
        var classes: [ViaClass] = []
        for via in board.vias {
            guard let net = via.net else { classes.append(.routing); continue }
            let nearHotPad = via.layers.count >= 2 && (hotShapes[net] ?? []).contains { entry in
                !Set(entry.layers).isDisjoint(with: via.layers) && Geometry.touches(Shape(core: [via.position], radius: 0), entry.shape, tolerance: reach)
            }
            if nearHotPad { classes.append(.thermal); continue }
            let centre = Shape(core: [via.position], radius: 0)
            let inBigPad = via.layers.contains { layer in
                (shapes[NetLayer(net: net, layer: layer)] ?? []).contains { entry in
                    entry.box.intersects(Box(minX: via.position.x, minY: via.position.y, maxX: via.position.x, maxY: via.position.y))
                        && Geometry.touches(centre, entry.shape, tolerance: 0) && Self.area(entry.shape) >= minArea
                }
            }
            if inBigPad { classes.append(.thermal); continue }
            let disk = via.shape
            let onPour = via.layers.contains { layer in
                guard let box = disk.box else { return false }
                return (islands[NetLayer(net: net, layer: layer)] ?? []).contains { $0.box.intersects(box) && Geometry.touches(disk, $0.region, tolerance: 0) }
            }
            classes.append(onPour ? .plane : .routing)
        }
        viaClasses = classes
    }

    /// The copper graph of a net, built once per run.
    func graph(_ net: String) -> CopperGraph {
        graphs.graph(net) { CopperGraph(net: net, index: self, physical: physical) }
    }

    /// How the class current spreads through a power net, worked out once per run.
    func flow(_ net: String, current: Double) -> CurrentFlow? {
        graphs.flow(net) { CurrentModel.flow(net, current: current, index: self) }
    }

    func component(_ ref: String) -> Component? { components[ref] }
    func classCurrent(_ c: CurrentClass) -> Double { classCurrents[c] ?? 0 }

    /// Box around a part's pad copper: its footprint as far as copper shows it.
    func partBox(_ ref: String) -> Box? {
        let boxes = (padsByPart[ref] ?? []).flatMap { board.pads[$0].shapes.compactMap(\.shape.box) }
        guard let first = boxes.first else { return nil }
        return boxes.dropFirst().reduce(first) { $0.union($1) }
    }

    /// Area of a core grown by its radius, nm².
    static func area(_ shape: Shape) -> Double { shape.area }

    /// The pad of `net` whose copper on `layer` contains the point, if any.
    func pad(containing p: Point, net: String, layer: String) -> Int? {
        let probe = Shape(core: [p], radius: 0)
        for entry in padShapes[NetLayer(net: net, layer: layer)] ?? [] where
            entry.box.minX <= p.x && p.x <= entry.box.maxX && entry.box.minY <= p.y && p.y <= entry.box.maxY {
            if Geometry.touches(probe, entry.shape, tolerance: 0) { return entry.pad }
        }
        return nil
    }

    /// Whether the point lies on a via of `net` (vias span every copper layer they join).
    func onVia(_ p: Point, net: String, layer: String) -> Bool {
        for i in viasByNet[net] ?? [] {
            let v = board.vias[i]
            guard v.layers.contains(layer) else { continue }
            let dx = Double(p.x - v.position.x), dy = Double(p.y - v.position.y)
            if (dx * dx + dy * dy).squareRoot() <= Double(v.diameter) / 2 { return true }
        }
        return false
    }

    /// Box around the pads of a net, and the first pad's position.
    func padLocation(net: String) -> Location? {
        let positions = (padsByNet[net] ?? []).map { board.pads[$0].position }
        guard let first = positions.first else { return nil }
        return Location(layer: nil, point: first, box: Box(positions))
    }

    func segmentLength(_ s: TrackSegment) -> Double {
        let dx = Double(s.end.x - s.start.x), dy = Double(s.end.y - s.start.y)
        return (dx * dx + dy * dy).squareRoot()
    }
}
