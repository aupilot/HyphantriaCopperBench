import BoardModel
import Intent

/// How a power net's current spreads from its sources to its loads: a geometric estimate.
///
/// - Sources are what feeds the net: regulator outputs, inductors, fuses, shunts, power FETs and battery terminals;
///   connectors when nothing else feeds it.
/// - Loads are what draws from it: ICs, motor drivers, regulator inputs, and connectors when something else feeds it.
///   A pin the design types as a signal (input, output, open drain…) draws nothing: a driver sensing a bridge output
///   is not a load on it.
/// - Every load part draws an equal share of the net's class current. Current runs to each load along the
///   least-resistance path from the nearest source; branches add up where paths share copper.
struct CurrentFlow {
    let net: String
    /// The class current, A.
    let current: Double
    let sources: [Int]
    let loads: [Int]
    /// Volts dropped from the nearest source, by graph node.
    let drop: [Double]
    /// Copper carrying current: each tree edge with the current through it, A.
    let branches: [(from: Int, to: Int, edge: CopperGraph.Edge, current: Double)]
    /// Loads no source reaches through copper.
    let unreached: [Int]
}

enum CurrentModel {
    /// Sources and loads of a net, as pad indices.
    static func terminals(_ net: String, _ index: BoardIndex) -> (sources: [Int], loads: [Int]) {
        let board = index.board
        let role = index.intent.nets[net]?.role
        var sources: [Int] = [], loads: [Int] = [], connectors: [Int] = []
        for p in index.padsByNet[net] ?? [] {
            let pad = board.pads[p]
            guard let component = index.component(pad.component) else { continue }
            let part = index.intent.parts[pad.component]
            let kind = PartFacts.kind(of: component)
            if role == .switchingNode {
                if part?.role == .switchingRegulator || part?.role == .powerFET { sources.append(p) }
                else if [.inductor, .diode, .schottky].contains(kind) { loads.append(p) }
                continue
            }
            switch part?.role {
            case .switchingRegulator, .linearRegulator:
                if PartFacts.isOutputPin(pad.pin) || pad.pinType == .powerOut { sources.append(p) }
                else if PartFacts.isInputPin(pad.pin) || pad.pinType == .powerIn { loads.append(p) }
            case .fuse, .currentSenseResistor, .powerFET:
                sources.append(p)
            case .motorDriver:
                loads.append(p)
            case .connector:
                connectors.append(p)
            default:
                switch kind {
                case .inductor, .battery: sources.append(p)
                case .connector: connectors.append(p)
                case .ic, .oscillator, .relay: loads.append(p)
                case nil, .other: if (index.padsByPart[pad.component]?.count ?? 0) >= 3 { loads.append(p) }
                default: break
                }
            }
        }
        if sources.isEmpty { sources = connectors } else { loads += connectors }
        let signal: Set<PinType> = [.input, .output, .bidirectional, .openDrain, .analogIn, .noConnect]
        loads = loads.filter { board.pads[$0].pinType.map { !signal.contains($0) } ?? true }
        return (sources, loads)
    }

    static func flow(_ net: String, current: Double, index: BoardIndex) -> CurrentFlow? {
        let (sources, loads) = terminals(net, index)
        guard !sources.isEmpty, !loads.isEmpty, current > 0 else { return nil }
        let graph = index.graph(net)
        let paths = graph.shortest(from: graph.nodes(ofPads: sources), cost: \.resistance)

        // Each load part draws an equal share, split over its pads that copper reaches.
        let board = index.board
        var byPart: [String: [Int]] = [:]
        for p in loads { byPart[board.pads[p].component, default: []].append(p) }
        var draw = [Double](repeating: 0, count: graph.nodes.count)
        var unreached: [Int] = []
        let share = current / Double(byPart.count)
        for part in byPart.keys.sorted(by: NaturalOrder.less) {
            let reached = byPart[part]!.compactMap { p -> Int? in
                let best = (graph.padNodes[p] ?? []).min { (paths.distance[$0], $0) < (paths.distance[$1], $1) }
                guard let best, paths.distance[best].isFinite else { unreached.append(p); return nil }
                return best
            }
            for node in reached { draw[node] += share / Double(reached.count) }
        }

        // Currents add up from the leaves of the shortest-path tree towards the sources.
        let order = paths.order
        var through = draw
        for node in order.reversed() {
            if let step = paths.previous[node] { through[step.node] += through[node] }
        }
        var drop = [Double](repeating: .infinity, count: graph.nodes.count)
        var branches: [(from: Int, to: Int, edge: CopperGraph.Edge, current: Double)] = []
        for node in order {
            guard let step = paths.previous[node] else { drop[node] = 0; continue }
            drop[node] = drop[step.node] + step.edge.resistance * through[node]
            if through[node] > 0 { branches.append((step.node, node, step.edge, through[node])) }
        }
        return CurrentFlow(net: net, current: current, sources: sources, loads: loads, drop: drop, branches: branches,
                           unreached: unreached.sorted())
    }
}
