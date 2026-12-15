import BoardModel
import Intent

/// Signal integrity: the return path and geometry of differential pairs, clocks and other high-speed nets.
/// A pair is one object holding both nets. Every value is a geometric estimate; nothing is simulated.
enum SignalIntegrity: CategoryEvaluator {
    static let id = "signal_integrity"

    struct Settings {
        var step: Double
        var returnCap: Double
        var coupledGap: Double
        var neckReach: Double
        var spread: Double
    }

    static func evaluate(_ index: BoardIndex, rubric: CategoryRubric) throws -> [ObjectEvaluation] {
        let settings = Settings(step: try rubric.parameter("sample_step_mm") * 1e6, returnCap: try rubric.parameter("return_via_cap_mm") * 1e6,
                                coupledGap: try rubric.parameter("coupled_gap_mm") * 1e6, neckReach: try rubric.parameter("neck_reach_mm") * 1e6,
                                spread: try rubric.parameter("location_spread_mm") * 1e6)
        let planes = Planes(index)
        // Intent may name nets the board no longer has; only nets with pads or tracks are scored.
        let boardNets = Set(index.padsByNet.keys).union(index.segmentsByNet.keys)
        var result: [ObjectEvaluation] = []
        var done = Set<String>()
        for net in index.intent.nets.keys.sorted(by: NaturalOrder.less) where !done.contains(net) && boardNets.contains(net) {
            let intent = index.intent.nets[net]!
            guard [.diffPair, .clock, .highSpeed].contains(intent.role) else { continue }
            var nets = [net]
            if intent.role == .diffPair, let p = intent.partner, p != net, boardNets.contains(p), index.intent.nets[p]?.role == .diffPair {
                nets = [net, p].sorted(by: NaturalOrder.less)
            }
            done.formUnion(nets)
            guard nets.contains(where: { !(index.segmentsByNet[$0] ?? []).isEmpty }) else { continue }
            let name = nets.joined(separator: pairSeparator)
            let unrouted = nets.contains { (index.unrouted[$0] ?? 0) > 0 }
            let notRouted = unrouted ? "net not fully routed" : nil

            var measurements: [Measurement] = []
            measurements.append(unreferenced(index, nets, name, planes, settings))
            if let m = returnVias(index, nets, name, planes, settings) { measurements.append(m) }
            if nets.count == 2 {
                var skew = skew(index, nets, name)
                skew.assessable = !unrouted; skew.reason = notRouted
                measurements.append(skew)
                var coupling = uncoupled(index, nets, name, settings)
                coupling.assessable = !unrouted; coupling.reason = notRouted
                measurements.append(coupling)
            }
            if var stub = stubs(index, nets, name) {
                stub.assessable = !unrouted; stub.reason = notRouted
                measurements.append(stub)
            }
            if let m = widthChanges(index, nets, name, settings) { measurements.append(m) }
            let location = nets.compactMap { index.padLocation(net: $0) }.first
            result.append(ObjectEvaluation(kind: nets.count == 2 ? "pair" : "net", name: name, weight: 1, measurements: measurements,
                                           location: location))
        }
        return result
    }

    /// Joins the two nets of a pair in its object name.
    static let pairSeparator = " / "

    // MARK: Return path

    /// Ground and power pours, the planes a signal can return through, and the ground vias that join them.
    struct Planes {
        let layers: [String]
        let order: [String: Int]
        var regions: [String: [RegionIndex]] = [:]
        var groundPoints: [Point] = []

