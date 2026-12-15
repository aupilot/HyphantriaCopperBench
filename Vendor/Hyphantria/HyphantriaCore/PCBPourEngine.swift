import Foundation

public struct PCBPourResult: Sendable {
    public var fills: [PolygonID: PCBPolygonGeometry] = [:]
    public var padGroups: [NetID: [Set<PCBCopperID>]] = [:]
    public var messages: [String] = []
    public var mechanicalPadNets: [PCBMechanicalPadKey: Set<NetID>] = [:]
    public var rebuiltLayers = 0
    public init() {}
}

struct PCBPourMaterial: Hashable, Sendable {
    var id: PCBCopperID
    var net: NetID?
    var layer: String
    var shape: PCBPolygonGeometry
    var throughHole = false
    var joinsLayers = false
    var center: PCBPoint
    var mechanical = false
    var automatic = false
}

/// Background worker with one content-keyed entry per layer. Hidden layers and
/// pan/zoom never enter the key. Reordering rebuilds the affected layer in order;
/// changed layers are poured concurrently.
public actor PCBPourCache {
    private struct Key: Hashable {
        var polygons: [PCBPolygon]
        var board: PCBPolygonGeometry
        var materials: [PCBPourMaterial]
        var holes: PCBPolygonGeometry
        var exclusions: PCBPolygonGeometry
        var clearances: [NetID: Double]
        var rules: DFMRules
    }
    private struct Entry { var key: Key; var fills: [PolygonID: PCBPolygonGeometry]; var messages: [String] }
    /// Most recent first. Mechanical pads resolve over two passes with different
    /// materials, so a layer keeps both keys or every calculation re-pours it twice.
    private var cache: [String: [Entry]] = [:]
    private static let entriesPerLayer = 2
    /// Per copper layer: each pour's last inputs and outputs, so an edit re-pours
    /// only the pours whose exact inputs changed.
    private var memos: [String: PCBPourMemo] = [:]
    private var contacts = PCBContactMemo()
    public init() {}

    public func calculate(_ project: Project, force: Bool = false) async throws -> PCBPourResult {
        if project.pcbPolygons.isEmpty && !project.footprints.contains(where: { $0.pads.contains { $0.effectiveRole == .mechanical } }) {
            cache = [:]; memos = [:]; contacts = .init(); return PCBPourResult()
        }
        // An explicit re-pour recomputes everything; the memos would give the same result.
        if force { memos = [:]; contacts = .init() }
        let raw = try PCBMaterialsMemo.shared.raw(project)
        var materials = try Self.resolvingMechanical(raw, project: project, fills: [:]).materials
        let limit = Set(raw.filter(\.automatic).map(\.id)).count + 2
        for _ in 0..<limit {
            var result = try await calculatePass(project, materials: materials, force: force)
            let resolved = try PCBMaterialsMemo.shared.resolved(project, fills: result.fills)
            result.mechanicalPadNets = resolved.nets
            if resolved.materials == materials {
                result.padGroups = try Self.connectivity(project, materials: materials, fills: result.fills, memo: &contacts)
                return result
            }
            materials = resolved.materials
        }
        throw EngineeringIntentError("Mechanical pad connectivity did not converge; check copper touching different nets.")
    }
    private func calculatePass(_ project: Project, materials: [PCBPourMaterial], force: Bool) async throws -> PCBPourResult {
        try Task.checkCancellation()
        var result = PCBPourResult()
        // Board cutouts shape the board; they are never poured.
        guard project.pcbPolygons.contains(where: { $0.kind != .cutout }) else { cache = [:]; memos = [:]; return result }
        let rules = project.constraints.dfm ?? .standard
        for polygon in project.pcbPolygons { try polygon.validate(in: project) }
        guard let board = try project.boardMaterial() else {
            throw ValidationIssue(.invalidGeometry, object: "polygon", message: "Create a board outline before pouring polygons")
        }
        // Placed footprint keepouts keep pours out like board keepouts; their IDs are derived and never clash.
        let footprintKeepouts = project.footprintKeepouts().map(\.polygon)
        let sources = try Dictionary((project.pcbPolygons + footprintKeepouts).map { ($0.id, try PCBPolygonGeometry.polygon($0.flattened)) },
                                     uniquingKeysWith: { first, _ in first })
        let holes = try Self.holes(project)
        // Only silk pours need the mask openings.
        var mask: [String: PCBPolygonGeometry] = [:]
        let silkMasks = Set(project.pcbPolygons.filter { $0.kind == .silk }.map { $0.layer == "T.Silk" ? "T.Mask" : "B.Mask" })
        for layer in ["T.Mask", "B.Mask"] where silkMasks.contains(layer) {
            mask[layer] = try Self.maskOpenings(project, layer: layer).union(PCBPolygonGeometry.union(project.pcbPolygons.filter { $0.layer == layer }.compactMap { sources[$0.id] }))
        }
        let clearances = Dictionary(uniqueKeysWithValues: project.nets.map { ($0.id, project.routingClearance(for: $0.id)) })
        let activeLayers = Set(project.pcbPolygons.filter { $0.kind != .cutout }.map(\.layer))
        cache = cache.filter { activeLayers.contains($0.key) }
        memos = memos.filter { activeLayers.contains($0.key) }
        struct Job: Sendable {
            var layer: String, kind: PCBPolygon.Kind, polygons: [PCBPolygon], keepouts: PCBPolygonGeometry, exclusions: PCBPolygonGeometry, materials: [PCBPourMaterial]
            var memo: PCBPourMemo
        }
        var keys: [String: Key] = [:], reused: [String: Entry] = [:], jobs: [Job] = []
        let layers = activeLayers.sorted()
        for layer in layers {
            try Task.checkCancellation()
            let polygons = project.pcbPolygons.filter { $0.layer == layer }
            guard let kind = polygons.first?.kind else { continue }
            let keepouts = try PCBPolygonGeometry.union((project.pcbPolygons + footprintKeepouts).filter { kind == .copper && $0.excludesPours(layer) }.compactMap { sources[$0.id] })
            let exclusions: PCBPolygonGeometry
            if kind == .silk {
                let openings = mask[layer == "T.Silk" ? "T.Mask" : "B.Mask"] ?? .init()
                exclusions = try openings.offset(rules.minSilkToCopper.siValue + PCBPolygonGeometry.clearanceAllowance)
            } else { exclusions = keepouts }
            let layerMaterials = materials.filter { $0.layer == layer }
            let key = Key(polygons: polygons, board: board, materials: layerMaterials, holes: kind == .copper ? holes : .init(),
                          exclusions: exclusions, clearances: kind == .copper ? clearances : [:], rules: rules)
            if !force, let entries = cache[layer], let hit = entries.firstIndex(where: { $0.key == key }) {
                reused[layer] = entries[hit]
                cache[layer]!.insert(cache[layer]!.remove(at: hit), at: 0)
                continue
            }
            keys[layer] = key
            jobs.append(.init(layer: layer, kind: kind, polygons: polygons, keepouts: keepouts, exclusions: exclusions, materials: layerMaterials,
                              memo: memos[layer] ?? .init()))
        }
        // Layers never affect one another, so changed ones are poured side by side.
        var built: [String: (fills: [PolygonID: PCBPolygonGeometry], messages: [String], memo: PCBPourMemo)] = [:]
        try await withThrowingTaskGroup(of: (String, [PolygonID: PCBPolygonGeometry], [String], PCBPourMemo).self) { group in
            for job in jobs {
                group.addTask {
                    var fills: [PolygonID: PCBPolygonGeometry] = [:], messages: [String] = [], memo = job.memo
                    if job.kind == .copper {
                        let area = try board.offset(-rules.minCopperToEdge.siValue - PCBPolygonGeometry.clearanceAllowance)
                        (fills, messages) = try Self.pourCopper(project, layer: job.layer, polygons: job.polygons, sources: sources, area: area,
                                                                keepouts: job.keepouts, holes: holes, materials: job.materials, rules: rules, memo: &memo)
                    } else {
                        for p in job.polygons { fills[p.id] = try sources[p.id]!.intersection(board).subtracting(job.exclusions) }
                    }
                    return (job.layer, fills, messages, memo)
                }
            }
            for try await (layer, fills, messages, memo) in group { built[layer] = (fills, messages, memo) }
        }
        for layer in layers {
            let entry: Entry
            if let key = keys[layer], let fresh = built[layer] {
                entry = .init(key: key, fills: fresh.fills, messages: fresh.messages)
                result.rebuiltLayers += 1
                cache[layer] = Array(([entry] + (cache[layer] ?? [])).prefix(Self.entriesPerLayer))
                if fresh.memo.isEmpty { memos[layer] = nil } else { memos[layer] = fresh.memo }
            } else if let old = reused[layer] { entry = old } else { continue }
            result.fills.merge(entry.fills) { _, new in new }; result.messages += entry.messages
        }
        try Task.checkCancellation()
        return result
    }

    /// Pours one copper layer in list order. Each pour is cut in one difference
    /// against only the rings whose bounds reach it: a ring that cannot touch the
    /// pour's bounds changes neither its winding nor its edges, so leaving it out
    /// leaves the fill unchanged. Grown copper, moats and earlier pours' clearance
    /// shapes are built once and reused until the pour they come from changes.
    private static func pourCopper(_ project: Project, layer: String, polygons: [PCBPolygon], sources: [PolygonID: PCBPolygonGeometry],
                                   area: PCBPolygonGeometry, keepouts: PCBPolygonGeometry, holes: PCBPolygonGeometry,
                                   materials: [PCBPourMaterial], rules: DFMRules, memo: inout PCBPourMemo) throws -> ([PolygonID: PCBPolygonGeometry], [String]) {
        memo.begin()
        defer { memo.end(keeping: Set(polygons.map(\.id))) }
        struct NetPair: Hashable { var first: NetID?; var second: NetID? }
        var clearances: [NetPair: Double] = [:]
        func clearance(_ first: NetID?, _ second: NetID?) -> Double {
            if let known = clearances[.init(first: first, second: second)] { return known }
            let value = project.polygonClearance(between: first, and: second)
            clearances[.init(first: first, second: second)] = value
            return value
        }
        let allowance = PCBPolygonGeometry.clearanceAllowance
        let gap = max(rules.effectivePolygonClearance.siValue, rules.minClearance.siValue)
        let minimumWidth = 2 * rules.minTrackWidth.siValue
        let nets = polygons.map(\.netID)
        // No pour here asks any material for more than this.
        let reach = Set(nets + materials.map(\.net)).map { clearance($0, $0) }.max().map { $0 + allowance + 1e-6 } ?? 0
        var index = PCBBoundsGrid()
        for (i, material) in materials.enumerated() { index.insert(i, material.shape.bounds.expanded(reach)) }
        let keepoutRings = PCBClipRings(keepouts), holeRings = PCBClipRings(holes)
        var grown: [Int: [Int64: PCBClipRings]] = [:], moats: [Int: PCBClipRings] = [:]

        // What never changes between island passes: the poured area and the fixed copper around it.
        var bases: [PCBPolygonGeometry] = [], boxes: [PCBIntegerBounds?] = [], fixed: [[[PCBIntegerPoint]]] = []
        for (i, polygon) in polygons.enumerated() {
            try Task.checkCancellation()
            guard let net = nets[i], let boundary = sources[polygon.id] else { bases.append(.init()); boxes.append(nil); fixed.append([]); continue }
            let base = try boundary.intersection(area)
            bases.append(base)
            guard let box = PCBIntegerBounds(base.rings) else { boxes.append(nil); fixed.append([]); continue }
            boxes.append(box)
            var rings: [[PCBIntegerPoint]] = []
            keepoutRings.append(touching: box, to: &rings)
            holeRings.append(touching: box, to: &rings)
            for j in index.query(boundary.bounds) {
                let material = materials[j]
                if material.net != net && !(material.automatic && material.net == nil) {
                    let nanometres = Int64((clearance(net, material.net) * 1e9).rounded())
                    let distance = Double(nanometres) / 1e9 + allowance
                    guard boundary.bounds.expanded(distance).intersects(material.shape.bounds) else { continue }
                    if grown[j]?[nanometres] == nil {
                        grown[j, default: [:]][nanometres] = try memo.grown(material.shape, nanometres: nanometres) { try material.shape.offset(distance) }
                    }
                    grown[j]![nanometres]!.append(touching: box, to: &rings)
                } else if material.throughHole && material.shape.bounds.intersects(boundary.bounds.expanded(gap)) {
                    // Thermal relief: a moat round the pad, bridged by two diagonal spokes.
                    if moats[j] == nil {
                        moats[j] = try memo.moat(.init(shape: material.shape, center: material.center, gap: gap, width: minimumWidth)) {
                            let expanded = try material.shape.offset(gap + allowance)
                            let bounds = expanded.bounds
                            let length = max(bounds.maxX - bounds.minX, bounds.maxY - bounds.minY) * 2
                            let spokes = try PCBPolygonGeometry.union([Double.pi / 4, -Double.pi / 4].map { angle in
                                let dx = cos(angle) * length, dy = sin(angle) * length
                                return try PCBPolygonGeometry.stroke([.meters(material.center.x.siValue - dx, material.center.y.siValue - dy),
                                                                      .meters(material.center.x.siValue + dx, material.center.y.siValue + dy)], width: minimumWidth + 0.000008)
                            })
                            return try expanded.subtracting(material.shape).subtracting(spokes)
                        }
                    }
                    moats[j]!.append(touching: box, to: &rings)
                }
            }
            fixed.append(rings)
        }

        // Removed islands never reserve space against later polygons. A
        // deterministic bounded pass propagates released space down the order;
        // after the first, a pass repours only what released space can reach.
        var poured = [PCBPolygonGeometry?](repeating: nil, count: polygons.count)
        var suppressed = [PCBPolygonGeometry](repeating: .init(), count: polygons.count)
        var clearanceShapes: [Int: [Int64: PCBClipRings]] = [:]
        var fills: [PolygonID: PCBPolygonGeometry] = [:]
        // Islands removed at the end of a pass, which later pours react to in the next.
        var removedIslands: [(index: Int, bounds: PCBGeometryBounds)] = []
        for pass in 0...polygons.count {
            // Pours whose fill changed this pass, with bounds covering old and new fill.
            var changed = removedIslands
            removedIslands = []
            for i in polygons.indices {
                try Task.checkCancellation()
                guard let net = nets[i] else { continue }
                guard let box = boxes[i] else { poured[i] = bases[i]; continue }
                let bounds = sources[polygons[i].id]!.bounds
                // Only earlier pours cut this one, so only their changes can reach it.
                if pass > 0 && !changed.contains(where: { other in
                    other.index < i && nets[other.index] != net
                        && other.bounds.intersects(bounds.expanded(clearance(net, nets[other.index]) + allowance))
                }) { continue }
                var rings = fixed[i]
                // Only earlier pours within reach can cut this one.
                for j in 0..<i {
                    guard let otherNet = nets[j], otherNet != net, let shape = poured[j], !shape.isEmpty,
                          shape.bounds.intersects(bounds.expanded(reach)) else { continue }
                    let distance = clearance(net, otherNet) + allowance
                    guard shape.bounds.intersects(bounds.expanded(distance)) else { continue }
                    let nanometres = Int64((distance * 1e9).rounded())
                    if clearanceShapes[j]?[nanometres] == nil {
                        // Only ever clip rings, so a big fill is grown in tiles.
                        clearanceShapes[j, default: [:]][nanometres] = try memo.clearance(of: polygons[j].id, shape: shape, nanometres: nanometres) { tiles in
                            try shape.tiledOffset(distance, tiles: &tiles)
                        }
                    }
                    clearanceShapes[j]![nanometres]!.append(touching: box, to: &rings)
                }
                rings += suppressed[i].rings
                let filled = try memo.fill(polygons[i].id, base: bases[i], rings: rings, minimumWidth: minimumWidth) { tiles in
                    try bases[i].subtracting(rings: rings).removingNarrowFeatures(minimumWidth: minimumWidth, tiles: &tiles)
                }
                if let previous = poured[i] {
                    if previous == filled { continue }
                    let extent = [previous, filled].filter { !$0.isEmpty }.map(\.bounds)
                    if let first = extent.first {
                        changed.append((i, extent.dropFirst().reduce(first) {
                            .init(minX: min($0.minX, $1.minX), minY: min($0.minY, $1.minY), maxX: max($0.maxX, $1.maxX), maxY: max($0.maxY, $1.maxY))
                        }))
                    }
                }
                poured[i] = filled; clearanceShapes[i] = nil
            }
            // Test all same-net pour regions together, so two polygons may
            // legitimately reach a pad through one another.
            var candidates: [(polygon: Int, net: NetID, region: PCBPolygonGeometry)] = []
            for i in polygons.indices { for region in poured[i]?.regions ?? [] { candidates.append((i, nets[i]!, region.geometry)) } }
            let local = candidates.map { PCBIndexedGeometry.worthwhile($0.region) ? PCBIndexedGeometry($0.region) : nil }
            var connected = [Bool](repeating: false, count: candidates.count)
            var queue: [Int] = []
            for (i, candidate) in candidates.enumerated() {
                try Task.checkCancellation()
                if try index.query(candidate.region.bounds).contains(where: { j in
                    guard materials[j].net == candidate.net else { return false }
                    return try local[i]?.overlaps(materials[j].shape) ?? candidate.region.overlaps(materials[j].shape)
                }) { connected[i] = true; queue.append(i) }
            }
            // Spread from connected regions through overlapping same-net ones.
            var regions = PCBBoundsGrid()
            for (i, candidate) in candidates.enumerated() { regions.insert(i, candidate.region.bounds) }
            while let j = queue.popLast() {
                try Task.checkCancellation()
                for i in regions.query(candidates[j].region.bounds) where !connected[i] && candidates[i].net == candidates[j].net {
                    let overlapping = try local[i]?.overlaps(candidates[j].region)
                        ?? local[j]?.overlaps(candidates[i].region, otherFirst: true)
                        ?? candidates[i].region.overlaps(candidates[j].region)
                    if overlapping { connected[i] = true; queue.append(i) }
                }
            }
            // Each region is whole and disjoint from the others, so the removed
            // copper is simply the regions left unconnected.
            var kept = [[PCBPolygonRegion]](repeating: [], count: polygons.count)
            var lost = [[PCBPolygonRegion]](repeating: [], count: polygons.count)
            for (i, candidate) in candidates.enumerated() {
                if connected[i] { kept[candidate.polygon] += candidate.region.regions } else { lost[candidate.polygon] += candidate.region.regions }
            }
            var removed = false
            for i in polygons.indices {
                if !lost[i].isEmpty {
                    // Dropping a region that touches nothing of its net changes no other region,
                    // so pouring again without it would give the kept regions: they become the
                    // pour as it stands. Later pours near the islands are poured again next pass,
                    // and the islands stay out if this pour is poured again for another reason.
                    let islands = PCBPolygonGeometry(regions: lost[i])
                    suppressed[i] = try suppressed[i].union(islands); removed = true
                    poured[i] = PCBPolygonGeometry(regions: kept[i]); clearanceShapes[i] = nil
                    removedIslands.append((i, islands.bounds))
                }
                fills[polygons[i].id] = PCBPolygonGeometry(regions: kept[i])
            }
            if !removed { break }
            if pass == polygons.count { throw ValidationIssue(.invalidGeometry, object: layer, message: "Polygon island removal did not converge") }
        }
        let messages = polygons.filter { fills[$0.id]?.isEmpty == true }.map {
            "\($0.id.rawValue) on \(layer): no connected copper remains after clearance and minimum-width cleanup."
        }
        return (fills, messages)
    }

    static func placed(_ points: [PCBPoint], pad: FootprintPad, placement: PCBPlacement) -> [PCBPoint] {
        let a = (pad.rotationDegrees ?? 0) * .pi / 180
        return points.map { p in placement.boardPoint(for: .meters(pad.position.x.siValue + p.x.siValue * cos(a) - p.y.siValue * sin(a),
                                                                  pad.position.y.siValue + p.x.siValue * sin(a) + p.y.siValue * cos(a))) }
    }
    public static func mechanicalNets(in project: Project, fills: [PolygonID: PCBPolygonGeometry] = [:]) throws -> [PCBMechanicalPadKey: Set<NetID>] {
        try PCBMaterialsMemo.shared.mechanicalNets(project, fills: fills)
    }

    /// Start from raw schematic/explicit assignments every time. Neither a
    /// previous pour nor a previous automatic assignment is a source of truth.
    static func resolvingMechanical(_ raw: [PCBPourMaterial], project: Project, fills: [PolygonID: PCBPolygonGeometry]) throws
        -> (materials: [PCBPourMaterial], nets: [PCBMechanicalPadKey: Set<NetID>]) {
        let indices = raw.indices.filter { raw[$0].mechanical }
        guard !indices.isEmpty else { return (raw, [:]) }
        var union = CopperUnion(count: raw.count)
        for (offset, i) in indices.enumerated() {
            try Task.checkCancellation()
            for j in indices.dropFirst(offset + 1) {
                let a = raw[i], b = raw[j]
                if a.id == b.id && a.joinsLayers && b.joinsLayers { union.join(i, j) }
                else if a.layer == b.layer && a.shape.bounds.intersects(b.shape.bounds), try a.shape.overlaps(b.shape.offset(1e-9)) { union.join(i, j) }
            }
        }
        var groups: [Int: Set<NetID>] = [:]
        let layers = Dictionary(grouping: raw.indices.filter { !raw[$0].mechanical && raw[$0].net != nil }) { raw[$0].layer }
        // Each fill is grown once, however many pads it reaches.
        var grown: [PolygonID: PCBIndexedGeometry] = [:]
        for i in indices {
            let a = raw[i], root = union.root(i)
            if let net = a.net { groups[root, default: []].insert(net) }
            for j in layers[a.layer] ?? [] where a.shape.bounds.intersects(raw[j].shape.bounds) {
                if try a.shape.overlaps(raw[j].shape.offset(1e-9)) { groups[root, default: []].insert(raw[j].net!) }
            }
            for polygon in project.pcbPolygons where polygon.kind == .copper && polygon.layer == a.layer {
                guard let net = polygon.netID, let fill = fills[polygon.id], a.shape.bounds.intersects(fill.bounds) else { continue }
                if grown[polygon.id] == nil { grown[polygon.id] = PCBIndexedGeometry(try fill.offset(1e-9)) }
                if try grown[polygon.id]!.overlaps(a.shape, otherFirst: true) { groups[root, default: []].insert(net) }
            }
        }
        var materials = raw, nets: [PCBMechanicalPadKey: Set<NetID>] = [:]
        for i in indices {
            let candidates = groups[union.root(i)] ?? []
            if materials[i].automatic { materials[i].net = candidates.count == 1 ? candidates.first : nil }
            if case .pad(let component, let pad) = raw[i].id {
                nets[.init(componentID: component, padID: pad, layer: raw[i].layer)] = candidates
            }
        }
        return (materials, nets)
    }
    static func padShape(_ pad: FootprintPad, placement: PCBPlacement) throws -> PCBPolygonGeometry {
        try .polygon(placed(pad.copperBoundary(tolerance: PCBPolygonGeometry.curveTolerance), pad: pad, placement: placement))
    }
    private static func bounds(_ points: [PCBPoint], _ margin: Double = 0) -> PCBGeometryBounds {
        var b = PCBGeometryBounds(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)
        for p in points { b = .init(minX: min(b.minX, p.x.siValue), minY: min(b.minY, p.y.siValue), maxX: max(b.maxX, p.x.siValue), maxY: max(b.maxY, p.y.siValue)) }
        return b.expanded(margin)
    }
    private static func boundary(_ copper: FootprintPad, _ placement: PCBPlacement) -> [PCBPoint] {
        placed(copper.copperBoundary(tolerance: PCBPolygonGeometry.curveTolerance), pad: copper, placement: placement)
    }
    /// The boxes around every mechanical pad's copper, on each layer. Overlap is tested against
    /// a 1 nm offset; the micrometre margin leaves room to spare.
    static func mechanicalReach(_ project: Project) -> [PCBGeometryBounds] {
        var found: [PCBGeometryBounds] = []
        for placement in project.pcbPlacements {
            guard let footprint = project.footprints.first(where: { $0.id == placement.footprintID }) else { continue }
            for pad in footprint.pads where pad.effectiveRole == .mechanical {
                for layer in project.copperLayers {
                    if let copper = pad.copper(onBoardLayer: layer, placement: placement) { found.append(bounds(boundary(copper, placement), 1e-6)) }
                }
            }
        }
        return found
    }
    /// With `near`, only mechanical pads and the copper whose bounds meet one of those boxes are built:
    /// all that resolving mechanical pad nets reads, at a fraction of the cost on a large board.
    static func materials(_ project: Project, includePads: Bool = true, includeRoutes: Bool = true, resolveMechanical: Bool = true,
                          near reach: [PCBGeometryBounds]? = nil) throws -> [PCBPourMaterial] {
        var items: [PCBPourMaterial] = []
        func needed(_ b: PCBGeometryBounds) -> Bool { reach.map { $0.contains { $0.intersects(b) } } ?? true }
        struct Pad: Hashable { var component: ComponentID; var pad: FootprintPadID }
        let nets = includePads ? Dictionary(PCBConnectivity.pads(in: project, resolvingMechanical: false).map { (Pad(component: $0.componentID, pad: $0.padID), $0.netID) }) { first, _ in first } : [:]
        for placement in (includePads ? project.pcbPlacements : []).sorted(by: { $0.componentID.rawValue < $1.componentID.rawValue }) {
            try Task.checkCancellation()
            guard let footprint = project.footprints.first(where: { $0.id == placement.footprintID }) else { continue }
            for pad in footprint.pads.sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
                let net = nets[.init(component: placement.componentID, pad: pad.id)] ?? nil
                for layer in project.copperLayers {
                    guard let copper = pad.copper(onBoardLayer: layer, placement: placement) else { continue }
                    let outline = boundary(copper, placement)
                    if pad.effectiveRole != .mechanical, !needed(bounds(outline)) { continue }
                    var shape = try PCBPolygonGeometry.polygon(outline)
                    if let drill = pad.drill {
                        let line = drill.centreLine
                        shape = try shape.subtracting(.stroke(placed([line.start, line.end], pad: pad, placement: placement), width: line.radius * 2))
                    }
                    items.append(.init(id: .pad(placement.componentID, pad.id), net: net, layer: layer, shape: shape,
                                       throughHole: pad.kind == .throughHole, joinsLayers: pad.kind == .throughHole && (pad.drill?.plated ?? false),
                                       center: placement.boardPoint(for: pad.position), mechanical: pad.effectiveRole == .mechanical,
                                       automatic: pad.effectiveRole == .mechanical && placement.mechanicalPadNets?[pad.id.rawValue] == nil))
                }
            }
        }
        for via in (includeRoutes ? project.vias.sorted(by: { $0.id.rawValue < $1.id.rawValue }) : []) {
            try Task.checkCancellation()
            guard let type = project.viaType(of: via), needed(bounds([via.position], type.diameter.siValue / 2)) else { continue }
            let shape = try PCBPolygonGeometry.circle(at: via.position, radius: type.diameter.siValue / 2)
                .subtracting(.circle(at: via.position, radius: type.drill.siValue / 2))
            for layer in project.copperLayers { items.append(.init(id: .via(via.id), net: via.netID, layer: layer, shape: shape, joinsLayers: true, center: via.position)) }
        }
        for track in (includeRoutes ? project.tracks.sorted(by: { $0.id.rawValue < $1.id.rawValue }) : []) {
            try Task.checkCancellation()
            guard needed(bounds(track.path, track.width.siValue / 2)) else { continue }
            items.append(.init(id: .track(track.id), net: track.netID, layer: track.layer,
                               shape: try .stroke(track.path, width: track.width.siValue), center: track.points.first ?? .millimeters(0, 0)))
        }
        // Board features stay put while parts are dragged, so they belong with the routes.
        for hole in (includeRoutes ? project.pcbHoles.sorted(by: { $0.id.rawValue < $1.id.rawValue }) : []) where hole.plated {
            for layer in project.copperLayers {
                guard needed(bounds([hole.position], (hole.padDiameter(onBoardLayer: layer) ?? hole.holeDiameter).siValue / 2)) else { continue }
                let shape = try PCBPolygonGeometry.circle(at: hole.position, radius: (hole.padDiameter(onBoardLayer: layer) ?? hole.holeDiameter).siValue / 2)
                    .subtracting(.circle(at: hole.position, radius: hole.holeDiameter.siValue / 2))
                items.append(.init(id: .hole(hole.id), net: hole.netID, layer: layer, shape: shape, throughHole: true, joinsLayers: true, center: hole.position))
            }
        }
        // A fiducial's whole mask opening stays bare, so pours keep clear of it.
        for fiducial in (includeRoutes ? project.pcbFiducials.sorted(by: { $0.id.rawValue < $1.id.rawValue }) : [])
        where project.copperLayers.contains(fiducial.copperLayer) && needed(bounds([fiducial.position], fiducial.maskDiameter.siValue / 2)) {
            items.append(.init(id: .fiducial(fiducial.id), net: nil, layer: fiducial.copperLayer,
                               shape: try .circle(at: fiducial.position, radius: fiducial.maskDiameter.siValue / 2), center: fiducial.position))
        }
        for graphic in (includeRoutes ? project.pcbDisplayGraphics() : []) where project.copperLayers.contains(graphic.layer) {
            for region in try graphic.geometry().regions where needed(region.geometry.bounds) {
                guard let anchor = region.rings.first?.first else { continue }
                items.append(.init(id: .graphic(graphic.id), net: graphic.netID, layer: graphic.layer,
                                   shape: region.geometry, center: anchor.point))
            }
        }
        return resolveMechanical ? try resolvingMechanical(items, project: project, fills: [:]).materials : items
    }
    static func holes(_ project: Project) throws -> PCBPolygonGeometry {
        var shapes: [PCBPolygonGeometry] = []
        for placement in project.pcbPlacements {
            for pad in project.footprints.first(where: { $0.id == placement.footprintID })?.pads ?? [] {
                if let drill = pad.drill {
                    let line = drill.centreLine
                    var hole = try PCBPolygonGeometry.stroke(placed([line.start, line.end], pad: pad, placement: placement), width: line.radius * 2)
                    if !drill.plated { hole = try hole.offset((project.constraints.dfm ?? .standard).minClearance.siValue + PCBPolygonGeometry.clearanceAllowance) }
                    shapes.append(hole)
                }
            }
        }
        for via in project.vias { if let type = project.viaType(of: via) { shapes.append(try .circle(at: via.position, radius: type.drill.siValue / 2)) } }
        for hole in project.pcbHoles {
            // An unplated hole keeps its whole keepout free of copper on every layer.
            shapes.append(try .circle(at: hole.position, radius: (hole.plated ? hole.holeDiameter : hole.clearDiameter).siValue / 2))
        }
        return try .union(shapes)
    }
    static func maskOpenings(_ project: Project, layer: String) throws -> PCBPolygonGeometry {
        var shapes: [PCBPolygonGeometry] = []
        for placement in project.pcbPlacements {
            guard let footprint = project.footprints.first(where: { $0.id == placement.footprintID }) else { continue }
            let side: FootprintLayer = (layer == "T.Mask") == (placement.side == .top) ? .topMask : .bottomMask
            for pad in footprint.pads {
                if let opening = pad.maskOpening(on: side, boardExpansion: project.constraints.effectiveSolderMaskExpansion) {
                    shapes.append(try padShape(opening.copper, placement: placement).offset(opening.expansion))
                }
            }
            for graphic in footprint.graphics ?? [] where graphic.layer == side {
                let a = graphic.start, b = graphic.end
                let local: [PCBPoint]
                switch graphic.kind {
                case .text: continue // Text artwork belongs on silkscreen only.
                case .line: shapes.append(try .stroke([placement.boardPoint(for: a), placement.boardPoint(for: b)], width: graphic.width.siValue)); continue
                case .rectangle: local = [a, .meters(b.x.siValue, a.y.siValue), b, .meters(a.x.siValue, b.y.siValue)]
                case .region: local = graphic.regionPoints
                case .circle, .arc:
                    let radius = hypot(b.x.siValue - a.x.siValue, b.y.siValue - a.y.siValue)
                    let n = max(16, Int(ceil(.pi / acos(max(-1, min(1, 1 - PCBPolygonGeometry.curveTolerance / max(radius, 1e-9)))))))
                    let start = graphic.kind == .arc ? atan2(b.y.siValue - a.y.siValue, b.x.siValue - a.x.siValue) : 0
                    let sweep = graphic.kind == .arc ? -Double.pi : 2 * .pi
                    local = (0...n).map { i in .meters(a.x.siValue + radius * cos(start + Double(i) * sweep / Double(n)), a.y.siValue + radius * sin(start + Double(i) * sweep / Double(n))) }
                    if graphic.kind == .arc { shapes.append(try .stroke(local.map(placement.boardPoint), width: graphic.width.siValue)); continue }
                }
                shapes.append(try .polygon(local.map(placement.boardPoint)))
            }
        }
        for via in project.vias {
            guard let type = project.viaType(of: via), !(layer == "T.Mask" ? type.tentedTop : type.tentedBottom) else { continue }
            shapes.append(try .circle(at: via.position, radius: type.diameter.siValue / 2 + project.constraints.effectiveSolderMaskExpansion.siValue))
        }
        let expansion = project.constraints.effectiveSolderMaskExpansion.siValue
        for hole in project.pcbHoles {
            let copper = hole.maskCopperDiameter(top: layer == "T.Mask").siValue
            shapes.append(try .circle(at: hole.position, radius: copper / 2 + expansion))
        }
        for fiducial in project.pcbFiducials where (layer == "T.Mask") == (fiducial.side == .top) {
            shapes.append(try .circle(at: fiducial.position, radius: fiducial.maskDiameter.siValue / 2))
        }
        for graphic in project.pcbDisplayGraphics() where graphic.layer == layer {
            shapes.append(try graphic.geometry())
        }
        return try .union(shapes)
    }
    static func connectivity(_ project: Project, materials: [PCBPourMaterial], fills: [PolygonID: PCBPolygonGeometry],
                             memo: inout PCBContactMemo) throws -> [NetID: [Set<PCBCopperID>]] {
        var all = materials
        for p in project.pcbPolygons where p.kind == .copper {
            for region in fills[p.id]?.regions ?? [] {
                all.append(.init(id: .polygon(p.id), net: p.netID, layer: p.layer, shape: region.geometry, center: p.boundary[0]))
            }
        }
        let nodes = all
        var union = CopperUnion(count: nodes.count)
        // Copper only touches copper on its own layer, so each layer finds its
        // contacts on its own core. Joins are then replayed in node order, exactly
        // as one sequential sweep would make them, so the groups come out the same.
        struct Cell: Hashable { var x: Int; var y: Int }
        let layerNames = Array(Set(nodes.map(\.layer))).sorted()
        let byLayer = Dictionary(grouping: nodes.indices.filter { nodes[$0].net != nil }) { nodes[$0].layer }
        try Task.checkCancellation()
        let known = memo
        // Contacts depend only on each node's net and shape, so an unchanged layer reuses its last sweep.
        let found = concurrentMap(layerNames.count) { n -> Result<PCBContactMemo.Layer, Error> in
            Result {
                let members = byLayer[layerNames[n]] ?? []
                let keys = members.map { PCBContactMemo.Node(net: nodes[$0].net, shape: nodes[$0].shape) }
                if let hit = known.layers[layerNames[n]], hit.nodes == keys { return hit }
                // A large pour region meets many pads; each test then reads only its nearby edges.
                var indexed: [Int: PCBIndexedGeometry] = [:]
                for k in members.indices where PCBIndexedGeometry.worthwhile(nodes[members[k]].shape) { indexed[k] = PCBIndexedGeometry(nodes[members[k]].shape) }
                func overlaps(_ i: Int, _ j: Int) throws -> Bool {
                    let a = nodes[members[i]].shape, b = nodes[members[j]].shape
                    if let local = indexed[i] { return try local.overlaps(b) }
                    if let local = indexed[j] { return try local.overlaps(a, otherFirst: true) }
                    return try a.overlaps(b)
                }
                // Positions within the layer, in node order.
                var cells: [Cell: [Int]] = [:], contacts: [Int: [Int]] = [:]
                for i in members.indices {
                    let a = nodes[members[i]], bounds = a.shape.bounds
                    let xs = Int(floor(bounds.minX / 0.005))...Int(floor(bounds.maxX / 0.005))
                    let ys = Int(floor(bounds.minY / 0.005))...Int(floor(bounds.maxY / 0.005))
                    var visited = Set<Int>()
                    for x in xs { for y in ys {
                        let key = Cell(x: x, y: y)
                        for j in cells[key] ?? [] where visited.insert(j).inserted && nodes[members[j]].net == a.net {
                            if try overlaps(i, j) { contacts[i, default: []].append(j) }
                        }
                        cells[key, default: []].append(i)
                    } }
                }
                return .init(nodes: keys, contacts: contacts)
            }
        }
        try Task.checkCancellation()
        var contacts: [Int: [Int]] = [:]
        memo.layers = [:]
        for (n, result) in found.enumerated() {
            let layer = try result.get(), members = byLayer[layerNames[n]] ?? []
            memo.layers[layerNames[n]] = layer
            for (i, js) in layer.contacts { contacts[members[i]] = js.map { members[$0] } }
        }
        var plated: [PCBCopperID: Int] = [:]
        for i in nodes.indices {
            let a = nodes[i]; guard a.net != nil else { continue }
            if a.joinsLayers { if let other = plated[a.id] { union.join(i, other) }; plated[a.id] = i }
            for j in contacts[i] ?? [] { union.join(i, j) }
        }
        var groups: [Int: Set<PCBCopperID>] = [:], nets: [Int: NetID] = [:]
        for i in nodes.indices {
            if case .graphic = nodes[i].id { continue }
            if let net = nodes[i].net {
                let root = union.root(i)
                groups[root, default: []].insert(nodes[i].id); nets[root] = net
            }
        }
        var result: [NetID: [Set<PCBCopperID>]] = [:]
        for root in groups.keys.sorted() { result[nets[root]!, default: []].append(groups[root]!) }
        return result
    }
}

