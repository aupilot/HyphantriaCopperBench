import BoardModel
import CopperHash
import CopperJSON
import Foundation

public enum KiCadImportError: Error, CustomStringConvertible {
    case notABoard(String)
    case unreadable(String, String)
    case invalid(String, String)

    public var description: String {
        switch self {
        case .notABoard(let path): "\(path) is not a KiCad board (a .kicad_pcb, its .kicad_pro, or a folder holding one)"
        case .unreadable(let path, let why): "cannot read \(path): \(why)"
        case .invalid(let path, let why): "invalid KiCad board \(path): \(why)"
        }
    }
}

/// Reads a KiCad board (`.kicad_pcb`, KiCad 5 to 10) and its project's design rules (`.kicad_pro`) into CopperBench's
/// board model. Zone copper is KiCad's saved fill, as KiCad last poured it; nothing is re-poured.
public enum KiCadImporter {
    public static let formatID = "kicad"

    /// The board file and, when there is one beside it, its project file.
    public struct Located: Sendable {
        public var pcb: URL
        public var project: URL?
    }

    /// Finds the board for a `.kicad_pcb`, a `.kicad_pro`, or a folder holding one project (or one board).
    public static func locate(_ url: URL) -> Located? {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        func withProject(_ pcb: URL) -> Located {
            let project = pcb.deletingPathExtension().appendingPathExtension("kicad_pro")
            return Located(pcb: pcb, project: fm.fileExists(atPath: project.path) ? project : nil)
        }
        if !isDirectory.boolValue {
            switch url.pathExtension.lowercased() {
            case "kicad_pcb": return withProject(url)
            case "kicad_pro":
                let pcb = url.deletingPathExtension().appendingPathExtension("kicad_pcb")
                return fm.fileExists(atPath: pcb.path) ? withProject(pcb) : nil
            default: return nil
            }
        }
        let names = ((try? fm.contentsOfDirectory(atPath: url.path)) ?? [])
            .filter { !$0.hasPrefix(".") && !$0.hasPrefix("_autosave") }.sorted()
        let projects = names.filter { $0.hasSuffix(".kicad_pro") }
        if projects.count == 1 {
            let pcb = url.appendingPathComponent(String(projects[0].dropLast(".kicad_pro".count)) + ".kicad_pcb")
            if fm.fileExists(atPath: pcb.path) { return withProject(pcb) }
        }
        let boards = names.filter { $0.hasSuffix(".kicad_pcb") }
        return boards.count == 1 ? withProject(url.appendingPathComponent(boards[0])) : nil
    }

    public static func canImport(_ url: URL) -> Bool {
        guard let found = locate(url), let handle = try? FileHandle(forReadingFrom: found.pcb) else { return false }
        defer { try? handle.close() }
        return SExprParser.topHead((try? handle.read(upToCount: 256)) ?? Data()) == "kicad_pcb"
    }

    public static func importBoard(_ url: URL) async throws -> Board {
        guard let found = locate(url) else { throw KiCadImportError.notABoard(url.path) }
        func read(_ file: URL) throws -> Data {
            do { return try Data(contentsOf: file) } catch { throw KiCadImportError.unreadable(file.path, String(describing: error)) }
        }
        let rulesFile = found.pcb.deletingPathExtension().appendingPathExtension("kicad_dru")
        return try board(pcb: try read(found.pcb), named: found.pcb.lastPathComponent,
                         project: try found.project.map { (try read($0), $0.lastPathComponent) },
                         customRules: FileManager.default.fileExists(atPath: rulesFile.path) ? rulesFile.lastPathComponent : nil)
    }

    /// Reads a board from file contents. `named` is the board file's name; `project` the `.kicad_pro` and its name;
    /// `customRules` the name of a `.kicad_dru` beside the board, which is noted but not read.
    public static func board(pcb: Data, named name: String, project: (data: Data, name: String)? = nil,
                             customRules: String? = nil) throws -> Board {
        let root: SExpr
        do { root = try SExprParser.parse(pcb) } catch { throw KiCadImportError.invalid(name, "\(error)") }
        guard root.head == "kicad_pcb" else { throw KiCadImportError.invalid(name, "the file is not a kicad_pcb") }

        var files = [SourceFile(path: name, sha256: SHA256.hex(pcb))]
        var notes: [String] = []
        var settings: JSON?
        if let project {
            do {
                settings = try JSON.parse(String(decoding: project.data, as: UTF8.self))
                files.append(SourceFile(path: project.name, sha256: SHA256.hex(project.data)))
            } catch {
                notes.append("\(project.name) could not be read, so its design rules are not used: \(error)")
            }
        }
        if let customRules { notes.append("Custom rules in \(customRules) are not read; the project's rules and net classes are.") }
        files.sort { $0.path < $1.path }

        var builder = KiCadBoardBuilder(root: root, project: settings)
        var board = builder.board()
        let stem = name.hasSuffix(".kicad_pcb") ? String(name.dropLast(".kicad_pcb".count)) : name
        board.source = Source(format: formatID, formatVersion: builder.formatVersion, name: stem, files: files, notes: notes + builder.notes)
        return board
    }
}

struct KiCadBoardBuilder {
    let root: SExpr
    let project: JSON?
    var notes: [String] = []

