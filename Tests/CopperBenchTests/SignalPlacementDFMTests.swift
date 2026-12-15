import BoardModel
import Foundation
import Intent
@testable import Scoring
import Testing

// MARK: - Hand-built boards for signal integrity, placement and DFM margin.
// Units: millimetres in, nanometres stored. Intent is stated unless a test checks inference.

private func p(_ x: Double, _ y: Double) -> Point { Point(nm(mm: x), nm(mm: y)) }

private func pad(_ name: String, _ net: String?, at c: Point, pin: String? = nil, size: Double = 0.2, layer: String = "T.Cu") -> Pad {
    let h = nm(mm: size / 2)
    let ring = [Point(c.x - h, c.y - h), Point(c.x + h, c.y - h), Point(c.x + h, c.y + h), Point(c.x - h, c.y + h)]
    let parts = name.split(separator: ".")
    return Pad(name: name, component: String(parts[0]), number: String(parts[1]), net: net, kind: .smd, position: c, drill: nil,
               shapes: [LayerShape(layers: [layer], shape: Shape(core: ring, radius: 0))], joinsLayers: false, nativeID: nil, pin: pin)
}

private func part(_ ref: String, _ kind: ComponentKind?, sheet: String? = nil) -> Component {
    Component(refdes: ref, value: nil, footprint: "", manufacturer: nil, mpn: nil, side: .top, position: p(0, 0), rotation: 0,
              sheet: sheet, nativeID: nil, kind: kind)
}

private func path(_ net: String, _ points: [Point], width: Double = 0.2, layer: String = "T.Cu") -> [TrackSegment] {
    zip(points, points.dropFirst()).map {
        TrackSegment(track: "t", index: 0, layer: layer, net: net, width: nm(mm: width), start: $0, end: $1, arc: false)
    }
}

private func via(_ net: String, at c: Point, layers: [String] = ["T.Cu", "B.Cu"]) -> Via {
    Via(name: "V", net: net, position: c, drill: nm(mm: 0.3), diameter: nm(mm: 0.6), layers: layers, tentedTop: true, tentedBottom: true)
}

