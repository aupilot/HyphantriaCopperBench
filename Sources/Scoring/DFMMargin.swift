import BoardModel

/// The fabrication limits DFM margin measures against: the rules the board declares, with the rubric's fab
/// profile filling any rule it leaves out.
struct FabRules {
    struct Rule {
        /// The minimum, nm.
        var minimum: Double
        /// What designers aim for when there is room, nm, when the board says.
        var preferred: Double?
        /// "declared" or the profile's name.
        var source: String
    }
    var clearance: Rule
    var trackWidth: Rule
    var holeToCopper: Rule
    var annularRing: Rule
    var holeToHole: Rule
    var copperToEdge: Rule
    /// Minimum clearance and width by net, where the net's class declares its own, nm.
    var netClearance: [String: Double]
    var netWidth: [String: Double]
    /// Rules the profile filled, in words.
    var assumptions: [String]

    init(board: Board, profile: FabProfile) {
        let r = board.rules
        var filled: [String] = []
        func rule(_ declared: Int64?, _ preferred: Int64?, _ fallback: Double, _ name: String) -> Rule {
            if r.declared, let declared, declared > 0 {
                return Rule(minimum: Double(declared), preferred: preferred.map(Double.init), source: "declared")
            }
            filled.append("\(name) \(trimmed(fallback)) mm")
            return Rule(minimum: fallback * 1e6, preferred: nil, source: profile.name)
        }
        clearance = rule(r.clearance.minimum, r.clearance.preferred, profile.clearance, "clearance")
        trackWidth = rule(r.trackWidth.minimum, r.trackWidth.preferred, profile.trackWidth, "track width")
        holeToCopper = rule(r.minHoleToCopper, nil, profile.holeToCopper, "hole to copper")
        annularRing = rule(r.minAnnularRing, nil, profile.annularRing, "annular ring")
        holeToHole = rule(r.minHoleToHole, nil, profile.holeToHole, "hole to hole")
        copperToEdge = rule(r.minCopperToEdge, nil, profile.copperToEdge, "copper to edge")
        assumptions = filled.isEmpty ? [] : ["fab rules from the \(profile.name) profile: " + filled.joined(separator: ", ")]

        var clearanceByNet: [String: Double] = [:], widthByNet: [String: Double] = [:]
        if r.declared {
            let classes = Dictionary(r.netClasses.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            for net in board.nets {
                guard let name = net.netClass, let c = classes[name] else { continue }
                if c.clearance.minimum > 0 { clearanceByNet[net.name] = Double(c.clearance.minimum) }
                if c.trackWidth.minimum > 0 { widthByNet[net.name] = Double(c.trackWidth.minimum) }
            }
        }
        netClearance = clearanceByNet; netWidth = widthByNet
    }

    /// The clearance two nets must keep: the larger of their rules.
    func clearance(_ a: String?, _ b: String?) -> Double {
        max(a.flatMap { netClearance[$0] } ?? clearance.minimum, b.flatMap { netClearance[$0] } ?? clearance.minimum)
    }
    func width(_ net: String?) -> Double { net.flatMap { netWidth[$0] } ?? trackWidth.minimum }
    var largestClearance: Double { max(clearance.minimum, netClearance.values.max() ?? 0) }

    /// "0.15 mm (declared), preferred 0.2 mm".
    static func describe(_ rule: Rule) -> String {
        "\(formatMM(rule.minimum, 3)) mm (\(rule.source))" + (rule.preferred.map { ", preferred \(formatMM($0, 3)) mm" } ?? "")
    }
}

/// DFM margin: how far the copper stays from each fabrication rule. For every rule the category measures the
/// tightest 5 % and the share within 10 % of the rule (vias in a pour or big pad of their own net are left out of
/// the annular ring); for clearance and track width it also rewards copper that
/// keeps more than the rule asks, so generous routing scores above routing that only just passes.
enum DFMMargin: CategoryEvaluator {
    static let id = "dfm_margin"