    /// Copper layers, top first: F.Cu, In1.Cu, …, B.Cu.
    let copperLayers: [String]
    /// Net names by KiCad net number (files before KiCad 10 refer to nets by number).
    let netNumbers: [Int: String]
    /// Whether this file predates KiCad 6.
    let legacy: Bool

    init(root: SExpr, project: JSON?) {
        self.root = root
        self.project = project
        legacy = (root["version"]?.int() ?? 0) < 20200000
        var layers: [(name: String, rank: Int)] = []
        for item in root["layers"]?.items.dropFirst() ?? [] {
            guard let name = item.string(1), name.hasSuffix(".Cu") else { continue }
            switch name {
            case "F.Cu": layers.append((name, 0))
            case "B.Cu": layers.append((name, Int.max))
            default: layers.append((name, Int(name.dropFirst(2).dropLast(3)) ?? 1000))
            }
        }
        copperLayers = layers.sorted { ($0.rank, $0.name) < ($1.rank, $1.name) }.map(\.name)
        var numbers: [Int: String] = [:]
        for net in root.all("net") {
            if let n = net.int(1), let name = net.string(2) { numbers[n] = name }
        }
        netNumbers = numbers
    }

    var formatVersion: String {
        let version = root.value("version") ?? "?"
        if let generator = root.value("generator_version") { return "\(generator), file \(version)" }
        if let host = root["host"]?.string(2) {
            let release = host.trimmingCharacters(in: CharacterSet(charactersIn: "()")).split(separator: ")").first.map(String.init) ?? host
            return "\(release), file \(version)"
        }
        return version
    }

    // MARK: Nets

    /// The net an item names: `(net 3)`, `(net 3 "GND")` or, from KiCad 10, `(net "GND")`. Net 0 and "" are no net.
    func net(_ item: SExpr) -> String? {
        guard let list = item["net"] else { return item.value("net_name").flatMap { $0.isEmpty ? nil : $0 } }
        let name: String?
        if list.items.count >= 3 { name = list.string(2) }
        else if list.isQuoted(1) { name = list.string(1) }
        else if let number = list.int(1) { name = netNumbers[number] ?? item.value("net_name") }
        else { name = list.string(1) }
        guard let name, !name.isEmpty else { return nil }
        return name
    }

    // MARK: Board

    mutating func board() -> Board {
        let rules = designRules()
        let components = footprints()
        let tracks = tracks()
        let vias = vias()
        let copper = zones()
        var otherCopper = copper.teardrops + artwork()
        otherCopper.sort { $0.kind.rawValue != $1.kind.rawValue ? $0.kind.rawValue < $1.kind.rawValue : NaturalOrder.less($0.name, $1.name) }
        var netNames = Set(netNumbers.values.filter { !$0.isEmpty })
        for pad in components.pads { if let n = pad.net { netNames.insert(n) } }
        for t in tracks { if let n = t.net { netNames.insert(n) } }
        for v in vias { if let n = v.net { netNames.insert(n) } }
        for z in copper.zones { if let n = z.net { netNames.insert(n) } }
        let numberOf = Dictionary(netNumbers.map { ($0.value, $0.key) }, uniquingKeysWith: min)
        let nets = netNames.sorted(by: NaturalOrder.less).map { name in
            Net(name: name, netClass: rules.classOf(name), nativeID: numberOf[name].map(String.init))
        }
        return Board(source: Source(format: KiCadImporter.formatID, formatVersion: formatVersion, name: "", files: []),
                     outline: outline(components.footprints), copperLayers: copperLayers, stackup: stackup(),
                     components: components.parts, nets: nets, pads: components.pads, tracks: tracks, vias: vias,
                     zones: copper.zones, otherCopper: otherCopper, rules: rules.rules)
    }

    // MARK: Points and shapes

    /// `(pts (xy x y) … (arc (start …) (mid …) (end …)) …)` as points, arcs drawn as chords.
    static func points(_ pts: SExpr?) -> [MM] {
        var result: [MM] = []
        for item in pts?.items.dropFirst() ?? [] {
            switch item.head {
            case "xy": if let x = item.double(1), let y = item.double(2) { result.append(MM(x, y)) }
            case "arc":
                guard let s = item.point("start"), let m = item.point("mid"), let e = item.point("end") else { continue }
                let arc = KiCadGeometry.arc(MM(s), MM(m), MM(e))
                result += result.last == arc.first ? Array(arc.dropFirst()) : arc
            default: break
            }
        }
        return result
    }

    /// The open polyline or closed ring a graphic draws, in its own frame, and whether it is a filled closed shape.
    /// Text, images and dimensions draw nothing.
    struct Drawing {
        var points: [MM]
        var closed: Bool
        var filled: Bool
        var width: Double
    }

