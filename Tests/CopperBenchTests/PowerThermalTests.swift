import BoardModel
import Foundation
import Intent
@testable import Scoring
import Testing

// MARK: - Hand-built boards with stated intent, so the metrics are tested apart from inference.
// Units: millimetres in, nanometres stored. Two copper layers, no stackup: the rubric's physical defaults apply.

private func p(_ x: Double, _ y: Double) -> Point { Point(nm(mm: x), nm(mm: y)) }

private func pad(_ name: String, _ net: String?, at c: Point, pin: String? = nil, w: Double = 0.6, h: Double = 0.6,
                 exposed: Bool = false) -> Pad {
    let hx = nm(mm: w / 2), hy = nm(mm: h / 2)
    let ring = [Point(c.x - hx, c.y - hy), Point(c.x + hx, c.y - hy), Point(c.x + hx, c.y + hy), Point(c.x - hx, c.y + hy)]
    let parts = name.split(separator: ".")
    return Pad(name: name, component: String(parts[0]), number: String(parts[1]), net: net, kind: .smd, position: c, drill: nil,
               shapes: [LayerShape(layers: ["T.Cu"], shape: Shape(core: ring, radius: 0))], joinsLayers: false, nativeID: nil,
               pin: pin, exposed: exposed)
}

private func part(_ ref: String, _ kind: ComponentKind) -> Component {
    Component(refdes: ref, value: nil, footprint: "", manufacturer: nil, mpn: nil, side: .top, position: p(0, 0), rotation: 0,
              sheet: nil, nativeID: nil, kind: kind)
}

private func path(_ net: String, _ points: [Point], width: Double, layer: String = "T.Cu") -> [TrackSegment] {
    zip(points, points.dropFirst()).map {
        TrackSegment(track: "t", index: 0, layer: layer, net: net, width: nm(mm: width), start: $0, end: $1, arc: false)
    }
}

private func via(_ net: String, at c: Point) -> Via {
    Via(name: "V", net: net, position: c, drill: nm(mm: 0.3), diameter: nm(mm: 0.6), layers: ["T.Cu", "B.Cu"],
        tentedTop: true, tentedBottom: true)
}

