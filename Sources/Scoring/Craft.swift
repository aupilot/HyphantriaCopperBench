import BoardModel
import Foundation

/// Craft: the finish of the track geometry, net by net. Geometry under pad copper is ignored.
enum Craft: CategoryEvaluator {
    static let id = "craft"
    /// Track ends closer than this meet at one node.
    static let joinTolerance: Int64 = 1_000

    struct Parameters {
        var angleTolerance: Double
        var off45MinLength: Double
        var jogMaxOffsetWidths: Double
        var jogMaxLengthWidths: Double
        var padEntryOffCentre: Double
        var padLongAspect: Double
        var padRowMin: Int
        var shortEndMinPads: Int
        var padExitTolerance: Double
    }

    static func evaluate(_ index: BoardIndex, rubric: CategoryRubric) throws -> [ObjectEvaluation] {
        let parameters = Parameters(
            angleTolerance: try rubric.parameter("angle_tolerance_deg"),
            off45MinLength: try rubric.parameter("off_45_min_length_mm") * 1e6,
            jogMaxOffsetWidths: try rubric.parameter("jog_max_offset_widths"),
            jogMaxLengthWidths: try rubric.parameter("jog_max_length_widths"),
            padEntryOffCentre: try rubric.parameter("pad_entry_off_centre"),
            padLongAspect: try rubric.parameter("pad_long_aspect"),
            padRowMin: Int(try rubric.parameter("pad_row_min")),
            shortEndMinPads: Int(try rubric.parameter("short_end_min_pads")),
            padExitTolerance: try rubric.parameter("pad_exit_tolerance_deg"))
        let frames = padFrames(index.board, parameters: parameters)
        var result: [ObjectEvaluation] = []
        for net in index.segmentsByNet.keys.sorted(by: NaturalOrder.less) {
            let segments = index.segmentsByNet[net]!.filter { index.board.tracks[$0].start != index.board.tracks[$0].end }
            guard !segments.isEmpty else { continue }
            var tally = Tally()
            let byLayer = Dictionary(grouping: segments, by: { index.board.tracks[$0].layer })
            for layer in byLayer.keys.sorted() {
                measure(net: net, layer: layer, segments: byLayer[layer]!, index: index, frames: frames, parameters: parameters, into: &tally)
            }
            result.append(ObjectEvaluation(kind: "net", name: net, weight: 1, measurements: tally.measurements(net: net),
                                           location: index.padLocation(net: net)))
        }
        return result
    }

    struct Tally {
        var acute: [Location] = []
        var offLength = 0.0, straightLength = 0.0
        var offLocations: [Location] = []
        var jogs: [Location] = []
        var entries = 0, sideEntries = 0
        var poorEntries: [Location] = []
        var dangling: [Location] = []

        func measurements(net: String) -> [Measurement] {
            var m: [Measurement] = [
                .init(metric: "acute_angles", value: Double(acute.count), locations: acute,
                      message: "\(net) has \(plural(acute.count, "acute corner")) (acid traps)"),
                .init(metric: "jogs", value: Double(jogs.count), locations: jogs,
                      message: "\(net) has \(plural(jogs.count, "needless jog"))"),
                .init(metric: "dangling", value: Double(dangling.count), locations: dangling,
                      message: "\(net) has \(plural(dangling.count, "dangling track end"))"),
            ]
            if straightLength > 0 {
                let share = offLength / straightLength
                m.append(.init(metric: "off_45", value: share, reference: "\(formatMM(straightLength)) mm of straight track",
                               locations: offLocations,
                               message: "\(Int((share * 100).rounded()))% of \(net)'s straight track is not at a multiple of 45°"))
            }
            if entries > 0 {
                let share = Double(poorEntries.count) / Double(entries)
                let offCentre = poorEntries.count - sideEntries
                m.append(.init(metric: "pad_entries", value: share,
                               reference: "\(entries) entries: \(sideEntries) not out of a short end, \(offCentre) off-centre",
                               locations: poorEntries,
                               message: "\(poorEntries.count) of \(entries) tracks leave \(net)'s pads badly (\(sideEntries) not out of a short end, \(offCentre) off-centre)"))
            }
            return m
        }
    }