        init(_ index: BoardIndex) {
            layers = index.board.copperLayers
            order = Dictionary(layers.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            func isPlane(_ net: String) -> Bool { [.ground, .powerRail].contains(index.intent.nets[net]?.role) }
            func isGround(_ net: String?) -> Bool { net.map { index.intent.nets[$0]?.role == .ground } ?? false }
            for key in index.islandIndexes.keys.sorted(by: { ($0.layer, $0.net) < ($1.layer, $1.net) }) where isPlane(key.net) {
                regions[key.layer, default: []] += index.islandIndexes[key]!
            }
            groundPoints = index.board.vias.filter { isGround($0.net) }.map(\.position)
                + index.board.pads.filter { $0.drill != nil && $0.kind == .throughHole && isGround($0.net) }.map(\.position)
        }

        /// Layers next to `layer` with a plane under the point.
        func references(_ p: Point, _ layer: String) -> Set<String> {
            guard let i = order[layer] else { return [] }
            var found = Set<String>()
            for j in [i - 1, i + 1] where j >= 0 && j < layers.count {
                if (regions[layers[j]] ?? []).contains(where: { $0.contains(p) }) { found.insert(layers[j]) }
            }
            return found
        }

        func nearestGround(_ p: Point) -> Double? { groundPoints.map { distance($0, p) }.min() }
    }

    /// Track length with no plane on a layer next to it.
    static func unreferenced(_ index: BoardIndex, _ nets: [String], _ name: String, _ planes: Planes, _ settings: Settings) -> Measurement {
        var missing = 0.0, total = 0.0, places: [Location] = []
        for net in nets {
            for i in index.segmentsByNet[net] ?? [] {
                let t = index.board.tracks[i]
                let length = index.segmentLength(t)
                guard length > 0 else { continue }
                total += length
                let pieces = max(1, Int((length / settings.step).rounded(.up)))
                for k in 0..<pieces {
                    let mid = lerp(t.start, t.end, (Double(k) + 0.5) / Double(pieces))
                    guard planes.references(mid, t.layer).isEmpty else { continue }
                    missing += length / Double(pieces)
                    if places.count < 10, !places.contains(where: { distance($0.point, mid) < settings.spread }) {
                        places.append(Location(layer: t.layer, point: mid))
                    }
                }
            }
        }
        let value = missing / 1e6
        return Measurement(metric: "unreferenced", value: value, reference: "of \(formatMM(total)) mm routed", locations: places,
                           message: value > 0 ? "\(name) runs \(formatMM(missing)) mm of its \(formatMM(total)) mm with no ground or power plane on a layer next to it"
                                              : "\(name) has a plane next to all \(formatMM(total)) mm of its routing")
    }

    /// Layers a net's copper leaves a via on: tracks ending on it and pads over it.
    static func usedLayers(_ index: BoardIndex, via v: Via, net: String) -> [String] {
        let r = Double(v.diameter) / 2
        var used = Set<String>()
        for i in index.segmentsByNet[net] ?? [] {
            let t = index.board.tracks[i]
            if distance(t.start, v.position) <= r || distance(t.end, v.position) <= r { used.insert(t.layer) }
        }
        for layer in v.layers where index.pad(containing: v.position, net: net, layer: layer) != nil { used.insert(layer) }
        return v.layers.filter(used.contains)
    }

    /// Layer changes that move the signal to another reference plane, and how far the nearest ground via is.
    static func returnVias(_ index: BoardIndex, _ nets: [String], _ name: String, _ planes: Planes, _ settings: Settings) -> Measurement? {
        var needs: [(via: Via, distance: Double)] = []
        for net in nets {
            for i in index.viasByNet[net] ?? [] {
                let v = index.board.vias[i]
                let used = usedLayers(index, via: v, net: net)
                guard used.count >= 2 else { continue }
                // One plane next to every layer used carries the return current past the via on its own.
                var shared: Set<String>?
                for layer in used { let refs = planes.references(v.position, layer); shared = shared.map { $0.intersection(refs) } ?? refs }
                if let shared, !shared.isEmpty { continue }
                needs.append((v, min(settings.returnCap, planes.nearestGround(v.position) ?? settings.returnCap)))
            }
        }
        guard !needs.isEmpty else { return nil }
        let sorted = needs.enumerated().sorted { a, b in (b.element.distance, a.offset) < (a.element.distance, b.offset) }.map(\.element)
        let worst = sorted[0]
        let far = worst.distance >= settings.returnCap ? "no ground via within \(formatMM(settings.returnCap)) mm" : "the nearest ground via is \(formatMM(worst.distance, 2)) mm away"
        return Measurement(metric: "return_via", value: worst.distance / 1e6, reference: plural(needs.count, "layer change") + " between reference planes",
                           locations: sorted.prefix(10).map { Location(layer: nil, point: $0.via.position) },
                           message: "\(name) changes reference plane at \(plural(needs.count, "via")); at the worst, \(far)")
    }

