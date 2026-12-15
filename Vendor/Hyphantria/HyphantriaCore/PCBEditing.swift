import Foundation

/// Board geometry is a project-owned value. The outline is a closed polygon on Edge.Cuts
/// (straight edges and arcs); an empty boundary means no outline has been drawn yet.
public struct PCBBoard: Codable, Hashable, Sendable {
    public var layers: [String]
    public var outline: PCBPolygon
    public var stackup: PCBStackup?
    public static let standardLayers = ["T.Cu", "B.Cu", "T.Mask", "B.Mask", "T.Silk", "B.Silk", "Edge.Cuts"]
}

public extension PCBPoint {
    static func millimeters(_ x: Double, _ y: Double) -> Self {
        .init(x: .init(siValue: x / 1000), y: .init(siValue: y / 1000))
    }
    var isFinite: Bool { x.siValue.isFinite && y.siValue.isFinite }
}

public extension PCBPlacement {

    func boardPoint(for local: PCBPoint) -> PCBPoint {
        let angle = rotationDegrees * .pi / 180
        let x = local.x.siValue * (side == .bottom ? -1 : 1)
        let y = local.y.siValue
        return .init(x: .init(siValue: position.x.siValue + x * cos(angle) - y * sin(angle)),
                     y: .init(siValue: position.y.siValue + x * sin(angle) + y * cos(angle)))
    }
}

public extension Project {
    /// The project without its polygons, tracks and vias. Two projects that differ
    /// only in copper geometry have equal results, so anything that reads no copper
    /// can be kept across copper edits by comparing these.
    var withoutCopperGeometry: Project {
        var project = self
        project.polygons = nil; project.tracks = []; project.vias = []
        return project
    }

    func compatibleFootprints(of component: ComponentInstance) -> [FootprintDefinition] {
        guard let packageID = physicalPackageID(for: component),
              let package = packages.first(where: { $0.id == packageID }) else { return [] }
        // Test in place: `filter` copies every (large) footprint it looks at.
        let ids = Set(package.compatibleFootprintIDs)
        return footprints.indices.filter { ids.contains(footprints[$0].id) }.map { footprints[$0] }
            .sorted { $0.id.rawValue < $1.id.rawValue }
    }

}

/// Derived physical endpoints, never serialized. Unplaced components have no physical endpoints.
public struct PCBPadConnection: Hashable, Sendable {
    public var componentID: ComponentID
    public var padID: FootprintPadID
    public var position: PCBPoint
    public var netID: NetID?
}

/// Per-layer identity keeps unplated copper on opposite sides independent.
public struct PCBMechanicalPadKey: Hashable, Sendable {
    public var componentID: ComponentID
    public var padID: FootprintPadID
    public var layer: String
    public init(componentID: ComponentID, padID: FootprintPadID, layer: String) {
        self.componentID = componentID; self.padID = padID; self.layer = layer
    }
}

public struct RatsnestEdge: Equatable, Sendable {
    public var netID: NetID
    /// Pad identities own the logical connection; positions can lie on attached copper.
    public var from: PCBPadConnection
    public var to: PCBPadConnection
    public var fromCopper: PCBCopperID? = nil
    public var toCopper: PCBCopperID? = nil
}

public enum PCBConnectivity {
    public static func pads(in project: Project, pours: PCBPourResult? = nil, resolvingMechanical: Bool = true) -> [PCBPadConnection] {
        var result = PCBPadMemo.shared.connections(in: project)
        if resolvingMechanical, project.footprints.contains(where: { $0.pads.contains { $0.effectiveRole == .mechanical } }),
           let nets = try? PCBPourCache.mechanicalNets(in: project, fills: pours?.fills ?? [:]) {
            struct Pad: Hashable { var component: ComponentID; var pad: FootprintPadID }
            var candidates: [Pad: Set<NetID>] = [:]
            for (key, value) in nets { candidates[.init(component: key.componentID, pad: key.padID), default: []].formUnion(value) }
            for i in result.indices {
                let found = candidates[.init(component: result[i].componentID, pad: result[i].padID)] ?? []
                if found.count == 1 { result[i].netID = found.first }
            }
        }
        return result
    }