    struct Node {
        var point: Point
        var ends: [(segment: Int, atStart: Bool)] = []
        /// Segments whose middle passes through this node: a T-junction.
        var throughs: [Int] = []
        var covered = false
    }

    static func measure(net: String, layer: String, segments: [Int], index: BoardIndex, frames: [Int: PadFrame],
                        parameters: Parameters, into tally: inout Tally) {
        let tracks = index.board.tracks
        // Join segment ends into nodes.
        var nodes: [Node] = []
        var grid: [Int64: [Int]] = [:]
        func key(_ cx: Int64, _ cy: Int64) -> Int64 { cx &* 1_000_003 &+ cy }
        func node(for p: Point) -> Int {
            let cx = p.x / joinTolerance, cy = p.y / joinTolerance
            for dx in -1...1 { for dy in -1...1 {
                for n in grid[key(cx + Int64(dx), cy + Int64(dy))] ?? [] where
                    abs(nodes[n].point.x - p.x) <= joinTolerance && abs(nodes[n].point.y - p.y) <= joinTolerance { return n }
            } }
            nodes.append(Node(point: p))
            grid[key(cx, cy), default: []].append(nodes.count - 1)
            return nodes.count - 1
        }
        var startNode: [Int: Int] = [:], endNode: [Int: Int] = [:]
        for s in segments {
            let a = node(for: tracks[s].start), b = node(for: tracks[s].end)
            startNode[s] = a; endNode[s] = b
            nodes[a].ends.append((s, true)); nodes[b].ends.append((s, false))
        }
        for i in nodes.indices {
            nodes[i].covered = index.pad(containing: nodes[i].point, net: net, layer: layer) != nil
                || index.onVia(nodes[i].point, net: net, layer: layer)
        }
        // T-junctions: a node lying on the middle of another segment. Sweep segments by min x.
        let byMinX = segments.sorted { min(tracks[$0].start.x, tracks[$0].end.x) < min(tracks[$1].start.x, tracks[$1].end.x) }
        let maxSpan = segments.map { abs(tracks[$0].end.x - tracks[$0].start.x) }.max() ?? 0
        let minXs = byMinX.map { min(tracks[$0].start.x, tracks[$0].end.x) }
        for i in nodes.indices where !nodes[i].covered {
            let q = nodes[i].point
            // Segments with minX in [q.x - maxSpan - tol, q.x + tol] can contain q.
            var lo = 0, hi = minXs.count
            while lo < hi { let mid = (lo + hi) / 2; if minXs[mid] < q.x - maxSpan - joinTolerance { lo = mid + 1 } else { hi = mid } }
            var k = lo
            while k < byMinX.count, minXs[k] <= q.x + joinTolerance {
                let s = byMinX[k]; k += 1
                let t = tracks[s]
                guard !t.arc, startNode[s] != i, endNode[s] != i,
                      max(t.start.x, t.end.x) >= q.x - joinTolerance,
                      min(t.start.y, t.end.y) <= q.y + joinTolerance, max(t.start.y, t.end.y) >= q.y - joinTolerance,
                      Geometry.pointSegmentDistance(q, t.start, t.end) <= Double(joinTolerance) else { continue }
                nodes[i].throughs.append(s)
            }
        }

        func far(_ s: Int, from atStart: Bool) -> Point { atStart ? tracks[s].end : tracks[s].start }
        func angle(_ from: Point, _ to: Point) -> Double { atan2(Double(to.y - from.y), Double(to.x - from.x)) * 180 / .pi }
        func difference(_ a: Double, _ b: Double) -> Double {
            let d = abs(a - b).truncatingRemainder(dividingBy: 360)
            return min(d, 360 - d)
        }
        func at(_ p: Point) -> Location { Location(layer: layer, point: p) }

        // Acute corners at shared ends.
        for n in nodes where !n.covered && n.ends.count + 2 * n.throughs.count >= 2 {
            let rays = (n.ends.map { angle(n.point, far($0.segment, from: $0.atStart)) }
                + n.throughs.flatMap { [angle(n.point, tracks[$0].start), angle(n.point, tracks[$0].end)] }).sorted()
            var gaps = zip(rays, rays.dropFirst()).map { $1 - $0 }
            gaps.append(360 - (rays.last! - rays.first!))
            // Gaps under the tolerance are overlapping duplicates, not corners.
            if gaps.contains(where: { $0 > parameters.angleTolerance && $0 < 90 - parameters.angleTolerance }) { tally.acute.append(at(n.point)) }
        }

        // Straight track off 45° multiples.
        for s in segments where !tracks[s].arc {
            let length = index.segmentLength(tracks[s])
            guard Double(length) >= parameters.off45MinLength, !(nodes[startNode[s]!].covered && nodes[endNode[s]!].covered) else { continue }
            tally.straightLength += length
            let r = (angle(tracks[s].start, tracks[s].end) + 360).truncatingRemainder(dividingBy: 45)
            if min(r, 45 - r) > parameters.angleTolerance {
                tally.offLength += length
                tally.offLocations.append(at(midpoint(tracks[s].start, tracks[s].end)))
            }
        }

        // Needless jogs: a short sideways step b between two parallel segments a and c.
        for b in segments where !tracks[b].arc {
            let n1 = startNode[b]!, n2 = endNode[b]!
            guard nodes[n1].ends.count == 2, nodes[n2].ends.count == 2, nodes[n1].throughs.isEmpty, nodes[n2].throughs.isEmpty,
                  !nodes[n1].covered, !nodes[n2].covered,
                  let a = nodes[n1].ends.first(where: { $0.segment != b }), let c = nodes[n2].ends.first(where: { $0.segment != b }),
                  !tracks[a.segment].arc, !tracks[c.segment].arc else { continue }
            let p1 = nodes[n1].point, p2 = nodes[n2].point
            let dirA = angle(far(a.segment, from: a.atStart), p1), dirB = angle(p1, p2), dirC = angle(p2, far(c.segment, from: c.atStart))
            guard difference(dirA, dirC) <= parameters.angleTolerance, difference(dirA, dirB) > parameters.angleTolerance else { continue }
            let width = Double(tracks[b].width)
            let ux = cos(dirA * .pi / 180), uy = sin(dirA * .pi / 180)
            let offset = abs(ux * Double(p2.y - p1.y) - uy * Double(p2.x - p1.x))
            if offset <= parameters.jogMaxOffsetWidths * width && index.segmentLength(tracks[b]) <= parameters.jogMaxLengthWidths * width {
                tally.jogs.append(at(midpoint(p1, p2)))
            }
        }

        // Pad entries: a segment with one end in a pad of its net and the other outside it.
        for s in segments {
            for atStart in [true, false] {
                let inside = atStart ? tracks[s].start : tracks[s].end, outside = far(s, from: atStart)
                guard let pad = index.pad(containing: inside, net: net, layer: layer),
                      index.pad(containing: outside, net: net, layer: layer) != pad,
                      let shape = index.board.pads[pad].shapes.first(where: { $0.layers.contains(layer) })?.shape else { continue }
                tally.entries += 1
                let freeExit = frames[pad]?.freeExit ?? true
                switch entryFault(from: inside, toward: outside, frame: PadFrame(shape, parameters: parameters), freeExit: freeExit,
                                  shape: shape, parameters: parameters) {
                case .notShortEnd?: tally.sideEntries += 1; tally.poorEntries.append(at(inside))
                case .offCentre?: tally.poorEntries.append(at(inside))
                case nil: break
                }
            }
        }

        // Dangling ends: an end that touches nothing else of its net on this layer.
        for n in nodes where n.ends.count == 1 && n.throughs.isEmpty && !n.covered {
            let own = n.ends[0].segment
            let end = Shape(core: [n.point], radius: tracks[own].width / 2)
            guard let reach = end.box?.grown(by: Connectivity.defaultTolerance) else { continue }
            let touchesTrack = segments.contains { s in
                s != own && Box([tracks[s].start, tracks[s].end])!.grown(by: tracks[s].width / 2).intersects(reach)
                    && Geometry.touches(end, tracks[s].shape, tolerance: Connectivity.defaultTolerance)
            }
            if touchesTrack { continue }
            let touchesPad = (index.padShapes[NetLayer(net: net, layer: layer)] ?? []).contains {
                $0.box.intersects(reach) && Geometry.touches(end, $0.shape, tolerance: Connectivity.defaultTolerance)
            }
            if touchesPad { continue }
            let touchesVia = (index.viasByNet[net] ?? []).contains { v in
                let via = index.board.vias[v]
                return via.layers.contains(layer) && Geometry.touches(end, via.shape, tolerance: Connectivity.defaultTolerance)
            }
            if touchesVia { continue }
            let touchesPour = (index.islands[NetLayer(net: net, layer: layer)] ?? []).contains {
                $0.box.intersects(reach) && Geometry.touches(end, $0.region, tolerance: Connectivity.defaultTolerance)
            }
            if touchesPour { continue }
            let touchesOther = index.board.otherCopper.contains { c in
                c.net == net && c.layers.contains(layer) && (c.shape.box?.intersects(reach) ?? false)
                    && Geometry.touches(end, c.shape, tolerance: Connectivity.defaultTolerance)
            }
            if touchesOther { continue }
            tally.dangling.append(at(n.point))
        }
    }