    /// One measured place: the measured value over the rule, capped.
    struct Sample {
        var ratio: Double
        /// Track length or edge length, nm; 1 for holes.
        var weight: Double
        var layer: String?
        var point: Point
    }

    struct Settings {
        var step: Double
        var cap: Double
        var near: Double
        var spread: Double
    }

    static func evaluate(_ index: BoardIndex, rubric: CategoryRubric) throws -> [ObjectEvaluation] {
        let settings = Settings(step: try rubric.parameter("sample_step_mm") * 1e6, cap: try rubric.parameter("ratio_cap"),
                                near: try rubric.parameter("near_rule_ratio"), spread: try rubric.parameter("location_spread_mm") * 1e6)
        let rules = index.fabRules
        let copper = CopperMap(index)
        var result: [ObjectEvaluation] = []

        func object(_ name: String, _ rule: FabRules.Rule, _ samples: [Sample], unit: Unit, margin: Bool) {
            guard !samples.isEmpty else { return }
            result.append(evaluation(name, rule, samples, unit: unit, margin: margin, settings))
        }
        let clearance = clearanceSamples(index, copper, settings)
        object("clearance", rules.clearance, clearance.routed, unit: .trackLength, margin: true)
        object("pour_clearance", rules.clearance, clearance.pour, unit: .trackLength, margin: true)
        object("track_width", rules.trackWidth, widthSamples(index, settings), unit: .trackLength, margin: true)
        let holes = Self.holes(index)
        // A via sunk in copper of its own net (a pour or a big pad) has that copper around it, so a thin ring there
        // cannot break out of anything: only routing vias and through-hole pads are measured.
        object("annular_ring", rules.annularRing, holes.compactMap { h in
            if case .via(let i) = h.owner, index.viaClasses[i] != .routing { return nil }
            return h.ring.map { Sample(ratio: min(settings.cap, $0 / rules.annularRing.minimum), weight: 1, layer: nil, point: h.point) }
        }, unit: .holes, margin: false)
        object("hole_to_copper", rules.holeToCopper, holeToCopper(index, copper, holes, rules.holeToCopper.minimum, settings),
               unit: .holes, margin: false)
        object("hole_to_hole", rules.holeToHole, holeSpacing(holes, rules.holeToHole.minimum, settings), unit: .holes, margin: false)
        object("copper_to_edge", rules.copperToEdge, edgeSamples(index, copper, rules.copperToEdge.minimum, settings),
               unit: .edgeLength, margin: false)
        result += balance(index)
        return result
    }

    enum Unit {
        case trackLength, edgeLength, holes
        func amount(_ w: Double) -> String {
            switch self {
            case .trackLength: "\(formatMM(w)) mm of track"
            case .edgeLength: "\(formatMM(w)) mm of board edge"
            case .holes: plural(Int(w.rounded()), "hole")
            }
        }
        var population: String {
            switch self { case .trackLength: "the track length"; case .edgeLength: "the board edge"; case .holes: "the holes" }
        }
    }

