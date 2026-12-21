import BoardModel
import CopperHash
import Foundation
import HyphantriaCore

public enum AltiumImportError: Error, CustomStringConvertible {
    case notABoard(String)
    case severalBoards(String, [String])
    case unreadable(String, String)
    case invalid(String, String)

    public var description: String {
        switch self {
        case .notABoard(let path): "\(path) is not an Altium board (a .PcbDoc, its .PrjPcb, or a folder holding one)"
        case .severalBoards(let path, let names): "\(path) holds several Altium boards (\(names.joined(separator: ", "))); name the .PcbDoc to assess"
        case .unreadable(let path, let why): "cannot read \(path): \(why)"
        case .invalid(let path, let why): "invalid Altium board \(path): \(why)"
        }
    }
}

/// Reads an Altium Designer board (`.PcbDoc`, binary, Altium 10 and later) into CopperBench's board model. Pour
/// copper is what Altium last poured and saved; nothing is re-poured. Internal planes, which Altium does not save as
/// copper, are drawn from the board outline (or their split regions) less the plane's pullback and clearances.
public enum AltiumImporter {
    public static let formatID = "altium"

    /// The boards an input names: a `.PcbDoc`; the boards a `.PrjPcb` lists; for a folder, the boards of its one
    /// project, else the `.PcbDoc` files in it.
    public static func boards(_ url: URL) -> [URL] {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [] }
        if !isDirectory.boolValue {
            switch url.pathExtension.lowercased() {
            case "pcbdoc": return [url]
            case "prjpcb": return projectBoards(url)
            default: return []
            }
        }
        let names = ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        let projects = names.filter { $0.lowercased().hasSuffix(".prjpcb") }
        if projects.count == 1 {
            let listed = projectBoards(url.appendingPathComponent(projects[0]))
            if !listed.isEmpty { return listed }
        }
        return names.filter { $0.lowercased().hasSuffix(".pcbdoc") }.map { url.appendingPathComponent($0) }
    }

    /// The board an input names, when it names exactly one.
    public static func locate(_ url: URL) -> URL? {
        let found = boards(url)
        return found.count == 1 ? found[0] : nil
    }

    /// `DocumentPath=` entries of a project that are boards and exist, in project order.
    static func projectBoards(_ project: URL) -> [URL] {
        guard let data = FileManager.default.contents(atPath: project.path) else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        let folder = project.deletingLastPathComponent()
        var result: [URL] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("DocumentPath") == .orderedSame else { continue }
            let path = parts[1].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\", with: "/")
            guard path.lowercased().hasSuffix(".pcbdoc") else { continue }
            let board = isAbsolute(path) ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
            if FileManager.default.fileExists(atPath: board.path), !result.contains(board) { result.append(board) }
        }
        return result
    }

    /// Whether a project path, its backslashes already turned to slashes, is absolute. Altium writes Windows paths:
    /// on Windows a drive (`C:/…`) or share (`//server/…`) is absolute too; elsewhere neither can name a file, so
    /// they stay relative to the project, where they are not found.
    static func isAbsolute(_ path: String, windows: Bool = onWindows) -> Bool {
        if path.hasPrefix("/") { return true }
        guard windows else { return false }
        let c = Array(path.utf8.prefix(3))
        guard c.count == 3, c[1] == UInt8(ascii: ":"), c[2] == UInt8(ascii: "/") else { return false }
        return (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(c[0] | 0x20)
    }

    #if os(Windows)
    static let onWindows = true
    #else
    static let onWindows = false
    #endif

    /// Whether the input names Altium boards: a compound file named `.PcbDoc`, a project or folder listing any.
    public static func canImport(_ url: URL) -> Bool {
        let found = boards(url)
        guard let first = found.first, let handle = try? FileHandle(forReadingFrom: first) else { return false }
        defer { try? handle.close() }
        return CompoundFile.isCompoundFile((try? handle.read(upToCount: 512)) ?? Data())
    }

    public static func importBoard(_ url: URL) async throws -> Board {
        let found = boards(url)
        guard !found.isEmpty else { throw AltiumImportError.notABoard(url.path) }
        guard found.count == 1 else { throw AltiumImportError.severalBoards(url.path, found.map(\.lastPathComponent)) }
        let data: Data
        do { data = try Data(contentsOf: found[0]) } catch { throw AltiumImportError.unreadable(found[0].path, String(describing: error)) }
        return try board(pcbDoc: data, named: found[0].lastPathComponent)
    }

    /// Reads a board from a `.PcbDoc`'s contents; `named` is the file's name.
    public static func board(pcbDoc: Data, named name: String) throws -> Board {
        let stem = (name as NSString).deletingPathExtension
        do {
            var builder = try AltiumBoardBuilder(document: AltiumPCBDocument(data: pcbDoc))
            var board = try builder.board()
            board.source = Source(format: formatID, formatVersion: builder.formatVersion, name: stem,
                                  files: [SourceFile(path: name, sha256: SHA256.hex(pcbDoc))], notes: builder.notes)
            return board
        } catch let error as CompoundFile.Error {
            throw AltiumImportError.invalid(name, error.description)
        }
    }
}

/// Altium's internal unit, 1/10 000 mil, in nanometres.
let nmPerUnit = 2.54
func nm(_ units: Int32) -> Int64 { Int64((Double(units) * nmPerUnit).rounded()) }
func nm(_ units: Double) -> Int64 { Int64((units * nmPerUnit).rounded()) }
func point(_ p: AltiumPoint) -> Point { Point(nm(p.x), nm(p.y)) }

struct AltiumBoardBuilder {
    let document: AltiumPCBDocument
    let record: AltiumRecord
    let primitives: AltiumPrimitives
    var notes: [String] = []
    var formatVersion = "PCB 6.0"

    /// One copper layer of the stack, top first.
    struct Layer {
        var name: String
        /// Altium's primitive layer number: 1–32 signal layers, 39–54 internal planes.
        var byte: UInt8
        var isPlane: Bool { byte >= 39 }
        var planeNet: String?
        var pullback: Int64?
        var thickness: Int64?
    }
    var layers: [Layer] = []
    var dielectrics: [Dielectric] = []
    var layerByByte: [UInt8: Layer] = [:]
    var netNames: [String] = []
    /// Polygons6 records, in order: primitives refer to them by index.
    var polygons: [AltiumRecord] = []
    var rules: [AltiumRecord] = []

