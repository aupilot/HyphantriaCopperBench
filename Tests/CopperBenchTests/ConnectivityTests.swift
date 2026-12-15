import BoardModel
import Testing

/// Tiny hand-built boards with known connectivity. Units: millimetres in, nanometres stored.
private func p(_ x: Double, _ y: Double) -> Point { Point(nm(mm: x), nm(mm: y)) }

private func smd(_ name: String, net: String?, at c: Point, layer: String = "T.Cu", size: Double = 1) -> Pad {
    let h = nm(mm: size / 2)
    let ring = [Point(c.x - h, c.y - h), Point(c.x + h, c.y - h), Point(c.x + h, c.y + h), Point(c.x - h, c.y + h)]
    let parts = name.split(separator: ".")
    return Pad(name: name, component: String(parts[0]), number: String(parts[1]), net: net, kind: .smd, position: c, drill: nil,
               shapes: [LayerShape(layers: [layer], shape: Shape(core: ring, radius: 0))], joinsLayers: false, nativeID: nil)
}

private func tht(_ name: String, net: String?, at c: Point, plated: Bool = true) -> Pad {
    let parts = name.split(separator: ".")
    return Pad(name: name, component: String(parts[0]), number: String(parts[1]), net: net, kind: .throughHole, position: c,
               drill: nm(mm: 0.8), shapes: [LayerShape(layers: ["T.Cu", "B.Cu"], shape: Shape(core: [c], radius: nm(mm: 0.8)))],
               joinsLayers: plated, nativeID: nil)
}

private func track(_ net: String?, _ a: Point, _ b: Point, layer: String = "T.Cu", width: Double = 0.2) -> TrackSegment {
    TrackSegment(track: "t", index: 0, layer: layer, net: net, width: nm(mm: width), start: a, end: b, arc: false)
}

private func via(_ net: String?, at c: Point) -> Via {
    Via(name: "V", net: net, position: c, drill: nm(mm: 0.3), diameter: nm(mm: 0.6), layers: ["T.Cu", "B.Cu"],
        tentedTop: true, tentedBottom: true)
}

private func board(pads: [Pad], tracks: [TrackSegment] = [], vias: [Via] = [], zones: [Zone] = []) -> Board {
    Board(source: Source(format: "test", formatVersion: "0", name: "test", files: []), outline: nil,
          copperLayers: ["T.Cu", "B.Cu"], stackup: nil, components: [], nets: [], pads: pads, tracks: tracks, vias: vias,
          zones: zones, otherCopper: [],
          rules: DesignRules(declared: false, clearance: .init(minimum: 0, preferred: nil), trackWidth: .init(minimum: 0, preferred: nil),
                             minDrill: nil, minAnnularRing: nil, minHoleToHole: nil, minCopperToEdge: nil, netClasses: []))
}

private func unrouted(_ b: Board) -> Int { Connectivity.analyze(b).unroutedConnections }

@Suite struct ConnectivityTests {
    let a = smd("R1.1", net: "N", at: p(0, 0))
    let b = smd("R2.1", net: "N", at: p(10, 0))

    @Test func trackJoinsTwoPads() {
        #expect(unrouted(board(pads: [a, b])) == 1)
        #expect(unrouted(board(pads: [a, b], tracks: [track("N", p(0, 0), p(10, 0))])) == 0)
    }

    @Test func gapLeavesConnectionOpen() {
        // 0.3 mm between centre lines of two 0.2 mm tracks leaves 0.1 mm of bare board.
        let t1 = track("N", p(0, 0), p(4.85, 0)), t2 = track("N", p(5.15, 0), p(10, 0))
        #expect(unrouted(board(pads: [a, b], tracks: [t1, t2])) == 1)
    }

    @Test func toleranceIsNanometres() {
        // Track ends 0.6 mm and 1 nm / 3 nm short of the far pad's edge (pad edge at 9.5 mm, track radius 0.1 mm).
        let touching = track("N", p(0, 0), Point(nm(mm: 9.4) - 1, 0))
        let short = track("N", p(0, 0), Point(nm(mm: 9.4) - 3, 0))
        #expect(unrouted(board(pads: [a, b], tracks: [touching])) == 0)
        #expect(unrouted(board(pads: [a, b], tracks: [short])) == 1)
    }