    func drawing(_ g: SExpr) -> Drawing? {
        let width = g["stroke"]?.number("width") ?? g.number("width") ?? 0
        let fill = g["fill"]
        let filled = fill.map { ["yes", "solid", "true"].contains($0.string(1) ?? "") || $0.value("type") == "solid" } ?? false
        let kind = g.head.map { String($0.drop { $0 != "_" }.dropFirst()) } ?? ""
        switch kind {
        case "line":
            guard let s = g.point("start"), let e = g.point("end") else { return nil }
            return Drawing(points: [MM(s), MM(e)], closed: false, filled: false, width: width)
        case "arc":
            guard let s = g.point("start"), let e = g.point("end") else { return nil }
            if let m = g.point("mid") { return Drawing(points: KiCadGeometry.arc(MM(s), MM(m), MM(e)), closed: false, filled: false, width: width) }
            // KiCad 5: (start) is the centre, (end) the arc's first point, (angle) its sweep, clockwise on screen.
            guard let sweep = g.number("angle") else { return nil }
            let centre = MM(s), first = MM(e)
            let mid = centre + (first - centre).rotated(-sweep / 2), last = centre + (first - centre).rotated(-sweep)
            return Drawing(points: KiCadGeometry.arc(first, mid, last), closed: false, filled: false, width: width)
        case "circle":
            guard let c = g.point("center") ?? g.point("start"), let e = g.point("end") else { return nil }
            let r = hypot(e.x - c.x, e.y - c.y)
            return Drawing(points: KiCadGeometry.circle(MM(c), r), closed: true, filled: filled, width: width)
        case "rect":
            guard let s = g.point("start"), let e = g.point("end") else { return nil }
            return Drawing(points: [MM(s.x, s.y), MM(e.x, s.y), MM(e.x, e.y), MM(s.x, e.y)], closed: true, filled: filled, width: width)
        case "poly":
            let points = Self.points(g["pts"])
            // A footprint or board polygon is filled unless it says otherwise; before KiCad 7 every polygon was.
            return Drawing(points: points, closed: true, filled: fill == nil || filled, width: width)
        case "curve":
            let c = Self.points(g["pts"])
            guard c.count == 4 else { return nil }
            let points = (0...16).map { i -> MM in
                let t = Double(i) / 16, u = 1 - t
                let a = u * u * u, b = 3 * u * u * t, d = 3 * u * t * t, e = t * t * t
                return MM(a * c[0].x + b * c[1].x + d * c[2].x + e * c[3].x, a * c[0].y + b * c[1].y + d * c[2].y + e * c[3].y)
            }
            return Drawing(points: points, closed: false, filled: false, width: width)
        default: return nil
        }
    }

    /// Board copper for a drawing: a filled shape becomes one polygon; an outline becomes one stroke per edge.
    static func copperShapes(_ d: Drawing, place: (MM) -> Point) -> [Shape] {
        let radius = nm(mm: d.width / 2)
        let points = d.points.map(place)
        if d.closed && d.filled && points.count >= 3 { return [Shape(core: points, radius: radius)] }
        let ring = d.closed ? points + [points[0]] : points
        guard radius > 0 else { return [] }
        return zip(ring, ring.dropFirst()).map { Shape(core: [$0, $1], radius: radius) }
    }

    // MARK: Layers

    /// The copper layers a layer list names: `*.Cu`, `F&B.Cu`, or names.
    func copper(_ layers: [String]) -> [String] {
        var named = Set<String>()
        for layer in layers {
            switch layer {
            case "*.Cu": return copperLayers
            case "F&B.Cu": named.formUnion(["F.Cu", "B.Cu"])
            default: named.insert(layer)
            }
        }
        return copperLayers.filter { named.contains($0) }
    }

    func layers(_ item: SExpr) -> [String] {
        if let list = item["layers"] { return copper(list.arguments) }
        if let layer = item.value("layer") { return copper([layer]) }
        return []
    }

    /// The layers a via spans: every copper layer from one end to the other.
    func span(_ a: String, _ b: String) -> [String] {
        guard let i = copperLayers.firstIndex(of: a), let j = copperLayers.firstIndex(of: b) else { return copperLayers }
        return Array(copperLayers[min(i, j)...max(i, j)])
    }

    // MARK: Outline

    mutating func outline(_ footprints: [SExpr]) -> Region? {
        var pieces: [[Point]] = [], rings: [[Point]] = []
        func add(_ g: SExpr, _ place: (MM) -> Point) {
            guard g.value("layer") == "Edge.Cuts", let d = drawing(g), d.points.count >= 2 else { return }
            let points = d.points.map(place)
            if d.closed { if points.count >= 3 { rings.append(points) } } else { pieces.append(points) }
        }
        for g in root.items where g.head?.hasPrefix("gr_") == true { add(g) { $0.nm } }
        for fp in footprints {
            let place = Self.placement(fp)
            for g in fp.items where g.head?.hasPrefix("fp_") == true { add(g) { place($0) } }
        }
        let chained = KiCadGeometry.rings(pieces)
        rings += chained.rings
        if chained.open > 0 { notes.append("\(counted(chained.open, "Edge.Cuts outline")) \(chained.open == 1 ? "is" : "are") not closed and left out of the board outline.") }
        guard let outerIndex = rings.indices.max(by: { abs(KiCadGeometry.signedArea(rings[$0])) < abs(KiCadGeometry.signedArea(rings[$1])) }) else {
            notes.append("Edge.Cuts has no closed outline; the board has no outline.")
            return nil
        }
        let outer = rings[outerIndex]
        var holes: [[Point]] = [], outside = 0
        for (i, ring) in rings.enumerated() where i != outerIndex {
            if KiCadGeometry.contains(outer, ring[0]) { holes.append(ring) } else { outside += 1 }
        }
        if outside > 0 { notes.append("\(counted(outside, "closed Edge.Cuts shape")) outside the largest outline \(outside == 1 ? "is" : "are") left out.") }
        return Region(outer: outer, holes: holes)
    }

