import Foundation

public enum PCBCopperID: Hashable, Sendable {
    case pad(ComponentID, FootprintPadID)
    case track(TrackID)
    case segment(TrackID, Int)
    case via(ViaID)
    case polygon(PolygonID)
    case hole(MountingHoleID)
    case fiducial(FiducialID)
    /// Free board artwork on a fabrication or editor layer.
    case graphic(PCBGraphicID)

}

public extension Project {
    func viaType(of via: Via) -> ViaType? { via.padstack ?? constraints.viaType(via.typeID) }
    /// Outer copper diameter in metres; zero for a via whose type is missing.
    func viaDiameter(_ via: Via) -> Double { viaType(of: via)?.diameter.siValue ?? 0 }
    var copperLayers: [String] { (pcbBoard?.layers ?? PCBBoard.standardLayers).filter { $0.hasSuffix(".Cu") } }
    /// The least clearance this net's copper keeps to other nets; checks enforce it.
    func routingClearance(for net: NetID?) -> Double { clearanceRule(for: net).minimum.siValue }
    func clearanceRule(for net: NetID?) -> PCBDimensionRule {
        net.flatMap { netClass(for: $0)?.clearance } ?? constraints.effectiveClearance
    }
    private func netClass(for net: NetID) -> NetClass? {
        guard let assignment = constraints.netAssignments.first(where: { $0.netID == net }) else { return nil }
        return constraints.netClasses.first { $0.id == assignment.netClassID }
    }
}

/// Board copper as checks see it: a point, a centre line or a polygon, grown by
/// `radius`. Plated through-hole copper on several layers is one shape.
public struct PCBCopperShape: Hashable, Sendable {
    public var id: PCBCopperID
    public var netID: NetID?
    public var layers: Set<String>
    public var vertices: [PCBPoint]
    public var radius: Double
    public var holes: [[PCBPoint]] = []
    /// The pad, via or hole centre, or a track segment's start.
    public var anchor: PCBPoint
    /// Which segment of its track this is.
    public var segmentIndex: Int?
}

public extension PCBRouting {
    /// Every pad, via, track segment, plated hole and fiducial on the board.
    static func copperShapes(in project: Project) -> [PCBCopperShape] {
        copper(in: project).map {
            .init(id: $0.id, netID: $0.netID, layers: $0.layers, vertices: $0.shape.vertices.map(\.point), radius: $0.shape.radius,
                  holes: $0.shape.holes.map { $0.map(\.point) }, anchor: $0.anchor.point, segmentIndex: $0.segmentIndex)
        }
    }
}

struct PCBRatsnestAnchor {
    var id: PCBCopperID
    var start: PCBPoint
    var end: PCBPoint
}

struct PCBRatsnestGroup {
    var padIndices: [Int]
    var anchors: [PCBRatsnestAnchor]
}

/// Geometry uses meters. Tracks and vias are exact capsules/disks. Rounded
/// rectangles are a rectangle plus radius; elliptical pads use 96 vertices.
/// Results are derived; they never mutate logical Net endpoints.
public enum PCBRouting {

}

extension PCBRouting {



    /// Airwire anchors include the entire copper connected to each pad island.
    /// `copper` is the net's copper when the caller already has it.
    static func ratsnestGroups(in project: Project, pads: [PCBPadConnection], netID: NetID, pours: PCBPourResult?,
                               copper netCopper: [Copper]? = nil) -> [PCBRatsnestGroup] {
        let items = netCopper ?? copper(in: project, pours: pours).filter { $0.netID == netID }
        var union = CopperUnion(count: items.count)
        let bounds = items.map { $0.shape.bounds.expanded(1e-10) }
        for i in items.indices {
            if Task.isCancelled { return [] }
            for j in items.indices where j > i {
                if items[i].isPlatedSibling(of: items[j]) || (bounds[i].intersects(bounds[j]) && !items[i].layers.isDisjoint(with: items[j].layers)
                   && items[i].shape.distance(to: items[j].shape) <= 1e-10) { union.join(i, j) }
            }
        }
        for group in pours?.padGroups[netID] ?? [] {
            let members = items.indices.filter { group.contains(items[$0].id) }
            if let first = members.first { for index in members.dropFirst() { union.join(first, index) } }
        }
        var padGroups: [Int: [Int]] = [:]
        for (index, pad) in pads.enumerated() {
            if let item = items.firstIndex(where: { $0.id == .pad(pad.componentID, pad.padID) }) {
                padGroups[union.root(item), default: []].append(index)
            }
        }
        return padGroups.map { root, indices in
            PCBRatsnestGroup(padIndices: indices,
                             anchors: items.indices.filter { union.root($0) == root }.map { ratsnestAnchor(items[$0]) })
        }.sorted { $0.padIndices[0] < $1.padIndices[0] }
    }