    static func midpoint(_ a: Point, _ b: Point) -> Point { Point(a.x + (b.x - a.x) / 2, a.y + (b.y - a.y) / 2) }

    enum EntryFault { case notShortEnd, offCentre }

    /// A pad's copper seen from its own axes.
    struct PadFrame {
        /// Centre of the pad's extent, nm.
        var cx: Double, cy: Double
        /// Unit vector along the long axis, or along an edge of a square pad; nil for a round pad.
        var ux: Double, uy: Double
        var hasAxis: Bool
        /// Square-ish (aspect under pad_long_aspect): either axis is a short end.
        var square: Bool
        /// Extent along and across the axis, nm.
        var length: Double, width: Double
        /// May be left in any direction: a pad of a part with fewer than short_end_min_pads pads, or the
        /// first or last pad of a row of at least pad_row_min alike pads of one part.
        var freeExit = false

        init(_ shape: Shape, parameters: Parameters) {
            let core = shape.core.map { (x: Double($0.x), y: Double($0.y)) }
            let r = Double(shape.radius)
            var ax = 1.0, ay = 0.0
            hasAxis = core.count >= 2
            if core.count == 2 {
                let dx = core[1].x - core[0].x, dy = core[1].y - core[0].y, l = (dx * dx + dy * dy).squareRoot()
                if l > 0 { ax = dx / l; ay = dy / l } else { hasAxis = false }
            } else if core.count >= 3 {
                var longest = -1.0
                for i in core.indices {
                    let a = core[i], b = core[(i + 1) % core.count]
                    let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
                    if l > longest, l > 0 { longest = l; ax = dx / l.squareRoot(); ay = dy / l.squareRoot() }
                }
            }
            let along = core.map { $0.x * ax + $0.y * ay }, across = core.map { -$0.x * ay + $0.y * ax }
            let a0 = along.min() ?? 0, a1 = along.max() ?? 0, c0 = across.min() ?? 0, c1 = across.max() ?? 0
            let ma = (a0 + a1) / 2, mc = (c0 + c1) / 2
            cx = ma * ax - mc * ay; cy = ma * ay + mc * ax
            var length = a1 - a0 + 2 * r, width = c1 - c0 + 2 * r
            if width > length { swap(&length, &width); (ax, ay) = (-ay, ax) }
            ux = ax; uy = ay
            self.length = length; self.width = width
            square = hasAxis && length < parameters.padLongAspect * width
        }
    }

