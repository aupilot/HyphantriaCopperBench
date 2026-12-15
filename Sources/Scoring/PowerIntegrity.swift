import BoardModel
import Intent

/// Power integrity: decoupling capacitors close to their pins, small switching hot loops, and low resistance
/// on rails that carry current. Every value is a geometric estimate from the copper.
enum PowerIntegrity: CategoryEvaluator {
    static let id = "power_integrity"

    static func evaluate(_ index: BoardIndex, rubric: CategoryRubric) throws -> [ObjectEvaluation] {
        let minClass = CurrentClass(amperes: try rubric.parameter("min_current_A"))
        var result: [ObjectEvaluation] = []
        let padIndex = Dictionary(index.board.pads.enumerated().map { ($1.name, $0) }, uniquingKeysWith: { a, _ in a })

        for ref in index.intent.parts.keys.sorted(by: NaturalOrder.less) {
            let part = index.intent.parts[ref]!
            var measurements: [Measurement] = []
            switch part.role {
            case .decouplingCapacitor:
                if let target = part.decouples.flatMap({ padIndex[$0] }), let m = decouplingPath(ref, to: target, index) { measurements.append(m) }
            case .switchingRegulator:
                if let m = hotLoop(ref, index) { measurements.append(m) }
            default: break
            }
            guard !measurements.isEmpty else { continue }
            result.append(ObjectEvaluation(kind: "part", name: ref, weight: 1, measurements: measurements, location: partLocation(ref, index)))
        }

        for net in index.intent.nets.keys.sorted(by: NaturalOrder.less) {
            let intent = index.intent.nets[net]!
            guard [.powerRail, .highCurrent].contains(intent.role), intent.current >= minClass,
                  let m = railDrop(net, intent.current, index) else { continue }
            result.append(ObjectEvaluation(kind: "net", name: net, weight: 1, measurements: [m], location: index.padLocation(net: net)))
        }
        return result
    }

    // MARK: Decoupling

    /// Copper path from the capacitor's rail pad to the IC it serves (whichever of the IC's pins on the rail is
    /// nearest along the copper), plus from its ground pad back to that IC's nearest ground pin; vias count with
    /// their height.
    static func decouplingPath(_ ref: String, to target: Int, _ index: BoardIndex) -> Measurement? {
        let board = index.board
        guard let rail = board.pads[target].net else { return nil }
        let icPins = (index.padsByPart[board.pads[target].component] ?? []).filter { board.pads[$0].net == rail }
        let capPads = index.padsByPart[ref] ?? []
        let railPads = capPads.filter { board.pads[$0].net == rail }
        guard let groundPad = capPads.first(where: { board.pads[$0].net != rail }), let ground = board.pads[groundPad].net,
              !railPads.isEmpty else { return nil }

        let railGraph = index.graph(rail)
        let railPaths = railGraph.shortest(from: railGraph.nodes(ofPads: railPads), cost: \.length)
        let railEnd = railGraph.nodes(ofPads: icPins).min { (railPaths.distance[$0], $0) < (railPaths.distance[$1], $1) }
        let notJoined = Measurement(metric: "decap_path", value: 0, assessable: false,
                                    reason: "\(ref) and \(board.pads[target].name) are not joined by copper", message: "")
        guard let railEnd, railPaths.distance[railEnd].isFinite, let pinIndex = railGraph.nodes[railEnd].pad else { return notJoined }
        let pin = board.pads[pinIndex]
        let railRoute = railGraph.path(to: railEnd, in: railPaths)

        // Back to ground: the IC's ground pins on the capacitor's ground net.
        let icGround = (index.padsByPart[pin.component] ?? []).filter { board.pads[$0].net == ground }
        var groundLength = 0.0, groundVias: Set<Int> = [], groundNote = ""
        if icGround.isEmpty {
            groundNote = "; \(pin.component) has no pin on \(ground), so only the supply side counts"
        } else {
            let g = index.graph(ground)
            let paths = g.shortest(from: g.nodes(ofPads: [groundPad]), cost: \.length)
            let end = g.nodes(ofPads: icGround).min { (paths.distance[$0], $0) < (paths.distance[$1], $1) }
            guard let end, paths.distance[end].isFinite else { return notJoined }
            groundLength = paths.distance[end]
            groundVias = Set(g.path(to: end, in: paths).edges.compactMap(\.via))
        }
        let railLength = railPaths.distance[railEnd]
        let vias = Set(railRoute.edges.compactMap(\.via)).count + groundVias.count
        let total = railLength + groundLength
        let viaText = vias > 0 ? ", \(plural(vias, "via"))" : ""
        let points = railRoute.nodes.map { railGraph.nodes[$0].point }
        return Measurement(
            metric: "decap_path", value: total / 1e6,
            reference: "\(formatMM(railLength)) mm to \(pin.name), \(formatMM(groundLength)) mm back to ground\(viaText)",
            locations: [Location(layer: nil, point: board.pads[railPads[0]].position, box: Box(points))],
            message: "\(ref) decouples \(pin.name) through \(formatMM(total)) mm of copper (\(formatMM(railLength)) mm to the pin, "
                + "\(formatMM(groundLength)) mm back to ground\(viaText))\(groundNote)")
    }