    private static func ratsnestAnchor(_ item: Copper) -> PCBRatsnestAnchor {
        if case .track(let id) = item.id, let index = item.segmentIndex {
            return .init(id: .segment(id, index), start: item.shape.vertices[0].point, end: item.shape.vertices[1].point)
        }
        return .init(id: item.id, start: item.anchor.point, end: item.anchor.point)
    }

    /// Pad/via centers and track centerlines are routable anchors, including segment interiors.
    static func closestRatsnestPoints(_ from: PCBRatsnestAnchor, _ to: PCBRatsnestAnchor) -> (from: PCBPoint, to: PCBPoint, distance: Double) {
        let a = Vector(from.start), b = Vector(from.end), c = Vector(to.start), d = Vector(to.end)
        var candidates = [(a, closest(a, c, d)), (b, closest(b, c, d)),
                          (closest(c, a, b), c), (closest(d, a, b), d)]
        let ab = b - a, cd = d - c, ac = c - a, determinant = ab.cross(cd)
        if abs(determinant) > 1e-24 {
            let t = ac.cross(cd) / determinant, u = ac.cross(ab) / determinant
            if (0...1).contains(t), (0...1).contains(u) {
                let crossing = Vector(x: a.x + t * ab.x, y: a.y + t * ab.y)
                candidates.append((crossing, crossing))
            }
        }
        let best = candidates.min { ($0.0 - $0.1).length < ($1.0 - $1.1).length }!
        return (best.0.point, best.1.point, (best.0 - best.1).length)
    }

    struct Copper: Sendable {
        let id: PCBCopperID
        let netID: NetID?
        let layers: Set<String>
        let shape: Shape
        let anchor: Vector
        var segmentIndex: Int? = nil
        /// A plated through-hole pad's items on different layers are one conductor.
        var joinsLayers = false
        var mechanical = false
        func isPlatedSibling(of other: Copper) -> Bool { joinsLayers && other.joinsLayers && id == other.id }
    }
    private static func appendCopper(of track: Track, to result: inout [Copper]) {
        // An arc segment is its flattened pieces, all carrying the segment's index.
        for index in track.points.indices.dropLast() {
            let piece = track.segmentPath(index)
            for (a, b) in zip(piece, piece.dropFirst()) {
                result.append(.init(id: .track(track.id), netID: track.netID, layers: [track.layer],
                                    shape: .init(vertices: [Vector(a), Vector(b)], radius: track.width.siValue / 2),
                                    anchor: Vector(a), segmentIndex: index))
            }
        }
    }
    static func copper(in project: Project, pours: PCBPourResult? = nil, padsAndViasOnly: Bool = false) -> [Copper] {
        var result = PCBPadMemo.shared.copper(in: project)
        let layers = Set(project.copperLayers)
        for via in project.vias.sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
            let p = Vector(via.position)
            result.append(.init(id: .via(via.id), netID: via.netID, layers: layers,
                                shape: .init(vertices: [p], radius: project.viaDiameter(via) / 2), anchor: p))
        }
        if !padsAndViasOnly {
            for track in project.tracks.sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
                appendCopper(of: track, to: &result)
            }
        }
        // A plated mounting hole is a ring on every layer, one item per distinct
        // diameter; an unplated one has no copper.
        for hole in project.pcbHoles.sorted(by: { $0.id.rawValue < $1.id.rawValue }) where hole.plated && !padsAndViasOnly {
            let p = Vector(hole.position)
            var groups: [(diameter: Double, layers: Set<String>)] = []
            for layer in layers.sorted() {
                guard let diameter = hole.padDiameter(onBoardLayer: layer)?.siValue else { continue }
                if let i = groups.firstIndex(where: { $0.diameter == diameter }) { groups[i].layers.insert(layer) }
                else { groups.append((diameter, [layer])) }
            }
            for group in groups {
                result.append(.init(id: .hole(hole.id), netID: hole.netID, layers: group.layers,
                                    shape: .init(vertices: [p], radius: group.diameter / 2), anchor: p, joinsLayers: true))
            }
        }
        for fiducial in project.pcbFiducials.sorted(by: { $0.id.rawValue < $1.id.rawValue }) where layers.contains(fiducial.copperLayer) && !padsAndViasOnly {
            let p = Vector(fiducial.position)
            result.append(.init(id: .fiducial(fiducial.id), netID: nil, layers: [fiducial.copperLayer],
                                shape: .init(vertices: [p], radius: fiducial.copperDiameter.siValue / 2), anchor: p))
        }
        if !padsAndViasOnly {
            result += PCBArtworkCopperMemo.shared.copper(in: project)
        }
        if result.contains(where: \.mechanical),
           let nets = try? PCBPourCache.mechanicalNets(in: project, fills: pours?.fills ?? [:]) {
            result = result.flatMap { item -> [Copper] in
                guard item.mechanical, case .pad(let component, let pad) = item.id else { return [item] }
                return item.layers.sorted().map { layer in
                    let candidates = nets[.init(componentID: component, padID: pad, layer: layer)] ?? []
                    return Copper(id: item.id, netID: candidates.count == 1 ? candidates.first : item.netID,
                                  layers: [layer], shape: item.shape, anchor: item.anchor,
                                  joinsLayers: item.joinsLayers, mechanical: true)
                }
            }
        }
        return result
    }
}