    init(document: AltiumPCBDocument) throws {
        self.document = document
        guard let board = try document.properties("Board6").first else { throw CompoundFile.Error("the file has no Board6 record") }
        record = board
        primitives = try document.primitives()
        if document.file.contains("FileHeader"), let header = try? document.file.stream("FileHeader") {
            let text = String(decoding: header.dropFirst(4).prefix(64), as: UTF8.self)
            if let range = text.range(of: #"PCB \d+(\.\d+)?"#, options: .regularExpression) { formatVersion = String(text[range]) }
        }
    }

    // MARK: Board

    mutating func board() throws -> Board {
        readStack()
        netNames = uniqued(try document.properties("Nets6").enumerated().map { i, r in r.text("NAME") ?? "Net\(i)" })
        polygons = try document.properties("Polygons6")
        rules = try document.properties("Rules6").filter { $0.bool("ENABLED") }
            .sorted { ($0.int("PRIORITY") ?? 0) < ($1.int("PRIORITY") ?? 0) }
        let outline = boardOutline()
        var parts = try components()
        let tracks = tracks()
        let vias = vias()
        var zones = pours()
        let planeZones = planes(outline: outline, pads: parts.pads, vias: vias)
        zones += planeZones
        parts.pads = Self.joinPlanes(parts.pads, planeZones)
        var otherCopper = parts.freeCopper + artwork()
        otherCopper.sort { $0.kind.rawValue != $1.kind.rawValue ? $0.kind.rawValue < $1.kind.rawValue : NaturalOrder.less($0.name, $1.name) }
        let classes = try netClasses()
        let designRules = designRules(classes: classes)
        var used = Set(netNames)
        for pad in parts.pads { if let n = pad.net { used.insert(n) } }
        let index = Dictionary(netNames.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let nets = used.sorted(by: NaturalOrder.less).map { name in
            BoardModel.Net(name: name, netClass: designRules.assignments[name] ?? classes.membership[name], nativeID: index[name].map(String.init))
        }
        let total = layers.reduce(Int64(0)) { $0 + ($1.thickness ?? 0) } + dielectrics.reduce(Int64(0)) { $0 + ($1.thickness ?? 0) }
        let complete = layers.allSatisfy { $0.thickness != nil } && dielectrics.allSatisfy { $0.thickness != nil } && dielectrics.count == layers.count - 1
        let stackup = Stackup(totalThickness: complete && total > 0 ? total : nil,
                              copperThickness: Dictionary(layers.compactMap { l in l.thickness.map { (l.name, $0) } }, uniquingKeysWith: { a, _ in a }),
                              dielectrics: dielectrics)
        notes.append("Pour copper is Altium's saved pour; repour polygons before assessing a board changed since they were last poured.")
        return Board(source: Source(format: AltiumImporter.formatID, formatVersion: formatVersion, name: "", files: []),
                     outline: outline, copperLayers: layers.map(\.name), stackup: stackup, components: parts.components, nets: nets,
                     pads: parts.pads, tracks: tracks, vias: vias, zones: zones, otherCopper: otherCopper, rules: designRules.rules)
    }

    func layer(_ byte: UInt8) -> String? { layerByByte[byte]?.name }
    func net(_ index: Int?) -> String? { index.flatMap { netNames.indices.contains($0) ? netNames[$0] : nil } }
    var signalLayers: [String] { layers.filter { !$0.isPlane }.map(\.name) }

    // MARK: Layer stack

    /// Copper layers and dielectrics in physical order: Altium's V9 stack, or for older files the V7 chain of
    /// `LAYERnNEXT` links from the top layer.
    mutating func readStack() {
        var stack: [Int: [String: String]] = [:]
        for key in record.keys where key.hasPrefix("V9_STACK_LAYER") {
            let rest = key.dropFirst("V9_STACK_LAYER".count)
            let digits = rest.prefix { $0.isNumber }
            guard let index = Int(digits) else { continue }
            let field = String(rest.dropFirst(digits.count).drop { $0 == "_" })
            if !field.hasPrefix("{") { stack[index, default: [:]][field] = record.text(key) }
        }
        func mils(_ text: String?) -> Int64? {
            var r = AltiumRecord()
            r["V"] = text
            return r.nm("V").flatMap { $0 > 0 ? $0 : nil }
        }
        func dielectric(_ fields: [String: String]) -> Dielectric {
            Dielectric(material: fields["DIELMATERIAL"].flatMap { $0.isEmpty ? nil : $0 } ?? (fields["DIELTYPE"] == "2" ? "prepreg" : "core"),
                       thickness: mils(fields["DIELHEIGHT"]), dielectricConstant: fields["DIELCONST"].flatMap(Double.init).flatMap { $0 > 1 ? $0 : nil })
        }
        var entries: [(layer: Layer?, dielectric: Dielectric?)] = []
        if !stack.isEmpty {
            for index in stack.keys.sorted() {
                let fields = stack[index]!
                let id = Int(fields["LAYERID"] ?? "") ?? 0
                let high = id >> 16, low = id & 0xFFFF
                if high == 0x0100 {
                    let byte = UInt8(low == 0xFFFF ? 32 : min(low, 31))
                    entries.append((Layer(name: fields["NAME"] ?? "", byte: byte, thickness: mils(fields["COPTHICK"])), nil))
                } else if high == 0x0101, (1...16).contains(low) {
                    let net = fields["NETNAME"] ?? record.text("PLANE\(low)NETNAME")
                    let pullback = mils(fields["PULLBACKDISTANCE"]) ?? record.nm("V9_CACHE_LAYER\(50 + low)_PULLBACKDISTANCE")
                    entries.append((Layer(name: fields["NAME"] ?? "", byte: UInt8(38 + low), planeNet: net == "(No Net)" ? nil : net,
                                          pullback: pullback, thickness: mils(fields["COPTHICK"])), nil))
                } else if fields["DIELHEIGHT"] != nil, fields["DIELTYPE"] != "3" {
                    entries.append((nil, dielectric(fields)))
                }
            }
        } else {
            // V7: LAYERn fields, with NEXT linking the stack from the top layer (1) down to the bottom layer (32).
            var byte = 1, seen = Set<Int>()
            while byte != 0, seen.insert(byte).inserted {
                let isPlane = (39...54).contains(byte)
                if (1...32).contains(byte) || isPlane {
                    let net = isPlane ? record.text("PLANE\(byte - 38)NETNAME") : nil
                    entries.append((Layer(name: record.text("LAYER\(byte)NAME") ?? "", byte: UInt8(byte), planeNet: net == "(No Net)" ? nil : net,
                                          pullback: isPlane ? record.nm("LAYER\(byte)PULLBACKDISTANCE") : nil,
                                          thickness: mils(record.text("LAYER\(byte)COPTHICK"))), nil))
                    if byte != 32, record.text("LAYER\(byte)DIELHEIGHT") != nil {
                        entries.append((nil, dielectric(["DIELHEIGHT": record.text("LAYER\(byte)DIELHEIGHT") ?? "",
                                                         "DIELCONST": record.text("LAYER\(byte)DIELCONST") ?? "",
                                                         "DIELMATERIAL": record.text("LAYER\(byte)DIELMATERIAL") ?? "",
                                                         "DIELTYPE": record.text("LAYER\(byte)DIELTYPE") ?? ""])))
                    }
                }
                if byte == 32 { break }
                byte = record.int("LAYER\(byte)NEXT") ?? 0
            }
        }
        var copper = entries.compactMap(\.layer)
        if copper.isEmpty { copper = [Layer(name: "Top Layer", byte: 1), Layer(name: "Bottom Layer", byte: 32)] }
        // Dielectrics between the outer copper layers; mask and overlay layers lie outside them.
        if let first = entries.firstIndex(where: { $0.layer != nil }), let last = entries.lastIndex(where: { $0.layer != nil }) {
            dielectrics = entries[first...last].compactMap(\.dielectric)
        }
        let names = uniqued(copper.map { l in
            l.name.isEmpty ? (l.byte == 1 ? "Top Layer" : l.byte == 32 ? "Bottom Layer" : l.isPlane ? "Internal Plane \(l.byte - 38)" : "Mid-Layer \(l.byte - 1)") : l.name
        })
        for i in copper.indices { copper[i].name = names[i] }
        layers = copper
        layerByByte = Dictionary(copper.map { ($0.byte, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The copper layers from one Altium layer number to another, inclusive, in stack order; all of them when either
    /// end is not a copper layer of the stack.
    func span(_ a: UInt8, _ b: UInt8) -> [String] {
        guard let i = layers.firstIndex(where: { $0.byte == a }), let j = layers.firstIndex(where: { $0.byte == b }) else { return layers.map(\.name) }
        return layers[min(i, j)...max(i, j)].map(\.name)
    }

    // MARK: Outline

    /// The board shape from Board6, with board cutouts as holes.
    mutating func boardOutline() -> Region? {
        let ring = Self.ring(record)
        guard ring.count >= 3 else {
            notes.append("The board shape has fewer than three vertices; the board has no outline.")
            return nil
        }
        let cutouts = primitives.regions.filter { $0.properties.bool("ISBOARDCUTOUT") }.map { Self.points($0.outline) }.filter { $0.count >= 3 }
        return Region(outer: ring, holes: cutouts)
    }

    /// A `KIND/VX/VY/CX/CY/SA/EA` outline, as boards and pours store it, with arcs drawn as chords.
    static func ring(_ r: AltiumRecord) -> [Point] {
        var vertices: [(x: Double, y: Double, arc: (cx: Double, cy: Double, start: Double, end: Double)?)] = []
        var i = 0
        while let x = r.mils("VX\(i)"), let y = r.mils("VY\(i)") {
            var arc: (Double, Double, Double, Double)?
            if r.int("KIND\(i)") == 1, let cx = r.mils("CX\(i)"), let cy = r.mils("CY\(i)"), let sa = r.double("SA\(i)"), let ea = r.double("EA\(i)") {
                arc = (cx * 25_400, cy * 25_400, sa, ea)
            }
            vertices.append((x * 25_400, y * 25_400, arc))
            i += 1
        }
        if vertices.count > 1, let first = vertices.first, let last = vertices.last, abs(first.x - last.x) < 1, abs(first.y - last.y) < 1 {
            vertices.removeLast()
        }
        var points: [Point] = []
        for (k, v) in vertices.enumerated() {
            points.append(Point(Int64(v.x.rounded()), Int64(v.y.rounded())))
            guard let arc = v.arc else { continue }
            let next = vertices[(k + 1) % vertices.count]
            let r = hypot(v.x - arc.cx, v.y - arc.cy)
            // The arc runs counter-clockwise from SA to EA; this vertex is whichever end it is nearer.
            let from = atan2(v.y - arc.cy, v.x - arc.cx), to = atan2(next.y - arc.cy, next.x - arc.cx)
            let atStart = abs(angleDifference(from * 180 / .pi, arc.start)) <= abs(angleDifference(from * 180 / .pi, arc.end))
            var sweep = to - from
            if atStart { while sweep <= 0 { sweep += 2 * .pi } } else { while sweep >= 0 { sweep -= 2 * .pi } }
            let n = segments(radius: r, sweep: abs(sweep))
            for s in 1..<max(n, 1) {
                let a = from + sweep * Double(s) / Double(n)
                points.append(Point(Int64((arc.cx + r * cos(a)).rounded()), Int64((arc.cy + r * sin(a)).rounded())))
            }
        }
        var kept: [Point] = []
        for p in points where p != kept.last { kept.append(p) }
        while kept.count > 1, kept.first == kept.last { kept.removeLast() }
        return kept
    }

    static func angleDifference(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        return d
    }

    /// The largest distance a chord may stray from its arc, nm.
    static let maxError = 5_000.0

    static func segments(radius r: Double, sweep: Double) -> Int {
        guard r > maxError else { return 1 }
        return min(360, max(1, Int((sweep / (2 * acos(1 - maxError / r))).rounded(.up))))
    }

    /// Region vertices, in Altium units, as a ring without repeated points.
    static func points(_ ring: [(x: Double, y: Double)]) -> [Point] {
        var kept: [Point] = []
        for v in ring {
            let p = Point(nm(v.x), nm(v.y))
            if p != kept.last { kept.append(p) }
        }
        while kept.count > 1, kept.first == kept.last { kept.removeLast() }
        return kept
    }

    /// An arc's points from its start angle counter-clockwise to its end angle, nm.
    static func arcPoints(_ arc: AltiumArc) -> [Point] {
        let cx = Double(arc.center.x) * nmPerUnit, cy = Double(arc.center.y) * nmPerUnit, r = Double(arc.radius) * nmPerUnit
        var sweep = (arc.endAngle - arc.startAngle).truncatingRemainder(dividingBy: 360)
        if sweep <= 0 { sweep += 360 }
        let from = arc.startAngle * .pi / 180, total = sweep * .pi / 180
        let n = segments(radius: r, sweep: total)
        var points: [Point] = []
        for s in 0...n {
            let a = from + total * Double(s) / Double(n)
            let p = Point(Int64((cx + r * cos(a)).rounded()), Int64((cy + r * sin(a)).rounded()))
            if p != points.last { points.append(p) }
        }
        if points.count == 1 { points.append(points[0]) }
        return points
    }

    /// A circle as a closed ring, nm.
    static func circle(_ c: Point, _ r: Double) -> [Point] {
        let n = max(16, segments(radius: r, sweep: 2 * .pi))
        return (0..<n).map { i in
            let a = 2 * .pi * Double(i) / Double(n)
            return Point(c.x + Int64((r * cos(a)).rounded()), c.y + Int64((r * sin(a)).rounded()))
        }
    }

    /// The outline of a stroke from `a` to `b`, `width` wide, with square ends half the width long.
    static func stroke(_ a: Point, _ b: Point, width: Int64) -> [Point] {
        let dx = Double(b.x - a.x), dy = Double(b.y - a.y), len = hypot(dx, dy), h = Double(width) / 2
        let (ux, uy) = len > 0 ? (dx / len, dy / len) : (1.0, 0.0)
        func at(_ p: Point, _ along: Double, _ across: Double) -> Point {
            Point(p.x + Int64((ux * along - uy * across).rounded()), p.y + Int64((uy * along + ux * across).rounded()))
        }
        return [at(a, -h, -h), at(b, h, -h), at(b, h, h), at(a, -h, h)]
    }

    // MARK: Components and pads

    struct Parts {
        var components: [Component] = []
        var pads: [Pad] = []
        /// Pads that belong to no component: plated holes and copper lands.
        var freeCopper: [CopperFeature] = []
    }

    mutating func components() throws -> Parts {
        let records = try document.properties("Components6")
        var designators: [Int: String] = [:], comments: [Int: String] = [:]
        for text in primitives.texts {
            guard let c = text.common.component else { continue }
            if text.isDesignator, designators[c] == nil { designators[c] = text.text }
            if text.isComment, comments[c] == nil { comments[c] = text.text }
        }
        var padsByComponent: [Int: [Int]] = [:]
        var free: [Int] = []
        for (i, pad) in primitives.pads.enumerated() where pad.isCopper {
            if let c = pad.common.component, records.indices.contains(c) { padsByComponent[c, default: []].append(i) } else { free.append(i) }
        }
        // Custom pad shapes: copper regions tied to a pad by its 1-based PADINDEX.
        var customShapes: [Int: [AltiumRegion]] = [:]
        for region in primitives.regions where region.isCopper && region.common.polygon == nil {
            guard let index = region.properties.int("PADINDEX"), primitives.pads.indices.contains(index - 1),
                  region.common.layer == primitives.pads[index - 1].common.layer else { continue }
            customShapes[index - 1, default: []].append(region)
        }

        var result = Parts()
        let placed = records.indices.filter { padsByComponent[$0] != nil }
        let padless = records.count - placed.count
        if padless > 0 { notes.append("\(counted(padless, "component")) without copper pads (logos, graphics) \(padless == 1 ? "is not a part" : "are not parts").") }
        let refs = uniqued(placed.map { designators[$0] ?? records[$0].text("SOURCEDESIGNATOR") ?? "?" })
        var pads: [Pad] = []
        for (c, ref) in zip(placed, refs) {
            let r = records[c]
            let description = r.text("SOURCEDESCRIPTION")
            let comment = comments[c].flatMap { $0.hasPrefix("=") || $0.hasPrefix(".") ? nil : $0 }
            result.components.append(Component(
                refdes: ref, value: description ?? comment, footprint: r.text("PATTERN") ?? "",
                manufacturer: nil, mpn: r.text("SOURCELIBREFERENCE"),
                side: r.text("LAYER")?.uppercased() == "BOTTOM" ? .bottom : .top,
                position: Point(r.nm("X") ?? 0, r.nm("Y") ?? 0), rotation: r.double("ROTATION") ?? 0,
                sheet: r.text("SOURCEHIERARCHICALPATH"), nativeID: r.text("UNIQUEID"),
                values: Self.values(description, refdes: ref)))
            var unnumbered = 0
            let own = padsByComponent[c]!.map { i -> Pad in
                let number = primitives.pads[i].name
                if number.isEmpty { unnumbered += 1 }
                return pad(i, name: number.isEmpty ? "\(ref).NP\(unnumbered)" : "\(ref).\(number)", component: ref, custom: customShapes[i] ?? [])
            }
            pads += Pad.markingExposed(own)
        }
        // Pad names must be unique; a number used twice in one part gets a suffix.
        pads.sort { NaturalOrder.less($0.name, $1.name) }
        let names = uniqued(pads.map(\.name))
        for i in pads.indices { pads[i].name = names[i] }
        result.pads = pads

        var dropped = 0
        for (k, i) in free.enumerated() {
            let p = pad(i, name: "", component: "", custom: customShapes[i] ?? [])
            guard let first = p.shapes.first else { dropped += 1; continue }
            let hole = p.kind == .throughHole
            let layers = Array(Set(p.shapes.filter { $0.shape == first.shape }.flatMap(\.layers)))
            let ordered = self.layers.map(\.name).filter(layers.contains)
            result.freeCopper.append(CopperFeature(name: "free pad \(k + 1)", kind: hole ? .platedHole : .artwork, net: p.net,
                                                   layers: ordered, shape: first.shape, joinsLayers: hole && ordered.count > 1))
        }
        if !free.isEmpty {
            notes.append("\(counted(free.count, "pad")) outside components \(free.count == 1 ? "is" : "are") read as plated holes and copper lands"
                         + (dropped > 0 ? "; \(dropped) without copper \(dropped == 1 ? "is" : "are") left out." : "."))
        }
        return result
    }

    /// One pad's copper on every signal layer it reaches; `joinPlanes` adds the internal planes.
    func pad(_ index: Int, name: String, component: String, custom: [AltiumRegion]) -> Pad {
        let p = primitives.pads[index]
        let position = point(p.position)
        let drilled = p.holeSize > 0
        let kind: Pad.Kind = !drilled ? .smd : p.plated ? .throughHole : .mechanical
        // Stack index per layer: 0 top, 1–30 mid layers, 31 bottom.
        func copper(_ byte: UInt8) -> (size: AltiumPoint, shape: UInt8, index: Int) {
            switch byte {
            case 1: return (p.topSize, p.topShape, 0)
            case 32: return (p.bottomSize, p.bottomShape, 31)
            default:
                let mid = Int(byte) - 1
                if p.stackMode == 2, let stack = p.stack, (1...29).contains(mid) { return (stack.innerSizes[mid - 1], stack.innerShapes[mid - 1], mid) }
                return (p.midSize, p.midShape, mid)
            }
        }
        var bytes: [UInt8]
        if p.common.layer == 74 || drilled {
            bytes = layers.filter { !$0.isPlane }.map(\.byte)
        } else {
            bytes = layerByByte[p.common.layer].map { [$0.byte] } ?? []
        }
        var groups: [(shape: Shape, layers: [String])] = []
        func add(_ shape: Shape, _ layer: String) {
            if let g = groups.firstIndex(where: { $0.shape == shape }) { groups[g].layers.append(layer) } else { groups.append((shape, [layer])) }
        }
        for byte in bytes {
            guard let layer = layer(byte) else { continue }
            let c = copper(byte)
            let offset = p.stack?.holeOffsets[c.index] ?? AltiumPoint(x: 0, y: 0)
            guard let shape = padShape(p, size: c.size, code: c.shape, index: c.index, offset: offset, at: position) else { continue }
            // Unplated holes keep only copper that reaches past the hole.
            if kind == .mechanical, max(c.size.x, c.size.y) <= p.holeSize { continue }
            add(shape, layer)
        }
        for region in custom {
            if let layer = layer(region.common.layer) { add(Shape(core: Self.points(region.outline), radius: 0), layer) }
        }
        let shapes = groups.map { LayerShape(layers: $0.layers, shape: $0.shape) }
        let number = p.name
        return Pad(name: name, component: component, number: number,
                   net: kind == .mechanical && shapes.isEmpty ? nil : net(p.common.net), kind: kind, position: position,
                   drill: drilled ? nm(p.holeSize) : nil, shapes: shapes,
                   joinsLayers: kind == .throughHole && shapes.flatMap(\.layers).count > 1, nativeID: nil,
                   exposed: ["EP", "EPAD", "PAD", "TAB"].contains(number.uppercased()))
    }

    /// A plated through-hole pad joins each internal plane that carries its net, as Altium's plane connection does:
    /// its smallest land is added on that plane. Pads of other nets have no copper there, only the plane's clearance.
    static func joinPlanes(_ pads: [Pad], _ planes: [Zone]) -> [Pad] {
        var netsByPlane: [String: Set<String>] = [:]
        for z in planes { if let n = z.net { netsByPlane[z.layer, default: []].insert(n) } }
        guard !netsByPlane.isEmpty else { return pads }
        return pads.map { pad in
            guard pad.kind == .throughHole, let net = pad.net, let inner = pad.shapes.min(by: { $0.shape.area < $1.shape.area }) else { return pad }
            let joined = netsByPlane.keys.sorted().filter { netsByPlane[$0]!.contains(net) }
            guard !joined.isEmpty else { return pad }
            var result = pad
            result.shapes.append(LayerShape(layers: joined, shape: inner.shape))
            return result
        }
    }

    /// One layer's pad copper. Shape codes: 1 round (an obround when not square), 2 rectangle, 3 octagon; an
    /// alternate shape of 9 in the stack is a rounded rectangle.
    func padShape(_ p: AltiumPad, size: AltiumPoint, code: UInt8, index: Int, offset: AltiumPoint, at centre: Point) -> Shape? {
        let w = Double(size.x) * nmPerUnit, h = Double(size.y) * nmPerUnit
        guard w > 0, h > 0 else { return nil }
        let ox = Double(offset.x) * nmPerUnit, oy = Double(offset.y) * nmPerUnit
        func inset(_ r: Double) -> (core: [(Double, Double)], radius: Double) {
            let hw = max(0, w / 2 - r), hh = max(0, h / 2 - r)
            if hw < 1 && hh < 1 { return ([(0, 0)], r) }
            if hw < 1 { return ([(0, -hh), (0, hh)], r) }
            if hh < 1 { return ([(-hw, 0), (hw, 0)], r) }
            return ([(-hw, -hh), (hw, -hh), (hw, hh), (-hw, hh)], r)
        }
        let local: (core: [(Double, Double)], radius: Double)
        if let stack = p.stack, stack.alternateShapes[index] == 9 {
            local = inset(min(w, h) * min(0.5, Double(stack.cornerRadiusPercent[index]) / 200))
        } else {
            switch code {
            case 1: local = inset(min(w, h) / 2)
            case 3:
                let hw = w / 2, hh = h / 2, c = min(w, h) / 4
                local = ([(hw - c, -hh), (hw, -hh + c), (hw, hh - c), (hw - c, hh), (-hw + c, hh), (-hw, hh - c), (-hw, -hh + c), (-hw + c, -hh)], 0)
            default: local = inset(0)
            }
        }
        let a = p.rotation * .pi / 180, cs = cos(a), sn = sin(a)
        let core = local.core.map { (x, y) -> Point in
            let lx = x + ox, ly = y + oy
            return Point(centre.x + Int64((lx * cs - ly * sn).rounded()), centre.y + Int64((lx * sn + ly * cs).rounded()))
        }
        return Shape(core: core, radius: Int64(local.radius.rounded()))
    }

    /// Resistance, capacitance or inductance stated in a part's description ("RES SMD 8.2M OHM 1%", "CAP CER 0.1UF").
    static func values(_ description: String?, refdes: String) -> [String: Double] {
        guard let text = description?.uppercased() else { return [:] }
        let prefix = refdes.prefix { $0.isLetter }.uppercased()
        func quantity(_ pattern: String, _ multipliers: [String: Double]) -> Double? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let n = Range(m.range(at: 1), in: text).flatMap({ Double(text[$0]) }),
                  let u = Range(m.range(at: 2), in: text).map({ String(text[$0]) }) else { return nil }
            return multipliers[u].map { n * $0 }
        }
        switch prefix {
        case "R":
            return quantity(#"(?<![\d.])(\d+(?:\.\d+)?)\s*([KMG]?)\s*(?:OHM|Ω)"#, ["": 1, "K": 1e3, "M": 1e6, "G": 1e9]).map { ["resistance": $0] } ?? [:]
        case "C":
            return quantity(#"(?<![\d.])(\d+(?:\.\d+)?)\s*([PNUµM])F\b"#, ["P": 1e-12, "N": 1e-9, "U": 1e-6, "µ": 1e-6, "M": 1e-3]).map { ["capacitance": $0] } ?? [:]
        case "L":
            return quantity(#"(?<![\d.])(\d+(?:\.\d+)?)\s*([NUµM])H\b"#, ["N": 1e-9, "U": 1e-6, "µ": 1e-6, "M": 1e-3]).map { ["inductance": $0] } ?? [:]
        default:
            return [:]
        }
    }

    // MARK: Tracks and vias

    mutating func tracks() -> [TrackSegment] {
        var result: [TrackSegment] = []
        var count = 0
        for t in primitives.tracks where t.common.polygon == nil && t.common.component == nil {
            guard let layer = layer(t.common.layer), !(layerByByte[t.common.layer]?.isPlane ?? true) else { continue }
            count += 1
            result.append(TrackSegment(track: "T\(count)", index: 0, layer: layer, net: net(t.common.net), width: nm(t.width),
                                       start: point(t.start), end: point(t.end), arc: false))
        }
        for a in primitives.arcs where a.common.polygon == nil && a.common.component == nil {
            guard let layer = layer(a.common.layer), !(layerByByte[a.common.layer]?.isPlane ?? true) else { continue }
            count += 1
            let points = Self.arcPoints(a)
            for (p, q) in zip(points, points.dropFirst()) {
                result.append(TrackSegment(track: "T\(count)", index: 0, layer: layer, net: net(a.common.net), width: nm(a.width),
                                           start: p, end: q, arc: true))
            }
        }
        return result
    }

    mutating func vias() -> [BoardModel.Via] {
        var blind = 0
        let result = primitives.vias.enumerated().map { i, v -> BoardModel.Via in
            let layers = span(v.startLayer, v.endLayer)
            if layers.count < self.layers.count { blind += 1 }
            return BoardModel.Via(name: "V\(i + 1)", net: net(v.common.net), position: point(v.position), drill: nm(v.holeSize), diameter: nm(v.diameter),
                       layers: layers, tentedTop: v.tentedTop, tentedBottom: v.tentedBottom)
        }
        if blind > 0 { notes.append("\(counted(blind, "via")) \(blind == 1 ? "is" : "are") blind or buried, spanning only some copper layers.") }
        return result
    }

    // MARK: Pours

    /// The layer a Polygons6 record names: TOP, BOTTOM, MIDn or PLANEn.
    func polygonLayer(_ r: AltiumRecord) -> UInt8? {
        let name = r.text("LAYER")?.uppercased() ?? ""
        if name == "TOP" { return 1 }
        if name == "BOTTOM" { return 32 }
        if name.hasPrefix("MID"), let n = Int(name.dropFirst(3)), (1...30).contains(n) { return UInt8(n + 1) }
        if name.hasPrefix("PLANE"), let n = Int(name.dropFirst(5)), (1...16).contains(n) { return UInt8(38 + n) }
        return nil
    }

    /// A polygon's name; Altium writes some as comma-separated character codes.
    static func polygonName(_ r: AltiumRecord, index: Int) -> String {
        guard let raw = r.text("NAME") else { return "Polygon \(index + 1)" }
        let codes = raw.split(separator: ",").compactMap { UInt32($0) }
        if codes.count == raw.split(separator: ",").count, !codes.isEmpty {
            let decoded = String(String.UnicodeScalarView(codes.compactMap(Unicode.Scalar.init)))
            if !decoded.isEmpty { return decoded }
        }
        return raw
    }

    /// Signal-layer pours with the copper Altium saved for them: solid regions, or the tracks and arcs of a hatched pour.
    mutating func pours() -> [Zone] {
        var regions: [Int: [Region]] = [:]
        for region in primitives.regions where region.isCopper {
            guard let p = region.common.polygon else { continue }
            let outer = Self.points(region.outline)
            guard outer.count >= 3 else { continue }
            regions[p, default: []].append(Region(outer: outer, holes: region.holes.map(Self.points).filter { $0.count >= 3 }))
        }
        for t in primitives.tracks {
            guard let p = t.common.polygon else { continue }
            regions[p, default: []].append(Region(outer: Self.stroke(point(t.start), point(t.end), width: nm(t.width))))
        }
        for a in primitives.arcs {
            guard let p = a.common.polygon else { continue }
            let points = Self.arcPoints(a)
            for (s, e) in zip(points, points.dropFirst()) { regions[p, default: []].append(Region(outer: Self.stroke(s, e, width: nm(a.width)))) }
        }
        var zones: [Zone] = [], names: [String] = []
        var shelved = 0, unpoured = 0, elsewhere = 0
        for (i, r) in polygons.enumerated() {
            let type = r.text("POLYGONTYPE")?.lowercased() ?? "polygon"
            guard type == "polygon" else { continue }
            guard let byte = polygonLayer(r), let layer = layer(byte), !(layerByByte[byte]?.isPlane ?? true) else { elsewhere += 1; continue }
            let fill = regions[i] ?? []
            // A pour of no net that removes dead copper rightly pours nothing.
            if fill.isEmpty, r.bool("SHELVED") { shelved += 1 } else if fill.isEmpty, net(r.int("NET")) != nil { unpoured += 1 }
            names.append(Self.polygonName(r, index: i))
            zones.append(Zone(name: "", layer: layer, net: net(r.int("NET")), outline: Self.ring(r), fill: fill))
        }
        for (i, name) in uniqued(names).enumerated() { zones[i].name = name }
        if shelved > 0 { notes.append("\(counted(shelved, "polygon pour")) \(shelved == 1 ? "is shelved and carries" : "are shelved and carry") no copper; restore and repour in Altium to assess \(shelved == 1 ? "it" : "them").") }
        if unpoured > 0 { notes.append("\(counted(unpoured, "polygon pour")) \(unpoured == 1 ? "has" : "have") no saved copper; repour in Altium and save before assessing.") }
        if elsewhere > 0 { notes.append("\(counted(elsewhere, "polygon pour")) on layers outside the copper stack \(elsewhere == 1 ? "is" : "are") left out.") }
        return zones
    }

    // MARK: Internal planes

    /// Each internal plane as zones: one per split-plane region, or one of the plane's net over the board less the
    /// plane's pullback. Holes of other nets get Altium's plane clearance; split lines, fills and regions drawn on the
    /// plane are voids.
    mutating func planes(outline: Region?, pads: [Pad], vias: [BoardModel.Via]) -> [Zone] {
        let planes = layers.filter(\.isPlane)
        guard !planes.isEmpty else { return [] }
        let clearance = rule("PlaneClearance").flatMap { $0.nm("CLEARANCE") } ?? 508_000
        let general = rule("Clearance").flatMap { $0.nm("GAP") } ?? 0
        // Anti-pads: every hole through the stack, with the radius it clears in a plane of another net.
        var holes: [(position: Point, radius: Double, net: String?, layers: Set<String>)] = []
        for pad in pads {
            guard let drill = pad.drill else { continue }
            holes.append((pad.position, Double(drill) / 2 + Double(clearance), pad.net, Set(layers.filter(\.isPlane).map(\.name))))
        }
        for via in vias {
            holes.append((via.position, max(Double(via.drill) / 2 + Double(clearance), Double(via.diameter) / 2 + Double(general)), via.net, Set(via.layers)))
        }
        for p in primitives.pads where p.common.component == nil && p.holeSize > 0 {
            holes.append((point(p.position), Double(nm(p.holeSize)) / 2 + Double(clearance), net(p.common.net), Set(layers.filter(\.isPlane).map(\.name))))
        }
        var zones: [Zone] = []
        var empty: [String] = [], drawn: [String] = [], failed: [String] = []
        for plane in planes {
            var voids: [[Point]] = []
            for t in primitives.tracks where t.common.layer == plane.byte { voids.append(Self.stroke(point(t.start), point(t.end), width: nm(t.width))) }
            for a in primitives.arcs where a.common.layer == plane.byte {
                let points = Self.arcPoints(a)
                for (s, e) in zip(points, points.dropFirst()) { voids.append(Self.stroke(s, e, width: nm(a.width))) }
            }
            for f in primitives.fills where f.common.layer == plane.byte { voids.append(Self.fill(f)) }
            for r in primitives.regions where r.common.layer == plane.byte && r.common.polygon == nil { voids.append(Self.points(r.outline)) }

            // Each area of the plane: its name, net, outline and the copper before holes of other nets are cleared.
            var areas: [(name: String, net: String, outline: [Point], copper: PCBPolygonGeometry)] = []
            let splits = polygons.enumerated().filter { polygonLayer($0.element) == plane.byte && ($0.element.text("POLYGONTYPE")?.lowercased().contains("split") ?? false) }
            do {
                if !splits.isEmpty {
                    for (i, r) in splits {
                        guard let n = net(r.int("NET")) else { continue }
                        let ring = Self.ring(r)
                        if ring.count >= 3 { areas.append((Self.polygonName(r, index: i), n, ring, try Self.geometry(ring))) }
                    }
                } else if let n = plane.planeNet, let outline {
                    let pullback = Double(plane.pullback ?? 508_000) / 1e9
                    let copper = try Self.geometry(outline.outer).subtracting(Self.rawGeometry(outline.holes)).offset(-pullback)
                    areas.append((plane.name, n, outline.outer, copper))
                }
                if areas.isEmpty { empty.append(plane.name); continue }
                for area in areas {
                    guard let box = Box(area.outline) else { continue }
                    var cut = voids
                    for h in holes where h.net != area.net && h.layers.contains(plane.name) {
                        let r = Int64(h.radius.rounded(.up))
                        guard h.position.x + r >= box.minX, h.position.x - r <= box.maxX, h.position.y + r >= box.minY, h.position.y - r <= box.maxY else { continue }
                        cut.append(Self.circle(h.position, h.radius))
                    }
                    let fill = try area.copper.subtracting(Self.rawGeometry(cut)).regions.compactMap(Self.region)
                    zones.append(Zone(name: area.name, layer: plane.name, net: area.net, outline: area.outline, fill: fill))
                }
                drawn.append(plane.name)
            } catch {
                failed.append(plane.name)
            }
        }
        if !failed.isEmpty { notes.append("Internal planes (\(failed.joined(separator: ", "))) could not be drawn and carry no copper.") }
        if !drawn.isEmpty {
            notes.append("Internal planes (\(drawn.joined(separator: ", "))) are drawn from the board outline or their split regions, less the pullback "
                         + "and \(Self.mm(clearance)) mm plane clearance around holes of other nets; Altium does not save plane copper.")
        }
        if !empty.isEmpty { notes.append("Internal planes without a net (\(empty.joined(separator: ", "))) carry no copper.") }
        return zones
    }

    /// A ring as polygon geometry, in either orientation.
    static func geometry(_ ring: [Point]) throws -> PCBPolygonGeometry {
        try .polygon(ring.map { .meters(Double($0.x) / 1e9, Double($0.y) / 1e9) })
    }

    /// Rings as geometry without a Clipper pass, turned counter-clockwise so that, filled non-zero, overlapping
    /// rings unite: for subtracting many shapes at once.
    static func rawGeometry(_ rings: [[Point]]) -> PCBPolygonGeometry {
        PCBPolygonGeometry(regions: rings.filter { $0.count >= 3 }.map { ring in
            let turned = Geometry.signedArea(ring) < 0 ? Array(ring.reversed()) : ring
            return PCBPolygonRegion(rings: [turned.map { PCBIntegerPoint(x: $0.x, y: $0.y) }])
        })
    }

    static func region(_ r: PCBPolygonRegion) -> Region? {
        guard let outer = r.rings.first, outer.count >= 3 else { return nil }
        return Region(outer: outer.map { Point($0.x, $0.y) }, holes: r.rings.dropFirst().map { $0.map { Point($0.x, $0.y) } })
    }

    static func fill(_ f: AltiumFill) -> [Point] {
        let a = f.corner1, b = f.corner2
        let cx = (Double(a.x) + Double(b.x)) / 2 * nmPerUnit, cy = (Double(a.y) + Double(b.y)) / 2 * nmPerUnit
        let hw = abs(Double(b.x) - Double(a.x)) / 2 * nmPerUnit, hh = abs(Double(b.y) - Double(a.y)) / 2 * nmPerUnit
        let t = f.rotation * .pi / 180
        return [(-hw, -hh), (hw, -hh), (hw, hh), (-hw, hh)].map { (x, y) in
            Point(Int64((cx + x * cos(t) - y * sin(t)).rounded()), Int64((cy + x * sin(t) + y * cos(t)).rounded()))
        }
    }

    // MARK: Other copper

    /// Footprint tracks, arcs, fills and regions on signal layers, and free fills and regions: copper that is neither
    /// track, pad nor pour.
    mutating func artwork() -> [CopperFeature] {
        var result: [CopperFeature] = []
        var count = 0
        func signal(_ byte: UInt8) -> String? { layerByByte[byte].flatMap { $0.isPlane ? nil : $0.name } }
        func add(_ shapes: [Shape], _ layer: String, _ net: String?) {
            count += 1
            for (k, shape) in shapes.enumerated() {
                result.append(CopperFeature(name: "G\(count)" + (shapes.count > 1 ? ".\(k + 1)" : ""), kind: .artwork, net: net,
                                            layers: [layer], shape: shape, joinsLayers: false))
            }
        }
        for t in primitives.tracks where t.common.component != nil && t.common.polygon == nil {
            guard let layer = signal(t.common.layer) else { continue }
            add([Shape(core: [point(t.start), point(t.end)], radius: nm(t.width) / 2)], layer, net(t.common.net))
        }
        for a in primitives.arcs where a.common.component != nil && a.common.polygon == nil {
            guard let layer = signal(a.common.layer) else { continue }
            let points = Self.arcPoints(a)
            add(zip(points, points.dropFirst()).map { Shape(core: [$0, $1], radius: nm(a.width) / 2) }, layer, net(a.common.net))
        }
        for f in primitives.fills where f.common.polygon == nil {
            guard let layer = signal(f.common.layer) else { continue }
            add([Shape(core: Self.fill(f), radius: 0)], layer, net(f.common.net))
        }
        for r in primitives.regions where r.isCopper && r.common.polygon == nil && r.properties.int("PADINDEX") == nil {
            guard let layer = signal(r.common.layer) else { continue }
            let ring = Self.points(r.outline)
            if ring.count >= 3 { add([Shape(core: ring, radius: 0)], layer, net(r.common.net)) }
        }
        let text = primitives.texts.filter { signal($0.common.layer) != nil }.count
        if text > 0 { notes.append("\(counted(text, "text")) on copper layers \(text == 1 ? "is" : "are") not read.") }
        return result
    }

    // MARK: Rules

    /// The board-wide rule of a kind: scoped to All on both sides, the lowest priority number winning.
    func rule(_ kind: String) -> AltiumRecord? {
        rules.first { $0.text("RULEKIND") == kind && Self.isAll($0.text("SCOPE1EXPRESSION")) && Self.isAll($0.text("SCOPE2EXPRESSION")) }
    }

    static func isAll(_ scope: String?) -> Bool { (scope ?? "All").trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("All") == .orderedSame }

    /// Net names and net classes a rule scope names: `InNet('X')`, `InNetClass('Y')`, joined with `or`. Nil for any
    /// other scope.
    static func scopeTerms(_ expression: String) -> [(isClass: Bool, name: String)]? {
        var text = expression.trimmingCharacters(in: .whitespaces)
        while text.hasPrefix("("), text.hasSuffix(")") { text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces) }
        guard let regex = try? NSRegularExpression(pattern: #"^\(*\s*(InNetClass|InNet)\s*\(\s*'([^']*)'\s*\)\s*\)*$"#, options: .caseInsensitive) else { return nil }
        var terms: [(Bool, String)] = []
        for part in text.components(separatedBy: " or ").flatMap({ $0.components(separatedBy: " OR ") }) {
            let part = part.trimmingCharacters(in: .whitespaces)
            guard let m = regex.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)),
                  let kind = Range(m.range(at: 1), in: part), let name = Range(m.range(at: 2), in: part) else { return nil }
            terms.append((part[kind].lowercased() == "innetclass", String(part[name])))
        }
        return terms.isEmpty ? nil : terms
    }

    struct NetClasses {
        /// Class name → member nets (Classes6 kind 0, superclasses left out).
        var members: [String: [String]] = [:]
        /// Net → the first class, by name, that lists it.
        var membership: [String: String] = [:]
    }

    func netClasses() throws -> NetClasses {
        var result = NetClasses()
        for r in try document.properties("Classes6") where r.int("KIND") == 0 && !r.bool("SUPERCLASS") {
            guard let name = r.text("NAME") else { continue }
            var members: [String] = [], i = 0
            while let m = r.text("M\(i)") { members.append(m); i += 1 }
            result.members[name] = members
        }
        for name in result.members.keys.sorted(by: NaturalOrder.less) {
            for net in result.members[name]! where result.membership[net] == nil { result.membership[net] = name }
        }
        return result
    }

    struct Rules {
        var rules: DesignRules
        /// Net → the class made from the scoped rules that cover it.
        var assignments: [String: String]
    }

    /// Board-wide rules set the limits. Clearance and width rules scoped to nets or net classes become net classes,
    /// a net joining the highest-priority scope that names it. Rules with other scopes (a layer, a component, a query)
    /// cannot be placed on nets: one that allows less than the board-wide rule lowers the board's minimum, and the
    /// board-wide value becomes the preferred one.
    mutating func designRules(classes: NetClasses) -> Rules {
        let width = rule("Width")
        var clearance = DimensionRule(minimum: rule("Clearance")?.nm("GAP") ?? 0, preferred: nil)
        var trackWidth = DimensionRule(minimum: width?.nm("MINLIMIT") ?? 0, preferred: width.flatMap { $0.nm("PREFEREDWIDTH") ?? $0.nm("PREFERREDWIDTH") })
        var lowered: [String] = []
        var order: [String] = [], byScope: [String: (clearance: AltiumRecord?, width: AltiumRecord?)] = [:]
        for r in rules where !(Self.isAll(r.text("SCOPE1EXPRESSION")) && Self.isAll(r.text("SCOPE2EXPRESSION"))) {
            let kind = r.text("RULEKIND") ?? ""
            guard ["Clearance", "Width"].contains(kind) else { continue }
            guard let scope = r.text("SCOPE1EXPRESSION"), Self.scopeTerms(scope) != nil, Self.isAll(r.text("SCOPE2EXPRESSION")) else {
                let name = "\(r.text("NAME") ?? kind) (\(r.text("SCOPE1EXPRESSION") ?? "All")\(Self.isAll(r.text("SCOPE2EXPRESSION")) ? "" : " to " + (r.text("SCOPE2EXPRESSION") ?? "")))"
                if kind == "Clearance", let gap = r.nm("GAP"), gap > 0, gap < clearance.minimum || clearance.minimum == 0 {
                    clearance = DimensionRule(minimum: gap, preferred: clearance.preferred ?? (clearance.minimum > 0 ? clearance.minimum : nil))
                    lowered.append("\(name) \(Self.mm(gap)) mm")
                }
                if kind == "Width", let minimum = r.nm("MINLIMIT"), minimum > 0, minimum < trackWidth.minimum || trackWidth.minimum == 0 {
                    trackWidth.minimum = minimum
                    lowered.append("\(name) \(Self.mm(minimum)) mm")
                }
                continue
            }
            if byScope[scope] == nil { order.append(scope) }
            var entry = byScope[scope] ?? (nil, nil)
            if kind == "Clearance", entry.clearance == nil { entry.clearance = r }
            if kind == "Width", entry.width == nil { entry.width = r }
            byScope[scope] = entry
        }
        var netClasses: [NetClassRule] = [], assignments: [String: String] = [:]
        for scope in order {
            let terms = Self.scopeTerms(scope)!
            let entry = byScope[scope]!
            let name = terms.count == 1 && terms[0].isClass ? terms[0].name : (entry.clearance ?? entry.width)?.text("NAME") ?? scope
            netClasses.append(NetClassRule(name: name, clearance: DimensionRule(minimum: entry.clearance?.nm("GAP") ?? 0, preferred: nil),
                                           trackWidth: DimensionRule(minimum: entry.width?.nm("MINLIMIT") ?? 0,
                                                                     preferred: entry.width.flatMap { $0.nm("PREFEREDWIDTH") ?? $0.nm("PREFERREDWIDTH") })))
            for term in terms {
                for net in term.isClass ? classes.members[term.name] ?? [] : [term.name] where assignments[net] == nil { assignments[net] = name }
            }
        }
        if !lowered.isEmpty {
            notes.append("Rules scoped to other than nets or net classes set the board's minimum, with the board-wide rule as the preferred value: "
                         + lowered.joined(separator: "; ") + ".")
        }
        func positive(_ v: Int64?) -> Int64? { v.flatMap { $0 > 0 ? $0 : nil } }
        let declared = !rules.isEmpty
        if !declared { notes.append("The board has no enabled design rules.") }
        let designRules = DesignRules(
            declared: declared,
            clearance: clearance, trackWidth: trackWidth,
            minDrill: positive(rule("HoleSize")?.nm("MINLIMIT")),
            minAnnularRing: positive(rule("MinimumAnnularRing")?.nm("MINIMUMRING")),
            minHoleToHole: positive(rule("HoleToHoleClearance")?.nm("GAP")),
            minCopperToEdge: positive(rule("BoardOutlineClearance")?.nm("GAP")),
            netClasses: netClasses.sorted { $0.name < $1.name })
        return Rules(rules: designRules, assignments: assignments)
    }

    static func mm(_ nanometres: Int64) -> String {
        var s = String(format: "%.3f", Double(nanometres) / 1e6)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
}