    /// Frames of every pad's first shape, with free exits marked. Parts with fewer than short_end_min_pads
    /// electrical pads (two-pad passives, test points) may be left in any direction. So may the first and
    /// last pad of a row: at least pad_row_min pads of one part, alike in size and orientation, side by side.
    static func padFrames(_ board: Board, parameters: Parameters) -> [Int: PadFrame] {
        var frames: [Int: PadFrame] = [:]
        var byComponent: [String: [Int]] = [:]
        for (i, pad) in board.pads.enumerated() {
            guard let shape = pad.shapes.first?.shape else { continue }
            frames[i] = PadFrame(shape, parameters: parameters)
            byComponent[pad.component, default: []].append(i)
        }
        for pads in byComponent.values {
            let electrical = Set(pads.filter { board.pads[$0].kind != .mechanical }.map { board.pads[$0].number })
            if electrical.count < parameters.shortEndMinPads { for p in pads { frames[p]!.freeExit = true } }
        }
        let parallel = sin(parameters.angleTolerance * .pi / 180)
        for pads in byComponent.values where pads.count >= parameters.padRowMin {
            for p in pads {
                guard let f = frames[p], f.hasAxis else { continue }
                // A square pad's row may run either way.
                let directions: [(Double, Double)] = f.square ? [(f.ux, f.uy), (-f.uy, f.ux)] : [(f.ux, f.uy)]
                for (ax, ay) in directions {
                    var offsets: [Double] = []
                    for q in pads {
                        guard let g = frames[q], g.hasAxis,
                              abs(g.length - f.length) <= 0.05 * f.length, abs(g.width - f.width) <= 0.05 * f.width,
                              abs(g.ux * f.uy - g.uy * f.ux) <= parallel else { continue }
                        let dx = g.cx - f.cx, dy = g.cy - f.cy
                        // Same line across the axis: no offset along it.
                        guard abs(dx * ax + dy * ay) <= 0.25 * f.width else { continue }
                        offsets.append(-dx * ay + dy * ax)
                    }
                    if offsets.count >= parameters.padRowMin, offsets.allSatisfy({ $0 >= 0 }) || offsets.allSatisfy({ $0 <= 0 }) {
                        frames[p]!.freeExit = true
                    }
                }
            }
        }
        return frames
    }