/// Copper artwork stays fixed during route previews, so keep its converted contours.
private final class PCBArtworkCopperMemo: @unchecked Sendable {
    static let shared = PCBArtworkCopperMemo()
    private let lock = NSLock()
    private var last: (graphics: [PCBGraphic], copper: [PCBRouting.Copper])?

    func copper(in project: Project) -> [PCBRouting.Copper] {
        let graphics = project.pcbDisplayGraphics().filter { $0.layer.hasSuffix(".Cu") }
        guard !graphics.isEmpty else { return [] }
        if let found = lock.withLock({ last?.graphics == graphics ? last?.copper : nil }) { return found }
        let copper = graphics.flatMap { graphic -> [PCBRouting.Copper] in
            guard let geometry = try? graphic.geometry() else { return [] }
            return geometry.regions.compactMap { region in
                let rings = region.rings.map { $0.map { PCBRouting.Vector($0.point) } }
                guard let exterior = rings.first, let anchor = exterior.first else { return nil }
                return .init(id: .graphic(graphic.id), netID: graphic.netID, layers: [graphic.layer],
                             shape: .init(vertices: exterior, holes: Array(rings.dropFirst())), anchor: anchor)
            }
        }
        lock.withLock { last = (graphics, copper) }
        return copper
    }
}

/// Pads depend on the parts, their placements and the nets, never on tracks or
/// vias. Routing and track edits ask for them many times over one unchanged set
/// of parts, so the last answer is kept. Unchanged arrays share storage, which
/// makes the comparison cheap.
final class PCBPadMemo: @unchecked Sendable {
    static let shared = PCBPadMemo()
    private struct Inputs: Equatable {
        var components: [ComponentInstance], devices: [DeviceDefinition], parts: [PartDefinition], packages: [PackageDefinition]
        var footprints: [FootprintDefinition], nets: [Net], placements: [PCBPlacement], copperLayers: [String]
        init(_ project: Project) {
            components = project.components; devices = project.devices; parts = project.parts; packages = project.packages
            footprints = project.footprints; nets = project.nets; placements = project.pcbPlacements; copperLayers = project.copperLayers
        }
    }
    private let lock = NSLock()
    private var connections: (inputs: Inputs, value: [PCBPadConnection])?
    private var copper: (inputs: Inputs, value: [PCBRouting.Copper])?

    /// `PCBConnectivity.pads` before mechanical pads take nets from the copper they touch.
    func connections(in project: Project) -> [PCBPadConnection] {
        let inputs = Inputs(project)
        if let found = lock.withLock({ connections?.inputs == inputs ? connections?.value : nil }) { return found }
        let value = PCBConnectivity.unresolvedPads(in: project)
        lock.withLock { connections = (inputs, value) }
        return value
    }

    /// Every pad's copper, in `PCBRouting.copper` order, before mechanical nets are resolved.
    func copper(in project: Project) -> [PCBRouting.Copper] {
        let inputs = Inputs(project)
        if let found = lock.withLock({ copper?.inputs == inputs ? copper?.value : nil }) { return found }
        let value = PCBRouting.padCopper(in: project)
        lock.withLock { copper = (inputs, value) }
        return value
    }
}