/// One copper layer's pour results, kept between calculations. Every value is
/// a pure function of its key, compared exactly, so a hit gives the very fill a
/// recalculation would (no drift). Entries unused for a few calculations are
/// dropped. Unchanged inputs usually share array storage with the stored ones,
/// which makes most comparisons a pointer check.
struct PCBPourMemo: Sendable {
    private struct Fill { var base: PCBPolygonGeometry; var rings: [[PCBIntegerPoint]]; var minimumWidth: Double; var filled: PCBPolygonGeometry; var used: Int }
    private struct Offset { var shape: PCBPolygonGeometry; var nanometres: Int64; var rings: PCBClipRings; var used: Int }
    private struct Grown: Hashable { var shape: PCBPolygonGeometry; var nanometres: Int64 }
    struct Moat: Hashable { var shape: PCBPolygonGeometry; var center: PCBPoint; var gap: Double; var width: Double }
    private struct Stamped { var rings: PCBClipRings; var used: Int }
    /// Generations an entry survives unused: enough for the mechanical-pad passes
    /// and island passes of one calculation plus the next edit.
    private static let lifetime = 3
    private var generation = 0
    private var fills: [PolygonID: [Fill]] = [:]
    private var clearances: [PolygonID: [Offset]] = [:]
    private var grown: [Grown: Stamped] = [:]
    private var moats: [Moat: Stamped] = [:]
    private var tiles: [PolygonID: PCBOpeningTiles] = [:]
    /// Each pour's fill grown by a clearance, by tile; the tile's radius is the distance.
    private var grownTiles: [PolygonID: PCBOpeningTiles] = [:]