    // MARK: Stackup

    func stackup() -> Stackup? {
        let total = root["general"]?.number("thickness").map { nm(mm: $0) }
        guard let stack = root["setup"]?["stackup"] else {
            return total.map { Stackup(totalThickness: $0, copperThickness: [:], dielectrics: []) }
        }
        var copper: [String: Int64] = [:], dielectrics: [Dielectric] = []
        for layer in stack.all("layer") {
            guard let name = layer.string(1) else { continue }
            let type = layer.value("type") ?? ""
            if type == "copper" {
                if let t = layer.number("thickness") { copper[name] = nm(mm: t) }
            } else if ["core", "prepreg"].contains(type) {
                var thickness = layer.number("thickness") ?? 0
                for sub in layer.all("addsublayer") { thickness += sub.number("thickness") ?? 0 }
                dielectrics.append(Dielectric(material: layer.value("material") ?? type, thickness: thickness > 0 ? nm(mm: thickness) : nil,
                                              dielectricConstant: layer.number("epsilon_r")))
            }
        }
        return Stackup(totalThickness: total, copperThickness: copper, dielectrics: dielectrics)
    }

    // MARK: Footprints and pads

    /// Footprint frame → board: KiCad angles turn counter-clockwise on screen, with y down.
    static func placement(_ fp: SExpr) -> (MM) -> Point {
        let at = fp["at"], origin = MM(at?.double(1) ?? 0, at?.double(2) ?? 0), angle = at?.double(3) ?? 0
        return { (origin + $0.rotated(angle)).nm }
    }

    struct Footprints {
        var parts: [Component] = []
        var pads: [Pad] = []
        var footprints: [SExpr] = []
    }

    mutating func footprints() -> Footprints {
        let all = root.items.filter { $0.head == "footprint" || $0.head == "module" }
        var result = Footprints()
        result.footprints = all
        var padless = 0
        var named: [(fp: SExpr, ref: String)] = []
        for fp in all {
            guard fp.items.contains(where: { $0.head == "pad" }) else { padless += 1; continue }
            named.append((fp, Self.text(fp, "Reference") ?? ""))
        }
        if padless > 0 { notes.append("\(counted(padless, "footprint")) without pads (logos, graphics) \(padless == 1 ? "is not a part" : "are not parts").") }
        let refs = uniqued(named.map { $0.ref.isEmpty ? "?" : $0.ref })
        var pads: [Pad] = []
        for ((fp, _), ref) in zip(named, refs) {
            let at = fp["at"]
            let side: Side = fp.value("layer") == "B.Cu" ? .bottom : .top
            let properties = Self.properties(fp)
            func property(_ keys: [String]) -> String? {
                for key in keys { if let v = properties[key], !v.isEmpty, v != "~" { return v } }
                return nil
            }
            var sheet = fp.value("sheetname") ?? properties["sheetname"]
            if let s = sheet, s.count > 1, s.hasSuffix("/") { sheet = String(s.dropLast()) }
            let lib = fp.string(1) ?? ""
            let tie = fp["net_tie_pad_groups"] != nil || lib.split(separator: ":").last?.hasPrefix("NetTie") == true
            result.parts.append(Component(
                refdes: ref, value: Self.text(fp, "Value"), footprint: lib,
                manufacturer: property(["manufacturer", "mfr", "mfg", "manufacturer_name", "manufacturer name"]),
                mpn: property(["mpn", "manufacturer part number", "manufacturer_part_number", "mfr part number", "mfr. no", "mfr_pn", "mfn", "part number", "pn"]),
                side: side, position: MM(at?.double(1) ?? 0, at?.double(2) ?? 0).nm, rotation: at?.double(3) ?? 0,
                sheet: sheet.flatMap { $0.isEmpty ? nil : $0 }, nativeID: fp.value("uuid") ?? fp.value("tstamp"),
                kind: tie ? .netTie : nil))
            pads += footprintPads(fp, ref: ref)
        }
        // Pad names must be unique; a number used twice in one footprint gets a suffix.
        pads.sort { NaturalOrder.less($0.name, $1.name) }
        let names = uniqued(pads.map(\.name))
        for i in pads.indices { pads[i].name = names[i] }
        result.pads = pads
        return result
    }

    /// The reference or value: `(property "Reference" "R1")` from KiCad 8, `(fp_text reference "R1")` before.
    static func text(_ fp: SExpr, _ name: String) -> String? {
        if let p = fp.all("property").first(where: { $0.string(1) == name }) { return p.string(2) }
        return fp.all("fp_text").first { $0.string(1) == name.lowercased() }?.string(2)
    }

    /// Footprint fields by lower-case name.
    static func properties(_ fp: SExpr) -> [String: String] {
        var result: [String: String] = [:]
        for p in fp.all("property") {
            guard let key = p.string(1), let value = p.string(2) else { continue }
            result[key.lowercased()] = value
        }
        return result
    }