    // MARK: Hot loop

    /// The area enclosed by a buck's input loop: power input pin → input capacitor → ground pin, along the copper,
    /// closed across the regulator. The capacitor that makes the shortest loop is taken as the input capacitor.
    static func hotLoop(_ ref: String, _ index: BoardIndex) -> Measurement? {
        let board = index.board
        let pads = (index.padsByPart[ref] ?? []).map { ($0, board.pads[$0]) }
        func notAssessable(_ why: String) -> Measurement {
            Measurement(metric: "hot_loop_area", value: 0, assessable: false, reason: why, message: "")
        }
        if pads.contains(where: { PartFacts.isGateDrivePin($0.1.pin) }) {
            return notAssessable("controller with external switches; its hot loop runs through them")
        }
        let roles = index.intent.nets
        let isPowerNet: (String?) -> Bool = { n in n.map { roles[$0]?.role != .ground } ?? false }
        var inputs = pads.filter { PartFacts.isPowerStageInputPin($0.1.pin) && isPowerNet($0.1.net) }
        if inputs.isEmpty { inputs = pads.filter { PartFacts.isInputPin($0.1.pin) && isPowerNet($0.1.net) } }
        guard let inputNet = inputs.first?.1.net else { return notAssessable("no power input pin identified") }
        inputs = inputs.filter { $0.1.net == inputNet }
        let groundPins = pads.filter { roles[$0.1.net ?? ""]?.role == .ground }
        guard let groundNet = groundPins.first?.1.net else { return notAssessable("no ground pin identified") }
        let grounds = groundPins.filter { $0.1.net == groundNet }

        // A boost's inductor runs from the input to the switch node; its hot loop is on the output side.
        let switchNets = Set(pads.filter { PartFacts.isSwitchPin($0.1.pin) }.compactMap(\.1.net))
        let isBoost = switchNets.contains { sw in
            (index.padsByNet[sw] ?? []).contains { p in
                guard let c = index.component(board.pads[p].component), PartFacts.kind(of: c) == .inductor else { return false }
                return (index.padsByPart[c.refdes] ?? []).contains { board.pads[$0].net == inputNet }
            }
        }
        if isBoost { return notAssessable("boost converter; its hot loop is on the output side") }

        // Input capacitors: from the input net to the regulator's ground net.
        let capacitors = Set((index.padsByNet[inputNet] ?? []).map { board.pads[$0].component }).filter { cap in
            guard let c = index.component(cap), [.capacitor, .polarizedCapacitor].contains(PartFacts.kind(of: c)) else { return false }
            return (index.padsByPart[cap] ?? []).contains { board.pads[$0].net == groundNet }
        }
        guard !capacitors.isEmpty else { return notAssessable("no capacitor from \(inputNet) to \(groundNet)") }
        let ceramic = capacitors.filter { index.component($0).flatMap(PartFacts.kind(of:)) == .capacitor }
        let candidates = (ceramic.isEmpty ? capacitors : ceramic).sorted(by: NaturalOrder.less)

        let inGraph = index.graph(inputNet), gndGraph = index.graph(groundNet)
        let fromInput = inGraph.shortest(from: inGraph.nodes(ofPads: inputs.map(\.0)), cost: \.length)
        let toGround = gndGraph.shortest(from: gndGraph.nodes(ofPads: grounds.map(\.0)), cost: \.length)
        var best: (length: Double, cap: String, inEnd: Int, gndEnd: Int)?
        for cap in candidates {
            let capPads = index.padsByPart[cap] ?? []
            let inEnd = inGraph.nodes(ofPads: capPads.filter { board.pads[$0].net == inputNet })
                .min { (fromInput.distance[$0], $0) < (fromInput.distance[$1], $1) }
            let gndEnd = gndGraph.nodes(ofPads: capPads.filter { board.pads[$0].net == groundNet })
                .min { (toGround.distance[$0], $0) < (toGround.distance[$1], $1) }
            guard let inEnd, let gndEnd, fromInput.distance[inEnd].isFinite, toGround.distance[gndEnd].isFinite else { continue }
            let length = fromInput.distance[inEnd] + toGround.distance[gndEnd]
            if best == nil || length < best!.length { best = (length, cap, inEnd, gndEnd) }
        }
        guard let best else { return notAssessable("no input capacitor joined by copper") }

        // The loop: input pin → capacitor along the input copper, capacitor → ground pin along the ground copper.
        let inRoute = inGraph.path(to: best.inEnd, in: fromInput).nodes.map { inGraph.nodes[$0].point }
        let gndRoute = gndGraph.path(to: best.gndEnd, in: toGround).nodes.map { gndGraph.nodes[$0].point }.reversed()
        let loop = dedupe(inRoute + gndRoute)
        let area = abs(Geometry.signedArea(loop)) / 1e12
        let vin = board.pads[inputs[0].0].name, gnd = gndRoute.last.flatMap { p in grounds.first { board.pads[$0.0].position == p }?.1.name }
            ?? board.pads[grounds[0].0].name
        return Measurement(
            metric: "hot_loop_area", value: area,
            reference: "through \(best.cap), \(formatMM(best.length)) mm of copper",
            locations: [Location(layer: nil, point: loop.first ?? board.pads[inputs[0].0].position, box: Box(loop))],
            message: "\(ref)'s input loop \(vin) → \(best.cap) → \(gnd) encloses \(round2(area)) mm² along \(formatMM(best.length)) mm of copper")
    }