    static func evaluation(_ name: String, _ rule: FabRules.Rule, _ samples: [Sample], unit: Unit, margin: Bool,
                           _ settings: Settings) -> ObjectEvaluation {
        let sorted = samples.enumerated().sorted { ($0.element.ratio, $0.offset) < ($1.element.ratio, $1.offset) }.map(\.element)
        let total = sorted.reduce(0) { $0 + $1.weight }
        func quantile(_ q: Double) -> Double {
            var sum = 0.0
            for s in sorted { sum += s.weight; if sum >= q * total { return s.ratio } }
            return sorted.last!.ratio
        }
        let label = name.replacingOccurrences(of: "_", with: " ")
        let reference = "rule " + FabRules.describe(rule)
        let ruleText = "\(formatMM(rule.minimum, 3)) mm"

        // The worst places, kept apart so one tight spot does not fill the list.
        var worst: [Location] = []
        for s in sorted where s.ratio < settings.near && worst.count < 10 {
            if worst.contains(where: { distance($0.point, s.point) < settings.spread }) { continue }
            worst.append(Location(layer: s.layer, point: s.point))
        }
        let tightest = sorted[0]
        let where_ = tightest.layer.map { " on \($0)" } ?? ""

        let p5 = quantile(0.05)
        var measurements = [Measurement(
            metric: "slack_p5", value: p5, reference: reference, locations: worst,
            message: "The tightest 5% of \(unit.population) keeps \(round2(p5))× the \(label) rule of \(ruleText); "
                + "the tightest place\(where_) keeps \(round2(tightest.ratio))×")]

        let nearWeight = sorted.prefix { $0.ratio < settings.near }.reduce(0) { $0 + $1.weight }
        let share = 100 * nearWeight / total
        measurements.append(Measurement(
            metric: "near_rule", value: share, reference: reference, locations: worst,
            message: "\(unit.amount(nearWeight)) (\(round2(share))% of \(unit.population)) \(unit == .holes && Int(nearWeight.rounded()) != 1 ? "are" : "is") within "
                + "\(Int(((settings.near - 1) * 100).rounded()))% of the \(label) rule of \(ruleText)"))

        if margin {
            // Over the copper that has a neighbour to keep apart from (clearance) or all of it (width): the size
            // the designer chose where it mattered.
            let contested = name == "track_width" ? sorted : sorted.filter { $0.ratio < settings.cap }
            let preferred = rule.preferred.map { "; preferred is \(round2($0 / rule.minimum))×" } ?? ""
            if !contested.isEmpty {
                let half = contested.reduce(0) { $0 + $1.weight } / 2
                var sum = 0.0, median = contested.last!.ratio
                for s in contested { sum += s.weight; if sum >= half { median = s.ratio; break } }
                let of = name == "track_width" ? unit.population : "\(unit.population) beside other copper"
                measurements.append(Measurement(
                    metric: "margin", value: median, reference: reference,
                    message: "Half of \(of) keeps at least \(round2(median))× the \(label) rule of \(ruleText)\(preferred)"))
            }
        }
        return ObjectEvaluation(kind: "rule", name: name, weight: 1, measurements: measurements, weightKey: name,
                                location: Location(layer: tightest.layer, point: tightest.point))
    }

    // MARK: Clearance and width

    /// Track length in steps, and every via, against the nearest copper of another net on the same layer: routed
    /// copper and pads in one list, pours in the other, since a pour's gap is set by its own clearance.
    static func clearanceSamples(_ index: BoardIndex, _ copper: CopperMap, _ settings: Settings) -> (routed: [Sample], pour: [Sample]) {
        let board = index.board, rules = index.fabRules
        let reach = settings.cap * rules.largestClearance
        var routed: [Sample] = [], pour: [Sample] = []
        func nearest(_ shape: Shape, layer: String, net: String?, owner: CopperMap.Owner) -> (routed: Double, pour: Double) {
            var best = (routed: settings.cap, pour: settings.cap)
            let partner = net.flatMap { pairPartner(index, $0) }
            copper.neighbours(of: shape, layer: layer, reach: reach, excluding: owner, net: net) { gap, other, isPour in
                // A pair's gap to its partner is an impedance target, judged under signal integrity.
                if let partner, other == partner { return }
                let ratio = gap / rules.clearance(net, other)
                if isPour { best.pour = min(best.pour, ratio) } else { best.routed = min(best.routed, ratio) }
            }
            return best
        }
        for (i, t) in board.tracks.enumerated() {
            let length = index.segmentLength(t)
            guard length > 0 else { continue }
            let pieces = max(1, Int((length / settings.step).rounded(.up)))
            for k in 0..<pieces {
                let a = lerp(t.start, t.end, Double(k) / Double(pieces)), b = lerp(t.start, t.end, Double(k + 1) / Double(pieces))
                let piece = Shape(core: [a, b], radius: t.width / 2)
                let r = nearest(piece, layer: t.layer, net: t.net, owner: .track(i))
                let w = length / Double(pieces), mid = lerp(a, b, 0.5)
                routed.append(Sample(ratio: r.routed, weight: w, layer: t.layer, point: mid))
                pour.append(Sample(ratio: r.pour, weight: w, layer: t.layer, point: mid))
            }
        }
        for (i, v) in board.vias.enumerated() {
            let all = v.layers.map { nearest(v.shape, layer: $0, net: v.net, owner: .via(i)) }
            routed.append(Sample(ratio: all.map(\.routed).min() ?? settings.cap, weight: Double(v.diameter), layer: nil, point: v.position))
            pour.append(Sample(ratio: all.map(\.pour).min() ?? settings.cap, weight: Double(v.diameter), layer: nil, point: v.position))
        }
        // A board with no pours of another net beside any track has no pour clearance to judge.
        if !pour.contains(where: { $0.ratio < settings.cap }) { pour = [] }
        return (routed, pour)
    }