    func footprintPads(_ fp: SExpr, ref: String) -> [Pad] {
        let place = Self.placement(fp)
        let all = fp.all("pad")
        var result: [Pad] = []
        var unnumbered = 0
        for pad in all {
            let number = pad.string(1) ?? ""
            let type = pad.string(2) ?? "smd", shape = pad.string(3) ?? "rect"
            guard let at = pad["at"], let x = at.double(1), let y = at.double(2) else { continue }
            // A pad's angle is its board angle, the footprint's included; KiCad leaves it out when it is 0.
            let angle = at.double(3) ?? 0
            let position = place(MM(x, y))
            let centre = MM(Double(position.x) / 1e6, Double(position.y) / 1e6)
            let drill = Self.drill(pad["drill"])
            let size = MM(pad["size"]?.double(1) ?? 0, pad["size"]?.double(2) ?? pad["size"]?.double(1) ?? 0)
            var layers = layers(pad)
            if type == "np_thru_hole", let d = drill, max(size.x, size.y) <= max(d.size.x, d.size.y) + 0.001 { layers = [] }
            let local = Self.padShapes(pad, shape: shape, size: size, offset: drill?.offset ?? MM(0, 0))
            let shapes = layers.isEmpty ? [] : local.map { s in
                LayerShape(layers: layers, shape: Shape(core: s.core.map { (centre + $0.rotated(angle)).nm }, radius: nm(mm: s.radius)))
            }
            let kind: Pad.Kind = switch type {
            case "thru_hole": .throughHole
            case "np_thru_hole": .mechanical
            default: .smd
            }
            if number.isEmpty { unnumbered += 1 }
            let name = number.isEmpty ? "\(ref).NP\(unnumbered)" : "\(ref).\(number)"
            let pinType = pad.value("pintype").flatMap(Self.pinType)
            let pin = pad.value("pinfunction").flatMap { $0.isEmpty ? nil : $0 }
            let heatsink = pad.all("property").contains { $0.arguments.contains { $0.contains("heatsink") } }
            result.append(Pad(
                name: name, component: ref, number: number, net: kind == .mechanical && layers.isEmpty ? nil : net(pad), kind: kind,
                position: position, drill: drill.map { nm(mm: min($0.size.x, $0.size.y)) }, shapes: shapes,
                joinsLayers: type == "thru_hole" && drill != nil && layers.count > 1, nativeID: pad.value("uuid") ?? pad.value("tstamp"),
                pin: pin, pinType: pinType,
                exposed: heatsink || ["EP", "EPAD", "PAD", "TAB"].contains(number.uppercased()) || ["EP", "EPAD", "EXP"].contains(pin?.uppercased() ?? "")))
        }
        return Pad.markingExposed(result)
    }

    struct Drill {
        var size: MM
        var offset: MM
    }

    /// `(drill 0.8)`, `(drill oval 1.0 2.0)`, with an optional `(offset x y)` that moves the copper off the hole.
    static func drill(_ list: SExpr?) -> Drill? {
        guard let list else { return nil }
        let numbers = list.arguments.compactMap(Double.init)
        let offset = list.point("offset").map(MM.init) ?? MM(0, 0)
        guard let first = numbers.first, first > 0 else { return nil }
        return Drill(size: MM(first, numbers.count > 1 ? numbers[1] : first), offset: offset)
    }

    /// Pad copper in the pad's own frame, mm, before its rotation.
    static func padShapes(_ pad: SExpr, shape: String, size: MM, offset: MM) -> [(core: [MM], radius: Double)] {
        let w = size.x, h = size.y
        func moved(_ points: [MM]) -> [MM] { points.map { $0 + offset } }
        /// A rectangle shrunk by `r`, which may leave a line or a point.
        func inset(_ r: Double) -> (core: [MM], radius: Double) {
            let hw = max(0, w / 2 - r), hh = max(0, h / 2 - r)
            if hw < 1e-6 && hh < 1e-6 { return ([offset], r) }
            if hw < 1e-6 { return (moved([MM(0, -hh), MM(0, hh)]), r) }
            if hh < 1e-6 { return (moved([MM(-hw, 0), MM(hw, 0)]), r) }
            return (moved([MM(-hw, -hh), MM(hw, -hh), MM(hw, hh), MM(-hw, hh)]), r)
        }
        switch shape {
        case "circle": return [([offset], w / 2)]
        case "oval": return [inset(min(w, h) / 2)]
        case "roundrect":
            return [inset(min(w, h) * min(0.5, pad.number("roundrect_rratio") ?? 0.25))]
        case "chamfered_rect":
            let c = min(w, h) * (pad.number("chamfer_ratio") ?? 0.2)
            let corners = Set(pad["chamfer"]?.arguments ?? [])
            let hw = w / 2, hh = h / 2
            var points: [MM] = []
            func corner(_ name: String, _ p: MM, _ toward1: MM, _ toward2: MM) {
                if corners.contains(name) { points += [p + toward1, p + toward2] } else { points.append(p) }
            }
            corner("top_left", MM(-hw, -hh), MM(0, c), MM(c, 0))
            corner("top_right", MM(hw, -hh), MM(-c, 0), MM(0, c))
            corner("bottom_right", MM(hw, hh), MM(0, -c), MM(-c, 0))
            corner("bottom_left", MM(-hw, hh), MM(c, 0), MM(0, -c))
            return [(moved(points), 0)]
        case "trapezoid":
            let dx = (pad["rect_delta"]?.double(1) ?? 0) / 2, dy = (pad["rect_delta"]?.double(2) ?? 0) / 2
            let hw = w / 2, hh = h / 2
            return [(moved([MM(-hw - dy, hh + dx), MM(hw + dy, hh - dx), MM(hw - dy, -hh + dx), MM(-hw + dy, -hh - dx)]), 0)]
        case "custom":
            let anchor = pad["options"]?.value("anchor") ?? "circle"
            var result: [(core: [MM], radius: Double)] = anchor == "rect" ? [inset(0)] : [([offset], min(w, h) / 2)]
            for p in pad["primitives"]?.items.dropFirst() ?? [] {
                let width = (p["stroke"]?.number("width") ?? p.number("width") ?? 0) / 2
                switch p.head {
                case "gr_poly":
                    let points = points(p["pts"])
                    if points.count >= 3 { result.append((moved(points), width)) }
                case "gr_line":
                    if let s = p.point("start"), let e = p.point("end") { result.append((moved([MM(s), MM(e)]), width)) }
                case "gr_circle":
                    if let c = p.point("center"), let e = p.point("end") {
                        result.append((moved([MM(c)]), hypot(e.x - c.x, e.y - c.y) + width))
                    }
                case "gr_rect":
                    if let s = p.point("start"), let e = p.point("end") {
                        result.append((moved([MM(s.x, s.y), MM(e.x, s.y), MM(e.x, e.y), MM(s.x, e.y)]), width))
                    }
                case "gr_arc":
                    if let s = p.point("start"), let m = p.point("mid"), let e = p.point("end") {
                        let arc = KiCadGeometry.arc(MM(s), MM(m), MM(e))
                        for (a, b) in zip(arc, arc.dropFirst()) { result.append((moved([a, b]), width)) }
                    }
                default: break
                }
            }
            return result
        default: return [inset(0)]
        }
    }