    var isEmpty: Bool { fills.isEmpty && clearances.isEmpty && grown.isEmpty && moats.isEmpty && tiles.isEmpty && grownTiles.isEmpty }
    mutating func begin() { generation += 1 }
    mutating func end(keeping polygons: Set<PolygonID>) {
        let oldest = generation - Self.lifetime + 1
        fills = fills.filter { polygons.contains($0.key) }.mapValues { $0.filter { $0.used >= oldest } }.filter { !$0.value.isEmpty }
        clearances = clearances.filter { polygons.contains($0.key) }.mapValues { $0.filter { $0.used >= oldest } }.filter { !$0.value.isEmpty }
        grown = grown.filter { $0.value.used >= oldest }
        moats = moats.filter { $0.value.used >= oldest }
        tiles = tiles.filter { polygons.contains($0.key) }.mapValues { var t = $0; t.prune(oldest: oldest); return t }.filter { !$0.value.isEmpty }
        grownTiles = grownTiles.filter { polygons.contains($0.key) }.mapValues { var t = $0; t.prune(oldest: oldest); return t }.filter { !$0.value.isEmpty }
    }
    /// The difference and narrow-feature cleanup of one pour; `make` gets the
    /// pour's tiled-cleanup results to reuse and update.
    mutating func fill(_ id: PolygonID, base: PCBPolygonGeometry, rings: [[PCBIntegerPoint]], minimumWidth: Double,
                       _ make: (inout PCBOpeningTiles) throws -> PCBPolygonGeometry) rethrows -> PCBPolygonGeometry {
        if let hit = fills[id]?.firstIndex(where: { $0.minimumWidth == minimumWidth && $0.base == base && $0.rings == rings }) {
            fills[id]![hit].used = generation
            return fills[id]![hit].filled
        }
        var pieces = tiles[id] ?? .init()
        pieces.generation = generation
        let filled = try make(&pieces)
        tiles[id] = pieces.isEmpty ? nil : pieces
        fills[id, default: []].append(.init(base: base, rings: rings, minimumWidth: minimumWidth, filled: filled, used: generation))
        return filled
    }
    /// An earlier pour's fill grown by a clearance; `make` gets the pour's grown
    /// tiles to reuse and update.
    mutating func clearance(of id: PolygonID, shape: PCBPolygonGeometry, nanometres: Int64,
                            _ make: (inout PCBOpeningTiles) throws -> PCBPolygonGeometry) rethrows -> PCBClipRings {
        if let hit = clearances[id]?.firstIndex(where: { $0.nanometres == nanometres && $0.shape == shape }) {
            clearances[id]![hit].used = generation
            return clearances[id]![hit].rings
        }
        var pieces = grownTiles[id] ?? .init()
        pieces.generation = generation
        let rings = PCBClipRings(try make(&pieces))
        grownTiles[id] = pieces.isEmpty ? nil : pieces
        clearances[id, default: []].append(.init(shape: shape, nanometres: nanometres, rings: rings, used: generation))
        return rings
    }
    /// Fixed copper grown by a clearance.
    mutating func grown(_ shape: PCBPolygonGeometry, nanometres: Int64, _ make: () throws -> PCBPolygonGeometry) rethrows -> PCBClipRings {
        let key = Grown(shape: shape, nanometres: nanometres)
        if let hit = grown[key] { grown[key]!.used = generation; return hit.rings }
        let rings = PCBClipRings(try make())
        grown[key] = .init(rings: rings, used: generation)
        return rings
    }
    /// A thermal-relief moat.
    mutating func moat(_ key: Moat, _ make: () throws -> PCBPolygonGeometry) rethrows -> PCBClipRings {
        if let hit = moats[key] { moats[key]!.used = generation; return hit.rings }
        let rings = PCBClipRings(try make())
        moats[key] = .init(rings: rings, used: generation)
        return rings
    }
}