    static func dedupe(_ points: [Point]) -> [Point] {
        var out: [Point] = []
        for p in points where out.last != p { out.append(p) }
        return out
    }

    // MARK: Rail drop

    /// The largest estimated drop from a source to a load at the net's class current.
    static func railDrop(_ net: String, _ cls: CurrentClass, _ index: BoardIndex) -> Measurement? {
        let current = index.classCurrent(cls)
        guard let flow = index.flow(net, current: current) else { return nil }
        let graph = index.graph(net)
        let board = index.board
        var worst: (drop: Double, pad: Int)?
        for p in flow.loads {
            for node in graph.padNodes[p] ?? [] where flow.drop[node].isFinite {
                if worst == nil || flow.drop[node] > worst!.drop { worst = (flow.drop[node], p) }
            }
        }
        if !flow.unreached.isEmpty && worst == nil {
            return Measurement(metric: "rail_drop", value: 0, assessable: false, reason: "no load is joined to a source by copper", message: "")
        }
        guard let worst else { return nil }
        let mv = worst.drop * 1000
        let load = board.pads[worst.pad]
        return Measurement(
            metric: "rail_drop", value: mv,
            reference: "\(trimmed(current)) A (\(cls.rawValue)) shared by the loads",
            locations: [Location(layer: nil, point: load.position)],
            message: "\(net) drops an estimated \(round2(mv)) mV to \(load.name) at \(trimmed(current)) A (\(cls.rawValue)) "
                + "spread over its loads")
    }

    static func partLocation(_ ref: String, _ index: BoardIndex) -> Location? {
        guard let box = index.partBox(ref) else { return nil }
        return Location(layer: nil, point: Point((box.minX + box.maxX) / 2, (box.minY + box.maxY) / 2), box: box)
    }
}