    /// KiCad pin electrical types; `passive+no_connect` reads as passive.
    static func pinType(_ text: String) -> PinType? {
        switch text.split(separator: "+").first.map(String.init) ?? text {
        case "input": .input
        case "output": .output
        case "bidirectional", "tri_state": .bidirectional
        case "passive": .passive
        case "power_in": .powerIn
        case "power_out": .powerOut
        case "open_collector", "open_emitter": .openDrain
        case "no_connect": .noConnect
        default: nil
        }
    }

    // MARK: Tracks and vias

    mutating func tracks() -> [TrackSegment] {
        let known = Set(copperLayers)
        var result: [TrackSegment] = []
        var count = 0
        for item in root.items where item.head == "segment" || item.head == "arc" {
            guard let layer = item.value("layer"), known.contains(layer),
                  let s = item.point("start"), let e = item.point("end") else { continue }
            count += 1
            let width = nm(mm: item.number("width") ?? 0), net = net(item), name = "T\(count)"
            if item.head == "arc", let m = item.point("mid") {
                let points = KiCadGeometry.arc(MM(s), MM(m), MM(e)).map(\.nm)
                var kept = [points[0]]
                for p in points.dropFirst() where p != kept.last! { kept.append(p) }
                if kept.count == 1 { kept.append(kept[0]) }
                for (a, b) in zip(kept, kept.dropFirst()) {
                    result.append(TrackSegment(track: name, index: 0, layer: layer, net: net, width: width, start: a, end: b, arc: true))
                }
            } else {
                result.append(TrackSegment(track: name, index: 0, layer: layer, net: net, width: width, start: MM(s).nm, end: MM(e).nm, arc: false))
            }
        }
        return result
    }

    /// Whether vias are covered by solder mask on each side: the via's own `tenting`, else the board's.
    func tenting(_ item: SExpr?) -> (top: Bool, bottom: Bool)? {
        guard let t = item?["tenting"] else { return nil }
        if t["front"] != nil || t["back"] != nil {
            return (t["front"]?.string(1) != "no", t["back"]?.string(1) != "no")
        }
        let words = Set(t.arguments)
        return (words.contains("front"), words.contains("back"))
    }

    mutating func vias() -> [Via] {
        let setup = root["setup"]
        let board = tenting(setup) ?? (setup?["pcbplotparams"]?.value("viasonmask") == "true" ? (false, false) : (true, true))
        var found: [(position: Point, via: SExpr)] = []
        for item in root.items where item.head == "via" {
            guard let at = item.point("at") else { continue }
            found.append((MM(at).nm, item))
        }
        found.sort { $0.position < $1.position }
        var blind = 0
        let result = found.enumerated().map { i, entry -> Via in
            let item = entry.via
            let ends = item["layers"]?.arguments ?? []
            let layers = ends.count >= 2 ? span(ends[0], ends[ends.count - 1]) : copperLayers
            if layers.count < copperLayers.count { blind += 1 }
            let tent = tenting(item) ?? board
            return Via(name: "V\(i + 1)", net: net(item), position: entry.position,
                       drill: nm(mm: item.number("drill") ?? 0), diameter: nm(mm: item.number("size") ?? 0),
                       layers: layers, tentedTop: tent.top, tentedBottom: tent.bottom)
        }
        if blind > 0 { notes.append("\(counted(blind, "via")) \(blind == 1 ? "is" : "are") blind or buried, spanning only some copper layers.") }
        return result
    }