/// Each copper layer's contacts from the last connectivity sweep, by position
/// within the layer, with the nets and shapes they were found from.
struct PCBContactMemo: Sendable {
    struct Node: Equatable, Sendable { var net: NetID?; var shape: PCBPolygonGeometry }
    struct Layer: Sendable { var nodes: [Node]; var contacts: [Int: [Int]] }
    var layers: [String: Layer] = [:]
}

/// A shape's rings with their bounds, so a pour picks out only those near it.
struct PCBClipRings: Sendable {
    let rings: [[PCBIntegerPoint]]
    let bounds: [PCBIntegerBounds]
    init(_ shape: PCBPolygonGeometry) {
        rings = shape.rings.filter { !$0.isEmpty }
        bounds = rings.map { PCBIntegerBounds([$0])! }
    }
    func append(touching box: PCBIntegerBounds, to out: inout [[PCBIntegerPoint]]) {
        for i in rings.indices where bounds[i].intersects(box) { out.append(rings[i]) }
    }
}

/// Uniform grid over item bounds; queries return each candidate once, in index order.
struct PCBBoundsGrid {
    private struct Cell: Hashable { var x: Int; var y: Int }
    private static let size = 0.002
    private var cells: [Cell: [Int]] = [:]
    private func span(_ b: PCBGeometryBounds) -> (ClosedRange<Int>, ClosedRange<Int>) {
        (Int(floor(b.minX / Self.size))...Int(floor(b.maxX / Self.size)), Int(floor(b.minY / Self.size))...Int(floor(b.maxY / Self.size)))
    }
    mutating func insert(_ item: Int, _ bounds: PCBGeometryBounds) {
        let (xs, ys) = span(bounds)
        for x in xs { for y in ys { cells[Cell(x: x, y: y), default: []].append(item) } }
    }
    func query(_ bounds: PCBGeometryBounds) -> [Int] {
        let (xs, ys) = span(bounds)
        var found = Set<Int>()
        for x in xs { for y in ys { if let items = cells[Cell(x: x, y: y)] { found.formUnion(items) } } }
        return found.sorted()
    }
}

