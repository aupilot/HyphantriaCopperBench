import BoardModel
import CopperHash
import CopperJSON
import Foundation
@testable import Report
@testable import Scoring
import Testing

// MARK: - Hand-built boards. Units: millimetres in, nanometres stored.

private func p(_ x: Double, _ y: Double) -> Point { Point(nm(mm: x), nm(mm: y)) }

private func pad(_ name: String, net: String?, at c: Point, layer: String = "T.Cu", w: Double = 1, h: Double = 1) -> Pad {
    let hx = nm(mm: w / 2), hy = nm(mm: h / 2)
    let ring = [Point(c.x - hx, c.y - hy), Point(c.x + hx, c.y - hy), Point(c.x + hx, c.y + hy), Point(c.x - hx, c.y + hy)]
    let parts = name.split(separator: ".")
    return Pad(name: name, component: String(parts[0]), number: String(parts[1]), net: net, kind: .smd, position: c, drill: nil,
               shapes: [LayerShape(layers: [layer], shape: Shape(core: ring, radius: 0))], joinsLayers: false, nativeID: nil)
}

private func seg(_ net: String?, _ a: Point, _ b: Point, layer: String = "T.Cu", width: Double = 0.2) -> TrackSegment {
    TrackSegment(track: "t", index: 0, layer: layer, net: net, width: nm(mm: width), start: a, end: b, arc: false)
}

private func path(_ net: String, _ points: [Point], layer: String = "T.Cu", width: Double = 0.2) -> [TrackSegment] {
    zip(points, points.dropFirst()).map { seg(net, $0, $1, layer: layer, width: width) }
}

private func via(_ net: String?, at c: Point) -> Via {
    Via(name: "V", net: net, position: c, drill: nm(mm: 0.3), diameter: nm(mm: 0.6), layers: ["T.Cu", "B.Cu"],
        tentedTop: true, tentedBottom: true)
}

private func square(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Region {
    Region(outer: [p(x0, y0), p(x1, y0), p(x1, y1), p(x0, y1)], holes: [])
}

private func board(pads: [Pad], tracks: [TrackSegment] = [], vias: [Via] = [], zones: [Zone] = []) -> Board {
    Board(source: Source(format: "test", formatVersion: "0", name: "test", files: []), outline: nil,
          copperLayers: ["T.Cu", "B.Cu"], stackup: nil, components: [], nets: [], pads: pads, tracks: tracks, vias: vias,
          zones: zones, otherCopper: [],
          rules: DesignRules(declared: false, clearance: .init(minimum: 0, preferred: nil), trackWidth: .init(minimum: 0, preferred: nil),
                             minDrill: nil, minAnnularRing: nil, minHoleToHole: nil, minCopperToEdge: nil, netClasses: []))
}

private let rubric = Rubric.builtIn()
/// The detour curve as the built-in rubric file spells it; tests break it to check validation.
private let detourCurve = "[[1, 10], [1.2, 8], [1.55, 5], [2.1, 3], [3, 0.5], [4, 0]]"

private func score(_ b: Board, _ mode: ScoreMode = .strict) throws -> BoardScore {
    try Scorer.score(board: b, connectivity: Connectivity.analyze(b), rubric: rubric, mode: mode)
}

private func metric(_ s: BoardScore, _ category: String, _ object: String, _ id: String) -> MetricScore? {
    s.categories.first { $0.id == category }?.objects.first { $0.name == object }?.metrics.first { $0.id == id }
}

private func r2(_ x: Double?) -> Double? { x.map { ($0 * 100).rounded() / 100 } }

// MARK: - Aggregation

@Suite struct AggregateTests {
    // Power integrity, signal integrity, thermal, placement, DFM margin, routing economy, craft.
    let weights: [Double] = [20, 20, 15, 15, 15, 10, 5]

    func mean(_ scores: [Double], _ weights: [Double]? = nil) -> Double? {
        Aggregate.powerMean(zip(scores, weights ?? self.weights).map { (score: $0, weight: $1) }, p: -0.5, floor: 0.5)
    }

    /// The worked values from the build plan.
    @Test func workedValues() {
        #expect(r2(mean([9, 9, 9, 9, 9, 9, 9])) == 9.00)
        #expect(r2(mean([1, 9, 9, 9, 9, 9, 9])) == 4.59)
        #expect(r2(mean([9, 9, 9, 9, 9, 9, 1])) == 7.44)
        // Thermal not applicable: left out, weights renormalise over the rest.
        #expect(r2(mean([1, 9, 1e9, 9, 9, 9, 9].enumerated().filter { $0.offset != 2 }.map(\.element),
                        weights.enumerated().filter { $0.offset != 2 }.map(\.element))) == 4.16)
    }

    @Test func gainIfFixed() {
        let items = zip([1.0, 9, 9, 9, 9, 9, 9], weights).map { (score: $0, weight: $1) }
        #expect(r2(Aggregate.gain(items, at: 0, p: -0.5, floor: 0.5)) == 4.60)
        for i in 1..<items.count { #expect(Aggregate.gain(items, at: i, p: -0.5, floor: 0.5) <= 0.07) }
    }

    @Test func floorAndEdges() {
        #expect(abs(mean([0], [1])! - 0.5) < 1e-12, "scores below the floor count as the floor")
        #expect(abs(mean([0, 10], [1, 0])! - 0.5) < 1e-12, "zero weight is ignored")
        #expect(mean([], []) == nil)
        #expect(mean([10, 10], [0, 0]) == nil)
        // The general path agrees with the p = -0.5 shortcut.
        let items = [(score: 3.0, weight: 2.0), (score: 8.0, weight: 1.0)]
        let fast = Aggregate.powerMean(items, p: -0.5, floor: 0.5)!
        let general = Aggregate.powerMean(items, p: -0.5000000001, floor: 0.5)!
        #expect(abs(fast - general) < 1e-6)
    }
}

