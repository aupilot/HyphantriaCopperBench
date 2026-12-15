import BoardModel
import CopperHash
import Foundation
import HyphantriaCore
import HyphantriaSerialization

public enum HyphantriaImportError: Error, CustomStringConvertible {
    case notAProject(String)
    case unreadable(String, String)
    case invalid(String)

    public var description: String {
        switch self {
        case .notAProject(let path): "\(path) is not a Hyphantria project (a .pcbd folder with project.yaml)"
        case .unreadable(let path, let why): "cannot read \(path): \(why)"
        case .invalid(let why): "invalid Hyphantria project: \(why)"
        }
    }
}

/// Reads a Hyphantria `.pcbd` project folder into CopperBench's board model.
/// This is the only CopperBench code that sees Hyphantria types.
public enum HyphantriaImporter {
    public static let formatID = "hyphantria"
    /// Points of one track closer than this are merged; Hyphantria keeps 1 nm stubs at pad bridges.
    public static let mergeDistance: Int64 = 10

    public static func canImport(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("project.yaml").path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }

    /// The decoded workspace and the files it was read from, sorted by path.
    public struct Loaded: Sendable {
        public var workspace: ProjectWorkspace
        public var files: [SourceFile]
        public var notes: [String]
    }

    /// Reads `project.yaml` and the documents it names. Models, PDFs and other assets are not read.
    public static func load(_ url: URL) throws -> Loaded {
        guard canImport(url) else { throw HyphantriaImportError.notAProject(url.path) }
        func read(_ path: String) throws -> (text: String, data: Data) {
            let fileURL = url.appendingPathComponent(path)
            let data: Data
            do { data = try Data(contentsOf: fileURL) } catch {
                throw HyphantriaImportError.unreadable(path, String(describing: error))
            }
            guard let text = String(data: data, encoding: .utf8) else { throw HyphantriaImportError.unreadable(path, "not UTF-8") }
            return (text, data)
        }
        let metadata = try read("project.yaml")
        let root: YAMLValue
        do { root = try YAML.parse(metadata.text) } catch { throw HyphantriaImportError.invalid("project.yaml: \(error)") }
        guard case .object(let fields) = root, case .object(let documents)? = fields["documents"] else {
            throw HyphantriaImportError.invalid("project.yaml has no documents table")
        }
        func path(_ key: String) throws -> String {
            guard case .string(let value)? = documents[key] else { throw HyphantriaImportError.invalid("project.yaml names no \(key) document") }
            return value
        }
        let references = ProjectFileReferences(schematic: try path("schematic"), pcb: try path("pcb"), parts: try path("parts"),
                                               footprints: try path("footprints"), constraints: try path("constraints"))
        do { try references.validate() } catch { throw HyphantriaImportError.invalid("\(error)") }

        var sources = ["project.yaml": metadata.text]
        var files = [SourceFile(path: "project.yaml", sha256: SHA256.hex(metadata.data))]
        for documentPath in Set([references.schematic, references.pcb, references.parts, references.footprints, references.constraints]) {
            let document = try read(documentPath)
            sources[documentPath] = document.text
            files.append(.init(path: documentPath, sha256: SHA256.hex(document.data)))
        }
        files.sort { $0.path < $1.path }

        var notes: [String] = []
        let workspace: ProjectWorkspace
        do {
            workspace = try ProjectCodec.decode(sources, validating: true)
        } catch let strict {
            do {
                workspace = try ProjectCodec.decode(sources, validating: false)
                notes.append("Project failed Hyphantria validation and was read without it: \(strict)")
            } catch {
                throw HyphantriaImportError.invalid("\(error)")
            }
        }
        return Loaded(workspace: workspace, files: files, notes: notes)
    }

    /// Loads the project, pours its copper polygons and converts it.
    public static func importBoard(_ url: URL) async throws -> Board {
        let loaded = try load(url)
        var notes = loaded.notes
        let (project, rejected) = pourable(physical(loaded.workspace.project, notes: &notes))
        let pours: PCBPourResult
        do { pours = try await PCBPourCache().calculate(project) } catch {
            throw HyphantriaImportError.invalid("pouring copper failed: \(error)")
        }
        let source = Source(format: formatID, formatVersion: ProjectWorkspace.schemaVersion,
                            name: url.standardizedFileURL.lastPathComponent, files: loaded.files)
        var board = convert(project, pours: pours, source: source)
        board.source.notes = notes + rejected.sorted().map { "Polygon left out, invalid in Hyphantria: \($0)" }
            + board.source.notes + pours.messages.sorted()
        return board
    }

