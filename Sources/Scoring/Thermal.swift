import BoardModel
import Intent

/// Thermal: copper and vias that spread heat from hot pads, track and via temperature rise for the current a net
/// carries, room between heat sources, and distance from heat-sensitive parts. Geometric estimates; no simulation.
enum Thermal: CategoryEvaluator {
    static let id = "thermal"

    static func evaluate(_ index: BoardIndex, rubric: CategoryRubric) throws -> [ObjectEvaluation] {
        let minClass = CurrentClass(amperes: try rubric.parameter("min_current_A"))
        let radius = try rubric.parameter("spread_radius_mm") * 1e6
        let step = nm(mm: try rubric.parameter("raster_step_mm"))
        let groupRadius = try rubric.parameter("via_group_radius_mm") * 1e6
        func target(_ prefix: String, _ c: CurrentClass) throws -> Double {
            try rubric.parameter("\(prefix)_\(max(c, .under0_5A).rawValue)")
        }
        let parts = index.intent.parts
        let sources = parts.keys.filter { parts[$0]!.heat == .source }.sorted(by: NaturalOrder.less)
        let hot = sources.filter { heatClass($0, index) >= minClass }
        var result: [ObjectEvaluation] = []

        for ref in sources {
            let cls = heatClass(ref, index)
            var measurements: [Measurement] = []
            if let pads = index.hotPads[ref] {
                let goal = try target("copper_mm2", cls)
                let area = connectedArea(pads, radius: radius, step: step, index)
                measurements.append(copper(ref, pads, cls, goal: goal, radius: radius, area: area, index))
                // Vias matter when the pad's own layer cannot spread the heat by itself.
                let ownLayers = Set(pads.flatMap { index.board.pads[$0].shapes.flatMap(\.layers) })
                let own = index.board.copperLayers.filter(ownLayers.contains).reduce(0) { $0 + (area[$1] ?? 0) } / 1e12
                if own < goal, let m = thermalVias(ref, pads, cls, goal: try target("vias_W_per_K", cls), index) { measurements.append(m) }
            }
            if cls >= minClass, let m = spacing(ref, among: hot, index) { measurements.append(m) }
            guard !measurements.isEmpty else { continue }
            var object = ObjectEvaluation(kind: "part", name: ref, weight: 1, measurements: measurements,
                                          location: PowerIntegrity.partLocation(ref, index))
            object.weightKey = cls.rawValue
            result.append(object)
        }

        for ref in parts.keys.filter({ parts[$0]!.heat == .sensitive }).sorted(by: NaturalOrder.less) {
            guard let m = sensitiveDistance(ref, from: hot, index) else { continue }
            result.append(ObjectEvaluation(kind: "part", name: ref, weight: 1, measurements: [m], location: PowerIntegrity.partLocation(ref, index)))
        }

        for net in index.intent.nets.keys.sorted(by: NaturalOrder.less) {
            let intent = index.intent.nets[net]!
            guard [.powerRail, .highCurrent, .switchingNode].contains(intent.role), intent.current >= minClass,
                  let m = temperatureRise(net, intent.current, groupRadius: groupRadius, index) else { continue }
            result.append(ObjectEvaluation(kind: "net", name: net, weight: 1, measurements: [m], location: index.padLocation(net: net)))
        }
        return result
    }

    /// A part's heat class: its own current class, else the largest class of the nets on its pads.
    static func heatClass(_ ref: String, _ index: BoardIndex) -> CurrentClass {
        if let c = index.intent.parts[ref]?.current { return c }
        let nets = (index.padsByPart[ref] ?? []).compactMap { index.board.pads[$0].net }
        return nets.compactMap { n -> CurrentClass? in
            let role = index.intent.nets[n]?.role
            return role == .ground ? nil : index.intent.nets[n]?.current
        }.max() ?? .under0_5A
    }

    // MARK: Hot pads

    /// Copper area tied to the hot pads within `radius`, on the pads' layers and every layer their thermal vias reach.
    static func copper(_ ref: String, _ pads: [Int], _ cls: CurrentClass, goal: Double, radius: Double, area: [String: Double],
                       _ index: BoardIndex) -> Measurement {
        let mm2 = index.board.copperLayers.reduce(0) { $0 + (area[$1] ?? 0) } / 1e12
        let ratio = goal > 0 ? mm2 / goal : 1
        let layerText = index.board.copperLayers.filter { (area[$0] ?? 0) > 0 }.joined(separator: ", ")
        return Measurement(
            metric: "hot_pad_copper", value: ratio,
            reference: "\(Int(mm2.rounded())) mm² within \(trimmed(radius / 1e6)) mm on \(layerText); target \(trimmed(goal)) mm² for \(cls.rawValue)",
            locations: [Location(layer: nil, point: index.board.pads[pads[0]].position)],
            message: "\(ref)'s hot pad reaches \(Int(mm2.rounded())) mm² of copper within \(trimmed(radius / 1e6)) mm "
                + "(target \(trimmed(goal)) mm² for \(cls.rawValue), \(Int((ratio * 100).rounded()))%)")
    }

