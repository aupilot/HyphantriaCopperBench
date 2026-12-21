import Assess
import BoardModel
import Foundation
@testable import ImportAltium
import Testing

// MARK: A small .PcbDoc written in memory

/// Writes a compound file of `storage/Data` streams, as Altium lays out a .PcbDoc: 512-byte sectors, one FAT sector,
/// no mini stream (the cutoff is 0, so every stream lives in ordinary sectors).
private func compoundFile(_ streams: [(storage: String, data: [UInt8])]) -> Data {
    func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
    func padded(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: (512 - bytes.count % 512) % 512) }
    let endOfChain: UInt32 = 0xFFFF_FFFE, free: UInt32 = 0xFFFF_FFFF

    // Directory: the root, then a storage and its Data stream per entry; storages are chained as right siblings.
    func entry(_ name: String, type: UInt8, right: UInt32 = free, child: UInt32 = free, start: UInt32 = endOfChain, size: Int = 0) -> [UInt8] {
        var e = [UInt8](repeating: 0, count: 128)
        let units = Array(name.utf16) + [0]
        for (i, u) in units.enumerated() { e[2 * i] = UInt8(u & 0xFF); e[2 * i + 1] = UInt8(u >> 8) }
        e[64] = UInt8(units.count * 2); e[66] = type; e[67] = 1
        e.replaceSubrange(68..<72, with: le32(free)); e.replaceSubrange(72..<76, with: le32(right)); e.replaceSubrange(76..<80, with: le32(child))
        e.replaceSubrange(116..<120, with: le32(start)); e.replaceSubrange(120..<124, with: le32(UInt32(size)))
        return e
    }
    let directorySectors = (128 * (1 + 2 * streams.count) + 511) / 512
    var next = UInt32(1 + directorySectors)
    var fat: [UInt32] = [0xFFFF_FFFD] + (0..<directorySectors).map { $0 == directorySectors - 1 ? endOfChain : UInt32($0 + 2) }
    var directory = entry("Root Entry", type: 5, child: streams.isEmpty ? free : 1)
    var body: [UInt8] = []
    for (i, s) in streams.enumerated() {
        let sectors = (s.data.count + 511) / 512
        let start = sectors == 0 ? endOfChain : next
        for k in 0..<sectors { fat.append(k == sectors - 1 ? endOfChain : next + UInt32(k) + 1) }
        next += UInt32(sectors)
        let storage = UInt32(1 + 2 * i)
        directory += entry(s.storage, type: 1, right: i + 1 < streams.count ? storage + 2 : free, child: storage + 1)
        directory += entry("Data", type: 2, start: start, size: s.data.count)
        body += padded(s.data)
    }
    precondition(fat.count <= 128, "the test writer keeps to one FAT sector")
    var header = [UInt8](repeating: 0, count: 512)
    header.replaceSubrange(0..<8, with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
    header[24] = 0x3E; header[26] = 3; header[28] = 0xFE; header[29] = 0xFF; header[30] = 9; header[32] = 6
    header.replaceSubrange(44..<48, with: le32(1))
    header.replaceSubrange(48..<52, with: le32(1))
    header.replaceSubrange(56..<60, with: le32(0))
    header.replaceSubrange(60..<64, with: le32(endOfChain))
    header.replaceSubrange(68..<72, with: le32(endOfChain))
    for k in 0..<109 { header.replaceSubrange(76 + 4 * k ..< 80 + 4 * k, with: le32(k == 0 ? 0 : free)) }
    let fatSector = fat.flatMap(le32) + [UInt8](repeating: 0xFF, count: 512 - 4 * fat.count)
    return Data(header + fatSector + padded(directory) + body)
}

/// Property records: a length and `|KEY=VALUE|…` per record, with Rules6's two-byte kind first.
private func properties(_ records: [[(String, String)]], kind: Bool = false) -> [UInt8] {
    records.flatMap { fields -> [UInt8] in
        let text = Array(("|" + fields.map { "\($0.0)=\($0.1)" }.joined(separator: "|") + "|").utf8) + [0]
        return (kind ? [0, 0] : []) + withUnsafeBytes(of: UInt32(text.count).littleEndian, Array.init) + text
    }
}