    // MARK: Zones

    mutating func zones() -> (zones: [Zone], teardrops: [CopperFeature]) {
        var zones: [Zone] = [], names: [String] = [], teardrops: [CopperFeature] = []
        var unfilled = 0, keepouts = 0, thick = 0, count = 0
        for zone in root.all("zone") {
            if zone["keepout"] != nil { keepouts += 1; continue }
            let layers = layers(zone)
            guard !layers.isEmpty else { continue }
            count += 1
            let net = net(zone)
            let isTeardrop = zone["attr"]?["teardrop"] != nil
            // KiCad 5 (and boards KiCad 6 converted from it) saves each fill as the centre line of a stroke the
            // zone's minimum width wide; the copper reaches half that width further.
            let stroked = zone["filled_areas_thickness"].map { $0.string(1) != "no" } ?? legacy
            let pen = stroked ? nm(mm: zone.number("min_thickness") ?? 0.254) / 2 : 0
            var fills: [String: [Region]] = [:]
            for fill in zone.all("filled_polygon") {
                let layer = fill.value("layer") ?? layers[0]
                let ring = Self.points(fill["pts"]).map(\.nm)
                guard ring.count >= 3 else { continue }
                var regions = KiCadGeometry.unfracture(ring)
                if pen > 0 {
                    regions = regions.compactMap { r in
                        KiCadGeometry.offset(r.outer, by: Double(pen)).map { Region(outer: $0, holes: r.holes.compactMap { KiCadGeometry.offset($0, by: -Double(pen)) }) }
                    }
                }
                fills[layer, default: []] += regions
            }
            if pen > 0 && !fills.isEmpty { thick += 1 }
            if isTeardrop {
                for layer in layers {
                    for (k, region) in (fills[layer] ?? []).enumerated() {
                        teardrops.append(CopperFeature(name: "teardrop \(count)" + (k > 0 ? ".\(k + 1)" : ""), kind: .artwork, net: net,
                                                       layers: [layer], shape: Shape(core: region.outer, radius: 0), joinsLayers: false))
                    }
                }
                continue
            }
            if fills.isEmpty { unfilled += 1 }
            let outline = Self.points(zone["polygon"]?["pts"]).map(\.nm)
            let base = zone.value("name").flatMap { $0.isEmpty ? nil : $0 } ?? "Z\(count)"
            for layer in layers {
                names.append(layers.count > 1 ? "\(base) \(layer)" : base)
                zones.append(Zone(name: "", layer: layer, net: net, outline: outline, fill: fills[layer] ?? []))
            }
        }
        for (i, name) in uniqued(names).enumerated() { zones[i].name = name }
        if keepouts > 0 { notes.append("\(counted(keepouts, "rule area")) (keepouts) \(keepouts == 1 ? "is" : "are") not copper and left out.") }
        if unfilled > 0 { notes.append("\(counted(unfilled, "zone")) \(unfilled == 1 ? "has" : "have") no saved fill; refill zones in KiCad (B) and save before assessing.") }
        if thick > 0 {
            notes.append("\(counted(thick, "zone")) \(thick == 1 ? "was" : "were") filled by KiCad 5, which saves each fill as the centre line of a stroke the zone's minimum "
                         + "width wide; their fills are grown by half that width, as KiCad draws them.")
        }
        if !teardrops.isEmpty { notes.append("\(counted(teardrops.count, "teardrop")) \(teardrops.count == 1 ? "is" : "are") read as track copper, not as pours.") }
        notes.append("Zone copper is KiCad's saved fill; refill zones before assessing a board changed since it was last filled.")
        return (zones, teardrops)
    }

    // MARK: Copper graphics

    mutating func artwork() -> [CopperFeature] {
        let known = Set(copperLayers)
        var result: [CopperFeature] = []
        var count = 0, text = 0
        func add(_ g: SExpr, _ place: (MM) -> Point, net: String?) {
            guard let layer = g.value("layer"), known.contains(layer) else { return }
            if g.head == "gr_text" || g.head == "fp_text" || g.head == "gr_text_box" || g.head == "fp_text_box" { text += 1; return }
            guard let d = drawing(g) else { return }
            count += 1
            let shapes = Self.copperShapes(d, place: place)
            for (k, shape) in shapes.enumerated() {
                result.append(CopperFeature(name: "G\(count)" + (shapes.count > 1 ? ".\(k + 1)" : ""), kind: .artwork, net: net,
                                            layers: [layer], shape: shape, joinsLayers: false))
            }
        }
        for g in root.items where g.head?.hasPrefix("gr_") == true { add(g, { $0.nm }, net: net(g)) }
        for fp in root.items where fp.head == "footprint" || fp.head == "module" {
            let place = Self.placement(fp)
            for g in fp.items where g.head?.hasPrefix("fp_") == true { add(g, place, net: nil) }
        }
        if text > 0 { notes.append("\(counted(text, "text")) on copper layers \(text == 1 ? "is" : "are") not read.") }
        return result
    }

    // MARK: Rules

    struct Rules {
        var rules: DesignRules
        var assignments: [String: String]
        var patterns: [(pattern: String, netClass: String)]
        var hasDefault: Bool