/// Runs `count` independent calculations on every core and returns their results
/// in order, so the outcome is the same as running them one after another.
/// `body` may read shared state but must not change it.
public func concurrentMap<T>(_ count: Int, _ body: (Int) -> T) -> [T] {
    guard count > 1 else { return (0..<count).map(body) }
    return withoutActuallyEscaping(body) { body in
        let work = UncheckedSendable(body)
        return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            let slots = UncheckedSendable(buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: count) { (slots.value + $0).initialize(to: work.value($0)) }
            initialized = count
        }
    }
}

/// Passes to worker threads what they only read, or write one slot of each.
private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}


/// The pour, the pour clearance check and the mechanical-pad check all need the same board
/// materials with mechanical pads resolved against the same fills, so the last ones are kept.
/// Unchanged arrays share storage, which makes the comparison cheap. Failures are never kept.
final class PCBMaterialsMemo: @unchecked Sendable {
    static let shared = PCBMaterialsMemo()
    private struct Resolved: Equatable { var project: Project; var fills: [PolygonID: PCBPolygonGeometry] }
    private let lock = NSLock()
    private var lastRaw: (project: Project, value: [PCBPourMaterial])?
    private var lastResolved: (inputs: Resolved, value: (materials: [PCBPourMaterial], nets: [PCBMechanicalPadKey: Set<NetID>]))?
    private var lastNets: (inputs: Resolved, value: [PCBMechanicalPadKey: Set<NetID>])?
    /// Pads near mechanical pads do not move with tracks and vias; kept by the board without them.
    private var lastPads: (board: Project, reach: [PCBGeometryBounds], pads: [PCBPourMaterial])?
    /// `PCBPourCache.materials(project, resolveMechanical: false)`.
    func raw(_ project: Project) throws -> [PCBPourMaterial] {
        if let found = lock.withLock({ lastRaw?.project == project ? lastRaw?.value : nil }) { return found }
        let value = try PCBPourCache.materials(project, resolveMechanical: false)
        lock.withLock { lastRaw = (project, value) }
        return value
    }
    /// `PCBPourCache.resolvingMechanical` of the raw materials against `fills`.
    func resolved(_ project: Project, fills: [PolygonID: PCBPolygonGeometry]) throws
        -> (materials: [PCBPourMaterial], nets: [PCBMechanicalPadKey: Set<NetID>]) {
        let inputs = Resolved(project: project, fills: fills)
        if let found = lock.withLock({ lastResolved?.inputs == inputs ? lastResolved?.value : nil }) { return found }
        let value = try PCBPourCache.resolvingMechanical(raw(project), project: project, fills: fills)
        lock.withLock { lastResolved = (inputs, value) }
        return value
    }
    /// The nets mechanical pads join; built from only the copper near them unless `resolved` already has them.
    func mechanicalNets(_ project: Project, fills: [PolygonID: PCBPolygonGeometry]) throws -> [PCBMechanicalPadKey: Set<NetID>] {
        let inputs = Resolved(project: project, fills: fills)
        if let found = lock.withLock({ lastResolved?.inputs == inputs ? lastResolved?.value.nets : lastNets?.inputs == inputs ? lastNets?.value : nil }) {
            return found
        }
        let board = project.withoutCopperGeometry
        let pads: (reach: [PCBGeometryBounds], pads: [PCBPourMaterial])
        if let found = lock.withLock({ lastPads?.board == board ? lastPads.map { ($0.reach, $0.pads) } : nil }) { pads = found }
        else {
            let reach = PCBPourCache.mechanicalReach(project)
            pads = (reach, try PCBPourCache.materials(project, includeRoutes: false, resolveMechanical: false, near: reach))
            lock.withLock { lastPads = (board, pads.reach, pads.pads) }
        }
        let routes = try PCBPourCache.materials(project, includePads: false, resolveMechanical: false, near: pads.reach)
        let value = try PCBPourCache.resolvingMechanical(pads.pads + routes, project: project, fills: fills).nets
        lock.withLock { lastNets = (inputs, value) }
        return value
    }
}