    /// Track widths against the width rule. Differential pairs are left out: their width is an impedance target.
    static func widthSamples(_ index: BoardIndex, _ settings: Settings) -> [Sample] {
        index.board.tracks.compactMap { t in
            let length = index.segmentLength(t)
            guard length > 0, t.net.flatMap({ pairPartner(index, $0) }) == nil else { return nil }
            return Sample(ratio: min(settings.cap, Double(t.width) / index.fabRules.width(t.net)), weight: length,
                          layer: t.layer, point: lerp(t.start, t.end, 0.5))
        }
    }

    /// The other net of a differential pair, from design intent.
    static func pairPartner(_ index: BoardIndex, _ net: String) -> String? {
        guard let n = index.intent.nets[net], n.role == .diffPair else { return nil }
        return n.partner
    }

    // MARK: Holes

    struct Hole {
        var owner: CopperMap.Owner?
        var net: String?
        var point: Point
        var drill: Double
        var plated: Bool
        /// Narrowest copper ring around a plated hole, nm.
        var ring: Double?
    }

    static func holes(_ index: BoardIndex) -> [Hole] {
        var holes: [Hole] = index.board.vias.enumerated().map { i, v in
            Hole(owner: .via(i), net: v.net, point: v.position, drill: Double(v.drill), plated: true, ring: Double(v.diameter - v.drill) / 2)
        }
        for (i, pad) in index.board.pads.enumerated() {
            guard let drill = pad.drill, drill > 0 else { continue }
            let plated = pad.kind == .throughHole
            // The ring is measured on the pad's narrowest copper: half its box's short side less the hole's radius.
            let ring = plated ? pad.shapes.compactMap { s -> Double? in
                guard let b = s.shape.box else { return nil }
                return Double(min(b.width, b.height)) / 2 - Double(drill) / 2
            }.min() : nil
            holes.append(Hole(owner: .pad(i), net: pad.net, point: pad.position, drill: Double(drill), plated: plated, ring: ring))
        }
        return holes
    }

    /// Each hole's edge against the nearest copper of another net on any layer, pours included.
    static func holeToCopper(_ index: BoardIndex, _ copper: CopperMap, _ holes: [Hole], _ rule: Double, _ settings: Settings) -> [Sample] {
        let reach = settings.cap * rule
        return holes.map { h in
            let drill = Shape(core: [h.point], radius: Int64(h.drill / 2))
            var best = settings.cap
            for l in index.board.copperLayers {
                // A hole without a net keeps clear of all copper but its own pad.
                copper.neighbours(of: drill, layer: l, reach: reach, excluding: h.owner, net: h.net) { gap, _, _ in best = min(best, gap / rule) }
            }
            return Sample(ratio: best, weight: 1, layer: nil, point: h.point)
        }
    }