    // MARK: Pairs

    static func skew(_ index: BoardIndex, _ nets: [String], _ name: String) -> Measurement {
        let lengths = nets.map { net in (index.segmentsByNet[net] ?? []).reduce(0.0) { $0 + index.segmentLength(index.board.tracks[$1]) } }
        let skew = abs(lengths[0] - lengths[1])
        return Measurement(metric: "skew", value: skew / 1e6, reference: "\(nets[0]) \(formatMM(lengths[0], 2)) mm, \(nets[1]) \(formatMM(lengths[1], 2)) mm",
                           message: "\(name) differ in routed length by \(formatMM(skew, 2)) mm (\(formatMM(lengths[0], 2)) and \(formatMM(lengths[1], 2)) mm)")
    }

    /// Length of each net of a pair that does not run beside its partner on the same layer; the larger of the two.
    static func uncoupled(_ index: BoardIndex, _ nets: [String], _ name: String, _ settings: Settings) -> Measurement {
        var worst = (length: 0.0, net: nets[0], places: [Location]())
        for (k, net) in nets.enumerated() {
            let partner = (index.segmentsByNet[nets[1 - k]] ?? []).map { index.board.tracks[$0] }
            var length = 0.0, places: [Location] = []
            for i in index.segmentsByNet[net] ?? [] {
                let t = index.board.tracks[i]
                let total = index.segmentLength(t)
                guard total > 0 else { continue }
                let pieces = max(1, Int((total / settings.step).rounded(.up)))
                for p in 0..<pieces {
                    let a = lerp(t.start, t.end, Double(p) / Double(pieces)), b = lerp(t.start, t.end, Double(p + 1) / Double(pieces))
                    let reach = max(settings.coupledGap, 2 * Double(t.width))
                    let coupled = partner.contains { o in
                        o.layer == t.layer && Geometry.segmentDistance(a, b, o.start, o.end) - Double(t.width + o.width) / 2 <= reach
                    }
                    guard !coupled else { continue }
                    length += total / Double(pieces)
                    let mid = lerp(a, b, 0.5)
                    if places.count < 10, !places.contains(where: { distance($0.point, mid) < settings.spread }) {
                        places.append(Location(layer: t.layer, point: mid))
                    }
                }
            }
            if length > worst.length { worst = (length, net, places) }
        }
        return Measurement(metric: "uncoupled", value: worst.length / 1e6, reference: nil, locations: worst.places,
                           message: "\(formatMM(worst.length)) mm of \(worst.net) runs away from its partner (further than \(formatMM(settings.coupledGap, 2)) mm or two track widths)")
    }

    // MARK: Stubs and width

