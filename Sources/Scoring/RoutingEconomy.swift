import BoardModel

/// Routing economy: how much copper and how many layer changes each net uses compared
/// with what its pads require.
enum RoutingEconomy: CategoryEvaluator {
    static let id = "routing_economy"

    static func evaluate(_ index: BoardIndex, rubric: CategoryRubric) throws -> [ObjectEvaluation] {
        let minEstimate = try rubric.parameter("min_estimate_mm") * 1e6
        let board = index.board
        var result: [ObjectEvaluation] = []
        for net in index.padsByNet.keys.sorted(by: NaturalOrder.less) {
            let pads = index.padsByNet[net]!.map { board.pads[$0] }
            guard pads.count >= 2 else { continue }
            let unrouted = index.unrouted[net] ?? 0
            let notRouted = unrouted > 0 ? "net not fully routed" : nil
            var measurements: [Measurement] = []

            let length = (index.segmentsByNet[net] ?? []).reduce(0.0) { $0 + index.segmentLength(board.tracks[$1]) }
            let estimate = octilinearMST(pads.map(\.position))
            if !index.netsWithPours.contains(net), length > 0, estimate >= minEstimate {
                let ratio = length / estimate
                measurements.append(Measurement(
                    metric: "detour", value: ratio, reference: "estimate \(formatMM(estimate, 3)) mm",
                    assessable: unrouted == 0, reason: notRouted,
                    message: "\(net) is routed in \(formatMM(length)) mm against an estimated \(formatMM(estimate)) mm (detour \(round2(ratio)))"))
            }

            let routingVias = (index.viasByNet[net] ?? []).filter { index.viaClasses[$0] == .routing }
            let layerSets = pads.map { Set($0.shapes.flatMap(\.layers)) }
            let common = layerSets.dropFirst().reduce(layerSets[0]) { $0.intersection($1) }
            let required = common.isEmpty ? 1 : 0
            let excess = max(0, routingVias.count - required)
            let perConnection = Double(excess) / Double(pads.count - 1)
            measurements.append(Measurement(
                metric: "excess_vias", value: perConnection,
                reference: "\(routingVias.count) routing vias, \(required) required, \(pads.count - 1) connections",
                assessable: unrouted == 0, reason: notRouted,
                locations: routingVias.map { Location(layer: nil, point: board.vias[$0].position) },
                message: "\(net) uses \(plural(routingVias.count, "routing via")) where its pads need \(required) (\(round2(perConnection)) extra per connection)"))

            result.append(ObjectEvaluation(kind: "net", name: net, weight: 1, measurements: measurements,
                                           location: index.padLocation(net: net)))
        }
        return result
    }

    /// Length of a minimum spanning tree of the points under the octilinear metric
    /// (routes run at multiples of 45°): max(dx, dy) + (√2 − 1)·min(dx, dy).
    static func octilinearMST(_ points: [Point]) -> Double {
        guard points.count > 1 else { return 0 }
        func distance(_ a: Point, _ b: Point) -> Double {
            let dx = abs(Double(a.x - b.x)), dy = abs(Double(a.y - b.y))
            return max(dx, dy) + (2.0.squareRoot() - 1) * min(dx, dy)
        }
        var inTree = [Bool](repeating: false, count: points.count)
        var best = [Double](repeating: .infinity, count: points.count)
        best[0] = 0
        var total = 0.0
        for _ in points.indices {
            var next = -1
            for i in points.indices where !inTree[i] && (next < 0 || best[i] < best[next]) { next = i }
            inTree[next] = true
            total += best[next]
            for i in points.indices where !inTree[i] { best[i] = min(best[i], distance(points[next], points[i])) }
        }
        return total
    }
}

func round2(_ x: Double) -> String { String(describing: (x * 100).rounded() / 100) }