private func rect(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Region {
    Region(outer: [p(x0, y0), p(x1, y0), p(x1, y1), p(x0, y1)], holes: [])
}

private func pour(_ net: String, _ layer: String, _ regions: [Region]) -> Zone {
    Zone(name: "Z", layer: layer, net: net, outline: regions[0].outer, fill: regions)
}

private let fourLayers = ["T.Cu", "In1.Cu", "In2.Cu", "B.Cu"]

/// Declared fab rules: clearance 0.2 (preferred 0.25), width 0.2 (preferred 0.25), ring 0.1, hole to hole 0.3, edge 0.2.
private let declared = DesignRules(declared: true, clearance: .init(minimum: nm(mm: 0.2), preferred: nm(mm: 0.25)),
                                   trackWidth: .init(minimum: nm(mm: 0.2), preferred: nm(mm: 0.25)), minDrill: nm(mm: 0.2),
                                   minAnnularRing: nm(mm: 0.1), minHoleToHole: nm(mm: 0.3), minCopperToEdge: nm(mm: 0.2), netClasses: [])

private func board(_ pads: [Pad], parts: [Component] = [], tracks: [TrackSegment] = [], vias: [Via] = [], zones: [Zone] = [],
                   layers: [String] = ["T.Cu", "B.Cu"], outline: Region? = nil, rules: DesignRules = declared) -> Board {
    Board(source: Source(format: "test", formatVersion: "0", name: "test", files: []), outline: outline,
          copperLayers: layers, stackup: nil, components: parts, nets: [], pads: pads, tracks: tracks, vias: vias,
          zones: zones, otherCopper: [], rules: rules)
}

private func net(_ role: NetRole, partner: String? = nil) -> NetIntent {
    NetIntent(role: role, current: .signal, partner: partner, confidence: 1, evidence: [], fingerprint: "")
}

private func intent(_ nets: [String: NetIntent], _ parts: [String: PartIntent] = [:]) -> DesignIntent {
    DesignIntent(netlistHash: "", nets: nets, parts: parts)
}

private let rubric = Rubric.builtIn()

private func score(_ b: Board, _ i: DesignIntent? = intent([:])) throws -> BoardScore {
    try Scorer.score(board: b, connectivity: Connectivity.analyze(b), rubric: rubric, mode: .partial, intent: i)
}

/// Placement gives a part a crossings object and, if it is a connector or crystal, another of that kind with the same name.
private func metric(_ s: BoardScore, _ category: String, _ object: String, _ id: String) -> MetricScore? {
    s.categories.first { $0.id == category }?.objects.filter { $0.name == object }.lazy.compactMap { $0.metrics.first { $0.id == id } }.first
}

private func close(_ a: Double?, _ b: Double, _ tolerance: Double = 1e-6) -> Bool {
    guard let a else { return false }
    return abs(a - b) <= tolerance * max(1, abs(b))
}

// MARK: - DFM margin

@Suite struct DFMMarginTests {
    /// Two 10 mm tracks of different nets side by side, `gap` mm apart edge to edge, ending on small pads.
    private func pairOfTracks(gap: Double) -> Board {
        let y = 0.2 + gap
        return board([pad("R1.1", "A", at: p(0, 0)), pad("R2.1", "A", at: p(10, 0)), pad("R3.1", "B", at: p(0, y)), pad("R4.1", "B", at: p(10, y))],
                     tracks: path("A", [p(0, 0), p(10, 0)]) + path("B", [p(0, y), p(10, y)]))
    }

    @Test func clearanceAtTheRuleAgainstClearanceToSpare() throws {
        let tight = try score(pairOfTracks(gap: 0.2)), roomy = try score(pairOfTracks(gap: 0.4))
        #expect(close(metric(tight, "dfm_margin", "clearance", "slack_p5")?.value, 1, 1e-3))
        #expect(close(metric(tight, "dfm_margin", "clearance", "near_rule")?.value, 100, 1e-3))
        #expect(close(metric(tight, "dfm_margin", "clearance", "margin")?.value, 1, 1e-3))
        #expect(metric(tight, "dfm_margin", "clearance", "margin")?.reference?.contains("preferred 0.25 mm") == true)
        #expect(close(metric(roomy, "dfm_margin", "clearance", "slack_p5")?.value, 2, 1e-3))
        #expect(metric(roomy, "dfm_margin", "clearance", "near_rule")?.value == 0)
        #expect(close(metric(roomy, "dfm_margin", "clearance", "margin")?.value, 2, 1e-3))
        // Copper kept further apart than the rule asks scores higher.
        let category = { (s: BoardScore) in s.categories.first { $0.id == "dfm_margin" }!.score! }
        #expect(category(roomy) > category(tight))
    }

    /// A track 0.25 mm from another net's pour: pour clearance 1.25× the rule; the routed clearance has no neighbour.
    @Test func pourClearanceIsMeasuredApart() throws {
        let b = board([pad("R1.1", "A", at: p(0, 0)), pad("R2.1", "A", at: p(10, 0))], tracks: path("A", [p(0, 0), p(10, 0)]),
                      zones: [pour("GND", "T.Cu", [rect(-5, 0.35, 15, 5)])])
        let s = try score(b)
        #expect(close(metric(s, "dfm_margin", "pour_clearance", "slack_p5")?.value, 1.25, 1e-3))
        #expect(close(metric(s, "dfm_margin", "pour_clearance", "margin")?.value, 1.25, 1e-3))
        #expect(metric(s, "dfm_margin", "clearance", "slack_p5")?.value == rubric.category("dfm_margin")!.parameters["ratio_cap"])
        #expect(metric(s, "dfm_margin", "clearance", "margin") == nil, "no track runs beside other routed copper")
    }

    /// A 0.3 mm signal track (1.5× the width rule) and a pair 0.1 mm apart: the pair's width and gap are impedance targets.
    @Test func pairsAreLeftToSignalIntegrity() throws {
        let b = board([pad("R1.1", "S", at: p(0, 10)), pad("R2.1", "S", at: p(10, 10)),
                       pad("J1.1", "D_P", at: p(0, 0)), pad("U1.1", "D_P", at: p(10, 0)),
                       pad("J1.2", "D_N", at: p(0, 0.3)), pad("U1.2", "D_N", at: p(10, 0.3))],
                      tracks: path("S", [p(0, 10), p(10, 10)], width: 0.3) + path("D_P", [p(0, 0), p(10, 0)]) + path("D_N", [p(0, 0.3), p(10, 0.3)]))
        let s = try score(b, intent(["D_P": net(.diffPair, partner: "D_N"), "D_N": net(.diffPair, partner: "D_P")]))
        #expect(close(metric(s, "dfm_margin", "track_width", "slack_p5")?.value, 1.5, 1e-6))
        #expect(close(metric(s, "dfm_margin", "track_width", "margin")?.value, 1.5, 1e-6))
        #expect(metric(s, "dfm_margin", "clearance", "near_rule")?.value == 0)
    }

    /// Two vias 1 mm apart: ring 0.15 (1.5× 0.1), holes 0.7 apart (2.33× 0.3), hole edge 0.55 from the other via's copper
    /// (2.75× the profile's 0.2, which the report names).
    @Test func holesAgainstRingSpacingAndCopper() throws {
        let b = board([pad("R1.1", "A", at: p(-5, 0)), pad("R2.1", "B", at: p(5, 0))],
                      tracks: path("A", [p(-5, 0), p(0, 0)]) + path("B", [p(5, 0), p(1, 0)]), vias: [via("A", at: p(0, 0)), via("B", at: p(1, 0))])
        let s = try score(b)
        #expect(close(metric(s, "dfm_margin", "annular_ring", "slack_p5")?.value, 1.5, 1e-6))
        #expect(close(metric(s, "dfm_margin", "hole_to_hole", "slack_p5")?.value, 0.7 / 0.3, 1e-6))
        #expect(close(metric(s, "dfm_margin", "hole_to_copper", "slack_p5")?.value, 2.75, 1e-6))
        #expect(s.assumptions.contains("fab rules from the generic-fine profile: hole to copper 0.2 mm"), "\(s.assumptions)")
    }

    /// A routing via with a 1.5× ring and a GND stitching via in a GND pour with a ring at the rule: the stitching via is
    /// surrounded by its own copper, so only the routing via is measured.
    @Test func viasInTheirOwnPourHaveNoRingToKeep() throws {
        var stitch = via("GND", at: p(8, 8))
        stitch.diameter = stitch.drill + 2 * nm(mm: 0.1)
        let b = board([pad("R1.1", "A", at: p(-5, 0)), pad("R2.1", "A", at: p(-5, 2))],
                      tracks: path("A", [p(-5, 0), p(-2, 0)]) + path("A", [p(-2, 0), p(-5, 2)], layer: "B.Cu"),
                      vias: [via("A", at: p(-2, 0)), stitch], zones: [pour("GND", "T.Cu", [rect(5, 5, 10, 10)])])
        let s = try score(b)
        #expect(close(metric(s, "dfm_margin", "annular_ring", "slack_p5")?.value, 1.5, 1e-6))
        #expect(metric(s, "dfm_margin", "annular_ring", "near_rule")?.value == 0)
    }

    /// A track 0.4 mm from the edge along 10 mm of a 20 mm square board, inside a pour pulled back only by the rule.
    @Test func copperToEdgeMeasuresTracksNotPours() throws {
        let b = board([pad("R1.1", "A", at: p(5, 0.5)), pad("R2.1", "A", at: p(15, 0.5))], tracks: path("A", [p(5, 0.5), p(15, 0.5)]),
                      zones: [pour("GND", "B.Cu", [rect(0.2, 0.2, 19.8, 19.8)])], outline: rect(0, 0, 20, 20))
        let s = try score(b)
        #expect(close(metric(s, "dfm_margin", "copper_to_edge", "slack_p5")?.value, 2, 0.02))
        #expect(metric(s, "dfm_margin", "copper_to_edge", "near_rule")?.value == 0)
    }

    @Test func copperBalanceTakesTheLighterLayerOfThePair() throws {
        let b = board([pad("R1.1", "A", at: p(-5, 0))], zones: [pour("GND", "T.Cu", [rect(0, 0, 10, 10)]), pour("GND", "B.Cu", [rect(0, 0, 5, 10)])])
        let s = try score(b)
        // The pad's 0.04 mm² sits on top.
        #expect(close(metric(s, "dfm_margin", "copper_balance", "copper_balance")?.value, 100 * 50 / 100.04, 1e-6))
    }

    @Test func undeclaredRulesComeFromTheProfile() {
        let undeclared = DesignRules(declared: false, clearance: .init(minimum: 0, preferred: nil), trackWidth: .init(minimum: 0, preferred: nil),
                                     minDrill: nil, minAnnularRing: nil, minHoleToHole: nil, minCopperToEdge: nil, netClasses: [])
        let rules = FabRules(board: board([], rules: undeclared), profile: .genericFine)
        #expect(rules.clearance.minimum == 100_000 && rules.clearance.source == "generic-fine")
        #expect(rules.holeToHole.minimum == 400_000)
        #expect(FabRules(board: board([]), profile: .genericFine).clearance.source == "declared")
    }
}

// MARK: - Signal integrity

@Suite struct SignalIntegrityTests {
    /// A 20 mm clock over a ground plane with a 4 mm gap in it.
    @Test func unreferencedLengthOverAPlaneGap() throws {
        let b = board([pad("U1.1", "CLK", at: p(0, 0)), pad("U2.1", "CLK", at: p(20, 0))], tracks: path("CLK", [p(0, 0), p(20, 0)]),
                      zones: [pour("GND", "B.Cu", [rect(-1, -5, 8, 5), rect(12, -5, 21, 5)])])
        let s = try score(b, intent(["CLK": net(.clock), "GND": net(.ground)]))
        #expect(close(metric(s, "signal_integrity", "CLK", "unreferenced")?.value, 4))
    }

    /// Top refers to In1 (ground), bottom to In2 (a power rail): the via moves the return current, and the nearest ground
    /// via is 3 mm away, beside the route. A layer change from top to In2 keeps In1 next to both layers and needs no ground via.
    @Test func returnViaWhenTheReferencePlaneChanges() throws {
        let planes = [pour("GND", "In1.Cu", [rect(-5, -5, 25, 5)]), pour("+3V3", "In2.Cu", [rect(-5, -5, 25, 5)])]
        let nets = intent(["CLK": net(.clock), "GND": net(.ground), "+3V3": net(.powerRail)])
        func clock(to layer: String) -> Board {
            board([pad("U1.1", "CLK", at: p(0, 0)), pad("U2.1", "CLK", at: p(20, 0), layer: layer), pad("U3.1", "GND", at: p(12, 3))],
                  tracks: path("CLK", [p(0, 0), p(10, 0)]) + path("CLK", [p(10, 0), p(20, 0)], layer: layer) + path("GND", [p(12, 3), p(10, 3)]),
                  vias: [via("CLK", at: p(10, 0), layers: fourLayers), via("GND", at: p(10, 3), layers: fourLayers)],
                  zones: planes, layers: fourLayers)
        }
        let changes = try score(clock(to: "B.Cu"), nets), shares = try score(clock(to: "In2.Cu"), nets)
        #expect(close(metric(changes, "signal_integrity", "CLK", "return_via")?.value, 3))
        #expect(metric(shares, "signal_integrity", "CLK", "return_via") == nil)
    }

    /// D_P runs straight for 20 mm; D_N follows it but detours 5 mm away between x = 10 and 15.
    @Test func pairSkewAndUncoupledLength() throws {
        let b = board([pad("J1.1", "D_P", at: p(0, 0)), pad("U1.1", "D_P", at: p(20, 0)), pad("J1.2", "D_N", at: p(0, 0.4)), pad("U1.2", "D_N", at: p(20, 0.4))],
                      tracks: path("D_P", [p(0, 0), p(20, 0)])
                          + path("D_N", [p(0, 0.4), p(10, 0.4), p(10, 5.4), p(15, 5.4), p(15, 0.4), p(20, 0.4)]))
        let s = try score(b, intent(["D_P": net(.diffPair, partner: "D_N"), "D_N": net(.diffPair, partner: "D_P")]))
        let object = "D_N / D_P"
        #expect(close(metric(s, "signal_integrity", object, "skew")?.value, 10))
        // D_N: the detour's 5 mm top and its two legs past the first 0.5 mm step (4.5 mm each).
        #expect(close(metric(s, "signal_integrity", object, "uncoupled")?.value, 14))
        let pair = s.categories.first { $0.id == "signal_integrity" }!.objects.first { $0.name == object }!
        #expect(pair.kind == "pair" && pair.weight == 3, "a pair weighs as one diff pair object")
    }

    /// A clock with a 5 mm branch off its trunk, and a via used only between the top and In1 on four layers.
    @Test func stubsFromBranchesAndViaBarrels() throws {
        let branch = board([pad("U1.1", "CLK", at: p(0, 0)), pad("U2.1", "CLK", at: p(20, 0)), pad("U3.1", "CLK", at: p(10, 5))],
                           tracks: path("CLK", [p(0, 0), p(10, 0), p(20, 0)]) + path("CLK", [p(10, 0), p(10, 5)]))
        let s = try score(branch, intent(["CLK": net(.clock)]))
        #expect(close(metric(s, "signal_integrity", "CLK", "stub")?.value, 5))

        let barrel = board([pad("U1.1", "CLK", at: p(0, 0)), pad("U2.1", "CLK", at: p(20, 0), layer: "In1.Cu")],
                           tracks: path("CLK", [p(0, 0), p(10, 0)]) + path("CLK", [p(10, 0), p(20, 0)], layer: "In1.Cu"),
                           vias: [via("CLK", at: p(10, 0), layers: fourLayers)], layers: fourLayers)
        let expected = Physical(board: barrel, defaults: rubric.physical).span("In1.Cu", "B.Cu") / 1e6
        #expect(close(metric(try score(barrel, intent(["CLK": net(.clock)])), "signal_integrity", "CLK", "stub")?.value, expected))
    }

    /// Widths 0.15 → 0.2 → 0.3 → 0.2 along a clock: the first change is a neck-down 0.5 mm from the pad and does not count.
    @Test func widthChangesAwayFromPads() throws {
        let tracks = path("CLK", [p(0, 0), p(0.5, 0)], width: 0.15) + path("CLK", [p(0.5, 0), p(5, 0)])
            + path("CLK", [p(5, 0), p(10, 0)], width: 0.3) + path("CLK", [p(10, 0), p(20, 0)])
        let s = try score(board([pad("U1.1", "CLK", at: p(0, 0)), pad("U2.1", "CLK", at: p(20, 0))], tracks: tracks), intent(["CLK": net(.clock)]))
        #expect(metric(s, "signal_integrity", "CLK", "width_changes")?.value == 2)
    }
}

// MARK: - Placement

@Suite struct PlacementTests {
    @Test func ratsnestCrossingsPerConnection() throws {
        let b = board([pad("R1.1", "A", at: p(0, 0)), pad("R2.1", "A", at: p(10, 10)), pad("R3.1", "B", at: p(0, 10)), pad("R4.1", "B", at: p(10, 0)),
                       pad("R5.1", "C", at: p(20, 0)), pad("R6.1", "C", at: p(20, 10))])
        let s = try score(b)
        #expect(metric(s, "placement", "R1", "crossings")?.value == 1)
        #expect(metric(s, "placement", "R5", "crossings")?.value == 0)
        // Six parts share the crossings importance equally.
        let r1 = s.categories.first { $0.id == "placement" }!.objects.first { $0.name == "R1" }!
        #expect(close(r1.weight, rubric.category("placement")!.objectWeights!.weights["crossings"]! / 6))
    }

    /// One 10 mm net across a 10 mm square: 2.5 mm of demand in each of four 2.5 mm cells, against 2 layers × 6.25 mm² over a
    /// 0.5 mm preferred pitch (0.25 + 0.25).
    @Test func congestionAgainstCapacity() throws {
        let b = board([pad("R1.1", "A", at: p(0, 1.25)), pad("R2.1", "A", at: p(10, 1.25))], outline: rect(0, 0, 10, 10))
        let s = try score(b)
        #expect(close(metric(s, "placement", "routing_demand", "congestion")?.value, 2.5 / (2 * 6.25 / 0.5)))
    }

    @Test func partsOfASheetTogether() throws {
        func layout(_ strayX: Double) -> Board {
            let parts = ["A1", "A2", "A3", "B1", "B2", "B3"].map { part($0, .resistor, sheet: String($0.prefix(1))) }
            let xs: [Double] = [0, 1, strayX, 20, 21, 22]
            return board(zip(parts, xs).map { pad("\($0.refdes).1", "N\($0.refdes)", at: p($1, 0)) }, parts: parts)
        }
        let compact = try score(layout(2)), stray = try score(layout(21.5))
        #expect(metric(compact, "placement", "A", "clustering")?.value == 100)
        #expect(metric(stray, "placement", "A", "clustering")!.value < 100)
        #expect(metric(stray, "placement", "B", "clustering")!.value < 100)
    }

    @Test func connectorDistanceToTheEdge() throws {
        let b = board([pad("J1.1", "A", at: p(2.1, 10)), pad("J1.2", "B", at: p(3.9, 10))], parts: [part("J1", .connector)], outline: rect(0, 0, 30, 30))
        #expect(close(metric(try score(b), "placement", "J1", "edge_distance")?.value, 2))
    }

    /// A crystal beside its IC, and an oscillator found by its pins whose output reaches the IC through a series resistor.
    @Test func crystalAndOscillatorToTheirIC() throws {
        let b = board([
            pad("U1.1", "XI", at: p(0, 0)), pad("U1.2", "XO", at: p(0, 1)), pad("U1.3", "CK", at: p(0, 2)),
            pad("Y1.1", "XI", at: p(10, 0)), pad("Y1.2", "XO", at: p(12, 0)),
            pad("Z1.1", "EN", at: p(30, 0), pin: "EN"), pad("Z1.2", "GND", at: p(31, 0), pin: "GND"),
            pad("Z1.3", "CK0", at: p(31, 1), pin: "OUT"), pad("Z1.4", "+3V3", at: p(30, 1), pin: "VCC"),
            pad("R1.1", "CK0", at: p(20, 2)), pad("R1.2", "CK", at: p(19, 2)),
        ], parts: [part("U1", .ic), part("Y1", .crystal), part("Z1", nil), part("R1", .resistor)])
        let s = try score(b, nil)
        #expect(close(metric(s, "placement", "Y1", "crystal_distance")?.value, (144.0 + 1).squareRoot()))
        #expect(close(metric(s, "placement", "Z1", "crystal_distance")?.value, (31.0 * 31 + 1).squareRoot()))
    }
}

// MARK: - Rubrics

@Suite struct M5RubricTests {
    @Test func olderRubricsLeaveTheNewCategoriesNotAssessed() throws {
        let file = PrivateBoards.testsDirectory.deletingLastPathComponent().appendingPathComponent("rubric/2026.12-2.json")
        let older = try Rubric.load(String(contentsOf: file, encoding: .utf8))
        #expect(older.fabProfile == .genericFine)
        let b = board([pad("R1.1", "A", at: p(0, 0)), pad("R2.1", "A", at: p(10, 0))], tracks: path("A", [p(0, 0), p(10, 0)]))
        let s = try Scorer.score(board: b, connectivity: Connectivity.analyze(b), rubric: older, mode: .strict, intent: intent([:]))
        let open = s.categories.filter { $0.status == .notAssessable }
        #expect(open.map(\.id) == ["signal_integrity", "placement", "dfm_margin"])
        #expect(open.allSatisfy { $0.reason == "not in this rubric" })
    }

    @Test func objectTypeWeightsTakeAnyKey() throws {
        let text = Rubric.builtInText.replacingOccurrences(of: #""clearance": 3,"#, with: #""anything at all": 3,"#)
        #expect(text != Rubric.builtInText)
        #expect(try Rubric.load(text).category("dfm_margin")?.objectWeights?.weights["anything at all"] == 3)
    }
}