    @Test func otherNetCopperDoesNotConnect() {
        #expect(unrouted(board(pads: [a, b], tracks: [track("M", p(0, 0), p(10, 0))])) == 1)
    }

    @Test func viaJoinsLayers() {
        let bottom = smd("R2.1", net: "N", at: p(10, 0), layer: "B.Cu")
        let top = track("N", p(0, 0), p(5, 0)), lower = track("N", p(5, 0), p(10, 0), layer: "B.Cu")
        #expect(unrouted(board(pads: [a, bottom], tracks: [top, lower])) == 1)
        #expect(unrouted(board(pads: [a, bottom], tracks: [top, lower], vias: [via("N", at: p(5, 0))])) == 0)
    }

    @Test func throughHolePadJoinsLayers() {
        let hole = tht("J1.1", net: "N", at: p(5, 0))
        let top = track("N", p(0, 0), p(5, 0)), lower = track("N", p(5, 0), p(10, 0), layer: "B.Cu")
        let bottom = smd("R2.1", net: "N", at: p(10, 0), layer: "B.Cu")
        #expect(unrouted(board(pads: [a, bottom, hole], tracks: [top, lower])) == 0)
    }

    /// A pad is one terminal: its lands on several layers belong to one pin, as in Hyphantria's
    /// ratsnest, even when the hole is not plated (the soldered lead joins them).
    @Test func padLandsAreOneTerminal() {
        let unplated = tht("J1.1", net: "N", at: p(5, 0), plated: false)
        let top = track("N", p(0, 0), p(5, 0)), lower = track("N", p(5, 0), p(10, 0), layer: "B.Cu")
        let bottom = smd("R2.1", net: "N", at: p(10, 0), layer: "B.Cu")
        #expect(unrouted(board(pads: [a, bottom, unplated], tracks: [top, lower])) == 0)
    }

    @Test func smdPadsOnOppositeSidesNeedAVia() {
        let bottom = smd("R2.1", net: "N", at: p(0, 0), layer: "B.Cu")
        #expect(unrouted(board(pads: [a, bottom])) == 1)
        #expect(unrouted(board(pads: [a, bottom], vias: [via("N", at: p(0, 0))])) == 0)
    }

    @Test func pourIslandJoinsPadsButNotAcrossAHole() {
        let fill = Region(outer: [p(-2, -2), p(12, -2), p(12, 2), p(-2, 2)])
        #expect(unrouted(board(pads: [a, b], zones: [Zone(name: "z", layer: "T.Cu", net: "N", outline: [], fill: [fill])])) == 0)
        // The far pad sits inside a hole of the pour with a 0.5 mm gap all round.
        let holed = Region(outer: fill.outer, holes: [[p(9, -1), p(11, -1), p(11, 1), p(9, 1)]])
        #expect(unrouted(board(pads: [a, b], zones: [Zone(name: "z", layer: "T.Cu", net: "N", outline: [], fill: [holed])])) == 1)
        // Two separate islands of one pour are not joined.
        let left = Region(outer: [p(-2, -2), p(4, -2), p(4, 2), p(-2, 2)]), right = Region(outer: [p(6, -2), p(12, -2), p(12, 2), p(6, 2)])
        #expect(unrouted(board(pads: [a, b], zones: [Zone(name: "z", layer: "T.Cu", net: "N", outline: [], fill: [left, right])])) == 1)
    }

    @Test func groupsAndCounts() {
        let c = smd("R3.1", net: "N", at: p(20, 0)), d = smd("R4.1", net: "N", at: p(30, 0))
        let result = Connectivity.analyze(board(pads: [a, b, c, d], tracks: [track("N", p(0, 0), p(10, 0))]))
        #expect(result.unroutedConnections == 2)
        #expect(result.nets.first?.groups == [["R1.1", "R2.1"], ["R3.1"], ["R4.1"]])
    }
}