extension PCBRouting {
    static func padCopper(in project: Project) -> [Copper] {
        var result: [Copper] = []
        let placements = Dictionary(project.pcbPlacements.map { ($0.componentID, $0) }, uniquingKeysWith: { first, _ in first })
        let footprints = Dictionary(project.footprints.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for connection in PCBConnectivity.pads(in: project, resolvingMechanical: false) {
            guard let placement = placements[connection.componentID],
                  let pad = footprints[placement.footprintID]?.pads.first(where: { $0.id == connection.padID }) else { continue }
            let id = PCBCopperID.pad(connection.componentID, connection.padID)
            guard pad.kind == .throughHole else {
                if let shape = padShape(pad, placement: placement) {
                    result.append(.init(id: id, netID: connection.netID, layers: [pad.boardCopperLayer(placement: placement)],
                                        shape: shape, anchor: Vector(connection.position), mechanical: pad.effectiveRole == .mechanical))
                }
                continue
            }
            // Component-side copper first: it stands for an unplated pad's connection.
            let home = pad.boardCopperLayer(placement: placement)
            let ordered = project.copperLayers.filter { $0 == home } + project.copperLayers.filter { $0 != home }
            let perLayer = ordered.compactMap { layer in
                pad.copper(onBoardLayer: layer, placement: placement).map { (layer: layer, copper: $0) }
            }
            let plated = pad.drill?.plated ?? true
            // Identical plated layers stay one item; an unplated hole joins nothing.
            var groups: [(layers: [String], copper: FootprintPad)] = []
            for entry in perLayer {
                if plated, let index = groups.firstIndex(where: { $0.copper == entry.copper }) { groups[index].layers.append(entry.layer) }
                else { groups.append(([entry.layer], entry.copper)) }
            }
            for group in groups {
                guard let shape = padShape(group.copper, placement: placement) else { continue }
                result.append(.init(id: id, netID: connection.netID, layers: Set(group.layers), shape: shape,
                                    anchor: Vector(connection.position), joinsLayers: plated, mechanical: pad.effectiveRole == .mechanical))
            }
        }
        return result
    }

    /// Board-space copper of one pad shape. Holes lie inside copper, so they add no edges.
    static func padShape(_ pad: FootprintPad, placement: PCBPlacement) -> Shape? {
        let w = pad.width.siValue / 2, h = pad.height.siValue / 2
        var radius = 0.0
        let vertices: [Vector]
        switch pad.shape {
        case .custom:
            vertices = pad.outlinePoints.map(Vector.init)
            radius = (pad.outline?.contains { $0.center != nil } == true) ? 0.000001 : 0
        case .circle where abs(w - h) < 1e-12:
            vertices = [.init(x: 0, y: 0)]; radius = w
        case .obround:
            // A capsule: the centre line along the longer side, grown by half the shorter.
            radius = min(w, h)
            vertices = abs(w - h) < 1e-12 ? [.init(x: 0, y: 0)]
                : w > h ? [.init(x: radius - w, y: 0), .init(x: w - radius, y: 0)]
                : [.init(x: 0, y: radius - h), .init(x: 0, y: h - radius)]
        case .circle, .oval:
            vertices = (0..<96).map { i in
                let angle = Double(i) * 2 * .pi / 96
                return .init(x: w * cos(angle), y: h * sin(angle))
            }
        case .rectangle, .roundedRectangle:
            if pad.shape == .roundedRectangle { radius = min(w, h) * 2 * (pad.cornerRadiusRatio ?? 0.2) }
            vertices = [.init(x: -w + radius, y: -h + radius), .init(x: w - radius, y: -h + radius),
                        .init(x: w - radius, y: h - radius), .init(x: -w + radius, y: h - radius)]
        }
        guard !vertices.isEmpty else { return nil }
        let world = vertices.map { local in
            let v = Vector(pad.rotated(local.point))
            return Vector(placement.boardPoint(for: .init(x: .init(siValue: pad.position.x.siValue + v.x),
                                                  y: .init(siValue: pad.position.y.siValue + v.y))))
        }
        return .init(vertices: world, radius: radius)
    }

    struct Vector: Sendable {
        var x: Double; var y: Double
        init(x: Double, y: Double) { self.x = x; self.y = y }
        init(_ p: PCBPoint) { x = p.x.siValue; y = p.y.siValue }
        var point: PCBPoint { .init(x: .init(siValue: x), y: .init(siValue: y)) }
        static func - (a: Self, b: Self) -> Self { .init(x: a.x - b.x, y: a.y - b.y) }
        func dot(_ b: Self) -> Double { x * b.x + y * b.y }
        func cross(_ b: Self) -> Double { x * b.y - y * b.x }
        var length: Double { hypot(x, y) }
    }
    static func closest(_ p: Vector, _ a: Vector, _ b: Vector) -> Vector {
        let ab = b - a
        let t = ab.dot(ab) == 0 ? 0 : min(1, max(0, (p - a).dot(ab) / ab.dot(ab)))
        return .init(x: a.x + t * ab.x, y: a.y + t * ab.y)
    }
    static func segmentDistance(_ a: Vector, _ b: Vector, _ c: Vector, _ d: Vector) -> Double {
        let ab = b - a, cd = d - c, ac = c - a
        let denominator = ab.cross(cd)
        if abs(denominator) > 1e-24 {
            let t = ac.cross(cd) / denominator, u = ac.cross(ab) / denominator
            if (0...1).contains(t), (0...1).contains(u) { return 0 }
        }
        return min((a - closest(a, c, d)).length, (b - closest(b, c, d)).length,
                   (c - closest(c, a, b)).length, (d - closest(d, a, b)).length)
    }

    struct Shape: Sendable {
        let vertices: [Vector]
        let radius: Double
        let holes: [[Vector]]
        /// Kept rather than computed: checks ask for it far more often than shapes are made.
        let bounds: PCBGeometryBounds
        init(vertices: [Vector], radius: Double = 0, holes: [[Vector]] = []) {
            self.vertices = vertices; self.radius = radius; self.holes = holes
            var minX = vertices.first?.x ?? 0, minY = vertices.first?.y ?? 0, maxX = minX, maxY = minY
            for v in vertices {
                minX = min(minX, v.x); minY = min(minY, v.y); maxX = max(maxX, v.x); maxY = max(maxY, v.y)
            }
            bounds = .init(minX: minX - radius, minY: minY - radius, maxX: maxX + radius, maxY: maxY + radius)
        }
        var edges: [(Vector, Vector)] {
            (0..<edgeCount).map(edge) + holes.flatMap { ring in
                zip(ring, ring.dropFirst() + ring.prefix(1)).map { ($0, $1) }
            }
        }
        /// One edge for a point or a segment, otherwise the closed ring's edges.
        private var edgeCount: Int { vertices.isEmpty ? 0 : vertices.count <= 2 ? 1 : vertices.count }
        private func edge(_ i: Int) -> (Vector, Vector) {
            vertices.count <= 2 ? (vertices[0], vertices[vertices.count - 1]) : (vertices[i], vertices[(i + 1) % vertices.count])
        }
        func contains(_ p: Vector) -> Bool {
            func inside(_ ring: [Vector]) -> Bool {
                guard ring.count > 2 else { return false }
                var contained = false
                for i in ring.indices {
                    let a = ring[i], b = ring[(i + 1) % ring.count]
                    guard (a.y > p.y) != (b.y > p.y) else { continue }
                    if p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { contained.toggle() }
                }
                return contained
            }
            return inside(vertices) && !holes.contains(where: inside)
        }
        func distance(to other: Shape) -> Double {
            if contains(other.vertices[0]) || other.contains(vertices[0]) { return -radius - other.radius }
            var distance = Double.infinity
            if !holes.isEmpty || !other.holes.isEmpty {
                let targetEdges = other.edges
                for (a, b) in edges {
                    for (c, d) in targetEdges { distance = min(distance, segmentDistance(a, b, c, d)) }
                }
            } else {
                for i in 0..<edgeCount {
                    let (a, b) = edge(i)
                    for j in 0..<other.edgeCount {
                        let (c, d) = other.edge(j)
                        distance = min(distance, segmentDistance(a, b, c, d))
                    }
                }
            }
            return distance - radius - other.radius
        }

    }
}

struct CopperUnion {
    var parents: [Int]
    init(count: Int) { parents = Array(0..<count) }
    func root(_ index: Int) -> Int {
        var current = index
        while parents[current] != current { current = parents[current] }
        return current
    }
    mutating func join(_ a: Int, _ b: Int) { parents[root(b)] = root(a) }
}