    /// The board as Hyphantria's PCB editor sees it: repeated schematic sheets expanded
    /// into one component and net per instance (the app's `physicalProject`).
    public static func physical(_ project: Project, notes: inout [String]) -> Project {
        do { return try project.resolvedSheetHierarchy() } catch {
            notes.append("Sheet hierarchy could not be resolved; the board is read without it: \(error)")
            return project
        }
    }

    /// Hyphantria's pour refuses the whole board when one polygon is invalid (for example a
    /// copper polygon on a net that no longer exists). Returns the project without such
    /// polygons and a line for each one left out.
    public static func pourable(_ project: Project) -> (Project, [String]) {
        var rejected: [String] = []
        let valid = project.pcbPolygons.filter { polygon in
            do { try polygon.validate(in: project); return true } catch {
                rejected.append("\(polygon.id.rawValue) (\(polygon.layer)): \(error)")
                return false
            }
        }
        guard !rejected.isEmpty else { return (project, []) }
        var result = project
        result.pcbPolygons = valid
        return (result, rejected)
    }

    /// Converts a decoded project whose pours are already computed.
    public static func convert(_ project: Project, pours: PCBPourResult, source: Source) -> Board {
        var converter = Converter(project: project, pours: pours)
        return converter.board(source: source)
    }
}

// MARK: - Conversion

private func nmPoint(_ p: PCBPoint) -> Point { Point(nm(m: p.x.siValue), nm(m: p.y.siValue)) }
private func nmLength(_ l: Length) -> Int64 { nm(m: l.siValue) }

/// Makes names unique in a fixed order: the first keeps its name, later ones get `~2`, `~3`, …
private func uniqueNames<ID: Hashable>(_ items: [(id: ID, name: String, order: String)]) -> [ID: String] {
    var result: [ID: String] = [:]
    var used: [String: Int] = [:]
    for item in items.sorted(by: { ($0.name, $0.order) < ($1.name, $1.order) }) {
        let count = used[item.name, default: 0] + 1
        used[item.name] = count
        result[item.id] = count == 1 ? item.name : "\(item.name)~\(count)"
    }
    return result
}

private struct Converter {
    let project: Project
    let pours: PCBPourResult
    var notes: [String] = []
    var portCache: [ComponentID: [PackagePinID: LogicalPort]] = [:]

    init(project: Project, pours: PCBPourResult) {
        self.project = project
        self.pours = pours
    }

    lazy var layerOrder: [String] = {
        let layers = project.copperLayers
        if let stackup = project.pcbBoard?.stackup {
            let stacked = stackup.copper.map(\.layer).filter(layers.contains)
            if Set(stacked) == Set(layers) { return stacked }
        }
        func rank(_ layer: String) -> (Int, Int) {
            if layer == "T.Cu" || layer == "F.Cu" { return (0, 0) }
            if layer == "B.Cu" { return (2, 0) }
            let digits = layer.drop { !$0.isNumber }.prefix { $0.isNumber }
            return (1, Int(digits) ?? 0)
        }
        return layers.sorted { (rank($0).0, rank($0).1, $0) < (rank($1).0, rank($1).1, $1) }
    }()

    func ordered(_ layers: some Sequence<String>, in order: [String]) -> [String] {
        let set = Set(layers)
        return order.filter(set.contains) + set.subtracting(order).sorted()
    }

    lazy var netNames: [NetID: String] = {
        let display = project.netDisplayNames
        return uniqueNames(project.nets.map { ($0.id, display[$0.id] ?? $0.id.rawValue, $0.id.rawValue) })
    }()

    lazy var refdes: [ComponentID: String] = uniqueNames(project.components.map { ($0.id, $0.reference, $0.id.rawValue) })

    mutating func board(source: Source) -> Board {
        let order = layerOrder
        let pads = convertPads(order: order)
        var result = Board(
            source: source, outline: outline(), copperLayers: order, stackup: stackup(),
            components: components(), nets: nets(), pads: pads, tracks: tracks(), vias: vias(order: order),
            zones: zones(), otherCopper: otherCopper(order: order), rules: rules())
        result.source.notes += notes
        return result
    }