    /// Area of copper joined to the pads within `radius` of any of them, by layer, nm²: on the pads' own layers and
    /// those their thermal vias reach. Copper shared by several pads counts once.
    static func connectedArea(_ pads: [Int], radius: Double, step: Int64, _ index: BoardIndex) -> [String: Double] {
        var total: [String: Double] = [:]
        let board = index.board
        var byNet: [String: [Int]] = [:]
        for p in pads { if let net = board.pads[p].net { byNet[net, default: []].append(p) } }
        for net in byNet.keys.sorted() {
            for (k, v) in connectedArea(byNet[net]!, net: net, radius: radius, step: step, index) { total[k, default: 0] += v }
        }
        return total
    }

    static func connectedArea(_ pads: [Int], net: String, radius: Double, step: Int64, _ index: BoardIndex) -> [String: Double] {
        let board = index.board
        let graph = index.graph(net)
        let reached = graph.connected(to: pads.flatMap { graph.padNodes[$0] ?? [] })
        let thermal = pads.flatMap { thermalVias(of: $0, index) }
        let layers = Set(pads.flatMap { board.pads[$0].shapes.flatMap(\.layers) }).union(thermal.flatMap { board.vias[$0].layers })
        let centres = pads.map { board.pads[$0].position }
        let r = Int64(radius)
        let window = centres.dropFirst().reduce(Box(minX: centres[0].x - r, minY: centres[0].y - r, maxX: centres[0].x + r, maxY: centres[0].y + r)) {
            $0.union(Box(minX: $1.x - r, minY: $1.y - r, maxX: $1.x + r, maxY: $1.y + r))
        }
        let columns = Int(window.width / step) + 1, rows = Int(window.height / step) + 1
        // Cells within the radius of some pad.
        var inside = [Bool](repeating: false, count: columns * rows)
        for c in centres {
            let x0 = Int((c.x - r - window.minX) / step), y0 = Int((c.y - r - window.minY) / step)
            for y in max(0, y0)...min(rows - 1, y0 + Int(2 * r / step) + 1) {
                let dy = Double(window.minY + Int64(y) * step + step / 2 - c.y)
                for x in max(0, x0)...min(columns - 1, x0 + Int(2 * r / step) + 1) {
                    let dx = Double(window.minX + Int64(x) * step + step / 2 - c.x)
                    if dx * dx + dy * dy <= radius * radius { inside[y * columns + x] = true }
                }
            }
        }
        var total: [String: Double] = [:]
        for layer in board.copperLayers where layers.contains(layer) {
            var grid = [Bool](repeating: false, count: columns * rows)
            func mark(_ box: Box, _ covers: (Point) -> Bool) {
                guard box.intersects(window) else { return }
                let x0 = max(0, Int((box.minX - window.minX) / step)), x1 = min(columns - 1, Int((box.maxX - window.minX) / step))
                let y0 = max(0, Int((box.minY - window.minY) / step)), y1 = min(rows - 1, Int((box.maxY - window.minY) / step))
                guard x0 <= x1, y0 <= y1 else { return }
                for y in y0...y1 {
                    for x in x0...x1 where inside[y * columns + x] && !grid[y * columns + x] {
                        let q = Point(window.minX + Int64(x) * step + step / 2, window.minY + Int64(y) * step + step / 2)
                        if covers(q) { grid[y * columns + x] = true }
                    }
                }
            }
            let key = NetLayer(net: net, layer: layer)
            for (k, island) in (index.islandIndexes[key] ?? []).enumerated() {
                guard let id = graph.islandIDs[key]?[k], graph.islands[id].nodes.contains(where: reached.contains) else { continue }
                mark(island.box, island.contains)
            }
            for t in index.segmentsByNet[net] ?? [] {
                let s = board.tracks[t]
                guard s.layer == layer, let first = graph.trackNodes[t]?.first, reached.contains(first), let box = s.shape.box else { continue }
                let half = Double(s.width) / 2
                mark(box) { Geometry.pointSegmentDistance($0, s.start, s.end) <= half }
            }
            for entry in index.padShapes[key] ?? [] where (graph.padNodes[entry.pad] ?? []).contains(where: reached.contains) {
                mark(entry.box) { Geometry.touches(Shape(core: [$0], radius: 0), entry.shape, tolerance: 0) }
            }
            for v in index.viasByNet[net] ?? [] where board.vias[v].layers.contains(layer) {
                guard (graph.viaNodes[v] ?? []).contains(where: reached.contains), let box = board.vias[v].shape.box else { continue }
                let via = board.vias[v]
                mark(box) { distance($0, via.position) <= Double(via.diameter) / 2 }
            }
            let count = grid.lazy.filter { $0 }.count
            if count > 0 { total[layer] = Double(count) * Double(step) * Double(step) }
        }
        return total
    }