    /// Not out of a short end: a track must leave an elongated pad within pad_exit_tolerance_deg of its long
    /// axis (either end), and a square pad of one of its axes; round pads and free exits may be left in any
    /// direction. Off-centre, for every pad: the track's centre line misses the pad centre by more than the
    /// allowed fraction of the pad's width across it.
    static func entryFault(from inside: Point, toward outside: Point, frame: PadFrame, freeExit: Bool, shape: Shape,
                           parameters: Parameters) -> EntryFault? {
        let dx = Double(outside.x - inside.x), dy = Double(outside.y - inside.y)
        let length = (dx * dx + dy * dy).squareRoot()
        guard length > 0 else { return nil }
        let ux = dx / length, uy = dy / length
        if frame.hasAxis && !freeExit {
            let off = acos(min(1, abs(ux * frame.ux + uy * frame.uy))) * 180 / .pi   // 0 along the axis, 90 across it
            let alongAxis = off <= parameters.padExitTolerance
            let acrossAxis = off >= 90 - parameters.padExitTolerance
            if !(alongAxis || (frame.square && acrossAxis)) { return .notShortEnd }
        }
        // Width across the exit: the core's extent on the perpendicular, plus the radius each side.
        let core = shape.core
        let projections = core.map { -uy * Double($0.x) + ux * Double($0.y) }
        let across = (projections.max()! - projections.min()!) + 2 * Double(shape.radius)
        let miss = abs(-uy * (frame.cx - Double(inside.x)) + ux * (frame.cy - Double(inside.y)))
        return across > 0 && miss > parameters.padEntryOffCentre * across ? .offCentre : nil
    }
}