public extension Project {

    /// Every net a board object, constraint, requirement, intent or tuner names.
    /// Schematic wires, labels, junctions and endpoints are not included.
    /// A new stored NetID field must be added here, or net pruning may drop its net.
    var netIDsReferencedOutsideSchematic: Set<NetID> {
        var named = Set<NetID>()
        named.formUnion(tracks.map(\.netID)); named.formUnion(vias.map(\.netID))
        named.formUnion(pcbPolygons.compactMap(\.netID)); named.formUnion(pcbHoles.compactMap(\.netID))
        named.formUnion(pcbGraphics.compactMap(\.netID))
        named.formUnion(pcbPlacements.flatMap { ($0.mechanicalPadNets ?? [:]).values })
        named.formUnion(constraints.netAssignments.map(\.netID))
        named.formUnion((constraints.impedanceProfiles ?? []).flatMap { $0.layers.compactMap(\.referenceNetID) })
        named.formUnion((signalRequirements?.paths ?? []).flatMap { $0.sections.map(\.netID) })
        named.formUnion(nets.compactMap { $0.routingIntent?.differentialPairNetID })
        named.formUnion(tuners.flatMap { $0.inputs.compactMap(\.netID) })
        for index in components.indices {
            named.formUnion(components[index].intent.placement.flatMap { $0.kind.netReferences })
        }
        return named
    }

}