    /// Thermal vias of a hot pad: vias of its net classed thermal that touch the pad within the rubric's reach.
    static func thermalVias(of p: Int, _ index: BoardIndex) -> [Int] {
        let board = index.board
        let pad = board.pads[p]
        guard let net = pad.net else { return [] }
        return (index.viasByNet[net] ?? []).filter { v in
            guard index.viaClasses[v] == .thermal else { return false }
            let via = board.vias[v]
            return pad.shapes.contains { s in
                !Set(s.layers).isDisjoint(with: via.layers)
                    && Geometry.touches(Shape(core: [via.position], radius: 0), s.shape, tolerance: index.thermalViaReach)
            }
        }
    }

    /// Conductance of the thermal vias under an exposed pad, against the target for the part's class. Surface-mount
    /// parts with three or more pads only: two-pad parts and through-hole parts shed heat another way.
    static func thermalVias(_ ref: String, _ pads: [Int], _ cls: CurrentClass, goal: Double, _ index: BoardIndex) -> Measurement? {
        let board = index.board
        guard (index.padsByPart[ref]?.count ?? 0) >= 3 else { return nil }
        let smd = pads.filter { board.pads[$0].drill == nil && board.pads[$0].kind == .smd }
        guard !smd.isEmpty else { return nil }
        var conductance = 0.0, count = 0
        for p in smd {
            let padLayers = Set(board.pads[p].shapes.flatMap(\.layers))
            for v in thermalVias(of: p, index) {
                let via = board.vias[v]
                guard let from = via.layers.first(where: padLayers.contains) else { continue }
                let far = via.layers.max { index.physical.span(from, $0) < index.physical.span(from, $1) } ?? from
                conductance += index.physical.barrelConductance(span: index.physical.span(from, far), drill: via.drill)
                count += 1
            }
        }
        let ratio = goal > 0 ? conductance / goal : 1
        let mW = conductance * 1000
        return Measurement(
            metric: "thermal_vias", value: ratio,
            reference: "\(plural(count, "via")), \(round2(mW)) mW/K; target \(trimmed(goal * 1000)) mW/K for \(cls.rawValue)",
            locations: [Location(layer: nil, point: board.pads[smd[0]].position)],
            message: count == 0 ? "\(ref)'s exposed pad has no thermal vias (target \(trimmed(goal * 1000)) mW/K for \(cls.rawValue))"
                : "\(ref)'s exposed pad has \(plural(count, "thermal via")) conducting \(round2(mW)) mW/K "
                    + "(target \(trimmed(goal * 1000)) mW/K for \(cls.rawValue), \(Int((ratio * 100).rounded()))%)")
    }

    // MARK: Placement of heat

    /// Gap between two parts' copper, nm; 0 when they overlap.
    static func gap(_ a: Box, _ b: Box) -> Double {
        let dx = Double(max(0, max(a.minX - b.maxX, b.minX - a.maxX)))
        let dy = Double(max(0, max(a.minY - b.maxY, b.minY - a.maxY)))
        return (dx * dx + dy * dy).squareRoot()
    }

    static func nearest(_ ref: String, among others: [String], _ index: BoardIndex) -> (ref: String, gap: Double)? {
        guard let box = index.partBox(ref) else { return nil }
        var best: (ref: String, gap: Double)?
        for other in others where other != ref {
            guard let b = index.partBox(other) else { continue }
            let g = gap(box, b)
            if best == nil || g < best!.gap { best = (other, g) }
        }
        return best
    }

    static func spacing(_ ref: String, among hot: [String], _ index: BoardIndex) -> Measurement? {
        guard let (other, g) = nearest(ref, among: hot, index) else { return nil }
        return Measurement(
            metric: "heat_spacing", value: g / 1e6, reference: "nearest heat source \(other)",
            locations: [Location(layer: nil, point: PowerIntegrity.partLocation(ref, index)!.point)],
            message: "\(ref) sits \(formatMM(g)) mm from \(other), another heat source")
    }

    static func sensitiveDistance(_ ref: String, from hot: [String], _ index: BoardIndex) -> Measurement? {
        guard let (other, g) = nearest(ref, among: hot, index) else { return nil }
        return Measurement(
            metric: "heat_distance", value: g / 1e6, reference: "nearest heat source \(other)",
            locations: [Location(layer: nil, point: PowerIntegrity.partLocation(ref, index)!.point)],
            message: "\(ref) is heat-sensitive and sits \(formatMM(g)) mm from heat source \(other)")
    }

