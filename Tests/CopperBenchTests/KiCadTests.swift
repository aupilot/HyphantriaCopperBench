import BoardModel
import Foundation
@testable import ImportKiCad
import Testing

private func p(_ x: Double, _ y: Double) -> Point { Point(nm(mm: x), nm(mm: y)) }

/// A small KiCad 9 board: R1 turned 90° on top, J1 through-hole on the bottom, +3V3 routed with a track, a via and a
/// bottom arc, GND joined through a via to a bottom pour whose saved fill has a hole (KiCad "fractures" it).
private let kicad9 = """
(kicad_pcb (version 20241229) (generator "pcbnew") (generator_version "9.0")
  (general (thickness 1.6))
  (layers (0 "F.Cu" signal) (2 "B.Cu" signal) (4 "In1.Cu" signal "GND plane") (25 "Edge.Cuts" user))
  (setup
    (stackup
      (layer "F.Cu" (type "copper") (thickness 0.035))
      (layer "dielectric 1" (type "prepreg") (thickness 0.2) (material "FR4") (epsilon_r 4.4))
      (layer "In1.Cu" (type "copper") (thickness 0.0175))
      (layer "dielectric 2" (type "core") (thickness 1.2) (material "FR4") (epsilon_r 4.6))
      (layer "B.Cu" (type "copper") (thickness 0.035))))
  (net 0 "")
  (net 1 "GND")
  (net 2 "/power/+3V3")
  (gr_rect (start 0 0) (end 30 20) (stroke (width 0.05) (type default)) (fill no) (layer "Edge.Cuts"))
  (footprint "Resistor_SMD:R_0603_1608Metric" (layer "F.Cu") (uuid "r1") (at 10 10 90)
    (property "Reference" "R1" (at 0 0 90) (layer "F.SilkS"))
    (property "Value" "10k" (at 0 0 90) (layer "F.Fab"))
    (property "MPN" "RC0603FR-0710KL" (at 0 0 90) (layer "F.Fab"))
    (sheetname "/power/")
    (pad "1" smd roundrect (at -0.8 0 90) (size 0.8 0.9) (layers "F.Cu" "F.Mask" "F.Paste") (roundrect_rratio 0.25)
      (net 2 "/power/+3V3") (pintype "passive"))
    (pad "2" smd rect (at 0.8 0 90) (size 0.8 0.9) (layers "F.Cu" "F.Mask" "F.Paste") (net 1 "GND") (pintype "passive")))
  (footprint "Connector_PinHeader_2.54mm:PinHeader_1x02" (layer "B.Cu") (at 20 10 180)
    (property "Reference" "J1" (at 0 0 180) (layer "B.SilkS"))
    (property "Value" "Conn_01x02" (at 0 0 180) (layer "B.Fab"))
    (pad "1" thru_hole circle (at 0 0 180) (size 1.7 1.7) (drill 1) (layers "*.Cu" "*.Mask") (net 2 "/power/+3V3")
      (pinfunction "Pin_1") (pintype "passive"))
    (pad "2" thru_hole oval (at 0 2.54 180) (size 1.7 1.7) (drill 1) (layers "*.Cu" "*.Mask") (net 1 "GND")
      (pinfunction "Pin_2") (pintype "passive")))
  (footprint "Symbol:Logo" (layer "F.Cu") (at 5 5)
    (property "Reference" "G1" (at 0 0) (layer "F.SilkS"))
    (fp_poly (pts (xy 0 0) (xy 1 0) (xy 1 1)) (layer "F.SilkS")))
  (segment (start 10 10.8) (end 15 10.8) (width 0.25) (layer "F.Cu") (net 2))
  (segment (start 15 10.8) (end 15 10) (width 0.25) (layer "F.Cu") (net 2))
  (via (at 15 10) (size 0.6) (drill 0.3) (layers "F.Cu" "B.Cu") (net 2))
  (arc (start 15 10) (mid 17.5 12.5) (end 20 10) (width 0.25) (layer "B.Cu") (net 2))
  (segment (start 10 9.2) (end 10 7) (width 0.25) (layer "F.Cu") (net 1))
  (via (at 10 7) (size 0.6) (drill 0.3) (layers "F.Cu" "B.Cu") (net 1))
  (zone (net 1) (net_name "GND") (layer "B.Cu") (name "GND pour") (min_thickness 0.25) (filled_areas_thickness no)
    (polygon (pts (xy 8 4) (xy 22 4) (xy 22 8.5) (xy 8 8.5)))
    (filled_polygon (layer "B.Cu")
      (pts (xy 8 4) (xy 13 5) (xy 13 6) (xy 14 6) (xy 14 5) (xy 13 5) (xy 8 4) (xy 22 4) (xy 22 8.5) (xy 8 8.5))))
  (zone (net 0) (net_name "") (layer "F.Cu") (keepout (tracks not_allowed))
    (polygon (pts (xy 25 15) (xy 28 15) (xy 28 18)))))
"""