    /// Each hole's gap to the nearest other hole, edge to edge.
    static func holeSpacing(_ holes: [Hole], _ rule: Double, _ settings: Settings) -> [Sample] {
        let reach = settings.cap * rule
        let biggest = holes.map(\.drill).max() ?? 0
        var grid = SpatialGrid(cell: Int64(max(1e6, reach + biggest)))
        for (i, h) in holes.enumerated() { grid.insert(i, Box(minX: h.point.x, minY: h.point.y, maxX: h.point.x, maxY: h.point.y)) }
        return holes.enumerated().map { i, h in
            let r = Int64((reach + biggest).rounded(.up))
            var best = settings.cap
            for j in grid.query(Box(minX: h.point.x - r, minY: h.point.y - r, maxX: h.point.x + r, maxY: h.point.y + r)) where j != i {
                let o = holes[j]
                guard o.point != h.point else { continue }   // one hole listed twice (a pad over a via)
                let gap = distance(h.point, o.point) - h.drill / 2 - o.drill / 2
                best = min(best, max(0, gap) / rule)
            }
            return Sample(ratio: best, weight: 1, layer: nil, point: h.point)
        }
    }

    // MARK: Board edge

    /// The board edge in steps, each against the nearest track, via or pad on any layer. Pours are left out: tools pull
    /// them back by the edge rule itself, so they would measure the rule rather than the layout.
    static func edgeSamples(_ index: BoardIndex, _ copper: CopperMap, _ rule: Double, _ settings: Settings) -> [Sample] {
        guard let outline = index.board.outline else { return [] }
        let reach = settings.cap * rule
        var samples: [Sample] = []
        for ring in [outline.outer] + outline.holes where ring.count >= 2 {
            for i in ring.indices {
                let a = ring[i], b = ring[(i + 1) % ring.count]
                let length = distance(a, b)
                guard length > 0 else { continue }
                let pieces = max(1, Int((length / settings.step).rounded(.up)))
                for k in 0..<pieces {
                    let p = lerp(a, b, (Double(k) + 0.5) / Double(pieces))
                    let probe = Shape(core: [p], radius: 0)
                    var best = settings.cap, layer: String?
                    for l in index.board.copperLayers {
                        copper.neighbours(of: probe, layer: l, reach: reach, excluding: nil, net: nil, pours: false) { gap, _, _ in
                            if gap / rule < best { best = gap / rule; layer = l }
                        }
                    }
                    samples.append(Sample(ratio: best, weight: length / Double(pieces), layer: layer, point: p))
                }
            }
        }
        return samples
    }

    // MARK: Copper balance