// MARK: - Rubric

@Suite struct RubricTests {
    @Test func curveInterpolatesAndClamps() {
        let c = Curve([(1, 10), (1.3, 5), (2.5, 0)])
        #expect(c(0.5) == 10)
        #expect(c(1) == 10)
        #expect(abs(c(1.15) - 7.5) < 1e-9)
        #expect(c(1.3) == 5)
        #expect(abs(c(1.9) - 2.5) < 1e-9)
        #expect(c(9) == 0)
    }

    @Test func builtInMatchesRubricFile() throws {
        let file = PrivateBoards.testsDirectory.deletingLastPathComponent()
            .appendingPathComponent("rubric").appendingPathComponent(Rubric.builtInFileName)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text == Rubric.builtInText, "run scripts/embed-rubric.sh rubric/\(Rubric.builtInFileName)")
        #expect(rubric.sha256 == SHA256.hex(text))
        #expect(rubric.version + ".json" == Rubric.builtInFileName)
        #expect(rubric.categories.map(\.weight).reduce(0, +) == 100)
    }

    @Test func everyMeasuredMetricIsInTheRubric() throws {
        // Scoring a board touches every metric of the implemented categories; a missing one throws.
        let a = pad("R1.1", net: "N", at: p(0, 0)), b = pad("R2.1", net: "N", at: p(10, 0))
        _ = try score(board(pads: [a, b], tracks: path("N", [p(0, 0), p(10, 0)])))
    }

    @Test func breakableCurveIsInTheRubric() {
        #expect(Rubric.builtInText.contains(detourCurve), "update detourCurve to the rubric's detour curve")
    }

    @Test(arguments: [
        ("{}", "version"),
        (#"{"version": "x", "power_mean_p": 0.5}"#, "negative"),
        (Rubric.builtInText.replacingOccurrences(of: detourCurve, with: "[[1, 10], [1, 5]]"), "increase"),
        (Rubric.builtInText.replacingOccurrences(of: detourCurve, with: "[[1, 12], [2, 5]]"), "0…10"),
        (Rubric.builtInText.replacingOccurrences(of: #""weight": 10,"#, with: #""weight": "ten","#), "weight"),
        ("not json", "JSON"),
    ])
    func invalidRubricsAreRejected(_ text: String, _ expected: String) {
        do {
            _ = try Rubric.load(text)
            Issue.record("accepted an invalid rubric")
        } catch {
            #expect(String(describing: error).contains(expected), "\(error)")
        }
    }
}

// MARK: - JSON reading

@Suite struct JSONParserTests {
    @Test func roundTrip() throws {
        let value = JSON.object([
            "a": .array([.int(1), .int(-2), .number(0.25, decimals: 3), .bool(true), .null]),
            "s": .string("tab\t \"q\" ü 😀 \\"),
            "o": .object(["x": .mm(1_234_567)]),
        ])
        let text = value.serialized()
        #expect(try JSON.parse(text).serialized() == text)
        #expect(try JSON.parse(#"{"u": "ü😀"}"#)["u"]?.string == "ü😀")
        #expect(try JSON.parse("[1e3, -0.5, 7]").array?.map { $0.double } == [1000, -0.5, 7])
    }

    @Test(arguments: ["", "{", "[1,]", #"{"a" 1}"#, "tru", "[1] 2", #""\x""#])
    func malformedInputThrows(_ text: String) {
        #expect(throws: JSONParseError.self) { try JSON.parse(text) }
    }
}

// MARK: - Modes

@Suite struct ModeTests {
    // N1 is routed; N2 is not.
    let pads = [pad("R1.1", net: "N1", at: p(0, 0)), pad("R2.1", net: "N1", at: p(10, 0)),
                pad("R1.2", net: "N2", at: p(0, 5)), pad("R2.2", net: "N2", at: p(10, 5))]
    var routedN1: [TrackSegment] { path("N1", [p(0, 0), p(10, 0)]) }
    var routedN2: [TrackSegment] { path("N2", [p(0, 5), p(10, 5)]) }

    @Test func completeBoardScoresTheSameInBothModes() throws {
        let b = board(pads: pads, tracks: routedN1 + routedN2)
        let strict = try score(b, .strict), partial = try score(b, .partial)
        #expect(strict.status == .scored && partial.status == .scored)
        #expect(strict.completion.complete && strict.completion.factor == 1)
        #expect(strict.board != nil && strict.board == partial.board && strict.board == strict.quality)
        #expect(!strict.findings.contains { $0.rule == "completion.unrouted" })
    }

    @Test func strictScoresAnUnfinishedBoardZero() throws {
        let s = try score(board(pads: pads, tracks: routedN1), .strict)
        #expect(s.status == .incomplete)
        #expect(s.board == 0)
        #expect((s.quality ?? 0) > 0, "quality is still measured")
        #expect(s.completion.connections == 2 && s.completion.unrouted == 1 && s.completion.fraction == 0.5)
        let f = try #require(s.findings.first { $0.rule == "completion.unrouted" })
        #expect(f.fingerprint == "completion.unrouted|N2|" && f.severity == .major && f.message.contains("scores 0"))
        #expect(s.gains.first?.item == "completion")
    }

    @Test func partialMultipliesQualityByTheCompletionFactor() throws {
        let s = try score(board(pads: pads, tracks: routedN1), .partial)
        #expect(s.status == .scored)
        let factor = rubric.completionFactor(0.5)
        #expect(abs(s.completion.factor - factor) < 1e-12 && factor > 0 && factor < 1)
        #expect(abs(s.board! - s.quality! * factor) < 1e-12)
        #expect(s.board(in: .strict) == 0)
        #expect(s.board(in: .partial) == s.board)
    }

    @Test func unroutedNetsLowerCoverageNotScores() throws {
        let s = try score(board(pads: pads, tracks: routedN1), .partial)
        let detour = try #require(metric(s, "routing_economy", "N2", "excess_vias"))
        #expect(detour.score == nil && detour.reason == "net not fully routed")
        let economy = try #require(s.categories.first { $0.id == "routing_economy" })
        #expect(economy.coverage < 1)
        #expect(s.coverage < (try score(board(pads: pads, tracks: routedN1 + routedN2))).coverage)
    }

    @Test func moreRoutingRanksHigherInPartialMode() throws {
        let six = (0..<6).flatMap { i in [pad("A\(i).1", net: "S\(i)", at: p(0, Double(i) * 3)), pad("B\(i).1", net: "S\(i)", at: p(10, Double(i) * 3))] }
        func routed(_ n: Int) -> [TrackSegment] { (0..<n).flatMap { i in path("S\(i)", [p(0, Double(i) * 3), p(10, Double(i) * 3)]) } }
        let scores = try [3, 4, 5, 6].map { try score(board(pads: six, tracks: routed($0)), .partial).board! }
        #expect(scores == scores.sorted() && Set(scores).count == scores.count, "\(scores)")
    }

    @Test func categoriesWithNothingToScoreDropOut() throws {
        let s = try score(board(pads: pads, tracks: routedN1 + routedN2))
        #expect(s.categories.allSatisfy { $0.status != .notAssessable })
        // Two signal nets give power integrity, signal integrity and thermal nothing to score.
        let empty = s.categories.filter { $0.status == .notApplicable }.map(\.id)
        #expect(empty == ["power_integrity", "signal_integrity", "thermal"])
        #expect(s.coverage == 1)
    }
}

// MARK: - Routing economy

@Suite struct RoutingEconomyTests {
    @Test func octilinearSpanningTree() {
        #expect(RoutingEconomy.octilinearMST([p(0, 0), p(10, 0), p(10, 10)]) == Double(nm(mm: 20)))
        let diagonal = RoutingEconomy.octilinearMST([p(0, 0), p(3, 4)])
        #expect(abs(diagonal - (4 + (2.0.squareRoot() - 1) * 3) * 1e6) < 1)
        #expect(RoutingEconomy.octilinearMST([p(1, 1)]) == 0)
    }

    let a = pad("R1.1", net: "N", at: p(0, 0)), b = pad("R2.1", net: "N", at: p(10, 0))

    @Test func detourRatio() throws {
        let straight = try score(board(pads: [a, b], tracks: path("N", [p(0, 0), p(10, 0)])))
        #expect(metric(straight, "routing_economy", "N", "detour")?.value == 1)
        #expect(metric(straight, "routing_economy", "N", "detour")?.score == 10)
        // Out 5 mm, across, back: 20 mm for a 10 mm estimate.
        let around = try score(board(pads: [a, b], tracks: path("N", [p(0, 0), p(0, 5), p(10, 5), p(10, 0)])))
        let d = try #require(metric(around, "routing_economy", "N", "detour"))
        #expect(d.value == 2 && abs(d.score! - rubric.category("routing_economy")!.metrics[0].curve(2)) < 1e-12)
        #expect(around.findings.contains { $0.fingerprint == "routing_economy.detour|N|" })
    }

    @Test func viasBeyondTheMinimum() throws {
        // Both pads on top; a dive to the bottom and back costs two routing vias.
        let tracks = path("N", [p(0, 0), p(3, 0)]) + path("N", [p(3, 0), p(7, 0)], layer: "B.Cu") + path("N", [p(7, 0), p(10, 0)])
        let s = try score(board(pads: [a, b], tracks: tracks, vias: [via("N", at: p(3, 0)), via("N", at: p(7, 0))]))
        #expect(s.viaClasses[.routing] == 2)
        let m = try #require(metric(s, "routing_economy", "N", "excess_vias"))
        #expect(m.value == 2 && m.reference == "2 routing vias, 0 required, 1 connections")
        // A pad on the bottom forces one layer change.
        let bottom = pad("R2.1", net: "N", at: p(10, 0), layer: "B.Cu")
        let one = try score(board(pads: [a, bottom], tracks: path("N", [p(0, 0), p(5, 0)]) + path("N", [p(5, 0), p(10, 0)], layer: "B.Cu"),
                                  vias: [via("N", at: p(5, 0))]))
        #expect(metric(one, "routing_economy", "N", "excess_vias")?.value == 0)
    }

    @Test func viaClasses() throws {
        let big = pad("U1.9", net: "GND", at: p(0, 0), w: 3, h: 3), small = pad("R1.1", net: "GND", at: p(20, 0))
        let pour = Zone(name: "Z", layer: "B.Cu", net: "GND", outline: square(5, -5, 30, 5).outer, fill: [square(5, -5, 30, 5)])
        let s = try score(board(pads: [big, small], tracks: path("GND", [p(20, 0), p(25, 0)]),
                                vias: [via("GND", at: p(0.5, 0.5)), via("GND", at: p(25, 0)), via("GND", at: p(40, 0))], zones: [pour]))
        #expect(s.viaClasses == [ViaClass.thermal: 1, .plane: 1, .routing: 1])
    }
}

// MARK: - Craft

@Suite struct CraftTests {
    let a = pad("R1.1", net: "N", at: p(0, 0)), b = pad("R2.1", net: "N", at: p(20, 0))

    func craft(_ tracks: [TrackSegment], pads: [Pad]? = nil, _ id: String) throws -> MetricScore? {
        metric(try score(board(pads: pads ?? [a, b], tracks: tracks)), "craft", "N", id)
    }

    @Test func cleanRouteScoresTen() throws {
        let s = try score(board(pads: [a, b], tracks: path("N", [p(0, 0), p(5, 0), p(7, 2), p(13, 2), p(15, 0), p(20, 0)])))
        let craft = try #require(s.categories.first { $0.id == "craft" }?.objects.first)
        #expect(craft.metrics.allSatisfy { $0.score == 10 }, "\(craft.metrics.map { ($0.id, $0.value) })")
    }

    @Test func acuteCornerIsCounted() throws {
        // (0,0) → (10,0) → back to (4,3) → (20,3): a 27° hairpin at each end of the back-stroke.
        let tracks = path("N", [p(0, 0), p(10, 0), p(4, 3), p(20, 3), p(20, 0)])
        #expect(try craft(tracks, "acute_angles")?.value == 2)
        // A 45° branch joining a straight run leaves a 45° wedge: an acid trap too.
        let branch = path("N", [p(0, 0), p(20, 0)]) + path("N", [p(10, 0), p(14, 4)])
        #expect(try craft(branch, "acute_angles")?.value == 1)
    }

    @Test func off45LengthShare() throws {
        // 4.47 mm at about 27°, then 16 mm and 2 mm on the axes: share = 4.47 / 22.47.
        let m = try #require(try craft(path("N", [p(0, 0), p(4, 2), p(20, 2), p(20, 0)]), "off_45"))
        #expect(abs(m.value - 20.0.squareRoot() / (20.0.squareRoot() + 18)) < 1e-6, "\(m.value)")
    }

    @Test func microJogButNotDeliberateShift() throws {
        // A 0.1 mm step on a 0.2 mm track: the runs overlap.
        let micro = path("N", [p(0, 0), p(8, 0), p(8.1, 0.1), p(20, 0.1), p(20, 0)])
        #expect(try craft(micro, "jogs")?.value == 1)
        // A 1 mm shift is deliberate.
        let shift = path("N", [p(0, 0), p(8, 0), p(9, 1), p(20, 1), p(20, 0)])
        #expect(try craft(shift, "jogs")?.value == 0)
    }

    @Test func padEntries() throws {
        let wide = [pad("R1.1", net: "N", at: p(0, 0), w: 1.6, h: 0.8), pad("R2.1", net: "N", at: p(20, 0))]
        // Straight out of the centre along the pad's axis.
        #expect(try craft(path("N", [p(0, 0), p(20, 0)]), pads: wide, "pad_entries")?.value == 0)
        // Parts with fewer than three pads may be left in any direction, diagonals included.
        let angled = try #require(try craft(path("N", [p(0, 0), p(2, 2), p(18, 2), p(20, 0)]), pads: wide, "pad_entries"))
        #expect(angled.value == 0 && angled.reference == "2 entries: 0 not out of a short end, 0 off-centre")
        // Off-centre counts on every pad: along the axis but along the pad's edge; the far pad is entered on its centre line.
        let level = [wide[0], pad("R2.1", net: "N", at: p(20, 0.35))]
        let edge = try #require(try craft(path("N", [p(0, 0.35), p(20, 0.35)]), pads: level, "pad_entries"))
        #expect(edge.reference == "2 entries: 0 not out of a short end, 1 off-centre")
    }

    @Test func padExitsOnARow() throws {
        // U1 is a row of three 0.6 × 1.5 mm pads along x; their long axis is y. One track leaves pin `pin` at
        // `degrees` off that axis and ends on a one-pad part, which may be entered from anywhere.
        func exit(pin: Int, degrees: Double) throws -> MetricScore {
            let start = p(Double(pin - 1) * 1.27, 0)
            let end = p(Double(pin - 1) * 1.27 + 10 * tan(degrees * .pi / 180), 10)
            let pads = (1...3).map { pad("U1.\($0)", net: $0 == pin ? "N" : nil, at: p(Double($0 - 1) * 1.27, 0), w: 0.6, h: 1.5) }
            return try #require(try craft(path("N", [start, end]), pads: pads + [pad("R2.1", net: "N", at: end)], "pad_entries"))
        }
        // The middle pad must be left out of a short end, within pad_exit_tolerance_deg (10°).
        #expect(try exit(pin: 2, degrees: 0).value == 0)
        #expect(try exit(pin: 2, degrees: 8).value == 0)
        #expect(try exit(pin: 2, degrees: 20).reference == "2 entries: 1 not out of a short end, 0 off-centre")
        #expect(try exit(pin: 2, degrees: 45).value == 0.5)
        // The first and last pads of the row may be left at any angle.
        #expect(try exit(pin: 1, degrees: 45).value == 0)
        #expect(try exit(pin: 3, degrees: -60).value == 0)
    }

    @Test func squarePadExits() throws {
        // A square pad in the middle of a three-pad row is left along either of its axes, not diagonally.
        let row = (1...3).map { pad("U3.\($0)", net: $0 == 2 ? "N" : nil, at: p(Double($0 - 1) * 2, 0)) }
        let down = path("N", [p(2, 0), p(2, 10), p(20, 10)])
        #expect(try craft(down, pads: row + [pad("R2.1", net: "N", at: p(20, 10))], "pad_entries")?.value == 0)
        let diagonal = path("N", [p(2, 0), p(7, 5), p(20, 5)])
        #expect(try craft(diagonal, pads: row + [pad("R2.1", net: "N", at: p(20, 5))], "pad_entries")?.value == 0.5)
    }

    @Test func danglingEnd() throws {
        let stub = path("N", [p(0, 0), p(20, 0)]) + path("N", [p(10, 0), p(10, 3)])
        #expect(try craft(stub, "dangling")?.value == 1)
        // Ending on a via is not dangling.
        let s = try score(board(pads: [a, b], tracks: stub, vias: [via("N", at: p(10, 3))]))
        #expect(metric(s, "craft", "N", "dangling")?.value == 0)
    }
}

// MARK: - Report and diff

@Suite struct ScoreReportTests {
    let pads = [pad("R1.1", net: "N1", at: p(0, 0)), pad("R2.1", net: "N1", at: p(10, 0)),
                pad("R1.2", net: "N2", at: p(0, 5)), pad("R2.2", net: "N2", at: p(10, 5))]

    func report(_ tracks: [TrackSegment], _ mode: ScoreMode) throws -> JSON {
        let b = board(pads: pads, tracks: tracks)
        let c = Connectivity.analyze(b)
        return ReportBuilder.report(board: b, connectivity: c, score: try Scorer.score(board: b, connectivity: c, rubric: rubric, mode: mode),
                                    rubric: rubric, run: nil)
    }

    @Test func reportCarriesModeAndBothScores() throws {
        let r = try report(path("N1", [p(0, 0), p(10, 0)]), .partial)
        #expect(r["score"]?["mode"]?.string == "partial")
        #expect(r["score"]?["by_mode"]?["strict"]?.double == 0)
        #expect((r["score"]?["by_mode"]?["partial"]?.double ?? 0) > 0)
        #expect(r["rubric"]?["version"]?.string == rubric.version)
        #expect(r["categories"]?.array?.count == 7)
        #expect(try JSON.parse(r.serialized()).serialized() == r.serialized())
        let summary = Summary.render(r)
        #expect(summary.contains("(partial)") && summary.contains("strict 0.00") && summary.contains("route the 1 missing"))
    }

    @Test func summaryLeadsWithTheScoreAndNamesTheProduct() throws {
        let lines = Summary.render(try report(path("N1", [p(0, 0), p(10, 0)]), .partial)).split(separator: "\n").map(String.init)
        #expect(lines[0].hasPrefix("Score     0.") && lines[0].contains("/ 10 (partial)"), "\(lines[0])")
        #expect(lines[1].contains("coverage") && lines[1].contains("rubric \(rubric.version)"))
        #expect(lines.contains { $0.hasPrefix("Hyphantria CopperBench \(CopperBench.version) · ") })
    }

    /// Each fix names its object, then on the same line the worst metric in words, its unit and its score out of 10.
    @Test func fixFirstSaysWhatWasMeasured() throws {
        let r = try report(path("N1", [p(0, 0), p(10, 0)]) + path("N2", [p(0, 5), p(0, 8), p(10, 8), p(10, 5)]), .partial)
        #expect(r["categories"]?.array?.first?["metrics"]?.array?.first?["name"]?.string != nil, "the report names each metric")
        let lines = Summary.render(r).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let start = try #require(lines.firstIndex { $0.hasPrefix("Fix first") })
        let fixes = lines[(start + 1)...].prefix { !$0.isEmpty }
        let details = fixes.filter { $0.contains(" · scores ") }
        #expect(!details.isEmpty && details.allSatisfy { $0.hasPrefix("  +") && $0.hasSuffix("/10") && !$0.contains("→") }, "\(fixes)")
        #expect(fixes.allSatisfy { $0.hasPrefix("  +") }, "one line per fix")
        #expect(Summary.measured(52.86, unit: "%") == "52.9%" && Summary.measured(1, unit: "×") == "1.00×")
        #expect(Summary.measured(31.44, unit: "mm") == "31.4 mm" && Summary.measured(0.12, unit: "fraction of length") == "12% of length")
        #expect(Summary.measured(2, unit: "ends") == "2 ends" && Summary.measured(1.734, unit: "ratio") == "1.73")
    }

    /// Colour only adds escape codes: stripped, the text is the plain text, so columns and tests agree either way.
    @Test func colourOnlyAddsEscapeCodes() throws {
        let before = try report(path("N1", [p(0, 0), p(10, 0)]), .partial)
        let after = try report(path("N1", [p(0, 0), p(10, 0)]) + path("N2", [p(0, 5), p(0, 8), p(10, 8), p(10, 5)]), .partial)
        let colour = Style(colour: true)
        for r in [before, after] {
            let plain = Summary.render(r), coloured = Summary.render(r, style: colour)
            #expect(!plain.contains("\u{1B}") && coloured.contains("\u{1B}["))
            #expect(Style.strip(coloured) == plain)
        }
        let plain = ReportDiff.render(before: before, after: after, beforeName: "a", afterName: "b")
        let coloured = ReportDiff.render(before: before, after: after, beforeName: "a", afterName: "b", style: colour)
        #expect(coloured != plain && Style.strip(coloured) == plain)
    }

    @Test func scoresAreColouredByBand() {
        let st = Style(colour: true)
        #expect(st.score("8.00", 8) == "\u{1B}[32m8.00\u{1B}[0m")
        #expect(st.score("7.99", 7.99).contains("[33m") && st.score("6.00", 6).contains("[33m"))
        #expect(st.score("5.99", 5.99).contains("[31m"))
        #expect(st.score("9.10", 9.1, bold: true).hasPrefix("\u{1B}[1;32m"))
        #expect(Style.plain.score("5.99", 5.99) == "5.99")
    }

    @Test func diffMatchesFindingsByFingerprint() throws {
        let before = try report(path("N1", [p(0, 0), p(10, 0)]), .strict)
        let after = try report(path("N1", [p(0, 0), p(10, 0)]) + path("N2", [p(0, 5), p(0, 8), p(10, 8), p(10, 5)]), .strict)
        let text = ReportDiff.render(before: before, after: after, beforeName: "a", afterName: "b")
        #expect(text.contains("1 new · 1 resolved"), "\(text)")
        #expect(text.contains("− major N2 needs 1 more connection"))
        #expect(text.contains("+ ") && text.contains("detour"))
        #expect(!text.contains("Warning"))
        var other = before
        if case .object(var fields) = other, case .object(var r) = fields["rubric"]! {
            r["sha256"] = .string("0"); fields["rubric"] = .object(r); other = .object(fields)
        }
        #expect(ReportDiff.render(before: other, after: after, beforeName: "a", afterName: "b").contains("Warning: the reports use different rubrics"))
    }
}

@Suite struct ExplainTests {
    let pads = [pad("R1.1", net: "N1", at: p(0, 0)), pad("R2.1", net: "N1", at: p(10, 0)),
                pad("R1.2", net: "N2", at: p(0, 5)), pad("R2.2", net: "N2", at: p(10, 5))]
    let straight = path("N1", [p(0, 0), p(10, 0)])
    let detour = path("N2", [p(0, 5), p(0, 8), p(10, 8), p(10, 5)])

    func report(_ tracks: [TrackSegment], _ mode: ScoreMode = .strict) throws -> JSON {
        let b = board(pads: pads, tracks: tracks)
        let c = Connectivity.analyze(b)
        return ReportBuilder.report(board: b, connectivity: c, score: try Scorer.score(board: b, connectivity: c, rubric: rubric, mode: mode),
                                    rubric: rubric, run: nil)
    }

    func lines(_ text: String) -> [String] { text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }

    /// The summary's category table: each category's weight, share, score, coverage, objects and what it costs the board.
    @Test func summaryTableShowsWhatEachCategoryCosts() throws {
        let r = try report(straight + detour)
        let text = lines(Summary.render(r))
        let header = try #require(text.first { $0.hasPrefix("  Category") })
        for column in ["weight", "share", "score", "coverage", "objects", "costs board"] { #expect(header.contains(column)) }
        let routing = try #require(text.first { $0.hasPrefix("  Routing economy") })
        let gain = try #require(r["categories"]?.array?.first { $0["id"]?.string == "routing_economy" }?["gain"]?.double)
        #expect(gain > 0 && routing.hasSuffix("+" + Summary.fixed(gain, 2)), "\(routing)")
        #expect(text.contains { $0.hasPrefix("  Thermal") && $0.contains("no objects on this board") })
        #expect(text.contains { $0.contains("costs board: the rise in the board score") && $0.contains("-e explains each category") })
    }

    /// A strict report of an unfinished board scores 0, so costs are shown on quality instead of as zeros.
    @Test func unfinishedStrictBoardShowsCostsOnQuality() throws {
        // N1 unrouted, N2 routed with a detour.
        let text = lines(Summary.render(try report(detour)))
        let header = try #require(text.first { $0.hasPrefix("  Category") })
        #expect(header.hasSuffix("costs quality"))
        #expect(text.contains { $0.hasPrefix("  Routing economy") && !$0.hasSuffix("+0.00") }, "\(text)")
    }

    /// With no names, every assessed category is explained, in rubric order.
    @Test func explainCoversEveryAssessedCategory() throws {
        let r = try report(straight + detour)
        let text = try ScoreExplain.render(r)
        let assessed = (r["categories"]?.array ?? []).filter { $0["status"]?.string == "assessed" }.compactMap { $0["name"]?.string }
        let heads = lines(text).filter { line in assessed.contains { line.hasPrefix($0 + "  ") } }.map { $0.components(separatedBy: "  ")[0] }
        #expect(heads == assessed && text.hasPrefix("\n"))
    }

    /// A category is found by id or name in any spelling; it lists its metrics, with what fixing each everywhere is
    /// worth, and its costliest objects.
    @Test func categoryShowsMetricsAndCostliestObjects() throws {
        let r = try report(straight + detour)
        let text = lines(try ScoreExplain.render(r, categories: ["routing economy"]))
        for spelling in ["routing_economy", "Routing-Economy", "ROUTING ECONOMY"] {
            let other = lines(try ScoreExplain.render(r, categories: [spelling]))
            #expect(other == text)
        }
        #expect(text.contains { $0.hasPrefix("Routing economy  ") && $0.contains("costs the board +") })
        // The recomputed scores match the report, so the metric gains are shown; fixing detour everywhere is worth
        // exactly what fixing N2, the one detouring net, is worth.
        let header = try #require(text.first { $0.contains("Metric") })
        #expect(header.contains("category") && header.contains("board"))
        let n2 = try #require(r["objects"]?.array?.first { $0["id"]?.string == "net:N2" && $0["category"]?.string == "routing_economy" })
        let gain = "+" + Summary.fixed(n2["gain"]?.double ?? 0, 2)
        let detourLine = try #require(text.first { $0.hasPrefix("  Detour ratio") })
        #expect(detourLine.contains(gain), "\(detourLine)")
        // Objects are named once, in the list of what they cost the board, not again in the metric table.
        #expect(!text.contains { $0.contains("Metric") && $0.contains("worst") })
        let boardGain = "+" + Summary.fixed(n2["board_gain"]?.double ?? 0, 2)
        let start = try #require(text.firstIndex { $0.hasPrefix("Objects costing the most") })
        let first = text[start + 1]
        #expect(first.hasPrefix("  " + boardGain.leftPadded(6) + "  net:N2  "), "N2 leads the costliest objects: \(first)")
        #expect(!text.contains { $0.contains("net:N1") }, "N1 costs nothing and is left out")
        let everything = try ScoreExplain.render(r, categories: ["routing economy"], all: true)
        #expect(everything.contains("net:N1"))
    }

    /// An object is found by id or plain name, in every category that scores it, with its metrics and findings.
    @Test func objectShowsMetricsAndFindingsInEachCategory() throws {
        let r = try report(straight + detour)
        let text = lines(try ScoreExplain.render(r, objects: ["N2"]))
        let byID = lines(try ScoreExplain.render(r, objects: ["net:N2"])), anyCase = lines(try ScoreExplain.render(r, objects: ["n2"]))
        #expect(byID == text && anyCase == text)
        #expect(text.contains { $0.hasPrefix("net:N2 in Routing economy  ") })
        #expect(text.contains { $0.hasPrefix("net:N2 in Craft  ") })
        #expect(text.contains { $0.hasPrefix("  Detour ratio") && $0.contains("1.60") })
        #expect(text.contains { $0.contains("Costs Routing economy +") && $0.contains("the board +") })
        #expect(text.contains("Findings") && text.contains { $0.contains("detour") && $0.contains("at (") })

        // A net with an unrouted connection shows it once, under its first category.
        let open = lines(try ScoreExplain.render(try report(straight), objects: ["N2"]))
        #expect(open.filter { $0 == "Completion" }.count == 1)
        #expect(open.contains { $0.contains("N2 needs 1 more connection") })
    }

    /// Hierarchical net names are listed without their sheet path, unless two nets would then share a name.
    @Test func sheetPathsAreLeftOutOfListedNames() throws {
        let objects = ["net:/Power/+5V", "net:/A/SDA", "net:/B/SDA", "pair:/Hs/D_N / /Hs/D_P", "net:Net-(U1-LX)"]
            .map { JSON.object(["id": .string($0)]) }
        #expect(ScoreExplain.shortNames(objects) == [
            "net:/Power/+5V": "net:+5V", "net:/A/SDA": "net:/A/SDA", "net:/B/SDA": "net:/B/SDA",
            "pair:/Hs/D_N / /Hs/D_P": "pair:D_N / D_P", "net:Net-(U1-LX)": "net:Net-(U1-LX)",
        ])
    }

    /// With every category explained, "Fix first" leaves out the objects the explanations list again.
    @Test func explainingEveryCategoryDropsObjectsFromFixFirst() throws {
        let r = try report(straight + detour)
        #expect(Summary.render(r).contains("Fix first"))
        #expect(!Summary.render(r, objectFixes: false).contains("Fix first"))
    }

    @Test func unknownNamesSayWhatThereIs() throws {
        let r = try report(straight + detour)
        do { _ = try ScoreExplain.render(r, categories: ["heat"]); Issue.record("no error") } catch let e as ScoreExplain.NotFound {
            #expect(String(describing: e).hasPrefix("no category named 'heat'. The categories are power_integrity, "))
        }
        do { _ = try ScoreExplain.render(r, objects: ["N"]); Issue.record("no error") } catch let e as ScoreExplain.NotFound {
            #expect(Array(e.close.prefix(2)) == ["net:N1", "net:N2"], "\(e.close)")
            #expect(String(describing: e).hasPrefix("no part or net named 'N'. Did you mean:"))
        }
        #expect(throws: ScoreExplain.NotFound.self) { try ScoreExplain.render(r, categories: ["routing_economy"], objects: ["U99"]) }
    }

    @Test func colourOnlyAddsEscapeCodes() throws {
        let r = try report(straight + detour)
        for (categories, objects) in [([], []), (["routing economy"], []), ([], ["N2"])] as [([String], [String])] {
            let plain = try ScoreExplain.render(r, categories: categories, objects: objects)
            let coloured = try ScoreExplain.render(r, categories: categories, objects: objects, style: Style(colour: true))
            #expect(!plain.contains("\u{1B}") && coloured.contains("\u{1B}[") && Style.strip(coloured) == plain)
        }
    }
}