/// One binary primitive: a type byte and length-prefixed subrecords.
private func primitive(_ type: UInt8, _ parts: [[UInt8]]) -> [UInt8] {
    [type] + parts.flatMap { withUnsafeBytes(of: UInt32($0.count).littleEndian, Array.init) + $0 }
}

/// A primitive's fixed fields, written at their byte offsets.
private struct Fields {
    var bytes: [UInt8]
    init(_ count: Int, layer: UInt8, net: Int? = nil, polygon: Int? = nil, component: Int? = nil, flags: UInt16 = 0) {
        bytes = [UInt8](repeating: 0, count: count)
        bytes[0] = layer
        u16(1, flags)
        u16(3, net.map(UInt16.init) ?? 0xFFFF); u16(5, polygon.map(UInt16.init) ?? 0xFFFF); u16(7, component.map(UInt16.init) ?? 0xFFFF)
    }
    mutating func u16(_ o: Int, _ v: UInt16) { bytes[o] = UInt8(v & 0xFF); bytes[o + 1] = UInt8(v >> 8) }
    mutating func u32(_ o: Int, _ v: UInt32) { for i in 0..<4 { bytes[o + i] = UInt8(truncatingIfNeeded: v >> (8 * i)) } }
    mutating func mil(_ o: Int, _ v: Double) { u32(o, UInt32(bitPattern: Int32((v * 10_000).rounded()))) }
    mutating func point(_ o: Int, _ x: Double, _ y: Double) { mil(o, x); mil(o + 4, y) }
    mutating func f64(_ o: Int, _ v: Double) { for i in 0..<8 { bytes[o + i] = UInt8(truncatingIfNeeded: v.bitPattern >> (8 * i)) } }
}

private func pascal(_ s: String) -> [UInt8] { [UInt8(s.utf8.count)] + Array(s.utf8) }

private func track(layer: UInt8, net: Int, _ a: (Double, Double), _ b: (Double, Double), width: Double) -> [UInt8] {
    var f = Fields(45, layer: layer, net: net)
    f.point(13, a.0, a.1); f.point(21, b.0, b.1); f.mil(29, width)
    return primitive(4, [f.bytes])
}

/// A pad: round (1) or rectangular (2), `hole` 0 for surface mount, layer 74 for multi-layer.
private func pad(_ name: String, layer: UInt8, net: Int?, component: Int?, at x: Double, _ y: Double, size: (Double, Double),
                 shape: UInt8, hole: Double = 0, plated: Bool = true) -> [UInt8] {
    var f = Fields(120, layer: layer, net: net, component: component)
    f.point(13, x, y)
    for o in [21, 29, 37] { f.point(o, size.0, size.1) }
    f.mil(45, hole)
    f.bytes[49] = shape; f.bytes[50] = shape; f.bytes[51] = shape
    f.bytes[60] = plated ? 1 : 0
    return primitive(2, [pascal(name), [], [], [], f.bytes, []])
}

private func designator(_ text: String, component: Int) -> [UInt8] {
    var f = Fields(60, layer: 33, component: component)
    f.bytes[41] = 1
    return primitive(5, [f.bytes, pascal(text)])
}