private let project = """
{"board": {"design_settings": {"rules": {"min_clearance": 0.1, "min_track_width": 0.15, "min_via_annular_width": 0.1,
  "min_hole_to_hole": 0.25, "min_copper_edge_clearance": 0.01, "min_through_hole_diameter": 0.3, "min_hole_clearance": 0.2}}},
 "net_settings": {"classes": [{"name": "Default", "clearance": 0.2, "track_width": 0.25},
                              {"name": "Power", "clearance": 0.3, "track_width": 0.5}],
                  "netclass_patterns": [{"netclass": "Power", "pattern": "/power/*"}]}}
"""

private func read(_ text: String, project: String? = nil) throws -> Board {
    try KiCadImporter.board(pcb: Data(text.utf8), named: "test.kicad_pcb", project: project.map { (Data($0.utf8), "test.kicad_pro") })
}

private func box(_ points: [Point]) -> (min: Point, max: Point) {
    (Point(points.map(\.x).min()!, points.map(\.y).min()!), Point(points.map(\.x).max()!, points.map(\.y).max()!))
}

@Suite struct KiCadTests {
    @Test func parsesSExpressions() throws {
        let e = try SExprParser.parse(Data(#"(a "b c" (d 1.5 -2) e "q\"x")"#.utf8))
        #expect(e.head == "a")
        #expect(e.string(1) == "b c" && e.isQuoted(1))
        #expect(e["d"]?.double(1) == 1.5 && e["d"]?.double(2) == -2)
        #expect(e.flag("e"))
        #expect(e.string(4) == "q\"x")
        #expect(throws: SExprError.self) { try SExprParser.parse(Data("(a (b)".utf8)) }
    }

    @Test func readsLayersPartsAndPads() throws {
        let b = try read(kicad9, project: project)
        #expect(b.source.format == "kicad" && b.source.formatVersion == "9.0, file 20241229" && b.source.name == "test")
        #expect(b.copperLayers == ["F.Cu", "In1.Cu", "B.Cu"])
        #expect(b.components.map(\.refdes) == ["R1", "J1"], "the padless logo is not a part")
        #expect(b.source.notes.contains { $0.hasPrefix("1 footprint without pads") })

        let r1 = try #require(b.components.first { $0.refdes == "R1" })
        #expect(r1.side == .top && r1.position == p(10, 10) && r1.rotation == 90)
        #expect(r1.value == "10k" && r1.mpn == "RC0603FR-0710KL" && r1.sheet == "/power" && r1.footprint == "Resistor_SMD:R_0603_1608Metric")
        #expect(b.components.first { $0.refdes == "J1" }?.side == .bottom)

        // Footprint at 90° (counter-clockwise on screen, y down): local (0.8, 0) lands at (0, -0.8).
        let pads = Dictionary(uniqueKeysWithValues: b.pads.map { ($0.name, $0) })
        #expect(pads["R1.1"]?.position == p(10, 10.8) && pads["R1.2"]?.position == p(10, 9.2))
        #expect(pads["R1.1"]?.net == "/power/+3V3" && pads["R1.2"]?.net == "GND" && pads["R1.1"]?.pinType == .passive)
        let r12 = try #require(pads["R1.2"]?.shapes.first)
        #expect(r12.layers == ["F.Cu"])
        let corners = box(r12.shape.core)
        #expect(corners.min == p(9.55, 8.8) && corners.max == p(10.45, 9.6), "0.8 × 0.9 rect turned 90°")
        let round = try #require(pads["R1.1"]?.shapes.first?.shape)
        #expect(round.radius == nm(mm: 0.2) && round.core.count == 4, "roundrect: inset rectangle grown by 0.25 × 0.8")

        // J1 on the bottom at 180°: its pad 2 (local y 2.54) lands above pad 1.
        let j2 = try #require(pads["J1.2"])
        #expect(j2.position == p(20, 7.46) && j2.kind == .throughHole && j2.joinsLayers && j2.drill == nm(mm: 1))
        #expect(j2.shapes.first?.layers == ["F.Cu", "In1.Cu", "B.Cu"] && j2.pin == "Pin_2")
    }

    @Test func padWithoutAngleIsUnturnedOnTheBoard() throws {
        // D1 turned -90°, its pad written with no angle: the pad's board angle is 0, so the 0.8 × 1.15 rect stays
        // upright (a pad turned with its footprint is written with the footprint's angle, as R1's are above).
        let board = """
        (kicad_pcb (version 20260206) (generator "pcbnew") (generator_version "10.0")
          (layers (0 "F.Cu" signal) (2 "B.Cu" signal) (25 "Edge.Cuts" user))
          (net 0 "")
          (footprint "Diode_SMD:SOD-123" (layer "F.Cu") (at 10 10 -90)
            (property "Reference" "D1" (at 0 0 -90) (layer "F.SilkS"))
            (pad "1" smd rect (at -1.75 0) (size 0.8 1.15) (layers "F.Cu" "F.Mask" "F.Paste") (net "A"))))
        """
        let pad = try #require(try read(board).pads.first { $0.name == "D1.1" })
        #expect(pad.position == p(10, 8.25))
        let corners = box(try #require(pad.shapes.first).shape.core)
        #expect(corners.min == p(9.6, 7.675) && corners.max == p(10.4, 8.825))
    }

    @Test func readsCopper() throws {
        let b = try read(kicad9, project: project)
        let arc = b.tracks.filter(\.arc)
        #expect(b.tracks.filter { !$0.arc }.count == 3)
        #expect(arc.count >= 8 && Set(arc.map(\.track)).count == 1 && arc.allSatisfy { $0.layer == "B.Cu" && $0.net == "/power/+3V3" })
        #expect(arc.first?.start == p(15, 10) && arc.last?.end == p(20, 10))
        #expect(b.vias.map(\.name) == ["V1", "V2"] && b.vias.allSatisfy { $0.layers == b.copperLayers && $0.tentedTop })

        #expect(b.zones.count == 1, "the keepout is not copper")
        let zone = try #require(b.zones.first)
        #expect(zone.name == "GND pour" && zone.layer == "B.Cu" && zone.net == "GND")
        #expect(zone.fill.count == 1 && zone.fill[0].outer.count == 4 && zone.fill[0].holes.count == 1 && zone.fill[0].holes[0].count == 4,
                "the fractured fill splits into its outline and its hole")

        let outline = try #require(b.outline)
        #expect(box(outline.outer).min == p(0, 0) && box(outline.outer).max == p(30, 20))

        let connectivity = Connectivity.analyze(b)
        #expect(connectivity.unroutedConnections == 0, "the +3V3 track, via and arc and the GND via and pour join every pad")
        var cut = b
        cut.vias.removeAll { $0.net == "GND" }
        #expect(Connectivity.analyze(cut).unroutedConnections == 1)
    }

    @Test func readsStackupAndRules() throws {
        let b = try read(kicad9, project: project)
        let stack = try #require(b.stackup)
        #expect(stack.totalThickness == nm(mm: 1.6) && stack.copperThickness["F.Cu"] == nm(mm: 0.035) && stack.copperThickness["In1.Cu"] == nm(mm: 0.0175))
        #expect(stack.dielectrics.map(\.thickness) == [nm(mm: 0.2), nm(mm: 1.2)] && stack.dielectrics.first?.dielectricConstant == 4.4)

        let r = b.rules
        #expect(r.declared)
        #expect(r.clearance.minimum == nm(mm: 0.2), "the Default class clearance, above the board minimum")
        #expect(r.trackWidth.minimum == nm(mm: 0.15) && r.trackWidth.preferred == nm(mm: 0.25))
        #expect(r.minAnnularRing == nm(mm: 0.1) && r.minHoleToHole == nm(mm: 0.25) && r.minDrill == nm(mm: 0.3) && r.minHoleToCopper == nm(mm: 0.2))
        #expect(r.minCopperToEdge == nil, "KiCad's 0.01 mm placeholder is not a fabrication limit")
        #expect(r.netClasses.map(\.name) == ["Default", "Power"] && r.netClasses[1].clearance.minimum == nm(mm: 0.3))
        let classes = Dictionary(uniqueKeysWithValues: b.nets.map { ($0.name, $0.netClass) })
        #expect(classes["/power/+3V3"] == "Power" && classes["GND"] == "Default")
        #expect(b.source.files.map(\.path) == ["test.kicad_pcb", "test.kicad_pro"])

        let bare = try read(kicad9)
        #expect(!bare.rules.declared && bare.source.notes.contains { $0.hasPrefix("No design rules") })
    }

    /// KiCad 10 names nets in place of numbers.
    @Test func readsNetNames() throws {
        let text = kicad9.replacingOccurrences(of: "(net 2)", with: "(net \"/power/+3V3\")").replacingOccurrences(of: "(net 1)", with: "(net \"GND\")")
            .replacingOccurrences(of: "(net 0 \"\")\n  (net 1 \"GND\")\n  (net 2 \"/power/+3V3\")\n", with: "")
            .replacingOccurrences(of: "(net 2 \"/power/+3V3\")", with: "(net \"/power/+3V3\")").replacingOccurrences(of: "(net 1 \"GND\")", with: "(net \"GND\")")
        #expect(!text.contains("(net 1") && !text.contains("(net 2"))
        let b = try read(text)
        #expect(b.nets.map(\.name) == ["/power/+3V3", "GND"])
        #expect(Connectivity.analyze(b).unroutedConnections == 0)
    }

    /// KiCad 5: `module`, `fp_text`, numbered nets, net classes and limits in the board, arcs as centre and angle,
    /// and fills saved as the centre line of a min_thickness stroke.
    @Test func readsKiCad5() throws {
        let text = """
        (kicad_pcb (version 20171130) (host pcbnew "(5.1.7)-1")
          (general (thickness 1.6))
          (layers (0 F.Cu signal) (31 B.Cu signal) (44 Edge.Cuts user))
          (setup (trace_min 0.2) (via_min_drill 0.3) (pcbplotparams (viasonmask false)))
          (net 0 "")
          (net 1 GND)
          (net_class Default "This is the default net class." (clearance 0.15) (trace_width 0.25) (add_net GND))
          (gr_line (start 0 0) (end 10 0) (layer Edge.Cuts) (width 0.05))
          (gr_line (start 10 0) (end 10 8) (layer Edge.Cuts) (width 0.05))
          (gr_arc (start 8 8) (end 10 8) (angle 90) (layer Edge.Cuts) (width 0.05))
          (gr_line (start 8 10) (end 0 10) (layer Edge.Cuts) (width 0.05))
          (gr_line (start 0 10) (end 0 0) (layer Edge.Cuts) (width 0.05))
          (module Resistor_SMD:R_0603 (layer F.Cu) (tedit 0) (tstamp 1) (at 2 2)
            (fp_text reference R1 (at 0 0) (layer F.SilkS))
            (fp_text value 1k (at 0 0) (layer F.Fab))
            (pad 1 smd rect (at -0.8 0) (size 0.8 0.9) (layers F.Cu F.Paste F.Mask) (net 1 GND))
            (pad 2 smd rect (at 0.8 0) (size 0.8 0.9) (layers F.Cu F.Paste F.Mask) (net 1 GND)))
          (zone (net 1) (net_name GND) (layer F.Cu) (tstamp 0) (hatch edge 0.508) (min_thickness 0.254)
            (polygon (pts (xy 0 0) (xy 5 0) (xy 5 5) (xy 0 5)))
            (filled_polygon (pts (xy 1 1.5) (xy 3 1.5) (xy 3 2.5) (xy 1 2.5))))
        )
        """
        let b = try read(text)
        #expect(b.source.formatVersion == "5.1.7, file 20171130")
        #expect(b.components.map(\.refdes) == ["R1"] && b.components[0].value == "1k")
        #expect(b.pads.map(\.net) == ["GND", "GND"])
        let outline = try #require(b.outline, "the arc closes the outline only if it turns clockwise on screen")
        #expect(box(outline.outer).max == p(10, 10))
        let fill = try #require(b.zones.first?.fill.first)
        #expect(box(fill.outer).min == p(0.873, 1.373) && box(fill.outer).max == p(3.127, 2.627), "grown by half of min_thickness")
        #expect(b.rules.declared && b.rules.clearance.minimum == nm(mm: 0.15) && b.rules.trackWidth.minimum == nm(mm: 0.2)
                && b.rules.trackWidth.preferred == nm(mm: 0.25) && b.rules.minDrill == nm(mm: 0.3))
        #expect(b.nets.first?.netClass == "Default")
        #expect(Connectivity.analyze(b).unroutedConnections == 0, "the fill joins both pads")
    }

    @Test func unfracturesFills() {
        // A square with two holes, each joined to the outline by a cut that runs there and back.
        let ring = [p(0, 0), p(2, 2), p(2, 3), p(3, 3), p(3, 2), p(2, 2), p(0, 0), p(10, 0), p(6, 6), p(6, 7), p(7, 7), p(7, 6), p(6, 6),
                    p(10, 0), p(10, 10), p(0, 10)]
        let regions = KiCadGeometry.unfracture(ring)
        #expect(regions.count == 1 && regions[0].outer.count == 4 && regions[0].holes.count == 2)
        #expect(KiCadGeometry.unfracture([p(0, 0), p(1, 0), p(1, 1)]).count == 1)
    }

    @Test func matchesNetClassPatterns() {
        #expect(KiCadBoardBuilder.matches("/power/*", "/power/+3V3"))
        #expect(KiCadBoardBuilder.matches("USB?_D*", "USB1_D+"))
        #expect(!KiCadBoardBuilder.matches("GND", "AGND"))
        #expect(KiCadBoardBuilder.matches("*GND", "AGND"))
    }

    @Test func locatesBoards() throws {
        // Inside the package's own build folder, which nothing else reads.
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/test-scratch/kicad-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pcb = folder.appendingPathComponent("demo.kicad_pcb"), pro = folder.appendingPathComponent("demo.kicad_pro")
        try Data(kicad9.utf8).write(to: pcb)
        #expect(KiCadImporter.locate(folder)?.pcb.lastPathComponent == "demo.kicad_pcb")
        #expect(KiCadImporter.locate(folder)?.project == nil)
        try Data(project.utf8).write(to: pro)
        try Data(kicad9.utf8).write(to: folder.appendingPathComponent("demo-unrouted.kicad_pcb"))
        #expect(KiCadImporter.locate(folder)?.pcb.lastPathComponent == "demo.kicad_pcb", "the project names the board among several")
        #expect(KiCadImporter.locate(pro)?.pcb.lastPathComponent == "demo.kicad_pcb")
        #expect(KiCadImporter.canImport(pcb) && KiCadImporter.canImport(folder))
        #expect(!KiCadImporter.canImport(folder.appendingPathComponent("missing.kicad_pcb")))
    }
}