    /// Every placed pad with the net its schematic port gives it; mechanical pads keep only explicit nets.
    static func unresolvedPads(in project: Project) -> [PCBPadConnection] {
        var result: [PCBPadConnection] = []
        // A pad joins the first net, in ID order, that holds any of its ports.
        var firstNet: [NetEndpoint: (order: Int, id: NetID)] = [:]
        for (order, net) in project.nets.sorted(by: { $0.id.rawValue < $1.id.rawValue }).enumerated() {
            for endpoint in net.endpoints where firstNet[endpoint] == nil { firstNet[endpoint] = (order, net.id) }
        }
        // Looked up by ID: on a large board linear scans per placement dominate every edit.
        let footprints = Dictionary(project.footprints.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let components = Dictionary(project.components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let packages = Dictionary(project.packages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let parts = Dictionary(project.parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for placement in project.pcbPlacements.sorted(by: { $0.componentID.rawValue < $1.componentID.rawValue }) {
            // The footprint must be one of the component's package's footprints (`compatibleFootprints`).
            guard let footprint = footprints[placement.footprintID],
                  let component = components[placement.componentID],
                  let packageID = component.selectedPackageID ?? component.selectedPartID.flatMap({ parts[$0] })?.packageID,
                  packages[packageID]?.compatibleFootprintIDs.contains(footprint.id) == true else { continue }
            let pinMap = project.physicalPinMap(for: component)
            for pad in footprint.pads.sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
                guard pad.hasCopper else { continue }
                var net: (order: Int, id: NetID)?
                if pad.isElectrical {
                    for (port, pins) in pinMap where pins.contains(where: { $0 == pad.assignedPin }) {
                        guard let found = firstNet[.init(componentID: component.id, portID: port)] else { continue }
                        if net == nil || found.order < net!.order { net = found }
                    }
                }
                result.append(.init(componentID: component.id, padID: pad.id,
                                    position: placement.boardPoint(for: pad.connectionPosition),
                                    netID: pad.isElectrical ? net?.id : placement.mechanicalPadNets?[pad.id.rawValue]))
            }
        }
        return result
    }

    /// Deterministic minimum spanning tree using nearest copper in disconnected pad groups.
    public static func ratsnest(in project: Project, pours: PCBPourResult? = nil) -> [RatsnestEdge] {
        let pads = pads(in: project, pours: pours)
        // The board's copper is built once and shared out by net.
        let copper = Dictionary(grouping: PCBRouting.copper(in: project, pours: pours)) { $0.netID }
        let byNet = Dictionary(grouping: pads) { $0.netID }
        let nets = project.nets.sorted(by: { $0.id.rawValue < $1.id.rawValue }).filter { (byNet[$0.id]?.count ?? 0) > 1 }
        // Nets are independent: they are joined on all cores, a batch at a
        // time so a cancelled task stops between batches, and kept in net order.
        var edges: [RatsnestEdge] = []
        let batch = max(1, ProcessInfo.processInfo.activeProcessorCount * 2)
        for first in stride(from: 0, to: nets.count, by: batch) {
            if Task.isCancelled { return [] }
            let slice = Array(nets[first ..< min(first + batch, nets.count)])
            let results = UnsafeResults<[RatsnestEdge]>(count: slice.count)
            DispatchQueue.concurrentPerform(iterations: slice.count) { i in
                let net = slice[i]
                results.set(i, ratsnest(net: net.id, pads: byNet[net.id] ?? [], copper: copper[net.id] ?? [], in: project, pours: pours))
            }
            edges += results.values.flatMap { $0 }
        }
        return Task.isCancelled ? [] : edges
    }

    /// One net's edges: its copper islands joined nearest first, growing from
    /// the island of its first pad (Prim). Each island not yet joined keeps its
    /// nearest joined one, so a step looks only at the island just joined.
    /// Ties within 1e-12 m go to the first pair in (joined island, island,
    /// anchor, anchor) order, as a full scan in that order would pick.
    static func ratsnest(net: NetID, pads group: [PCBPadConnection], copper: [PCBRouting.Copper], in project: Project,
                         pours: PCBPourResult?) -> [RatsnestEdge] {
        let islands = PCBRouting.ratsnestGroups(in: project, pads: group, netID: net, pours: pours, copper: copper)
        guard islands.count > 1 else { return [] }
        typealias Candidate = (source: Int, from: Int, to: Int, points: (from: PCBPoint, to: PCBPoint, distance: Double))
        func before(_ x: Candidate, _ y: Candidate) -> Bool { (x.source, x.from, x.to) < (y.source, y.from, y.to) }
        /// The nearest anchors of a joined island to another, first in anchor order among equals.
        func nearest(_ a: Int, _ b: Int) -> Candidate? {
            var best: Candidate?
            for (i, from) in islands[a].anchors.enumerated() {
                for (j, to) in islands[b].anchors.enumerated() {
                    let points = PCBRouting.closestRatsnestPoints(from, to)
                    if best == nil || points.distance < best!.points.distance - 1e-12 { best = (a, i, j, points) }
                }
            }
            return best
        }
        var nearestJoined: [Candidate?] = Array(repeating: nil, count: islands.count)
        var joined = Array(repeating: false, count: islands.count)
        var edges: [RatsnestEdge] = []
        var latest = 0
        joined[0] = true
        for _ in 1 ..< islands.count {
            for b in islands.indices where !joined[b] {
                guard let candidate = nearest(latest, b) else { continue }
                if let held = nearestJoined[b] {
                    let d = candidate.points.distance, h = held.points.distance
                    if d < h - 1e-12 || (d <= h + 1e-12 && before(candidate, held)) { nearestJoined[b] = candidate }
                } else {
                    nearestJoined[b] = candidate
                }
            }
            guard let shortest = islands.indices.compactMap({ b in nearestJoined[b].map { $0.points.distance } }).min() else { break }
            var pick: (b: Int, candidate: Candidate)?
            for b in islands.indices where !joined[b] {
                guard let candidate = nearestJoined[b], candidate.points.distance <= shortest + 1e-12 else { continue }
                if pick == nil || candidate.source < pick!.candidate.source { pick = (b, candidate) }
            }
            guard let (b, candidate) = pick else { break }
            joined[b] = true
            nearestJoined[b] = nil
            latest = b
            let a = candidate.source
            let fromAnchor = islands[a].anchors[candidate.from], toAnchor = islands[b].anchors[candidate.to]
            var from = group[islands[a].padIndices[0]], to = group[islands[b].padIndices[0]]
            // Retain the actual pad identity when the nearest anchor is a pad.
            if let pad = group.first(where: { .pad($0.componentID, $0.padID) == fromAnchor.id }) { from = pad }
            if let pad = group.first(where: { .pad($0.componentID, $0.padID) == toAnchor.id }) { to = pad }
            from.position = candidate.points.from; to.position = candidate.points.to
            edges.append(.init(netID: net, from: from, to: to, fromCopper: fromAnchor.id, toCopper: toAnchor.id))
        }
        return edges
    }

}

/// Results written by index from `concurrentPerform` workers, each slot once.
private final class UnsafeResults<Value>: @unchecked Sendable {
    private var slots: [Value?]
    private let lock = NSLock()
    init(count: Int) { slots = Array(repeating: nil, count: count) }
    func set(_ index: Int, _ value: Value) { lock.lock(); slots[index] = value; lock.unlock() }
    var values: [Value] { slots.map { $0! } }
}