    /// The longest branch off the path between a net's two farthest pads, and the longest unused via barrel.
    static func stubs(_ index: BoardIndex, _ nets: [String], _ name: String) -> Measurement? {
        var branch = (length: 0.0, net: "", pad: ""), barrel = (length: 0.0, at: nil as Point?)
        var any = false
        for net in nets {
            let pads = index.padsByNet[net] ?? []
            for i in index.viasByNet[net] ?? [] {
                let v = index.board.vias[i]
                let used = usedLayers(index, via: v, net: net)
                guard let first = used.first, let last = used.last, let top = v.layers.first, let bottom = v.layers.last else { continue }
                any = true
                let stub = max(index.physical.span(top, first), index.physical.span(last, bottom))
                if stub > barrel.length { barrel = (stub, v.position) }
            }
            guard pads.count >= 3 else { continue }
            any = true
            let graph = index.graph(net)
            let padNodes = pads.map { graph.nodes(ofPads: [$0]) }
            // The trunk joins the two pads farthest apart along the copper.
            var trunk: (d: Double, from: Int, to: Int) = (-1, 0, 0)
            var searches: [CopperGraph.Paths] = []
            for (a, starts) in padNodes.enumerated() {
                let paths = graph.shortest(from: starts) { $0.length }
                searches.append(paths)
                for (b, ends) in padNodes.enumerated() where b > a {
                    if let d = ends.map({ paths.distance[$0] }).min(), d.isFinite, d > trunk.d { trunk = (d, a, b) }
                }
            }
            guard trunk.d >= 0, let end = padNodes[trunk.to].min(by: { searches[trunk.from].distance[$0] < searches[trunk.from].distance[$1] })
            else { continue }
            let spine = graph.path(to: end, in: searches[trunk.from]).nodes
            let fromSpine = graph.shortest(from: spine) { $0.length }
            for (k, nodes) in padNodes.enumerated() where k != trunk.from && k != trunk.to {
                guard let d = nodes.map({ fromSpine.distance[$0] }).min(), d.isFinite, d > branch.length else { continue }
                branch = (d, net, index.board.pads[pads[k]].name)
            }
        }
        guard any else { return nil }
        let value = max(branch.length, barrel.length)
        var parts: [String] = []
        if branch.length > 0 { parts.append("a \(formatMM(branch.length, 2)) mm branch to \(branch.pad)") }
        if barrel.length > 0 { parts.append("\(formatMM(barrel.length, 2)) mm of unused via barrel") }
        let location = branch.length >= barrel.length
            ? index.board.pads.first { $0.name == branch.pad }.map { Location(layer: nil, point: $0.position) }
            : barrel.at.map { Location(layer: nil, point: $0) }
        return Measurement(metric: "stub", value: value / 1e6, reference: nil, locations: location.map { [$0] } ?? [],
                           message: parts.isEmpty ? "\(name) has no stubs" : "\(name) has " + parts.joined(separator: " and "))
    }

    /// Places where tracks of one net and layer meet with different widths, away from the pads they neck down to.
    static func widthChanges(_ index: BoardIndex, _ nets: [String], _ name: String, _ settings: Settings) -> Measurement? {
        struct Key: Hashable { let point: Point; let layer: String }
        var changes: [Location] = []
        var segments = 0
        for net in nets {
            var widths: [Key: Set<Int64>] = [:]
            var order: [Key] = []
            for i in index.segmentsByNet[net] ?? [] {
                let t = index.board.tracks[i]
                segments += 1
                for p in [t.start, t.end] {
                    let key = Key(point: p, layer: t.layer)
                    if widths[key] == nil { order.append(key) }
                    widths[key, default: []].insert(t.width)
                }
            }
            let pads = (index.padsByNet[net] ?? []).map { index.board.pads[$0] }
            for key in order where widths[key]!.count > 1 {
                let probe = Shape(core: [key.point], radius: 0)
                let nearPad = pads.contains { pad in pad.shapes.contains { $0.layers.contains(key.layer) && Geometry.gap(probe, $0.shape) <= settings.neckReach } }
                if !nearPad { changes.append(Location(layer: key.layer, point: key.point)) }
            }
        }
        guard segments >= 2 else { return nil }
        return Measurement(metric: "width_changes", value: Double(changes.count), reference: nil, locations: Array(changes.prefix(10)),
                           message: changes.isEmpty ? "\(name) keeps one width between its pads"
                                                    : "\(name) changes width \(plural(changes.count, "time")) away from its pads")
    }
}