    func outline() -> Region? {
        guard let board = project.pcbBoard else { return nil }
        let outer = board.outline.flattened.map(nmPoint)
        guard outer.count >= 3 else { return nil }
        return Region(outer: outer, holes: project.boardCutouts.map { $0.flattened.map(nmPoint) }.filter { $0.count >= 3 })
    }

    func stackup() -> Stackup? {
        guard let s = project.pcbBoard?.stackup else { return nil }
        return Stackup(
            totalThickness: nmLength(s.totalThickness),
            copperThickness: Dictionary(s.copper.map { ($0.layer, nmLength($0.thickness)) }, uniquingKeysWith: { a, _ in a }),
            dielectrics: s.dielectrics.map { .init(material: $0.material, thickness: $0.thickness.map(nmLength), dielectricConstant: $0.dielectricConstant) })
    }

    mutating func components() -> [Component] {
        let byID = Dictionary(project.components.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let footprints = Dictionary(project.footprints.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let parts = Dictionary(project.parts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sheets = Dictionary(project.sheets.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var result: [Component] = []
        for placement in project.pcbPlacements {
            guard let component = byID[placement.componentID], let name = refdes[component.id] else { continue }
            let part = component.selectedPartID.flatMap { parts[$0] }
            result.append(Component(
                refdes: name, value: project.valueText(for: component),
                footprint: footprints[placement.footprintID]?.name ?? placement.footprintID.rawValue,
                manufacturer: part.map(\.manufacturer).flatMap { $0.isEmpty ? nil : $0 },
                mpn: (part?.manufacturerPartNumber ?? component.requestedPartNumber).flatMap { $0.isEmpty ? nil : $0 },
                side: placement.side == .bottom ? .bottom : .top, position: nmPoint(placement.position),
                rotation: placement.rotationDegrees, sheet: component.schematicPlacement.flatMap { sheets[$0.sheetID] },
                nativeID: component.id.rawValue, kind: kind(of: component),
                values: Self.values(part?.specifications, over: component.requirements.values)))
        }
        // Hyphantria gives a part no pads when its placed footprint is not one of its package's footprints
        // (PCBConnectivity.unresolvedPads). Tracks to such a part end in bare board, here and in Hyphantria.
        let packages = Dictionary(project.packages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var padless: [String] = []
        for placement in project.pcbPlacements {
            guard let component = byID[placement.componentID], let name = refdes[component.id],
                  let footprint = footprints[placement.footprintID] else { continue }
            let electrical = footprint.pads.filter(\.isElectrical).count
            guard electrical > 0 else { continue }
            let packageID = component.selectedPackageID ?? component.selectedPartID.flatMap { parts[$0] }?.packageID
            if packageID.flatMap({ packages[$0] })?.compatibleFootprintIDs.contains(footprint.id) != true {
                padless.append("\(name) (\(footprint.name), \(electrical) pads)")
            }
        }
        if !padless.isEmpty {
            padless.sort(by: NaturalOrder.less)
            notes.append("Parts whose placed footprint is not one of their package's footprints have no pads, as in Hyphantria; "
                + "tracks to them count as dangling: \(padless.joined(separator: ", ")).")
        }
        return result.sorted { NaturalOrder.less($0.refdes, $1.refdes) }
    }

    mutating func nets() -> [BoardModel.Net] {
        let classes = Dictionary(project.constraints.netClasses.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let assigned = Dictionary(project.constraints.netAssignments.compactMap { a in classes[a.netClassID].map { (a.netID, $0) } },
                                  uniquingKeysWith: { a, _ in a })
        let names = netNames
        return project.nets.compactMap { net in
            names[net.id].map { BoardModel.Net(name: $0, netClass: assigned[net.id], nativeID: net.id.rawValue,
                                               declared: declaration(of: net, names: names)) }
        }.sorted { NaturalOrder.less($0.name, $1.name) }
    }

    /// Hyphantria's net traits share CopperBench's vocabulary; currents and the pair partner come from the
    /// net's electrical properties and routing intent.
    func declaration(of net: HyphantriaCore.Net, names: [NetID: String]) -> NetDeclaration? {
        let currents = [net.electrical.typicalCurrent, net.electrical.maximumCurrent, net.routingIntent?.targetCurrent]
            .compactMap { $0?.value.siValue }
        let result = NetDeclaration(
            traits: Set(net.traits.map(\.rawValue)), current: currents.max(),
            voltage: net.electrical.nominalVoltage?.value.siValue,
            pairedWith: net.routingIntent?.differentialPairNetID.flatMap { names[$0] })
        return result.isEmpty ? nil : result
    }

    /// The part class: Hyphantria's own device class, else the library device's declared type.
    func kind(of component: ComponentInstance) -> ComponentKind? {
        if let generic = project.deviceClass(of: component) { return Self.kind(generic) }
        switch project.device(for: component)?.type.lowercased() {
        case "ic", "integrated_circuit", "integrated circuit": return .ic
        case "transistor": return .transistor
        case "oscillator": return .oscillator
        default: return nil
        }
    }

    static func kind(_ kind: GenericDeviceKind) -> ComponentKind? {
        switch kind {
        case .resistor: .resistor
        case .capacitor: .capacitor
        case .polarizedCapacitor: .polarizedCapacitor
        case .inductor: .inductor
        case .ferriteBead: .ferriteBead
        case .diode, .photodiode: .diode
        case .schottky: .schottky
        case .zener: .zener
        case .tvs, .bidirectionalTVS: .tvs
        case .led: .led
        case .fuse: .fuse
        case .crystal: .crystal
        case .resonator: .resonator
        case .npn, .pnp: .bjt
        case .nmos, .pmos: .mosfet
        case .njfet, .pjfet: .jfet
        case .opAmp, .comparator, .andGate, .nandGate, .orGate, .norGate, .xorGate, .inverter, .buffer: .ic
        case .connector, .connector2, .connector3, .connector4, .jumper: .connector
        case .switchSPST, .switchSPDT, .pushbutton: .switch
        case .transformer: .transformer
        case .relay: .relay
        case .cell: .battery
        case .testPoint: .testPoint
        case .netTie: .netTie
        case .mechanical: .mechanical
        case .other: .other
        case .ground, .power, .port: nil
        }
    }

    /// Values in SI units: the placed part's own specifications where it states them, else the component's requirements.
    static func values(_ part: PartSpecifications?, over required: PartSpecifications) -> [String: Double] {
        var result: [String: Double] = [:]
        for specs in [required, part].compactMap({ $0 }) {
            let entries: [(String, Double?)] = [
                ("resistance", specs.resistance?.value.siValue), ("capacitance", specs.capacitance?.value.siValue),
                ("inductance", specs.inductance?.value.siValue), ("current_rating", specs.currentRating?.value.siValue),
                ("saturation_current", specs.saturationCurrent?.value.siValue),
                ("forward_current", specs.forwardCurrent?.value.siValue), ("drain_current", specs.drainCurrent?.value.siValue),
                ("collector_current", specs.collectorCurrent?.value.siValue),
                ("voltage_rating", specs.voltageRating?.value.siValue), ("power_rating", specs.powerRating?.value.siValue),
                ("nominal_frequency", specs.nominalFrequency?.value.siValue),
            ]
            for case let (key, value?) in entries where value.isFinite { result[key] = value }
        }
        return result
    }

    /// Each package pin's logical port: its name, electrical type and exposed-pad flag.
    mutating func ports(of componentID: ComponentID) -> [PackagePinID: LogicalPort] {
        if let cached = portCache[componentID] { return cached }
        var result: [PackagePinID: LogicalPort] = [:]
        if let component = project.components.first(where: { $0.id == componentID }) {
            let ports: [LogicalPort]
            if case .generic(let kind) = component.device {
                ports = kind.portNames.map { LogicalPort(id: LogicalPortID(rawValue: $0)!, name: $0, electricalType: kind.electricalType(for: LogicalPortID(rawValue: $0)!)) }
            } else {
                ports = project.device(for: component)?.units.flatMap(\.ports) ?? []
            }
            let byID = Dictionary(ports.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // A pin shared by several ports takes the first port in name order.
            for (portID, pins) in project.physicalPinMap(for: component).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                guard let port = byID[portID] else { continue }
                for pin in pins where result[pin] == nil { result[pin] = port }
            }
        }
        portCache[componentID] = result
        return result
    }

    static func pinType(_ type: ElectricalType) -> PinType? {
        switch type {
        case .input: .input
        case .output: .output
        case .bidirectional: .bidirectional
        case .passive: .passive
        case .powerInput: .powerIn
        case .powerOutput: .powerOut
        case .powerGround: .ground
        case .openDrain, .openCollector: .openDrain
        case .noConnect: .noConnect
        case .analogInput: .analogIn
        case .switching: .switching
        default: nil
        }
    }

    mutating func convertPads(order: [String]) -> [Pad] {
        struct Key: Hashable { let component: ComponentID; let pad: FootprintPadID }
        let connections = Dictionary(PCBConnectivity.pads(in: project, pours: pours).map { (Key(component: $0.componentID, pad: $0.padID), $0) },
                                     uniquingKeysWith: { a, _ in a })
        var shapes: [Key: [LayerShape]] = [:]
        var anchors: [Key: Point] = [:]
        for copper in PCBRouting.copperShapes(in: project) {
            guard case .pad(let component, let pad) = copper.id else { continue }
            let key = Key(component: component, pad: pad)
            shapes[key, default: []].append(LayerShape(
                layers: ordered(copper.layers, in: order),
                shape: Shape(core: copper.vertices.map(nmPoint), radius: nm(m: copper.radius))))
            if anchors[key] == nil { anchors[key] = nmPoint(copper.anchor) }
        }
        let placements = Dictionary(project.pcbPlacements.map { ($0.componentID, $0) }, uniquingKeysWith: { a, _ in a })
        let footprints = Dictionary(project.footprints.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let names = netNames
        let references = refdes
        var result: [Pad] = []
        for (key, layerShapes) in shapes {
            guard let ref = references[key.component] else { continue }
            let footprintPad = placements[key.component].flatMap { footprints[$0.footprintID] }?.pads.first { $0.id == key.pad }
            let kind: Pad.Kind
            if footprintPad?.isElectrical == false { kind = .mechanical }
            else { kind = footprintPad?.kind == .throughHole ? .throughHole : .smd }
            let drill = footprintPad?.drill
            let connection = connections[key]
            let port = footprintPad.flatMap { $0.isElectrical ? ports(of: key.component)[$0.assignedPin] : nil }
            result.append(Pad(
                name: "\(ref).\(key.pad.rawValue)", component: ref, number: key.pad.rawValue,
                net: connection?.netID.flatMap { names[$0] }, kind: kind,
                position: connection.map { nmPoint($0.position) } ?? anchors[key]!,
                drill: drill.map { nm(m: min($0.width.siValue, $0.height.siValue)) },
                shapes: layerShapes.sorted { ($0.layers.first.flatMap { order.firstIndex(of: $0) } ?? .max) < ($1.layers.first.flatMap { order.firstIndex(of: $0) } ?? .max) },
                joinsLayers: drill?.plated == true && Set(layerShapes.flatMap(\.layers)).count > 1,
                nativeID: "\(key.component.rawValue)/\(key.pad.rawValue)",
                pin: port?.name, pinType: port.flatMap { Self.pinType($0.electricalType) }, exposed: port?.exposedPad != nil))
        }
        // Pad names must be unique; duplicates (one pad id used twice in a footprint) get a suffix.
        var seen: [String: Int] = [:]
        result.sort { NaturalOrder.less($0.name, $1.name) || ($0.name == $1.name && ($0.nativeID ?? "") < ($1.nativeID ?? "")) }
        for i in result.indices {
            let count = seen[result[i].name, default: 0] + 1
            seen[result[i].name] = count
            if count > 1 { result[i].name += "~\(count)" }
        }
        return result
    }

    mutating func tracks() -> [TrackSegment] {
        let names = netNames
        var result: [TrackSegment] = []
        var dropped = 0, merged = 0
        for track in project.tracks.sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
            let width = nmLength(track.width)
            var pieces: [TrackSegment] = []
            for index in track.points.indices.dropLast() {
                let path = track.segmentPath(index).map(nmPoint)
                let isArc = path.count > 2
                var kept: [Point] = []
                for p in path {
                    if let last = kept.last, abs(p.x - last.x) <= HyphantriaImporter.mergeDistance,
                       abs(p.y - last.y) <= HyphantriaImporter.mergeDistance { merged += 1; continue }
                    kept.append(p)
                }
                for (a, b) in zip(kept, kept.dropFirst()) {
                    pieces.append(.init(track: track.id.rawValue, index: index, layer: track.layer, net: names[track.netID],
                                        width: width, start: a, end: b, arc: isArc))
                }
            }
            if pieces.isEmpty {
                // Every point within the merge distance: a stub inside a pad. Keep it as one zero-length piece.
                guard let p = track.points.first.map(nmPoint) else { continue }
                dropped += 1
                pieces.append(.init(track: track.id.rawValue, index: 0, layer: track.layer, net: names[track.netID],
                                    width: width, start: p, end: p, arc: false))
            }
            result += pieces
        }
        if merged > 0 { notes.append("Merged \(merged) track points within \(HyphantriaImporter.mergeDistance) nm of their neighbour.") }
        if dropped > 0 { notes.append("\(dropped) tracks are shorter than \(HyphantriaImporter.mergeDistance) nm and kept as zero-length stubs.") }
        return result
    }

    mutating func vias(order: [String]) -> [BoardModel.Via] {
        let names = netNames
        let sorted = project.vias.sorted { ($0.position.x.siValue, $0.position.y.siValue, $0.id.rawValue) < ($1.position.x.siValue, $1.position.y.siValue, $1.id.rawValue) }
        var missing = 0
        let result = sorted.enumerated().map { index, via -> BoardModel.Via in
            let type = project.viaType(of: via)
            if type == nil { missing += 1 }
            return BoardModel.Via(name: "V\(index + 1)", net: names[via.netID], position: nmPoint(via.position),
                       drill: type.map { nmLength($0.drill) } ?? 0, diameter: type.map { nmLength($0.diameter) } ?? 0,
                       layers: order, tentedTop: type?.tentedTop ?? false, tentedBottom: type?.tentedBottom ?? false)
        }
        if missing > 0 { notes.append("\(missing) vias name a via type the project does not define; their size is 0.") }
        return result
    }

    mutating func zones() -> [Zone] {
        let names = netNames
        var unfilled = 0
        let result = project.pcbPolygons.filter { $0.kind == .copper }.map { polygon -> Zone in
            let fill = pours.fills[polygon.id]
            if fill == nil { unfilled += 1 }
            let regions = (fill?.regions ?? []).compactMap { region -> Region? in
                let rings = region.rings.map { $0.map { Point($0.x, $0.y) } }
                guard let outer = rings.first, outer.count >= 3 else { return nil }
                return Region(outer: outer, holes: Array(rings.dropFirst()))
            }
            return Zone(name: polygon.id.rawValue, layer: polygon.layer, net: polygon.netID.flatMap { names[$0] },
                        outline: polygon.flattened.map(nmPoint), fill: regions)
        }
        if unfilled > 0 { notes.append("\(unfilled) copper polygons have no poured fill.") }
        return result.sorted { $0.name < $1.name }
    }

    mutating func otherCopper(order: [String]) -> [CopperFeature] {
        let names = netNames
        var result: [CopperFeature] = []
        for copper in PCBRouting.copperShapes(in: project) {
            let kind: CopperFeature.Kind, name: String
            switch copper.id {
            case .hole(let id): kind = .platedHole; name = id.rawValue
            case .fiducial(let id): kind = .fiducial; name = id.rawValue
            case .graphic(let id): kind = .artwork; name = id.rawValue
            default: continue
            }
            result.append(CopperFeature(name: name, kind: kind, net: copper.netID.flatMap { names[$0] },
                                        layers: ordered(copper.layers, in: order),
                                        shape: Shape(core: copper.vertices.map(nmPoint), radius: nm(m: copper.radius)),
                                        joinsLayers: kind == .platedHole))
        }
        return result.sorted { ($0.kind.rawValue, $0.name, $0.layers.first ?? "") < ($1.kind.rawValue, $1.name, $1.layers.first ?? "") }
    }

    func rules() -> DesignRules {
        let constraints = project.constraints
        let dfm = constraints.dfm ?? .standard
        func rule(_ r: PCBDimensionRule) -> DimensionRule { .init(minimum: nmLength(r.minimum), preferred: nmLength(r.preferred)) }
        return DesignRules(
            declared: constraints.dfm != nil, clearance: rule(dfm.clearance), trackWidth: rule(dfm.trackWidth),
            minDrill: nmLength(dfm.minHoleSize), minAnnularRing: nmLength(dfm.minAnnularRing),
            minHoleToHole: nmLength(dfm.minHoleToHole), minCopperToEdge: nmLength(dfm.minCopperToEdge),
            netClasses: constraints.netClasses.map { .init(name: $0.name, clearance: rule($0.clearance), trackWidth: rule($0.trackWidth)) }
                .sorted { $0.name < $1.name })
    }
}