    /// Copper area on mirrored layers: the outer pair, then each inner pair.
    static func balance(_ index: BoardIndex) -> [ObjectEvaluation] {
        let board = index.board, layers = board.copperLayers
        guard layers.count >= 2 else { return [] }
        var area: [String: Double] = [:]
        for zone in board.zones {
            for region in zone.fill {
                area[zone.layer, default: 0] += abs(Geometry.signedArea(region.outer)) - region.holes.reduce(0) { $0 + abs(Geometry.signedArea($1)) }
            }
        }
        for t in board.tracks { area[t.layer, default: 0] += index.segmentLength(t) * Double(t.width) }
        for pad in board.pads { for s in pad.shapes { for l in s.layers { area[l, default: 0] += BoardIndex.area(s.shape) } } }
        for v in board.vias { for l in v.layers { area[l, default: 0] += BoardIndex.area(v.shape) } }
        // One object for the board, scored on its least balanced pair, so more layers do not mean more weight.
        var pairs: [(name: String, share: Double, text: String)] = []
        for i in 0..<(layers.count / 2) {
            let a = layers[i], b = layers[layers.count - 1 - i]
            let x = area[a] ?? 0, y = area[b] ?? 0
            guard max(x, y) > 0 else { continue }
            pairs.append(("\(a)/\(b)", 100 * min(x, y) / max(x, y), "\(a) \(formatMM(x / 1e6, 0)) mm², \(b) \(formatMM(y / 1e6, 0)) mm²"))
        }
        guard let worst = pairs.enumerated().min(by: { ($0.element.share, $0.offset) < ($1.element.share, $1.offset) })?.element else { return [] }
        return [ObjectEvaluation(
            kind: "layers", name: "copper_balance", weight: 1,
            measurements: [Measurement(metric: "copper_balance", value: worst.share, reference: pairs.map(\.text).joined(separator: "; "),
                                       message: "\(worst.name) is the least balanced pair: the lighter layer carries \(Int(worst.share.rounded()))% of the heavier's copper (\(worst.text))")],
            weightKey: "copper_balance")]
    }
}

/// Every piece of copper on each layer, indexed for "what is near this shape" queries.
struct CopperMap {
    enum Owner: Hashable { case pad(Int), track(Int), via(Int), other(Int) }
    struct Item { let owner: Owner; let net: String?; let shape: Shape }
    private var items: [String: [Item]] = [:]
    private var grids: [String: SpatialGrid] = [:]
    private var pours: [String: [(net: String, region: RegionIndex)]] = [:]
    static let cell: Int64 = 1_000_000

    init(_ index: BoardIndex) {
        let board = index.board
        func add(_ layer: String, _ item: Item) {
            guard let box = item.shape.box else { return }
            if grids[layer] == nil { grids[layer] = SpatialGrid(cell: Self.cell) }
            grids[layer]!.insert(items[layer, default: []].count, box)
            items[layer, default: []].append(item)
        }
        for (i, pad) in board.pads.enumerated() {
            for s in pad.shapes { for l in s.layers { add(l, Item(owner: .pad(i), net: pad.net, shape: s.shape)) } }
        }
        for (i, t) in board.tracks.enumerated() { add(t.layer, Item(owner: .track(i), net: t.net, shape: t.shape)) }
        for (i, v) in board.vias.enumerated() { for l in v.layers { add(l, Item(owner: .via(i), net: v.net, shape: v.shape)) } }
        for (i, c) in board.otherCopper.enumerated() { for l in c.layers { add(l, Item(owner: .other(i), net: c.net, shape: c.shape)) } }
        for key in index.islandIndexes.keys.sorted(by: { ($0.layer, $0.net) < ($1.layer, $1.net) }) {
            for region in index.islandIndexes[key]! { pours[key.layer, default: []].append((key.net, region)) }
        }
    }

    /// Calls `visit(gap, net, isPour)` for copper on `layer` within `reach` of the shape, skipping `excluding` and
    /// copper of `net` (when `net` is set). Pours of the same net never count; pours of other nets report their
    /// nearest gap.
    func neighbours(of shape: Shape, layer: String, reach: Double, excluding: Owner?, net: String?, pours: Bool = true,
                    _ visit: (Double, String?, Bool) -> Void) {
        guard let box = shape.box?.grown(by: Int64(reach.rounded(.up))) else { return }
        if let grid = grids[layer], let list = items[layer] {
            for id in grid.query(box) {
                let item = list[id]
                if item.owner == excluding { continue }
                if let net, item.net == net { continue }
                guard let b = item.shape.box, b.intersects(box) else { continue }
                let gap = Geometry.gap(shape, item.shape)
                if gap <= reach { visit(gap, item.net, false) }
            }
        }
        guard pours else { return }
        for pour in self.pours[layer] ?? [] where pour.net != net {
            if let gap = pour.region.gap(shape, within: reach) { visit(gap, pour.net, true) }
        }
    }
}

func lerp(_ a: Point, _ b: Point, _ t: Double) -> Point {
    Point(a.x + Int64((Double(b.x - a.x) * t).rounded()), a.y + Int64((Double(b.y - a.y) * t).rounded()))
}