private func rectangle(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [(String, String)] {
    [(x0, y0), (x1, y0), (x1, y1), (x0, y1)].enumerated().flatMap { i, p in
        [("KIND\(i)", "0"), ("VX\(i)", "\(p.0)mil"), ("VY\(i)", "\(p.1)mil")]
    }
}

/// A polygonal region: common fields, hole count at 14, properties at 18, then the outline as double points in
/// Altium units.
private func region(layer: UInt8, net: Int?, polygon: Int?, _ outline: [(Double, Double)], properties: String) -> [UInt8] {
    var f = Fields(22, layer: layer, net: net, polygon: polygon)
    let text = Array(properties.utf8)
    f.u32(18, UInt32(text.count))
    var bytes = f.bytes + text + withUnsafeBytes(of: UInt32(outline.count).littleEndian, Array.init)
    for p in outline {
        for v in [p.0 * 10_000, p.1 * 10_000] { bytes += withUnsafeBytes(of: v.bitPattern.littleEndian, Array.init) }
    }
    return primitive(11, [bytes])
}

/// Three copper layers (top, a GND plane, bottom) on a 1000 × 800 mil board. R1 (0603, 10 kΩ) feeds J1 (two
/// through-hole pins) on +3V3; R1.2 reaches the GND plane through a via, and J1.2 joins the plane through its barrel.
/// A bottom GND pour, an unplated mounting hole and board-wide, net-class and component-scoped rules complete it.
private func demoBoard(v9: Bool = true) -> Data {
    var board: [(String, String)] = rectangle(0, 0, 1000, 800)
    if v9 {
        board += [
            ("V9_STACK_LAYER0_NAME", "Top Layer"), ("V9_STACK_LAYER0_LAYERID", "\(0x0100_0001)"), ("V9_STACK_LAYER0_COPTHICK", "1.4mil"),
            ("V9_STACK_LAYER1_NAME", "Dielectric 1"), ("V9_STACK_LAYER1_DIELHEIGHT", "8mil"), ("V9_STACK_LAYER1_DIELTYPE", "2"),
            ("V9_STACK_LAYER1_DIELCONST", "4.2"), ("V9_STACK_LAYER1_DIELMATERIAL", "FR-4"),
            ("V9_STACK_LAYER2_NAME", "GND"), ("V9_STACK_LAYER2_LAYERID", "\(0x0101_0001)"), ("V9_STACK_LAYER2_COPTHICK", "0.7mil"),
            ("V9_STACK_LAYER2_NETNAME", "GND"), ("V9_STACK_LAYER2_PULLBACKDISTANCE", "20mil"),
            ("V9_STACK_LAYER3_NAME", "Dielectric 2"), ("V9_STACK_LAYER3_DIELHEIGHT", "40mil"), ("V9_STACK_LAYER3_DIELTYPE", "1"),
            ("V9_STACK_LAYER4_NAME", "Bottom Layer"), ("V9_STACK_LAYER4_LAYERID", "\(0x0100_FFFF)"), ("V9_STACK_LAYER4_COPTHICK", "1.4mil"),
        ]
    } else {
        // Before AD 19: LAYERnNEXT links the stack from the top layer through plane 1 (39) to the bottom layer (32).
        board += [
            ("LAYER1NAME", "Top Layer"), ("LAYER1NEXT", "39"), ("LAYER1COPTHICK", "1.4mil"), ("LAYER1DIELHEIGHT", "8mil"),
            ("LAYER39NAME", "GND"), ("LAYER39NEXT", "32"), ("PLANE1NETNAME", "GND"), ("LAYER39PULLBACKDISTANCE", "20mil"),
            ("LAYER39DIELHEIGHT", "40mil"), ("LAYER32NAME", "Bottom Layer"), ("LAYER32NEXT", "0"),
        ]
    }
    let nets = properties([[("NAME", "GND")], [("NAME", "+3V3")]])
    let components = properties([
        [("X", "300mil"), ("Y", "400mil"), ("LAYER", "TOP"), ("PATTERN", "0603"), ("SOURCEDESIGNATOR", "R1"),
         ("SOURCEDESCRIPTION", "RES SMD 10K OHM 1% 1/10W 0603"), ("SOURCELIBREFERENCE", "RC0603FR-0710KL"), ("UNIQUEID", "AAAA")],
        [("X", "700mil"), ("Y", "450mil"), ("LAYER", "TOP"), ("PATTERN", "HDR1X2"), ("SOURCEDESIGNATOR", "J1"), ("UNIQUEID", "BBBB")],
        [("X", "500mil"), ("Y", "100mil"), ("LAYER", "TOP"), ("PATTERN", "LOGO")],
    ])
    let classes = properties([[("KIND", "0"), ("NAME", "Power"), ("M0", "+3V3")], [("KIND", "0"), ("NAME", "All Nets"), ("SUPERCLASS", "TRUE"), ("M0", "GND")]])
    let rules = properties([
        [("RULEKIND", "Clearance"), ("NAME", "Clearance"), ("ENABLED", "TRUE"), ("PRIORITY", "2"), ("SCOPE1EXPRESSION", "All"), ("SCOPE2EXPRESSION", "All"), ("GAP", "8mil")],
        [("RULEKIND", "Clearance"), ("NAME", "Tight"), ("ENABLED", "TRUE"), ("PRIORITY", "1"), ("SCOPE1EXPRESSION", "InComponent('R1')"), ("SCOPE2EXPRESSION", "All"), ("GAP", "6mil")],
        [("RULEKIND", "Width"), ("NAME", "Width"), ("ENABLED", "TRUE"), ("PRIORITY", "2"), ("SCOPE1EXPRESSION", "All"), ("MINLIMIT", "6mil"), ("PREFEREDWIDTH", "10mil")],
        [("RULEKIND", "Width"), ("NAME", "Power"), ("ENABLED", "TRUE"), ("PRIORITY", "1"), ("SCOPE1EXPRESSION", "InNetClass('Power')"), ("MINLIMIT", "20mil"), ("PREFEREDWIDTH", "30mil")],
        [("RULEKIND", "PlaneClearance"), ("NAME", "PlaneClearance"), ("ENABLED", "TRUE"), ("PRIORITY", "1"), ("SCOPE1EXPRESSION", "All"), ("CLEARANCE", "20mil")],
        [("RULEKIND", "HoleSize"), ("NAME", "Disabled"), ("ENABLED", "FALSE"), ("PRIORITY", "1"), ("SCOPE1EXPRESSION", "All"), ("MINLIMIT", "50mil")],
    ], kind: true)
    let polygons = properties([[("LAYER", "BOTTOM"), ("NET", "0"), ("POLYGONTYPE", "Polygon"), ("NAME", "71,78,68")] + rectangle(100, 550, 300, 750)])

    let pads = pad("1", layer: 1, net: 1, component: 0, at: 270, 400, size: (30, 40), shape: 2)
        + pad("2", layer: 1, net: 0, component: 0, at: 330, 400, size: (30, 40), shape: 2)
        + pad("1", layer: 74, net: 1, component: 1, at: 700, 400, size: (60, 60), shape: 2, hole: 40)
        + pad("2", layer: 74, net: 0, component: 1, at: 700, 500, size: (60, 60), shape: 1, hole: 40)
        + pad("", layer: 74, net: nil, component: nil, at: 150, 150, size: (125, 125), shape: 1, hole: 125, plated: false)
    let tracks = track(layer: 1, net: 1, (270, 400), (270, 300), width: 25)
        + track(layer: 1, net: 1, (270, 300), (700, 300), width: 25)
        + track(layer: 1, net: 1, (700, 300), (700, 400), width: 25)
        + track(layer: 1, net: 0, (330, 400), (330, 550), width: 12)
    var via = Fields(64, layer: 74, net: 0, flags: 0x60)
    via.point(13, 330, 550); via.mil(21, 24); via.mil(25, 12); via.bytes[29] = 1; via.bytes[30] = 32
    let texts = designator("R1", component: 0) + designator("J1", component: 1)
    let regions = region(layer: 32, net: 0, polygon: 0, [(100, 550), (300, 550), (300, 750), (100, 750)], properties: "|KIND=0|")

    return compoundFile([
        ("Board6", properties([board])), ("Nets6", nets), ("Components6", components), ("Classes6", classes), ("Rules6", rules),
        ("Polygons6", polygons), ("Pads6", pads), ("Tracks6", tracks), ("Vias6", primitive(3, [via.bytes])), ("Texts6", texts),
        ("Regions6", regions),
    ])
}

private func mil(_ v: Double) -> Int64 { Int64((v * 25_400).rounded()) }

@Suite struct AltiumTests {
    @Test func readsPropertyRecords() {
        let r = AltiumRecord(bytes: Array("|name=R1|%UTF8%COMMENT=10 kΩ|COMMENT=10 k?|WIDTH=0.25mm|GAP=8mil|X=12.5|".utf8))
        #expect(r.text("NAME") == "R1")
        #expect(r.text("comment") == "10 kΩ", "the %UTF8% copy wins over the ANSI one")
        #expect(r.nm("WIDTH") == 250_000 && r.nm("GAP") == 203_200 && r.mils("X") == 12.5)
        #expect(AltiumBoardBuilder.polygonName(AltiumRecord(bytes: Array("|NAME=71,78,68|".utf8)), index: 0) == "GND")
        #expect(AltiumBoardBuilder.scopeTerms("InNet('A') or InNetClass('B')")?.map(\.name) == ["A", "B"])
        #expect(AltiumBoardBuilder.scopeTerms("OnLayer('Top Layer')") == nil)
    }

    @Test func readsStackPartsAndRules() throws {
        let board = try AltiumImporter.board(pcbDoc: demoBoard(), named: "demo.PcbDoc")
        #expect(board.source.format == "altium" && board.source.name == "demo")
        #expect(board.copperLayers == ["Top Layer", "GND", "Bottom Layer"])
        #expect(board.stackup?.dielectrics.map(\.thickness) == [mil(8), mil(40)])
        #expect(board.stackup?.dielectrics.first?.material == "FR-4" && board.stackup?.dielectrics.first?.dielectricConstant == 4.2)
        #expect(board.stackup?.totalThickness == mil(1.4) * 2 + mil(0.7) + mil(48))
        #expect(board.outline?.outer.count == 4)

        #expect(board.components.map(\.refdes) == ["R1", "J1"], "the logo without pads is not a part")
        let r1 = try #require(board.components.first)
        #expect(r1.values["resistance"] == 10_000 && r1.mpn == "RC0603FR-0710KL" && r1.nativeID == "AAAA" && r1.footprint == "0603")
        #expect(board.pads.map(\.name) == ["J1.1", "J1.2", "R1.1", "R1.2"])
        #expect(board.pads.first { $0.name == "R1.1" }?.kind == .smd)
        #expect(board.nets.map(\.name) == ["+3V3", "GND"])
        #expect(board.nets.first { $0.name == "+3V3" }?.netClass == "Power")

        #expect(board.rules.declared)
        #expect(board.rules.clearance.minimum == mil(6) && board.rules.clearance.preferred == mil(8), "the component rule lowers the minimum")
        #expect(board.rules.trackWidth.minimum == mil(6) && board.rules.trackWidth.preferred == mil(10))
        #expect(board.rules.netClasses.map(\.name) == ["Power"] && board.rules.netClasses.first?.trackWidth.minimum == mil(20))
        #expect(board.rules.minDrill == nil, "a disabled rule is not read")
        #expect(board.source.notes.contains { $0.contains("1 component without copper pads") })
        #expect(board.source.notes.contains { $0.contains("Tight (InComponent('R1')) 0.152 mm") })
        #expect(board.source.notes.contains { $0.contains("1 pad outside components") && $0.contains("1 without copper is left out") })
    }

    @Test func readsCopperAndPlanes() throws {
        let board = try AltiumImporter.board(pcbDoc: demoBoard(), named: "demo.PcbDoc")
        #expect(board.tracks.count == 4 && board.tracks.allSatisfy { $0.layer == "Top Layer" })
        let via = try #require(board.vias.first)
        #expect(via.layers == board.copperLayers && via.drill == mil(12) && via.tentedTop && via.tentedBottom)

        let pour = try #require(board.zones.first { $0.layer == "Bottom Layer" })
        #expect(pour.name == "GND" && pour.net == "GND" && pour.fill.count == 1)

        // The plane: the board less its 20 mil pullback, with anti-pads for J1.1 (+3V3) and the unplated hole.
        let plane = try #require(board.zones.first { $0.layer == "GND" })
        #expect(plane.net == "GND" && plane.fill.count == 1 && plane.fill[0].holes.count == 2)
        let xs = plane.fill[0].outer.map(\.x)
        #expect(xs.min() == mil(20) && xs.max() == mil(980))

        // J1.2 (GND) joins the plane; J1.1 (+3V3) does not.
        let j1 = board.pads.filter { $0.component == "J1" }
        #expect(j1.first { $0.number == "2" }?.shapes.flatMap(\.layers).contains("GND") == true)
        #expect(j1.first { $0.number == "1" }?.shapes.flatMap(\.layers).contains("GND") == false)
        #expect(j1.allSatisfy { $0.kind == .throughHole && $0.joinsLayers && $0.drill == mil(40) })
        #expect(Connectivity.analyze(board).unroutedConnections == 0, "R1.2 reaches J1.2 through the via and the plane")
    }

    @Test func readsV7LayerChain() throws {
        let board = try AltiumImporter.board(pcbDoc: demoBoard(v9: false), named: "old.PcbDoc")
        #expect(board.copperLayers == ["Top Layer", "GND", "Bottom Layer"])
        #expect(board.stackup?.dielectrics.map(\.thickness) == [mil(8), mil(40)])
        #expect(board.zones.first { $0.layer == "GND" }?.net == "GND")
        #expect(Connectivity.analyze(board).unroutedConnections == 0)
    }

    @Test func rejectsOtherFiles() {
        #expect(throws: AltiumImportError.self) { try AltiumImporter.board(pcbDoc: Data(repeating: 0, count: 1024), named: "x.PcbDoc") }
        #expect(throws: AltiumImportError.self) { try AltiumImporter.board(pcbDoc: compoundFile([("Nets6", [])]), named: "x.PcbDoc") }
    }

    @Test func projectPathsOnEachPlatform() {
        #expect(AltiumImporter.isAbsolute("/boards/Main.PcbDoc", windows: false))
        #expect(!AltiumImporter.isAbsolute("C:/boards/Main.PcbDoc", windows: false), "a drive is not a path off Windows")
        #expect(!AltiumImporter.isAbsolute("PCB/Main.PcbDoc", windows: false))
        #expect(AltiumImporter.isAbsolute("C:/boards/Main.PcbDoc", windows: true))
        #expect(AltiumImporter.isAbsolute("d:/Main.PcbDoc", windows: true))
        #expect(AltiumImporter.isAbsolute("//server/share/Main.PcbDoc", windows: true))
        #expect(AltiumImporter.isAbsolute("/boards/Main.PcbDoc", windows: true), "rooted on the current drive")
        #expect(!AltiumImporter.isAbsolute("PCB/Main.PcbDoc", windows: true))
        #expect(!AltiumImporter.isAbsolute("C:Main.PcbDoc", windows: true), "drive-relative stays with the project")
        #expect(!AltiumImporter.isAbsolute("1:/Main.PcbDoc", windows: true))
    }

    @Test func locatesBoardsAndAssesses() async throws {
        // Inside the package's own build folder, which nothing else reads.
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/test-scratch/altium-\(UUID().uuidString)")
        let boards = folder.appendingPathComponent("PCB")
        try FileManager.default.createDirectory(at: boards, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pcb = boards.appendingPathComponent("Main.PcbDoc")
        try demoBoard().write(to: pcb)
        try demoBoard().write(to: folder.appendingPathComponent("Spare.PcbDoc"))
        #expect(AltiumImporter.boards(folder).map(\.lastPathComponent) == ["Spare.PcbDoc"], "without a project, the folder's own boards")

        let project = folder.appendingPathComponent("Demo.PrjPcb")
        try Data("[Document1]\r\nDocumentPath=Sheet.SchDoc\r\n[Document2]\r\nDocumentPath=PCB\\Main.PcbDoc\r\n".utf8).write(to: project)
        #expect(AltiumImporter.locate(folder) == pcb, "the project names its board")
        #expect(AltiumImporter.locate(project) == pcb)
        #expect(AltiumImporter.canImport(project) && AltiumImporter.canImport(pcb))
        #expect(!AltiumImporter.canImport(folder.appendingPathComponent("missing.PcbDoc")))

        let run = try await Assess.run(project, options: .init(mode: .partial))
        #expect(run.board.source.format == "altium" && run.board.source.name == "Main")
        #expect(run.score.completion.complete)
    }
}