private func pour(_ net: String, _ layer: String, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Zone {
    let ring = [p(x0, y0), p(x1, y0), p(x1, y1), p(x0, y1)]
    return Zone(name: "Z", layer: layer, net: net, outline: ring, fill: [Region(outer: ring)])
}

private func board(_ parts: [Component], _ pads: [Pad], tracks: [TrackSegment] = [], vias: [Via] = [], zones: [Zone] = []) -> Board {
    Board(source: Source(format: "test", formatVersion: "0", name: "test", files: []), outline: nil,
          copperLayers: ["T.Cu", "B.Cu"], stackup: nil, components: parts, nets: [], pads: pads, tracks: tracks, vias: vias,
          zones: zones, otherCopper: [],
          rules: DesignRules(declared: false, clearance: .init(minimum: 0, preferred: nil), trackWidth: .init(minimum: 0, preferred: nil),
                             minDrill: nil, minAnnularRing: nil, minHoleToHole: nil, minCopperToEdge: nil, netClasses: []))
}

private func net(_ role: NetRole, _ current: CurrentClass = .signal) -> NetIntent {
    NetIntent(role: role, current: current, confidence: 1, evidence: [], fingerprint: "")
}

private func intent(_ nets: [String: NetIntent], _ parts: [String: PartIntent] = [:]) -> DesignIntent {
    DesignIntent(netlistHash: "", nets: nets, parts: parts)
}

private let rubric = Rubric.builtIn()

private func score(_ b: Board, _ i: DesignIntent) throws -> BoardScore {
    try Scorer.score(board: b, connectivity: Connectivity.analyze(b), rubric: rubric, mode: .partial, intent: i)
}

private func metric(_ s: BoardScore, _ category: String, _ object: String, _ id: String) -> MetricScore? {
    s.categories.first { $0.id == category }?.objects.first { $0.name == object }?.metrics.first { $0.id == id }
}

private func close(_ a: Double?, _ b: Double, _ tolerance: Double = 1e-6) -> Bool {
    guard let a else { return false }
    return abs(a - b) <= tolerance * max(1, abs(b))
}

/// Physics for the test boards: the rubric's defaults, as the scorer uses them.
private func physics(_ b: Board) -> Physical { Physical(board: b, defaults: rubric.physical) }

// MARK: - Power integrity

@Suite struct PowerIntegrityTests {
    /// A buck's input loop: VIN (0,0) → C1+ (4,0) along a track, C1− (4,2) → GND (0,2) along another: a 4 × 2 mm rectangle.
    @Test func hotLoopAreaOfABuck() throws {
        let b = board([part("U1", .ic), part("C1", .capacitor)], [
            pad("U1.1", "+12V", at: p(0, 0), pin: "VIN"), pad("U1.2", "GND", at: p(0, 2), pin: "GND"),
            pad("U1.3", "SW", at: p(0, 4), pin: "SW"),
            pad("C1.1", "+12V", at: p(4, 0)), pad("C1.2", "GND", at: p(4, 2)),
        ], tracks: path("+12V", [p(0, 0), p(4, 0)], width: 0.5) + path("GND", [p(0, 2), p(4, 2)], width: 0.5))
        let s = try score(b, intent(["+12V": net(.powerRail, .from0_5To2A), "GND": net(.ground), "SW": net(.switchingNode, .from2To5A)],
                                    ["U1": PartIntent(role: .switchingRegulator, heat: .source, current: .from2To5A, fingerprint: "")]))
        let m = metric(s, "power_integrity", "U1", "hot_loop_area")
        #expect(close(m?.value, 8), "\(String(describing: m))")
        #expect(m?.reference == "through C1, 8.0 mm of copper")
    }

    @Test func boostHotLoopIsNotAssessed() throws {
        // The inductor runs from the input to the switch node: a boost, whose hot loop is on the output side.
        let b = board([part("U1", .ic), part("C1", .capacitor), part("L1", .inductor)], [
            pad("U1.1", "VIN", at: p(0, 0), pin: "VIN"), pad("U1.2", "GND", at: p(0, 2), pin: "GND"),
            pad("U1.3", "SW", at: p(0, 4), pin: "SW"),
            pad("C1.1", "VIN", at: p(4, 0)), pad("C1.2", "GND", at: p(4, 2)),
            pad("L1.1", "VIN", at: p(8, 0)), pad("L1.2", "SW", at: p(8, 4)),
        ])
        let s = try score(b, intent(["VIN": net(.powerRail, .from0_5To2A), "GND": net(.ground), "SW": net(.switchingNode, .from0_5To2A)],
                                    ["U1": PartIntent(role: .switchingRegulator, fingerprint: "")]))
        let m = metric(s, "power_integrity", "U1", "hot_loop_area")
        #expect(m?.score == nil && m?.reason?.contains("boost") == true)
    }

    /// Supply side 4 mm to the IC's nearer VDD pin; ground side 1 mm of track, a via, 4 mm across a bottom pour,
    /// a via and 1 mm of track to the IC's ground pin.
    @Test func decouplingPathCountsViasAndCrossesPoursStraight() throws {
        let b = board([part("U2", .ic), part("C2", .capacitor)], [
            pad("U2.1", "+3V3", at: p(20, 0), pin: "VDD"), pad("U2.2", "GND", at: p(20, 2), pin: "GND"),
            pad("U2.3", "+3V3", at: p(20, 10), pin: "VDD"),
            pad("C2.1", "+3V3", at: p(24, 0)), pad("C2.2", "GND", at: p(24, 2)),
        ], tracks: path("+3V3", [p(24, 0), p(20, 0), p(20, 10)], width: 0.3)
            + path("GND", [p(24, 2), p(24, 3)], width: 0.3) + path("GND", [p(20, 2), p(20, 3)], width: 0.3),
           vias: [via("GND", at: p(24, 3)), via("GND", at: p(20, 3))],
           zones: [pour("GND", "B.Cu", 18, 2, 26, 4)])
        // Intent names the far VDD pin; the path goes to the IC's pin nearest along the copper.
        let s = try score(b, intent(["+3V3": net(.powerRail, .under0_5A), "GND": net(.ground)],
                                    ["C2": PartIntent(role: .decouplingCapacitor, decouples: "U2.3", fingerprint: "")]))
        let span = physics(b).span("T.Cu", "B.Cu") / 1e6
        let m = metric(s, "power_integrity", "C2", "decap_path")
        #expect(close(m?.value, 10 + 2 * span, 1e-4), "\(String(describing: m))")
        #expect(m?.reference?.hasPrefix("4.0 mm to U2.1") == true && m?.reference?.hasSuffix("2 vias") == true)
    }

    /// 3 A (the 2-5A class current) through 50 mm of 0.25 mm track in five pieces.
    @Test func railDropFollowsTrackResistance() throws {
        let points = (0...5).map { p(Double($0) * 10, 0) }
        let b = board([part("J1", .connector), part("U3", .ic)], [
            pad("J1.1", "+5V", at: p(0, 0)), pad("U3.1", "+5V", at: p(50, 0), pin: "VDD"),
        ], tracks: path("+5V", points, width: 0.25))
        let s = try score(b, intent(["+5V": net(.powerRail, .from2To5A)]))
        let r = physics(b).trackResistance(length: 50e6, width: 0.25e6, layer: "T.Cu")
        let drop = metric(s, "power_integrity", "+5V", "rail_drop")
        #expect(close(drop?.value, 3 * r * 1000, 1e-6), "\(String(describing: drop))")

        // IPC-2221 for the whole 50 mm run: far below the conduction limit at that length.
        let rise = metric(s, "thermal", "+5V", "temperature_rise")
        let ipc = physics(b).temperatureRise(current: 3, area: 0.25e-3 * 35e-6, outerLayer: true)
        #expect(close(rise?.value, ipc, 1e-6), "\(String(describing: rise))")
        let finding = s.findings.first { $0.rule == "thermal.temperature_rise" }
        #expect(finding?.message.contains("50.0 mm run of 0.25 mm track") == true, "\(finding?.message ?? "")")
    }

    @Test func aShortNeckStaysCool() throws {
        let b = board([part("J1", .connector), part("U3", .ic)], [
            pad("J1.1", "+5V", at: p(0, 0), w: 0.3, h: 0.3), pad("U3.1", "+5V", at: p(1, 0), pin: "VDD", w: 0.3, h: 0.3),
        ], tracks: path("+5V", [p(0, 0), p(1, 0)], width: 0.25))
        let s = try score(b, intent(["+5V": net(.powerRail, .from2To5A)]))
        // 1 mm of 0.25 mm track at 3 A: conduction to its ends caps the rise near 0.6 °C; IPC-2221 alone says 164 °C.
        let area = 0.25e-3 * 35e-6
        let conduction = 9 * Physical.resistivity * 1e-6 / (8 * Physical.conductivity * area * area)
        #expect(close(metric(s, "thermal", "+5V", "temperature_rise")?.value, conduction, 1e-6))
        #expect(conduction < 1)
    }
}

// MARK: - Thermal

@Suite struct ThermalTests {
    private func regulator(_ extraPads: [Pad] = [], vias: [Via] = [], zones: [Zone]) -> Board {
        board([part("U4", .ic)], [
            pad("U4.1", "+12V", at: p(0, 8), pin: "VIN"), pad("U4.2", "SW", at: p(1, 8), pin: "SW"),
            pad("U4.3", "GND", at: p(2, 8), pin: "GND"),
            pad("U4.9", "GND", at: p(0, 0), pin: "EP", w: 2, h: 2, exposed: true),
        ] + extraPads, vias: vias, zones: zones)
    }
    private let regulatorIntent = intent(["+12V": net(.powerRail, .from0_5To2A), "GND": net(.ground), "SW": net(.switchingNode, .from0_5To2A)],
                                         ["U4": PartIntent(role: .switchingRegulator, heat: .source, current: .from0_5To2A, fingerprint: "")])

    @Test func hotPadCopperCountsTheJoinedPourOnce() throws {
        // A 10 × 10 mm ground pour round the exposed pad, all of it within the 10 mm spread radius.
        let s = try score(regulator(zones: [pour("GND", "T.Cu", -5, -5, 5, 5)]), regulatorIntent)
        #expect(close(metric(s, "thermal", "U4", "hot_pad_copper")?.value, 100.0 / 50))   // target 50 mm² for 0.5-2A
        // The pad's own layer spreads the heat, so its vias are not scored.
        #expect(metric(s, "thermal", "U4", "thermal_vias") == nil)
    }

    @Test func thermalViasCarryHeatToAnotherLayer() throws {
        let inPad = [p(-0.5, -0.5), p(0.5, -0.5), p(-0.5, 0.5), p(0.5, 0.5)].map { via("GND", at: $0) }
        let b = regulator(vias: inPad + [via("GND", at: p(1.8, 0)), via("GND", at: p(4, 0))],
                          zones: [pour("GND", "B.Cu", -5, -5, 5, 5)])
        let s = try score(b, regulatorIntent)
        // Four vias in the pad and one 0.8 mm beside it are thermal; the one 3 mm away only reaches the pour.
        #expect(s.viaClasses[.thermal] == 5 && s.viaClasses[.plane] == 1)
        let g = physics(b).barrelConductance(span: physics(b).span("T.Cu", "B.Cu"), drill: nm(mm: 0.3))
        #expect(close(metric(s, "thermal", "U4", "thermal_vias")?.value, 5 * g / 0.01))
        // The pad (4 mm²) and the two outer via lands (0.28 mm² each) on top, and the whole bottom pour the vias reach;
        // the via lands are sampled on a 0.25 mm grid.
        let lands = 2 * Double.pi * 0.3 * 0.3
        #expect(close(metric(s, "thermal", "U4", "hot_pad_copper")?.value, (104 + lands) / 50, 0.005))
    }

    @Test func spacingAndHeatSensitiveDistance() throws {
        let b = board([part("Q1", .mosfet), part("Q2", .mosfet), part("Y1", .crystal)], [
            pad("Q1.1", "D1", at: p(0, 0), w: 1, h: 1), pad("Q2.1", "D2", at: p(4, 0), w: 1, h: 1),
            pad("Y1.1", "XO", at: p(0, -6), w: 1, h: 1),
        ])
        let fet = PartIntent(role: .powerFET, heat: .source, current: .from2To5A, fingerprint: "")
        let s = try score(b, intent(["D1": net(.highCurrent, .from2To5A), "D2": net(.highCurrent, .from2To5A), "XO": net(.clock)],
                                    ["Q1": fet, "Q2": fet, "Y1": PartIntent(heat: .sensitive, confidence: 0.8, fingerprint: "")]))
        #expect(close(metric(s, "thermal", "Q1", "heat_spacing")?.value, 3))
        #expect(close(metric(s, "thermal", "Y1", "heat_distance")?.value, 5))
        // Heat sources weigh by class (2-5A: 3); the crystal takes the default × its confidence.
        let objects = s.categories.first { $0.id == "thermal" }?.objects ?? []
        #expect(objects.first { $0.name == "Q1" }?.weight == 3)
        #expect(close(objects.first { $0.name == "Y1" }?.weight, 0.8))
    }
}

// MARK: - Copper graph and physics

@Suite struct CopperGraphTests {
    @Test func trackEndingOnAnotherTrackJoinsIt() {
        let b = board([], [pad("R1.1", "N", at: p(0, 0)), pad("R2.1", "N", at: p(10, 0)), pad("R3.1", "N", at: p(5, 5))],
                      tracks: path("N", [p(0, 0), p(10, 0)], width: 0.2) + path("N", [p(5, 5), p(5, 0)], width: 0.2))
        let index = BoardIndex(board: b, connectivity: Connectivity.analyze(b), rubric: rubric, intent: intent([:]))
        let g = index.graph("N")
        let paths = g.shortest(from: g.padNodes[0]!, cost: \.length)
        #expect(close(g.padNodes[2]!.map { paths.distance[$0] }.min(), 10e6))
    }

    @Test func stackupDefaultsAreReported() {
        let b = board([], [])
        let physical = physics(b)
        #expect(physical.assumptions == ["board thickness 1.6 mm", "copper 35 µm", "via plating 25 µm"])
        // One 0.3 mm via through 1.6 mm conducts about 5 mW/K.
        let g = physical.barrelConductance(span: 1.6e6, drill: nm(mm: 0.3))
        #expect(g > 0.0045 && g < 0.0055, "\(g)")
    }

    @Test func aCoreWithoutThicknessIsWhatTheBoardLeavesForIt() {
        // RegulatorBoard's stackup: four 70 µm coppers, 0.2 mm prepregs round a core of unstated thickness, 1.58 mm in all.
        var b = board([], [])
        b.copperLayers = ["T.Cu", "In1.Cu", "In2.Cu", "B.Cu"]
        let prepreg = Dielectric(material: "PP", thickness: nm(mm: 0.2), dielectricConstant: 4.5)
        b.stackup = Stackup(totalThickness: nm(mm: 1.58), copperThickness: Dictionary(uniqueKeysWithValues: b.copperLayers.map { ($0, nm(mm: 0.07)) }),
                            dielectrics: [prepreg, Dielectric(material: "Core", thickness: nil, dielectricConstant: 4.6), prepreg])
        let physical = physics(b)
        #expect(physical.assumptions == ["via plating 25 µm"])
        #expect(close(physical.span("T.Cu", "In1.Cu"), 0.27e6, 1e-9))
        #expect(close(physical.span("In1.Cu", "In2.Cu"), 0.97e6, 1e-9))   // 70 µm copper + the 0.9 mm core
        #expect(close(physical.span("T.Cu", "B.Cu"), 1.51e6, 1e-9))
    }

    @Test func olderRubricsLoadWithDefaults() throws {
        let file = PrivateBoards.testsDirectory.deletingLastPathComponent()
            .appendingPathComponent("rubric").appendingPathComponent("2026.12-1.json")
        let old = try Rubric.load(String(contentsOf: file, encoding: .utf8))
        #expect(old.physical == .standard && old.thermalViaReach == 0)
        #expect(old.classCurrents == Rubric.defaultClassCurrents)
    }
}