    // MARK: Temperature rise

    /// The hottest track run or via on the net's current paths, at the current each carries in the drop estimate.
    ///
    /// - A run is a track chain between pads, vias, pours and branch points. Its rise is IPC-2221's, capped by what
    ///   conduction along the run to the copper at its two ends allows: a short neck into a pad or pour loses heat
    ///   there, which IPC-2221 ignores. The cap still rises as the neck gets thinner.
    /// - A via uses IPC-2221 on its barrel, as via current calculators do. Vias side by side within `groupRadius`
    ///   that join the same layers share their current.
    static func temperatureRise(_ net: String, _ cls: CurrentClass, groupRadius: Double, _ index: BoardIndex) -> Measurement? {
        let current = index.classCurrent(cls)
        guard let flow = index.flow(net, current: current) else { return nil }
        let graph = index.graph(net)
        let board = index.board
        let physical = index.physical
        struct Pair: Hashable { let a: Int, b: Int; init(_ x: Int, _ y: Int) { a = min(x, y); b = max(x, y) } }
        var through: [Pair: Double] = [:]
        for b in flow.branches { through[Pair(b.from, b.to)] = b.current }
        /// A node a track run passes straight through.
        func passes(_ n: Int) -> Bool {
            let node = graph.nodes[n]
            return node.pad == nil && node.via == nil && graph.nodeIslands[n].isEmpty
                && graph.edges[n].count == 2 && graph.edges[n].allSatisfy { $0.kind == .track }
        }
        var seen = Set<Pair>()
        var worst: (rise: Double, text: String, at: Point, layer: String?)?
        for b in flow.branches {
            let a = graph.nodes[b.from], c = graph.nodes[b.to]
            var rise = 0.0, text = ""
            switch b.edge.kind {
            case .track:
                guard seen.insert(Pair(b.from, b.to)).inserted else { continue }
                var length = b.edge.length, width = b.edge.width, amps = b.current
                for (start, back) in [(b.to, b.from), (b.from, b.to)] {
                    var n = start, p = back
                    while passes(n), let e = graph.edges[n].first(where: { $0.to != p }), seen.insert(Pair(n, e.to)).inserted {
                        length += e.length; width = min(width, e.width)
                        amps = max(amps, through[Pair(n, e.to)] ?? 0)
                        p = n; n = e.to
                    }
                }
                let area = width * Physical.metre * physical.copperThickness(a.layer)
                let ipc = physical.temperatureRise(current: amps, area: area, outerLayer: physical.outer.contains(a.layer))
                let run = length * Physical.metre
                let conduction = amps * amps * Physical.resistivity * run * run / (8 * Physical.conductivity * area * area)
                rise = min(ipc, conduction)
                text = "a \(formatMM(length)) mm run of \(formatMM(width, 2)) mm track on \(a.layer) carrying \(round2(amps)) A"
            case .barrel:
                guard let v = b.edge.via else { continue }
                let via = board.vias[v]
                let parallel = (index.viasByNet[net] ?? []).filter { w in
                    let o = board.vias[w]
                    return o.layers.contains(a.layer) && o.layers.contains(c.layer) && distance(o.position, via.position) <= groupRadius
                }.count
                let share = b.current / Double(max(1, parallel))
                rise = physical.temperatureRise(current: share, area: physical.barrelArea(drill: via.drill), outerLayer: false)
                text = parallel > 1 ? "\(parallel) vias side by side carrying \(round2(share)) A each"
                    : "a single \(formatMM(Double(via.drill), 2)) mm via carrying \(round2(b.current)) A"
            default:
                continue
            }
            if worst == nil || rise > worst!.rise {
                worst = (rise, text, Point((a.point.x + c.point.x) / 2, (a.point.y + c.point.y) / 2), b.edge.kind == .track ? a.layer : nil)
            }
        }
        guard let worst else {
            guard !flow.branches.isEmpty else { return nil }
            return Measurement(metric: "temperature_rise", value: 0, reference: "\(trimmed(current)) A (\(cls.rawValue)) spread over the loads",
                               message: "\(net) carries its current in pours and pads only; no track or via to heat")
        }
        let shown = worst.rise.isFinite ? round2(worst.rise) : "unbounded"
        return Measurement(
            metric: "temperature_rise", value: worst.rise.isFinite ? worst.rise : 1000,
            reference: "\(trimmed(current)) A (\(cls.rawValue)) spread over the loads",
            locations: [Location(layer: worst.layer, point: worst.at)],
            message: "\(net)'s hottest copper is \(worst.text): an estimated \(shown) °C rise")
    }
}