        func classOf(_ net: String) -> String? {
            if let c = assignments[net] { return c }
            for p in patterns where KiCadBoardBuilder.matches(p.pattern, net) { return p.netClass }
            return hasDefault ? "Default" : nil
        }
    }

    /// A KiCad net class pattern: `*` and `?` wildcards, matched against the whole net name.
    static func matches(_ pattern: String, _ text: String) -> Bool {
        let p = Array(pattern), t = Array(text)
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == t[ti]) { pi += 1; ti += 1 }
            else if pi < p.count && p[pi] == "*" { star = pi; mark = ti; pi += 1 }
            else if star >= 0 { pi = star + 1; mark += 1; ti = mark }
            else { return false }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    mutating func designRules() -> Rules {
        func positive(_ mm: Double?) -> Int64? { mm.flatMap { $0 > 0 ? nm(mm: $0) : nil } }
        let empty = DesignRules(declared: false, clearance: DimensionRule(minimum: 0, preferred: nil), trackWidth: DimensionRule(minimum: 0, preferred: nil),
                                minDrill: nil, minAnnularRing: nil, minHoleToHole: nil, minCopperToEdge: nil, netClasses: [])
        // KiCad 6 and later keep the rules in the project file.
        if let settings = project?["board"]?["design_settings"], let rules = settings["rules"] {
            func rule(_ key: String) -> Int64? { positive(rules[key]?.double) }
            let minClearance = rule("min_clearance") ?? 0
            var classes: [(name: String, clearance: Int64?, width: Int64?)] = []
            var assignments: [String: String] = [:], patterns: [(String, String)] = []
            let netSettings = project?["net_settings"]
            for c in netSettings?["classes"]?.array ?? [] {
                guard let name = c["name"]?.string else { continue }
                classes.append((name, positive(c["clearance"]?.double), positive(c["track_width"]?.double)))
                for net in c["nets"]?.array ?? [] { if let n = net.string { assignments[n] = name } }
            }
            for (net, value) in netSettings?["netclass_assignments"]?.object ?? [:] {
                if let c = value.string ?? value.array?.first?.string { assignments[net] = c }
            }
            for p in netSettings?["netclass_patterns"]?.array ?? [] {
                if let pattern = p["pattern"]?.string, let c = p["netclass"]?.string { patterns.append((pattern, c)) }
            }
            let fallback = classes.first { $0.name == "Default" }
            var edge = rule("min_copper_edge_clearance")
            if let e = edge, e < 50_000 {
                notes.append("The project's copper-to-edge rule (\(trim(e)) mm) is KiCad's placeholder and is not used as a fabrication limit.")
                edge = nil
            }
            let declared = DesignRules(
                declared: true,
                clearance: DimensionRule(minimum: max(minClearance, fallback?.clearance ?? 0), preferred: nil),
                trackWidth: DimensionRule(minimum: rule("min_track_width") ?? 0, preferred: fallback?.width),
                minDrill: rule("min_through_hole_diameter"),
                minAnnularRing: rule("min_via_annular_width") ?? rule("min_via_annulus"),
                minHoleToHole: rule("min_hole_to_hole"), minCopperToEdge: edge,
                netClasses: classes.map { c in
                    NetClassRule(name: c.name, clearance: DimensionRule(minimum: max(minClearance, c.clearance ?? 0), preferred: nil),
                                 trackWidth: DimensionRule(minimum: 0, preferred: c.width))
                }.sorted { $0.name < $1.name },
                minHoleToCopper: rule("min_hole_clearance"))
            return Rules(rules: declared, assignments: assignments, patterns: patterns, hasDefault: fallback != nil)
        }
        // KiCad 5 keeps them in the board.
        let netClasses = root.all("net_class")
        if !netClasses.isEmpty {
            let setup = root["setup"]
            var assignments: [String: String] = [:]
            var classes: [NetClassRule] = []
            for c in netClasses {
                guard let name = c.string(1) else { continue }
                classes.append(NetClassRule(name: name, clearance: DimensionRule(minimum: positive(c.number("clearance")) ?? 0, preferred: nil),
                                            trackWidth: DimensionRule(minimum: 0, preferred: positive(c.number("trace_width")))))
                for net in c.all("add_net") { if let n = net.string(1) { assignments[n] = name } }
            }
            let fallback = classes.first { $0.name == "Default" }
            let declared = DesignRules(
                declared: true,
                clearance: DimensionRule(minimum: fallback?.clearance.minimum ?? positive(setup?.number("trace_clearance")) ?? 0, preferred: nil),
                trackWidth: DimensionRule(minimum: positive(setup?.number("trace_min")) ?? 0, preferred: fallback?.trackWidth.preferred),
                minDrill: positive(setup?.number("via_min_drill")), minAnnularRing: nil,
                minHoleToHole: positive(setup?.number("hole_to_hole_min")), minCopperToEdge: positive(setup?.number("edge_clearance")),
                netClasses: classes.sorted { $0.name < $1.name })
            return Rules(rules: declared, assignments: assignments, patterns: [], hasDefault: fallback != nil)
        }
        notes.append("No design rules were found (no .kicad_pro beside the board).")
        return Rules(rules: empty, assignments: [:], patterns: [], hasDefault: false)
    }

    private func trim(_ nanometres: Int64) -> String {
        var s = String(format: "%.3f", Double(nanometres) / 1e6)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
}
