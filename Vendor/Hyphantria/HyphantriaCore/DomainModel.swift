import Foundation

public struct Project: Codable, Hashable, Sendable {
    public var id: ProjectID
    public var name: String
    public var sheets: [Sheet]
    public var components: [ComponentInstance]
    public var devices: [DeviceDefinition]
    public var parts: [PartDefinition]
    public var packages: [PackageDefinition]
    public var footprints: [FootprintDefinition]
    public var nets: [Net]
    public var wires: [Wire]
    public var junctions: [Junction]
    public var labels: [Label]
    /// Adjustable engineering parameters and the components that set them.
    public var tuners: [Tuner]
    public var passiveDefaults: PassiveDefaults?
    public var pcbBoard: PCBBoard?
    public var pcbPlacements: [PCBPlacement]
    public var tracks: [Track]
    public var vias: [Via]
    /// Editable polygon definitions in pour order; absent in earlier documents.
    public var polygons: [PCBPolygon]?
    /// Board-only mounting holes; nil when the board has none.
    public var holes: [PCBMountingHole]?
    /// Board-only assembly fiducials; nil when the board has none.
    public var fiducials: [PCBFiducial]?
    /// Free board silkscreen and scrapbook lines and text; nil when the board has none.
    public var graphics: [PCBGraphic]?
    /// PCB diagnostic waivers, with the geometry/rules they were accepted against.
    public var pcbCheckWaivers: [PCBCheckWaiver]?
    /// Electrical checks accepted as they are: markers on the sheet, or list entries.
    public var ercWaivers: [ERCWaiver]?
    public var constraints: ConstraintSet
    /// Schematic-authored requirements consumed by manual and automatic PCB tools.
    public var signalRequirements: SignalRequirements?
    /// Sorted keys of suppressed rule-derived layout intents; read and write
    /// through `layoutIntentSuppressions`.
    public var suppressedLayoutIntents: [String]?
    /// Definitions edited in this project take precedence over shared refreshes.
    public var localLibraryDefinitionIDs: [String]?
    /// Assembly choices only; copper, connectivity and library assignments are shared.
    public var assemblyVariants: [AssemblyVariant]?
    /// Production releases, oldest first; nil before the first release.
    public var releases: [ProjectRelease]?

    /// Resolved views carry navigation back to the source; these maps are never saved.
    public var hierarchyComponentSources: [ComponentID: ComponentID] = [:]
    public var hierarchyComponentPaths: [ComponentID: [ComponentID]] = [:]
    public var hierarchyNetSources: [NetID: Set<NetID>] = [:]
    /// Local channel aliases for presentation; scoped net names remain intact.
    public var hierarchyNetDisplayNames: [NetID: String] = [:]
    public var hierarchySheetPaths: [SheetID: [ComponentID]] = [:]
    public var hierarchySheetSources: [SheetID: SheetID] = [:]
    public var hierarchyResolvedNetIDs: [String: NetID] = [:]
    public var hierarchySignalSources: [SignalPathID: SignalPathID] = [:]
    public var hierarchyPairSources: [DifferentialPairID: DifferentialPairID] = [:]
    public var hierarchyGroupSources: [SignalGroupID: SignalGroupID] = [:]
    public var isHierarchyResolved = false
    private enum CodingKeys: String, CodingKey {
        case id, name, sheets, components, devices, parts, packages, footprints, nets, wires, junctions, labels
        case tuners, passiveDefaults, pcbBoard, pcbPlacements, tracks, vias, polygons, holes, fiducials, graphics, constraints, signalRequirements
        case suppressedLayoutIntents, localLibraryDefinitionIDs, assemblyVariants, releases, pcbCheckWaivers, ercWaivers
    }

    public init(
        id: ProjectID,
        name: String,
        sheets: [Sheet] = [],
        components: [ComponentInstance] = [],
        devices: [DeviceDefinition] = [],
        parts: [PartDefinition] = [],
        packages: [PackageDefinition] = [],
        footprints: [FootprintDefinition] = [],
        nets: [Net] = [],
        wires: [Wire] = [],
        junctions: [Junction] = [],
        labels: [Label] = [],
        tuners: [Tuner] = [],
        passiveDefaults: PassiveDefaults? = nil,
        pcbBoard: PCBBoard? = nil,
        pcbPlacements: [PCBPlacement] = [],
        tracks: [Track] = [],
        vias: [Via] = [],
        polygons: [PCBPolygon]? = nil,
        holes: [PCBMountingHole]? = nil,
        fiducials: [PCBFiducial]? = nil,
        constraints: ConstraintSet = .init(),
        signalRequirements: SignalRequirements? = nil,
        suppressedLayoutIntents: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.sheets = sheets
        self.components = components
        self.devices = devices
        self.parts = parts
        self.packages = packages
        self.footprints = footprints
        self.nets = nets
        self.wires = wires
        self.junctions = junctions
        self.labels = labels
        self.tuners = tuners
        self.passiveDefaults = passiveDefaults
        self.pcbBoard = pcbBoard
        self.pcbPlacements = pcbPlacements
        self.tracks = tracks
        self.vias = vias
        self.polygons = polygons
        self.holes = holes
        self.fiducials = fiducials
        self.constraints = constraints
        self.signalRequirements = signalRequirements
        self.suppressedLayoutIntents = suppressedLayoutIntents
    }
}

public struct Sheet: Codable, Hashable, Sendable {
    public var id: SheetID
    public var name: String
    public var size: String?
    public var stickyNotes: [SchematicNote]?

    public init(id: SheetID, name: String, size: String? = nil, stickyNotes: [SchematicNote]? = nil) {
        self.id = id; self.name = name; self.size = size; self.stickyNotes = stickyNotes
    }
}

public struct SchematicNote: Codable, Hashable, Sendable, Identifiable {
    public enum Color: String, Codable, CaseIterable, Sendable {
        case yellow, mint, sky, pink, lavender, white
    }

    public struct Run: Codable, Hashable, Sendable {
        /// A mention retains its last written text if its target is removed.
        public var text: String
        /// The stable component or schematic net ID, when this run is a mention.
        public var target: String?

    }

    public var id: SchematicNoteID
    public var position: SchematicPoint
    public var width: Double
    public var height: Double
    public var color: Color
    public var isCollapsed: Bool
    public var content: [Run]

}

extension Project {
    mutating func remapStickyNoteNets(_ destination: (SheetID, NetID) -> NetID) {
        for index in sheets.indices {
            guard var notes = sheets[index].stickyNotes else { continue }
            let sheetID = sheets[index].id
            for i in notes.indices {
                for j in notes[i].content.indices {
                    guard let target = notes[i].content[j].target, let net = NetID(rawValue: target) else { continue }
                    notes[i].content[j].target = destination(sheetID, net).rawValue
                }
            }
            sheets[index].stickyNotes = notes
        }
    }
}

public struct SchematicPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
}

public struct PCBPoint: Codable, Hashable, Sendable {
    public var x: Length
    public var y: Length
    public init(x: Length, y: Length) { self.x = x; self.y = y }
}

public struct SchematicPlacement: Codable, Hashable, Sendable {
    public var sheetID: SheetID
    public var position: SchematicPoint
    public var rotationDegrees: Double
    /// Missing in older documents, which predate mirroring; treated as not mirrored.
    public var mirrored: Bool?

}

public enum GenericDeviceKind: String, CaseIterable, Codable, Hashable, Sendable {
    case resistor, capacitor, inductor, diode, led, testPoint = "test_point"
    case polarizedCapacitor = "polarized_capacitor", ferriteBead = "ferrite_bead"
    case schottky, zener, tvs, bidirectionalTVS = "bidirectional_tvs", photodiode
    /// Joins two nets that must stay separate in the netlist (AGND to PGND) with
    /// a strip of board copper: no purchased part, no BoM or pick & place line.
    case netTie = "net_tie"
    case cell, fuse, jumper, switchSPST = "switch_spst", switchSPDT = "switch_spdt", pushbutton
    case npn, pnp, nmos, pmos, njfet, pjfet, opAmp = "op_amp", comparator
    case andGate = "and_gate", nandGate = "nand_gate", orGate = "or_gate", norGate = "nor_gate", xorGate = "xor_gate", inverter, buffer
    case crystal, resonator, transformer, relay, connector2 = "connector_2", connector3 = "connector_3", connector4 = "connector_4"
    case ground, power, port
    /// Library-only classes with no generic symbol: a connector of any size, and the
    /// catch-all Other and Mechanical classes (see `memberTypes`).
    case connector, other, mechanical

    public var portNames: [String] {
        switch self {
        case .diode, .led, .schottky, .zener, .tvs, .photodiode: ["A", "K"]
        case .polarizedCapacitor, .cell: ["+", "-"]
        case .testPoint, .ground, .power, .port: ["1"]
        case .switchSPDT: ["C", "NO", "NC"]
        case .npn, .pnp: ["B", "C", "E"]
        case .nmos, .pmos, .njfet, .pjfet: ["G", "D", "S"]
        case .opAmp, .comparator: ["IN+", "IN-", "OUT", "V+", "V-"]
        case .andGate, .nandGate, .orGate, .norGate, .xorGate: ["A", "B", "Y"]
        case .inverter, .buffer: ["A", "Y"]
        case .resonator, .connector3: ["1", "2", "3"]
        case .transformer: ["P1", "P2", "S1", "S2"]
        case .relay: ["COIL1", "COIL2", "C", "NO", "NC"]
        case .connector4: ["1", "2", "3", "4"]
        case .connector, .other, .mechanical: []
        default: ["1", "2"]
        }
    }
    public var title: String {
        if self == .cell { return "Battery" }
        return rawValue.replacingOccurrences(of: "_", with: " ").capitalized
    }
    public func electricalType(for port: LogicalPortID) -> ElectricalType {
        switch self {
        case .opAmp, .comparator:
            if port.rawValue == "OUT" { return .output }
            return port.rawValue.hasPrefix("V") ? .powerInput : .analogInput
        case .andGate, .nandGate, .orGate, .norGate, .xorGate, .inverter, .buffer:
            return port.rawValue == "Y" ? .output : .input
        case .cell: return port.rawValue == "+" ? .powerOutput : .powerGround
        case .ground: return .powerGround
        case .power: return .powerOutput
        default: return .passive
        }
    }

    public var logicalPorts: Set<LogicalPortID> {
        Set(portNames.map { LogicalPortID(rawValue: $0)! })
    }
}

public enum ComponentDevice: Codable, Hashable, Sendable {
    case generic(GenericDeviceKind)
    case definition(DeviceID)
    case sheet(SheetID)

    private enum CodingKeys: String, CodingKey { case kind, definition, sheet }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let kind = try container.decodeIfPresent(GenericDeviceKind.self, forKey: .kind) { self = .generic(kind); return }
        if let id = try container.decodeIfPresent(DeviceID.self, forKey: .definition) { self = .definition(id); return }
        if let id = try container.decodeIfPresent(SheetID.self, forKey: .sheet) { self = .sheet(id); return }
        throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "A component device needs kind or definition")
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .generic(let kind): try container.encode(kind, forKey: .kind)
        case .definition(let id): try container.encode(id, forKey: .definition)
        case .sheet(let id): try container.encode(id, forKey: .sheet)
        }
    }
}

public enum ComponentResolution: String, Codable, Sendable { case resolved, generic, placeholder }

/// The glyph of a ground symbol, as Altium's power-port styles: bars for power
/// ground, a triangle for signal ground, a rake for earth. A source that leaves its
/// grounds unnamed tells them apart by glyph alone. The glyph never connects
/// anything: same-named symbols are one net whatever their style.
public enum GroundStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case power, signal, earth

}

public struct ComponentInstance: Codable, Hashable, Sendable, Identifiable {
    /// Pins deliberately left unused on this instance; nil in older documents.
    public var intentionallyUnconnectedPorts: [LogicalPortID]?
    /// Optional body model, independent of the shared copper footprint (also for generic parts).
    public var model3d: Model3DReference?
    public var id: ComponentID
    public var reference: String
    public var device: ComponentDevice
    /// The engineer's own text beside the symbol. Nil draws the text derived from
    /// the requirements (see `Project.valueText(for:)`).
    public var schematicText: String?
    public var role: String?
    public var requirements: ComponentRequirements
    public var selectedPackageID: PackageID?
    public var selectedPartID: PartID?
    public var population: Population
    public var schematicPlacement: SchematicPlacement?
    public var intent: ComponentIntent
    public var provenance: [Provenance]
    public var resolution: ComponentResolution?
    public var requestedPartNumber: String?
    public var sourcePinNumbers: [String: [String]]?
    /// Per-instance override of the selected part's pin map, keyed by logical port
    /// raw value. Lets two interchangeable gates within one package ("similar"
    /// units) swap which physical pins implement them, without touching wiring.
    public var pinMapOverride: [String: [String]]?
    /// Placements for a multi-channel chip's secondary units, keyed by
    /// `DeviceUnitID`. One physical part in one package draws one symbol per
    /// interchangeable channel — a dual op-amp is one component with two
    /// triangles, which may sit on different sheets. The device's first unit
    /// (by sorted unit ID) always uses `schematicPlacement`; every other unit
    /// appears here, so a single-unit component is stored exactly as before.
    /// A non-nil dictionary marks separate unit placement; any subset may be
    /// placed, including secondary units alone. Nil retains a legacy flattened symbol.
    /// Read and write through `placement(ofUnit:)` and `setPlacement(_:ofUnit:)`
    /// rather than touching either field directly.
    public var unitPlacements: [String: SchematicPlacement]?
    /// Missing in older documents, whose generic symbols used full-size geometry.
    public var symbolScale: Double?
    /// Local artwork for this sheet instance. Altium can draw the same source
    /// sheet with different box sizes and entry positions on each parent.
    /// Nil retains the generated sheet symbol used by older projects.
    public var sheetSymbolDrawing: SymbolDrawing?
    /// Local, unrotated offset for the reference designator label. Nil uses the default position.
    public var referenceLabelOffset: SchematicPoint?
    /// Local, unrotated offset for the value label. Nil uses the default position.
    public var valueLabelOffset: SchematicPoint?
    /// Independent local label offsets for separately placed units. Missing entries
    /// retain the component-level offsets used by older documents.
    public var unitReferenceLabelOffsets: [String: SchematicPoint]?
    public var unitValueLabelOffsets: [String: SchematicPoint]?
    /// How a ground symbol is drawn. Nil is power ground.
    public var groundStyle: GroundStyle?

}

public extension Project {
    /// The library definition behind a component, or nil for a generic device.
    func device(for component: ComponentInstance) -> DeviceDefinition? {
        if case .sheet(let id) = component.device {
            guard var device = sheetSymbolDevice(for: id) else { return nil }
            // Port renames retain their IDs and artwork. Adding or removing a
            // port falls back to a complete generated symbol rather than hiding
            // a new terminal or drawing one that no longer exists.
            if let drawing = component.sheetSymbolDrawing,
               Set(drawing.pins.map(\.portID)) == device.logicalPortIDs {
                device.symbol = drawing
            }
            return device
        }
        guard case .definition(let id) = component.device else { return nil }
        return devices.first { $0.id == id }
    }

}

public extension ComponentInstance {
    /// The unit whose symbol uses `schematicPlacement`. Sorting keeps the choice
    /// stable no matter how a library lists its units.
    static func primaryUnitID(of device: DeviceDefinition) -> DeviceUnitID? {
        device.units.map(\.id).min { $0.rawValue < $1.rawValue }
    }

    func placement(ofUnit unitID: DeviceUnitID, in device: DeviceDefinition) -> SchematicPlacement? {
        Self.primaryUnitID(of: device) == unitID ? schematicPlacement : unitPlacements?[unitID.rawValue]
    }

    /// Units still waiting for a symbol placement, in the same order as the canvas.
    func missingUnitIDs(in device: DeviceDefinition) -> [DeviceUnitID] {
        guard device.units.count > 1, unitPlacements != nil else { return [] }
        return device.units.map(\.id).sorted { $0.rawValue < $1.rawValue }
            .filter { placement(ofUnit: $0, in: device) == nil }
    }

}

/// What the circuit needs from a component: its engineering values, keyed by the
/// `DeviceParameters` registry and stored in the same typed record a datasheet
/// fills, so a requirement and a part's documented value compare directly. Each
/// value keeps its own provenance — read from a reference design, typed by the
/// engineer, or derived by a rule.
public struct ComponentRequirements: Codable, Hashable, Sendable {
    public var values: PartSpecifications
    /// Parameter IDs printed on the schematic beside the headline values, such
    /// as a feedback resistor's 0.1 % tolerance or a filter capacitor's C0G.
    public var critical: Set<String>
    /// Operating conditions for the advisory derating rules.
    public var rules: PassiveRuleInputs?

    private enum CodingKeys: String, CodingKey { case values, critical, rules }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        values = try c.decodeIfPresent(PartSpecifications.self, forKey: .values) ?? .init()
        critical = Set(try c.decodeIfPresent([String].self, forKey: .critical) ?? [])
        rules = try c.decodeIfPresent(PassiveRuleInputs.self, forKey: .rules)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if values != PartSpecifications() { try c.encode(values, forKey: .values) }
        // Sorted, so saving twice writes the same file.
        if !critical.isEmpty { try c.encode(critical.sorted(), forKey: .critical) }
        try c.encodeIfPresent(rules, forKey: .rules)
    }
}

public struct Population: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable { case required, optional }
    public enum Default: String, Codable, Hashable, Sendable { case fitted, notFitted = "not_fitted" }
    public var state: State
    public var defaultState: Default?

}

/// Functional domains describe fixed parts of an IC; channels may be interchangeable.
public enum DeviceUnitGrouping: String, Codable, Hashable, Sendable {
    case functional, channels
}

public struct DeviceDefinition: Codable, Hashable, Sendable {
    @DefinitionVersion public var version = 1
    public var id: DeviceID
    public var name: String
    public var type: String
    public var units: [DeviceUnit]
    /// Nil supports older libraries that did not retain extraction's grouping intent.
    public var unitGrouping: DeviceUnitGrouping?
    public var symbol: SymbolDrawing?
    /// True when this project arranged the symbol itself, for example like the
    /// reference design it adopted. Refreshing the definition from the shared
    /// library keeps such a symbol while it still draws the library's ports.
    public var localSymbol: Bool?
    /// What the datasheet says about laying this device out, read once and kept
    /// in the shared library.
    public var layoutGuidance: DeviceLayoutGuidance?

    public init(id: DeviceID, name: String, type: String, units: [DeviceUnit], symbol: SymbolDrawing? = nil,
                unitGrouping: DeviceUnitGrouping? = nil) {
        self.id = id; self.name = name; self.type = type; self.units = units
        self.symbol = symbol; self.unitGrouping = unitGrouping
    }

    public var logicalPortIDs: Set<LogicalPortID> { Set(units.flatMap(\.ports).map(\.id)) }

}

public struct DeviceUnit: Codable, Hashable, Sendable {
    public var id: DeviceUnitID
    public var ports: [LogicalPort]
    /// Optional artwork for this functional block, independent of the whole-package symbol.
    public var symbol: SymbolDrawing?
    /// The discrete elements this unit draws, for an array or a bias-resistor
    /// transistor. Elements wired together inside the package share a unit, so every
    /// port still belongs to exactly one unit.
    public var elements: [DeviceElement]?
    public init(id: DeviceUnitID, ports: [LogicalPort], symbol: SymbolDrawing? = nil, elements: [DeviceElement]? = nil) {
        self.id = id; self.ports = ports; self.symbol = symbol; self.elements = elements
    }
}

/// One discrete element inside a package, as its internal connection diagram
/// shows it: a transistor of a dual, a diode of a pair, a resistor of a network.
public struct DeviceElement: Codable, Hashable, Sendable {
    public var kind: GenericDeviceKind
    /// Each of the kind's generic terminals (B, C, E; A, K; 1, 2) and the port it is
    /// wired to. Terminals joined inside the package name the same port.
    public var terminals: [String: LogicalPortID]
    /// A bias-resistor transistor's series base resistor (R1), as printed.
    public var baseResistor: String?
    /// A bias-resistor transistor's base–emitter resistor (R2), as printed.
    public var baseEmitterResistor: String?
}

public struct LogicalPort: Codable, Hashable, Sendable {
    public var id: LogicalPortID
    public var name: String
    public var electricalType: ElectricalType
    public var connectionRequired: Bool
    /// The pin type exactly as the datasheet's pin table prints it, kept beside the
    /// normalized electrical type for later placement and routing.
    public var datasheetType: DatasheetPinType?
    /// How the exposed (thermal) pad in this port must be connected, as the
    /// datasheet says; nil for a port with no exposed pad.
    public var exposedPad: ExposedPad?
    /// A PCB requirement the pin table states for this pin beyond ordinary routing,
    /// such as a copper island for heat or isolated pads, in the datasheet's words.
    public var layoutNote: String?
    public init(id: LogicalPortID, name: String, electricalType: ElectricalType, connectionRequired: Bool = true,
                datasheetType: DatasheetPinType? = nil, exposedPad: ExposedPad? = nil, layoutNote: String? = nil) {
        self.id = id; self.name = name; self.electricalType = electricalType
        self.connectionRequired = connectionRequired; self.datasheetType = datasheetType
        self.exposedPad = exposedPad; self.layoutNote = layoutNote
    }

    private enum CodingKeys: String, CodingKey { case id, name, electricalType, connectionRequired, datasheetType, exposedPad, layoutNote }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(LogicalPortID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        electricalType = try container.decode(ElectricalType.self, forKey: .electricalType)
        connectionRequired = try container.decodeIfPresent(Bool.self, forKey: .connectionRequired) ?? true
        datasheetType = try container.decodeIfPresent(DatasheetPinType.self, forKey: .datasheetType)
        exposedPad = try container.decodeIfPresent(ExposedPad.self, forKey: .exposedPad)
        layoutNote = try container.decodeIfPresent(String.self, forKey: .layoutNote)
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(electricalType, forKey: .electricalType)
        if !connectionRequired { try container.encode(false, forKey: .connectionRequired) }
        try container.encodeIfPresent(datasheetType, forKey: .datasheetType)
        try container.encodeIfPresent(exposedPad, forKey: .exposedPad)
        try container.encodeIfPresent(layoutNote, forKey: .layoutNote)
    }
}

/// The three ways a datasheet asks for an exposed (thermal) pad to be connected.
public enum ExposedPad: String, Codable, Hashable, Sendable, CaseIterable {
    /// Internally connected to ground: it goes on the schematic's ground.
    case ground
    /// Internally isolated, but the datasheet asks for it on circuit ground.
    case isolatedToGround = "isolated_to_ground"
    /// Internally part of another node, such as a switch node: it must never go
    /// on ground, and needs a copper island of its own to shed heat.
    case island
}

/// A pin-table type code such as "I", "I/O", "P" or "G", with the meaning the
/// datasheet's own legend gives it. Codes are vendor-specific, so both are kept verbatim.
public struct DatasheetPinType: Codable, Hashable, Sendable {
    public var code: String
    public var meaning: String?
    public init(code: String, meaning: String? = nil) { self.code = code; self.meaning = meaning }

    private enum CodingKeys: String, CodingKey { case code, meaning }
    /// Also accepts a bare code string, the shape a model sometimes returns.
    public init(from decoder: Decoder) throws {
        if let code = try? decoder.singleValueContainer().decode(String.self) {
            self.init(code: code); return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(code: try container.decode(String.self, forKey: .code),
                  meaning: try container.decodeIfPresent(String.self, forKey: .meaning))
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        try container.encodeIfPresent(meaning, forKey: .meaning)
    }

}

public struct ElectricalType: Codable, Hashable, RawRepresentable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let passive = Self(rawValue: "passive")
    public static let input = Self(rawValue: "input")
    public static let output = Self(rawValue: "output")
    public static let bidirectional = Self(rawValue: "bidirectional")
    public static let openDrain = Self(rawValue: "open_drain")
    public static let openCollector = Self(rawValue: "open_collector")
    public static let noConnect = Self(rawValue: "no_connect")
    public static let powerInput = Self(rawValue: "power_input")
    public static let powerOutput = Self(rawValue: "power_output")
    public static let powerGround = Self(rawValue: "power_ground")
    public static let analogInput = Self(rawValue: "analog_input")
    public static let switching = Self(rawValue: "switching")
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws { var container = encoder.singleValueContainer(); try container.encode(rawValue) }
}

public struct PartDefinition: Codable, Hashable, Sendable {
    @DefinitionVersion public var version = 1
    /// This orderable part's body model; different parts may share one footprint.
    public var model3d: Model3DReference?
    public var id: PartID
    public var manufacturer: String
    public var manufacturerPartNumber: String
    /// A documented electrical/PCB configuration of this exact orderable MPN.
    /// Configuration records retain their own package and physical pin mapping.
    public var configuration: String?
    public var deviceID: DeviceID
    public var packageID: PackageID
    public var pinMap: [LogicalPortID: [PackagePinID]]
    public var provenance: [Provenance]
    public var specifications: PartSpecifications?
    /// Where this exact part can be ordered: one listing per distributor part
    /// number, so a bill of materials or a cart can be built for any of them.
    public var distributorParts: [DistributorPart]
    /// A one-line catalogue description, such as DigiKey's "RES 10K OHM 1% 1/10W
    /// 0603". Nil when the part's source gave none; see `Project.partDescription(for:)`.
    public var description: String?

    private enum CodingKeys: String, CodingKey { case version, id, manufacturer, manufacturerPartNumber, configuration, deviceID, packageID, pinMap, provenance, specifications, distributorParts, description, model3d }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        _version = try container.decode(DefinitionVersion.self, forKey: .version)
        id = try container.decode(PartID.self, forKey: .id)
        manufacturer = try container.decode(String.self, forKey: .manufacturer)
        manufacturerPartNumber = try container.decode(String.self, forKey: .manufacturerPartNumber)
        configuration = try container.decodeIfPresent(String.self, forKey: .configuration)
        model3d = try container.decodeIfPresent(Model3DReference.self, forKey: .model3d)
        deviceID = try container.decode(DeviceID.self, forKey: .deviceID)
        packageID = try container.decode(PackageID.self, forKey: .packageID)
        let rawMap = try container.decode([String: [PackagePinID]].self, forKey: .pinMap)
        var result: [LogicalPortID: [PackagePinID]] = [:]
        for (rawPort, pins) in rawMap {
            guard let port = LogicalPortID(rawValue: rawPort) else {
                throw DecodingError.dataCorruptedError(forKey: .pinMap, in: container, debugDescription: "Invalid logical port ID \(rawPort)")
            }
            result[port] = pins
        }
        pinMap = result
        provenance = try container.decodeIfPresent([Provenance].self, forKey: .provenance) ?? []
        specifications = try container.decodeIfPresent(PartSpecifications.self, forKey: .specifications)
        distributorParts = try container.decodeIfPresent([DistributorPart].self, forKey: .distributorParts) ?? []
        description = try container.decodeIfPresent(String.self, forKey: .description)
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(id, forKey: .id)
        try container.encode(manufacturer, forKey: .manufacturer)
        try container.encode(manufacturerPartNumber, forKey: .manufacturerPartNumber)
        try container.encodeIfPresent(configuration, forKey: .configuration)
        try container.encodeIfPresent(model3d, forKey: .model3d)
        try container.encode(deviceID, forKey: .deviceID)
        try container.encode(packageID, forKey: .packageID)
        try container.encode(Dictionary(uniqueKeysWithValues: pinMap.map { ($0.key.rawValue, $0.value) }), forKey: .pinMap)
        if !provenance.isEmpty { try container.encode(provenance, forKey: .provenance) }
        try container.encodeIfPresent(specifications, forKey: .specifications)
        if !distributorParts.isEmpty { try container.encode(distributorParts, forKey: .distributorParts) }
        try container.encodeIfPresent(description, forKey: .description)
    }
}

/// Library listings accept any supplier name. Only `allCases` are offered by
/// the app's supported assignment integrations; adding a listing never enables one.
public struct Distributor: RawRepresentable, Codable, CaseIterable, Hashable, Sendable {
    public let rawValue: String
    public static let digikey = Self(rawValue: "digikey")
    public static let allCases: [Self] = [.digikey]

    public init(rawValue: String) {
        let name = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rawValue = name.lowercased() == "digikey" ? "digikey" : name
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue.lowercased() == rhs.rawValue.lowercased()
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(rawValue.lowercased()) }

    public init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// One distributor's listing of a manufacturer part: what to order it by.
public struct DistributorPart: Codable, Hashable, Sendable {
    public var distributor: Distributor
    /// The distributor's own part number, e.g. DigiKey's "311-10.0KHRCT-ND".
    public var partNumber: String
    public var productURL: String?
    /// Spelled so the file's snake-case key, product_url, reads back to this field.
    private enum CodingKeys: String, CodingKey { case distributor, partNumber, productURL = "productUrl" }
}

public struct PackageBody: Codable, Hashable, Sendable {
    public var width: Length
    public var length: Length
    public var height: Length?
    public var widthMinimum: Length?
    public var widthMaximum: Length?
    public var lengthMinimum: Length?
    public var lengthMaximum: Length?
    /// The drawing's height limits, when it gives them (15.4 +0.00/−0.40 mm).
    public var heightMinimum: Length?
    public var heightMaximum: Length?
    /// A cylindrical body's diameter, such as an aluminium electrolytic's can; nil
    /// for a rectangular body. Width and length then bound the part: the can
    /// itself, or the square seat plate an SMD electrolytic stands on.
    public var diameter: Length?
    /// A round body's orientation key, such as the tab on a TO-18 can's flange.
    public var key: PackageKey?
    /// The plan-view side ("width" or "length") the drawing leaves undimensioned, such as a
    /// vertical-standing trimmer's depth; its value spans the land pattern on that axis instead
    /// of being a drawing fact, so nothing is checked against it.
    public var derivedSide: String?
}

/// A tab sticking out of a round body's rim at its base, which says which way round the
/// part goes: a TO-18 or TO-99 can's is 45° from pin 1.
public struct PackageKey: Codable, Hashable, Sendable {
    /// Direction of the tab's centreline from the body's centre, in degrees counterclockwise
    /// from +X, PCB top view (+Y up).
    public var angle: Double
    /// Across the tab.
    public var width: Length
    /// How far the tab reaches beyond the body's diameter.
    public var length: Length
}

public struct PackageDefinition: Codable, Hashable, Sendable {
    @DefinitionVersion public var version = 1
    public var id: PackageID
    public var name: String
    public var pins: [PackagePinID]
    public var compatibleFootprintIDs: [FootprintID]
    public var body: PackageBody?
}

public enum Model3DFormat: String, Codable, Hashable, Sendable, CaseIterable {
    /// ISO 10303-21 (AP214/AP242): exact solids, tessellated here.
    case step
    /// COLLADA 1.4/1.5: triangles as drawn by a modelling tool.
    case dae

}

/// A body model, independent of footprint geometry. The file is named by its content and
/// stored compressed beside the YAML: in the project package, or in the library's model store.
public struct Model3DReference: Codable, Hashable, Sendable {
    /// SHA-256 of the original, uncompressed file, in lowercase hex.
    public var sha256: String
    public var format: Model3DFormat
    public var offset: Model3DOffset?
    public var rotationDegrees: Model3DRotation?
    public var scale: Double?
    /// How the placement was set; nil when nobody has: the model sits where its file puts it.
    public var alignment: Model3DAlignment?
    /// Where the body came from; nil for a model chosen by hand.
    public var source: Model3DSource?
    /// Where the model disagrees with its package drawing (DRAWING_TO_3D.md, decision 3).
    public var discrepancies: [String]?
    public static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// Where a body model came from.
public enum Model3DSource: String, Codable, Hashable, Sendable {
    /// The manufacturer's download.
    case vendor
    /// Built from the measured views of the package drawing (DRAWING_TO_3D.md).
    case drawing
    /// Built from features read off a drawing whose views couldn't be measured.
    case drawingFeatures = "drawing_features"
}

/// Where a model's placement came from (3D_VIEW.md, phase 4).
public struct Model3DAlignment: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Hashable, Sendable {
        /// Found by matching the model's contacts to the pads.
        case automatic
        /// Carried over from another tool's board, such as Altium's.
        case imported
        /// Set or accepted by a person.
        case confirmed
    }
    public var source: Source
    /// Automatic only: the fit, from 0 to 1.
    public var score: Double?
    /// Automatic only: the model fits more than one way round and shows nothing that settles which.
    public var pin1Unverified: Bool?
}

public struct Model3DOffset: Codable, Hashable, Sendable {
    public var x: Length
    public var y: Length
    public var z: Length
}

/// Right-handed rotations about local X, then Y, then Z, in degrees.
public struct Model3DRotation: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
}

/// Assembly geometry in the footprint's unrotated top-view frame. The PCB surface is Z 0;
/// the housing may extend below it. Omitted values are unknown, never inferred from a name.
public struct FootprintMounting: Codable, Hashable, Sendable {
    public struct BoardEdge: Codable, Hashable, Sendable {
        /// The PCB is on the left of the directed line from start to end.
        public var start: PCBPoint
        public var end: PCBPoint
    }
    public var heightAboveBoard: Length?
    /// The drawing's limits on the height above the board, when it gives them.
    public var heightAboveBoardMinimum: Length?
    public var heightAboveBoardMaximum: Length?
    public var boardEdge: BoardEdge?
    /// Documented areas where board material must be absent; these do not create board cuts.
    public var cutouts: [[PCBPoint]]?
    public var provenance: [Provenance]?
}

public struct FootprintDefinition: Codable, Hashable, Sendable {
    @DefinitionVersion public var version = 1

    public var id: FootprintID
    public var name: String
    public var graphics: [FootprintGraphic]?
    public var pads: [FootprintPad]
    public var provenance: [Provenance]?
    public var model3d: Model3DReference?
    public var mounting: FootprintMounting?
    /// False while the editable silk version is active.
    public var generatedSilkscreen: Bool?
    /// Both versions survive saves and toggling. Only graphics is rendered/exported.
    public var defaultSilkscreen: [FootprintGraphic]?
    public var editableSilkscreen: [FootprintGraphic]?
    /// True for a net tie: its electrical pads share copper and join their nets
    /// on purpose, so neither the library check nor the DRC calls it a short.
    public var netTie: Bool?
    public var isNetTie: Bool { netTie == true }
    /// Areas the drawing keeps clear round the part. They move with every placement and
    /// apply to everything but the part's own pads and body.
    public var keepouts: [FootprintKeepout]?
}

/// A keep-out area of a footprint, in the footprint's unrotated top-view frame, like its
/// pads. On the board it becomes a keepout of the same scope (see `PCBPolygon.KeepoutScope`)
/// on the layers `layers` names relative to the side the part is placed on.
public struct FootprintKeepout: Codable, Hashable, Sendable, Identifiable {
    public enum Layers: String, Codable, CaseIterable, Sendable {
        /// Every copper layer, and components on both sides.
        case all
        /// The copper layer and component side the part is placed on.
        case componentSide = "component_side"
        /// The other outer copper layer and side.
        case oppositeSide = "opposite_side"
    }
    public var id: String
    /// A closed ring, at least three vertices; the closing edge is implied.
    public var boundary: [PCBPoint]
    /// Nil keeps out on every layer.
    public var layers: Layers?
    /// Nil keeps out copper and components alike.
    public var scope: PCBPolygon.KeepoutScope?
    /// True when some edge was scaled from the drawing rather than dimensioned: the
    /// area is the drawing's, its size only approximately so. Cleared once checked.
    public var approximate: Bool?
    /// What the drawing calls the area and why it is there, e.g. "antenna keep-out".
    public var note: String?
    public var effectiveLayers: Layers { layers ?? .all }
}

public struct FootprintPad: Codable, Hashable, Sendable {
    public enum Role: String, Codable, Hashable, Sendable { case electrical, mechanical, hole }
    /// Absent in legacy libraries, where every pad is electrical.
    public var role: Role?
    public var name: String?
    public var effectiveRole: Role { role ?? .electrical }
    public var hasCopper: Bool { effectiveRole != .hole }
    public var isElectrical: Bool { effectiveRole == .electrical }
    public enum Kind: String, Codable, Hashable, Sendable { case smd, throughHole = "through_hole" }
    /// `obround` is a rectangle with semicircular ends across its shorter side (a
    /// stadium), the usual oblong pad; `oval` is a true ellipse.
    public enum Shape: String, Codable, Hashable, Sendable { case rectangle, roundedRectangle = "rounded_rectangle", circle, oval, obround, custom }
    public var id: FootprintPadID
    public var kind: Kind
    /// The top copper shape of a through-hole pad, or an SMD pad's only shape.
    public var shape: Shape
    public var position: PCBPoint
    public var width: Length
    public var height: Length
    /// Stable pad identity is independent of its editable package assignment.
    /// Several pads may share one package pin.
    public var packagePin: PackagePinID?
    /// SMD pads only; through-hole pads have copper on both sides.
    public var copperSide: PCBPlacement.Side?
    public var pasteEnabled: Bool?
    /// False covers the pad with solder mask (no opening), as for a net tie.
    /// Nil opens it.
    public var maskEnabled: Bool?
    public var pasteExpansion: Length?
    /// Signed solder-mask offset: positive exposes more copper, negative overlaps
    /// it. Nil uses the board default, subject to the documented mask rule.
    public var maskExpansion: Length?
    public var maskRule: SolderMaskRule?
    /// A separately dimensioned mask opening, in the pad's local axes. Its
    /// documented offset is retained so changing the preference offsets this
    /// outline rather than replacing it with the copper outline.
    public var maskShape: PadCopperShape?
    public var maskReferenceExpansion: Length?
    public var assignedPin: PackagePinID { packagePin ?? PackagePinID(rawValue: id.rawValue)! }
    public var cornerRadiusRatio: Double?
    /// Closed pad-local outline in physical units; nil for standard shapes.
    public var outline: [PadOutlineEdge]?
    public var rotationDegrees: Double?
    /// Every through-hole pad has a hole; SMD pads never do.
    public var drill: PadDrill?
    /// Through-hole copper on every inner layer; nil repeats the top shape.
    public var inner: PadCopperShape?
    /// Through-hole copper on the bottom layer; nil repeats the top shape.
    public var bottom: PadCopperShape?
}

/// Datasheet limits are nonnegative clearance/overlap magnitudes. Definition
/// supplies the sign; without one, the preference's sign is retained.
public struct SolderMaskRule: Codable, Hashable, Sendable {
    public enum Definition: String, Codable, CaseIterable, Sendable {
        case nonSolderMaskDefined = "non_solder_mask_defined"
        case solderMaskDefined = "solder_mask_defined"
    }
    public var definition: Definition?
    public var minimum: Length?
    public var maximum: Length?
    public func expansion(for preference: Length) -> Length {
        var magnitude = abs(preference.siValue)
        if let minimum { magnitude = max(magnitude, minimum.siValue) }
        if let maximum { magnitude = min(magnitude, maximum.siValue) }
        let negative = definition == .solderMaskDefined || (definition == nil && preference.siValue < 0)
        return .init(siValue: negative ? -magnitude : magnitude)
    }
    public var problems: [String] {
        if [minimum, maximum].compactMap({ $0 }).contains(where: { !$0.siValue.isFinite || $0.siValue < 0 }) {
            return ["Solder-mask limits must be finite, nonnegative magnitudes"]
        }
        if let minimum, let maximum, minimum.siValue > maximum.siValue {
            return ["Solder-mask minimum must not exceed its maximum"]
        }
        return []
    }
}

/// A pad's hole in pad-local axes, turning with the pad. Equal sides make a
/// round hole; unequal sides an obround slot along the longer one.
public struct PadDrill: Codable, Hashable, Sendable {
    public var width: Length
    public var height: Length
    /// An unplated hole never joins the copper on its two sides.
    public var plated: Bool
    /// Nil: the board house's standard tolerance.
    public var tolerance: HoleTolerance?
    /// The obround as a centre line and radius, pad-local and unrotated.
    public var centreLine: (start: PCBPoint, end: PCBPoint, radius: Double) {
        let w = width.siValue / 2, h = height.siValue / 2, radius = min(w, h)
        let dx = max(0, w - radius), dy = max(0, h - radius)
        return (.init(x: .init(siValue: -dx), y: .init(siValue: -dy)), .init(x: .init(siValue: dx), y: .init(siValue: dy)), radius)
    }
}

/// A finished hole's allowed deviation, for holes that need more than the board
/// house's standard: press-fit pins, locating pins. Both limits are magnitudes;
/// zero on both means the standard tolerance, which a press-fit flag may still
/// accompany.
public struct HoleTolerance: Codable, Hashable, Sendable {
    /// How much larger the finished hole may be.
    public var plus: Length
    /// How much smaller the finished hole may be.
    public var minus: Length
    private var pressFit: Bool?
    /// The hole takes a press-fit pin; board houses control its plating more tightly.
    public var isPressFit: Bool {
        get { pressFit ?? false }
        set { pressFit = newValue ? true : nil }
    }

}

/// One copper layer's shape of a through-hole pad. It shares the pad's centre,
/// rotation and hole.
public struct PadCopperShape: Codable, Hashable, Sendable {
    public var shape: FootprintPad.Shape
    public var width: Length
    public var height: Length
    public var cornerRadiusRatio: Double?
    public var outline: [PadOutlineEdge]?
    public init(shape: FootprintPad.Shape, width: Length, height: Length, cornerRadiusRatio: Double? = nil, outline: [PadOutlineEdge]? = nil) {
        self.shape = shape; self.width = width; self.height = height; self.cornerRadiusRatio = cornerRadiusRatio; self.outline = outline
    }
}

/// The footprint copper layers a through-hole pad's shapes describe.
public enum PadStackLayer: String, CaseIterable, Sendable { case top, inner, bottom }

public struct Net: Codable, Hashable, Sendable {
    public var id: NetID
    /// Source ownership. Global joining is resolved by sheet scope, not destructive merging.
    public var sheetID: SheetID?
    public var sourceNetID: NetID?
    public var name: String?
    public var traits: Set<NetTrait>
    public var endpoints: Set<NetEndpoint>
    public var electrical: NetElectricalProperties
    public var routingIntent: RoutingIntent?
    public var provenance: [Provenance]

    private enum CodingKeys: String, CodingKey { case id, sheetID, sourceNetID, name, traits, endpoints, electrical, routingIntent, provenance }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(NetID.self, forKey: .id)
        sheetID = try container.decodeIfPresent(SheetID.self, forKey: .sheetID)
        sourceNetID = try container.decodeIfPresent(NetID.self, forKey: .sourceNetID)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        traits = Set(try container.decodeIfPresent([NetTrait].self, forKey: .traits) ?? [])
        endpoints = Set(try container.decodeIfPresent([NetEndpoint].self, forKey: .endpoints) ?? [])
        electrical = try container.decodeIfPresent(NetElectricalProperties.self, forKey: .electrical) ?? .init()
        routingIntent = try container.decodeIfPresent(RoutingIntent.self, forKey: .routingIntent)
        provenance = try container.decodeIfPresent([Provenance].self, forKey: .provenance) ?? []
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(sheetID, forKey: .sheetID)
        try container.encodeIfPresent(sourceNetID, forKey: .sourceNetID)
        try container.encodeIfPresent(name, forKey: .name)
        if !traits.isEmpty { try container.encode(traits.sorted { $0.rawValue < $1.rawValue }, forKey: .traits) }
        if !endpoints.isEmpty {
            try container.encode(endpoints.sorted {
                ($0.componentID.rawValue, $0.portID.rawValue) < ($1.componentID.rawValue, $1.portID.rawValue)
            }, forKey: .endpoints)
        }
        if electrical.nominalVoltage != nil || electrical.typicalCurrent != nil || electrical.maximumCurrent != nil {
            try container.encode(electrical, forKey: .electrical)
        }
        try container.encodeIfPresent(routingIntent, forKey: .routingIntent)
        if !provenance.isEmpty { try container.encode(provenance, forKey: .provenance) }
    }
}

public struct NetEndpoint: Codable, Hashable, Sendable {
    public var componentID: ComponentID
    public var portID: LogicalPortID
    public init(componentID: ComponentID, portID: LogicalPortID) { self.componentID = componentID; self.portID = portID }
}

public struct NetTrait: Codable, Hashable, RawRepresentable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let power = Self(rawValue: "power")
    public static let ground = Self(rawValue: "ground")
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws { var container = encoder.singleValueContainer(); try container.encode(rawValue) }
}

public struct SourcedValue<Value: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    public var value: Value
    public var provenance: Provenance
}

public struct NetElectricalProperties: Codable, Hashable, Sendable {
    public var nominalVoltage: SourcedValue<Voltage>?
    public var typicalCurrent: SourcedValue<Current>?
    public var maximumCurrent: SourcedValue<Current>?
    public init(nominalVoltage: SourcedValue<Voltage>? = nil, typicalCurrent: SourcedValue<Current>? = nil, maximumCurrent: SourcedValue<Current>? = nil) {
        self.nominalVoltage = nominalVoltage; self.typicalCurrent = typicalCurrent; self.maximumCurrent = maximumCurrent
    }
}

public enum IntentStrength: String, Codable, Hashable, Sendable {
    case required, stronglyRecommended = "strongly_recommended", recommended, preferred, informational
}

public struct ComponentIntent: Codable, Hashable, Sendable {
    public var placement: [PlacementIntent]
}

/// A layout intent anchored on the component that carries it (the owner). The
/// automatic layout engine reads these beside the intents its own rules derive
/// (see `LayoutIntents.swift`).
public struct PlacementIntent: Codable, Hashable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        case near(componentID: ComponentID, portID: LogicalPortID?)
        case betweenPorts(componentID: ComponentID, portIDs: [LogicalPortID])
        case avoidNet(NetID)
        case minimizeLoopArea(netIDs: [NetID])
        /// The owner decouples these ports of `componentID`. Rank 1 sits closest
        /// to the pin: the highest frequency, usually the smallest value.
        case decouples(componentID: ComponentID, portIDs: [LogicalPortID], rank: Int)
        /// The exact high-current loop as ordered pads, closing back on the first.
        case hotLoop(endpoints: [NetEndpoint])
        /// On a board edge with its mating side facing outward.
        case edge
        /// Reachable for a probe: on top, and not under another part.
        case accessible
        case keepAway(from: IntentTarget, distance: Length?, reason: KeepAwayReason)
        /// Placed as one block with these parts.
        case group(componentIDs: [ComponentID])
        case sameSide(componentID: ComponentID)
        case heatSource(power: Power?)
        case heatSensitive
        /// Matched with another part (the two inputs of a differential stage):
        /// side by side, turned the same way, so heat and stress reach both alike.
        case matched(componentID: ComponentID)
        /// Board stress shifts it (a voltage reference): away from mounting
        /// holes and the middle of the board, where flexing is worst.
        case stressSensitive
        /// How `netID` connects at the owner's pads.
        case topology(netID: NetID, topology: NetTopology)
    }
    public var kind: Kind
    public var strength: IntentStrength
    /// Where the intent came from; nil means the engineer.
    public var provenance: Provenance?
    /// For an AI-inferred intent, whether the engineer has accepted it. Until
    /// then the engine caps it at `recommended`.
    public var accepted: Bool?
}

public struct RoutingIntent: Codable, Hashable, Sendable {
    public enum Priority: String, Codable, Hashable, Sendable { case low, normal, high }
    public enum DifferentialPolarity: String, Codable, Hashable, Sendable { case positive, negative }
    public var priority: Priority
    public var keepShort: Bool
    public var maximumLength: Length?
    public var targetCurrent: SourcedValue<Current>?
    public var differentialPairNetID: NetID?
    public var differentialPolarity: DifferentialPolarity?
    public var differentialImpedance: Resistance?
}

public struct Wire: Codable, Hashable, Sendable {
    public var id: WireID
    public var sheetID: SheetID
    public var netID: NetID
    public var points: [SchematicPoint]
}

public struct Junction: Codable, Hashable, Sendable {
    public var id: JunctionID
    public var sheetID: SheetID
    public var netID: NetID
    public var position: SchematicPoint
}

public struct Label: Codable, Hashable, Sendable {
    public var id: LabelID
    public var sheetID: SheetID
    public var netID: NetID
    public var text: String
    public var position: SchematicPoint
    public var rotationDegrees: Double
}

public struct PCBPlacement: Codable, Hashable, Sendable {
    public enum Side: String, Codable, Hashable, Sendable { case top, bottom }
    public var componentID: ComponentID
    public var footprintID: FootprintID
    public var position: PCBPoint
    public var rotationDegrees: Double
    public var side: Side
    public var isLocked: Bool
    /// Explicit board-only assignments for mechanical pads. Automatic assignments
    /// are derived from current copper and are never persisted here.
    public var mechanicalPadNets: [String: NetID]?
    /// Local, unrotated offset of the reference designator from the footprint
    /// origin, so it keeps its place as the part is moved, rotated or flipped.
    /// Nil uses the default position above the pads.
    public var referenceLabelOffset: PCBPoint?
    /// Letter height of the reference designator on silkscreen. Nil uses the
    /// project's `ConstraintSet.effectiveDesignatorHeight`.
    public var referenceLabelHeight: Length?
    /// Additional rotation in the footprint's local frame, about the text anchor.
    /// Nil retains the original orientation inherited from the component.
    public var referenceLabelRotationDegrees: Double?
    /// Mirrors only the text in its own frame, without changing the board side.
    public var referenceLabelMirrored: Bool?
    /// A hidden designator keeps its place but is neither drawn nor written to
    /// the legend; saved only when true.
    public var referenceLabelHidden: Bool?
    /// An inner copper layer (In1.Cu…) carrying this placement's surface pads in
    /// place of the component side. Only net ties, which are bare copper, use it;
    /// nil keeps the pads on `side`.
    public var copperLayer: String?
}

/// Identifies generated copper so it can be rebuilt without moving routed traces.
public struct PCBPadBridge: Codable, Hashable, Sendable {
    public var componentID: ComponentID
    public var padID: FootprintPadID
    public var sourceTrackID: TrackID
    /// An explicitly edited width; nil follows the source track's width.
    public var widthOverride: Length?
}

public struct Track: Codable, Hashable, Sendable {
    public var id: TrackID
    public var netID: NetID
    public var layer: String
    public var width: Length
    /// Vertices of the centre line. Changing how many there are straightens every
    /// arc, so an edit can never leave a bulge on the wrong segment.
    public var points: [PCBPoint] { didSet { if oldValue.count != points.count { bulges = nil } } }
    /// DXF-style bulge per vertex, as `PCBPolygon` stores arcs: segment i runs from
    /// vertex i to i + 1 as an arc sweeping 4·atan(bulge), counter-clockwise when
    /// positive. Nil means every segment is straight.
    public var bulges: [Double]?
    public var differentialRouteID: String?
    public var lengthPattern: PCBLengthPattern?
    /// Automatic pad-centre lead; removed when the pad no longer overlaps its source.
    public var padBridge: PCBPadBridge?
    /// Saved only when set, so unlocked copper keeps its compact form.
    private var locked: Bool?
}

public extension Track {
    /// Whether any segment is an arc.
    var hasArcs: Bool { bulges?.count == points.count && bulges!.contains { $0 != 0 } }

    func bulge(at index: Int) -> Double {
        guard let bulges, bulges.count == points.count, bulges.indices.contains(index) else { return 0 }
        return bulges[index]
    }

    /// Segment `index` as a polyline from vertex `index` to the next, its arc flattened.
    func segmentPath(_ index: Int) -> [PCBPoint] {
        let a = points[index], b = points[index + 1]
        let bulge = bulge(at: index)
        guard bulge != 0 else { return [a, b] }
        // The closing edge b → a is straight, so the ring is the arc from a to b.
        return PCBArcGeometry.flatten([a, b], bulges: [bulge, 0])
    }

    /// The whole centre line with arcs flattened: what copper geometry, DRC,
    /// pours and fabrication outputs use.
    var path: [PCBPoint] {
        guard hasArcs else { return points }
        return points.indices.dropLast().flatMap { segmentPath($0).dropLast() } + [points[points.count - 1]]
    }
}

/// A placed through via retains its padstack independently of library membership.
public struct Via: Codable, Hashable, Sendable {
    public var id: ViaID
    public var netID: NetID
    public var position: PCBPoint
    public var typeID: ViaTypeID
    /// Routing drafts may contain only an ID; placement captures the padstack.
    public var padstack: ViaType?
    public var differentialRouteID: String?
    private var locked: Bool?
}

/// A named via padstack stored in the project constraints. Through vias only
/// for now; blind and buried spans can be added as extra fields later.
public struct ViaType: Codable, Hashable, Sendable, Identifiable {
    public var id: ViaTypeID
    public var drill: Length
    public var diameter: Length
    public var tentedTop: Bool
    public var tentedBottom: Bool
    /// Filled and capped (VIPPO), so it may sit inside an SMD pad when the DFM rules allow it.
    private var inPad: Bool?
    public var isValid: Bool {
        drill.siValue.isFinite && diameter.siValue.isFinite && drill.siValue > 0 && diameter.siValue > drill.siValue
    }
}

/// IPC-7251 density level for through-hole holes and copper a datasheet leaves
/// undimensioned. A hole is the lead's widest span plus 0.25 mm at A, 0.2 mm at B
/// and 0.15 mm at C. A pad is its hole plus two 0.05 mm minimum rings plus the
/// level's fabrication allowance: 0.6 mm at A (most copper), 0.5 mm at B (nominal),
/// 0.4 mm at C (least).
public enum LandPatternLevel: String, Codable, CaseIterable, Hashable, Sendable {
    case a = "A", b = "B", c = "C"
}

/// Fabrication minimums. The app keeps a default profile; each project stores
/// its own copy, taken from that profile when the project is created.
public struct PCBDifferentialCheckRules: Codable, Hashable, Sendable {
    public var dimensionalTolerance: Length
    /// Longitudinal pair length: corresponding P/N regions count once.
    public var maximumTotalLength: Length
    public var minimumWidth: Length?
    public var maximumWidth: Length?
    /// The low end is the board's minimum clearance between the two nets.
    public var maximumGap: Length?
    public init(dimensionalTolerance: Length = .init(siValue: 0.000001),
                maximumTotalLength: Length = .init(siValue: 0.004)) {
        self.dimensionalTolerance = dimensionalTolerance
        self.maximumTotalLength = maximumTotalLength
    }
    public var isValid: Bool {
        [dimensionalTolerance, maximumTotalLength].allSatisfy { $0.siValue.isFinite && $0.siValue >= 0 }
        && [minimumWidth, maximumWidth, maximumGap].allSatisfy { $0.map { $0.siValue.isFinite && $0.siValue > 0 } ?? true }
        && (minimumWidth == nil || maximumWidth == nil || minimumWidth!.siValue <= maximumWidth!.siValue)
    }
}

public struct DFMRules: Codable, Hashable, Sendable {
    /// One board-wide limit, independent of impedance-profile and imported pair settings.
    public var maximumPairLengthDifference: Length?
    public var effectiveMaximumPairLengthDifference: Length {
        get { maximumPairLengthDifference ?? .init(siValue: 0.002) }
        set { maximumPairLengthDifference = newValue }
    }
    public var differentialPairChecks: PCBDifferentialCheckRules?
    public var effectiveDifferentialPairChecks: PCBDifferentialCheckRules {
        get { differentialPairChecks ?? .init() }
        set { differentialPairChecks = newValue }
    }
    /// Manufacturing increment for impedance-profile dimensions. Older boards use 10 µm.
    public var geometryResolution: Length?
    public var effectiveGeometryResolution: Length {
        get { geometryResolution ?? .init(siValue: 0.00001) }
        set { geometryResolution = newValue }
    }
    public var polygonClearance: Length?
    public var effectivePolygonClearance: Length {
        get { polygonClearance ?? .init(siValue: 0.0002) }
        set { polygonClearance = newValue }
    }
    /// Checks enforce the minimum width and clearance; routing uses the preferred
    /// values wherever there is room.
    public var minTrackWidth: Length
    public var minClearance: Length
    /// Nil means 0.25 mm; never below the minimum.
    public var preferredTrackWidth: Length?
    /// Nil means 0.25 mm; never below the minimum.
    public var preferredClearance: Length?
    public var trackWidth: PCBDimensionRule {
        get { .init(minimum: minTrackWidth, preferred: .init(siValue: max(minTrackWidth.siValue, preferredTrackWidth?.siValue ?? 0.00025))) }
        set { minTrackWidth = newValue.minimum; preferredTrackWidth = newValue.preferred }
    }
    public var clearance: PCBDimensionRule {
        get { .init(minimum: minClearance, preferred: .init(siValue: max(minClearance.siValue, preferredClearance?.siValue ?? 0.00025))) }
        set { minClearance = newValue.minimum; preferredClearance = newValue.preferred }
    }
    public var minHoleSize: Length
    public var minAnnularRing: Length
    public var minHoleToHole: Length
    public var minCopperToEdge: Length
    public var minSilkToCopper: Length
    public var minSilkLineWidth: Length
    public var minSilkTextHeight: Length
    public var minSolderMaskWeb: Length
    /// Sizes copper for through-hole pads whose datasheet gives only the hole. Nil means level B.
    public var landPatternLevel: LandPatternLevel?
    /// Whether the fabricator fills and caps vias placed inside SMD pads. Nil means no.
    public var allowViaInPad: Bool?

    /// Track width and clearance are 0.15 mm minimum, 0.25 mm preferred. The rest
    /// are JLCPCB standard two-layer, 1 oz copper capabilities; the annular ring
    /// and hole spacing are the via limits (0.1 mm larger pad, 0.2 mm hole to hole).
    public static let standard = DFMRules(
        minTrackWidth: .init(siValue: 0.00015), minClearance: .init(siValue: 0.00015),
        minHoleSize: .init(siValue: 0.00015), minAnnularRing: .init(siValue: 0.00005),
        minHoleToHole: .init(siValue: 0.0002), minCopperToEdge: .init(siValue: 0.0002),
        minSilkToCopper: .init(siValue: 0.00015), minSilkLineWidth: .init(siValue: 0.00015),
        minSilkTextHeight: .init(siValue: 0.001), minSolderMaskWeb: .init(siValue: 0.0001))

    public init(minTrackWidth: Length, minClearance: Length, minHoleSize: Length, minAnnularRing: Length,
                minHoleToHole: Length, minCopperToEdge: Length, minSilkToCopper: Length, minSilkLineWidth: Length,
                minSilkTextHeight: Length, minSolderMaskWeb: Length, landPatternLevel: LandPatternLevel? = nil) {
        self.minTrackWidth = minTrackWidth; self.minClearance = minClearance; self.minHoleSize = minHoleSize
        self.minAnnularRing = minAnnularRing; self.minHoleToHole = minHoleToHole; self.minCopperToEdge = minCopperToEdge
        self.minSilkToCopper = minSilkToCopper; self.minSilkLineWidth = minSilkLineWidth
        self.minSilkTextHeight = minSilkTextHeight; self.minSolderMaskWeb = minSolderMaskWeb
        self.landPatternLevel = landPatternLevel
    }

    public enum Rule: String, CaseIterable, Sendable {
        case geometryResolution = "Geometry resolution"
        case polygonClearance = "Polygon clearance to other nets"
        case minTrackWidth = "Minimum track width", minClearance = "Minimum net-to-net clearance"
        case minHoleSize = "Minimum hole size", minAnnularRing = "Minimum annular ring"
        case minHoleToHole = "Minimum hole-to-hole spacing", minCopperToEdge = "Minimum copper to board edge"
        case minSilkToCopper = "Minimum silk to exposed copper", minSilkLineWidth = "Minimum silk line width"
        case minSilkTextHeight = "Minimum silk text height", minSolderMaskWeb = "Minimum solder mask web"
        public var keyPath: WritableKeyPath<DFMRules, Length> {
            switch self {
            case .geometryResolution: \.effectiveGeometryResolution
            case .polygonClearance: \.effectivePolygonClearance
            case .minTrackWidth: \.minTrackWidth
            case .minClearance: \.minClearance
            case .minHoleSize: \.minHoleSize
            case .minAnnularRing: \.minAnnularRing
            case .minHoleToHole: \.minHoleToHole
            case .minCopperToEdge: \.minCopperToEdge
            case .minSilkToCopper: \.minSilkToCopper
            case .minSilkLineWidth: \.minSilkLineWidth
            case .minSilkTextHeight: \.minSilkTextHeight
            case .minSolderMaskWeb: \.minSolderMaskWeb
            }
        }
    }
    public var isValid: Bool {
        Rule.allCases.allSatisfy { rule in
            let v = self[keyPath: rule.keyPath].siValue
            return v.isFinite && v > 0
        } && [preferredTrackWidth, preferredClearance].allSatisfy { $0.map { $0.siValue.isFinite && $0.siValue > 0 } ?? true }
        && effectiveDifferentialPairChecks.isValid
        && effectiveMaximumPairLengthDifference.siValue.isFinite && effectiveMaximumPairLengthDifference.siValue >= 0
    }
}

/// A routing dimension: checks enforce the minimum; routing uses the preferred
/// value wherever there is room and narrows toward the minimum only where needed.
public struct PCBDimensionRule: Codable, Hashable, Sendable {
    public var minimum: Length
    public var preferred: Length
    public init(minimum: Length, preferred: Length) { self.minimum = minimum; self.preferred = preferred }
    func isValid(allowingZero: Bool) -> Bool {
        let low = minimum.siValue, high = preferred.siValue
        return low.isFinite && high.isFinite && (allowingZero ? low >= 0 : low > 0) && high >= low
    }
}

public struct ConstraintSet: Codable, Hashable, Sendable {
    /// The first type is the default for routing.
    public var viaTypes: [ViaType]
    public var dfm: DFMRules?
    /// How far solder-mask openings extend beyond pad and via copper, unless a
    /// pad overrides it. Nil means `defaultSolderMaskExpansion`.
    public var solderMaskExpansion: Length?
    /// Letter height of reference designators on silkscreen, unless a placement
    /// sets its own. Nil means `defaultDesignatorHeight`.
    public var designatorHeight: Length?
    public var impedanceProfiles: [PCBImpedanceProfile]?
    public var netClasses: [NetClass]
    public var netAssignments: [NetAssignment]
    /// Temperature rise in kelvin that current-carrying copper is sized for. Nil means 20 K.
    public var allowedTemperatureRise: Double?
    /// Auto Layout's choices for this project; nil means the defaults.
    public var autoLayout: AutoLayoutSettings?
    public static let defaultSolderMaskExpansion = Length(siValue: 0.00001)
    public var effectiveClearance: PCBDimensionRule { (dfm ?? .standard).clearance }
    public init(viaTypes: [ViaType] = [], dfm: DFMRules? = nil, solderMaskExpansion: Length? = nil, designatorHeight: Length? = nil, netClasses: [NetClass] = [], netAssignments: [NetAssignment] = [], impedanceProfiles: [PCBImpedanceProfile]? = nil, allowedTemperatureRise: Double? = nil) {
        self.allowedTemperatureRise = allowedTemperatureRise
        self.viaTypes = viaTypes; self.dfm = dfm; self.solderMaskExpansion = solderMaskExpansion
        self.designatorHeight = designatorHeight
        self.netClasses = netClasses; self.netAssignments = netAssignments
        self.impedanceProfiles = impedanceProfiles
    }
    public func viaType(_ id: ViaTypeID) -> ViaType? { viaTypes.first { $0.id == id } }
    public var effectiveSolderMaskExpansion: Length { solderMaskExpansion ?? Self.defaultSolderMaskExpansion }
}

public struct NetClass: Codable, Hashable, Sendable {
    public var id: NetClassID
    public var name: String
    public var trackWidth: PCBDimensionRule
    public var clearance: PCBDimensionRule
}

public struct NetAssignment: Codable, Hashable, Sendable {
    public var netID: NetID
    public var netClassID: NetClassID
}

public struct Provenance: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Hashable, Sendable {
        case user, datasheet, referenceDesign = "reference_design", engineeringRule = "engineering_rule"
        case calculation, aiInference = "ai_inference", `import`
        /// A distributor's catalogue record, such as a DigiKey product listing.
        case distributor
    }
    public enum Confidence: String, Codable, Hashable, Sendable { case authoritative, high, medium, low }
    public var source: Source
    public var reference: String?
    public var page: Int?
    public var confidence: Confidence?
}

/// A straight edge, or circular arc when center is present. Coordinates are pad-local,
/// Y up. Arc direction is explicit; endpoints on the same point describe a full circle.
public struct PadOutlineEdge: Codable, Hashable, Sendable {
    public var start: PCBPoint
    public var end: PCBPoint
    public var center: PCBPoint?
    public var clockwise: Bool?
    public var sweep: Double {
        guard let c = center else { return 0 }
        var angle = atan2(end.y.siValue - c.y.siValue, end.x.siValue - c.x.siValue)
            - atan2(start.y.siValue - c.y.siValue, start.x.siValue - c.x.siValue)
        if clockwise == true { while angle >= 0 { angle -= 2 * .pi } }
        else { while angle <= 0 { angle += 2 * .pi } }
        return angle
    }
    /// Maximum sagitta 1 µm. Exact arcs remain in canonical documents.
    public func flattened(tolerance: Double = 0.000001) -> [PCBPoint] {
        guard let c = center else { return [start, end] }
        let r = hypot(start.x.siValue - c.x.siValue, start.y.siValue - c.y.siValue)
        guard r.isFinite, r > 0, sweep.isFinite else { return [] }
        let step = 2 * acos(max(-1, min(1, 1 - tolerance / r)))
        let count = min(4096, max(2, Int(ceil(abs(sweep) / max(step, 0.001)))))
        let initial = atan2(start.y.siValue - c.y.siValue, start.x.siValue - c.x.siValue)
        return (0...count).map { i in
            let a = initial + sweep * Double(i) / Double(count)
            return .init(x: .init(siValue: c.x.siValue + r * cos(a)), y: .init(siValue: c.y.siValue + r * sin(a)))
        }
    }
}

public extension FootprintPad {
    func rotated(_ point: PCBPoint) -> PCBPoint {
        let a = (rotationDegrees ?? 0) * .pi / 180
        return .init(x: .init(siValue: point.x.siValue * cos(a) - point.y.siValue * sin(a)),
                     y: .init(siValue: point.x.siValue * sin(a) + point.y.siValue * cos(a)))
    }
    var outlinePoints: [PCBPoint] { (outline ?? []).flatMap { $0.flattened().dropLast() } }
    static func contains(_ p: PCBPoint, in points: [PCBPoint]) -> Bool {
        var inside = false
        for i in points.indices {
            let a = points[i], b = points[(i+1)%points.count]
            if (a.y.siValue > p.y.siValue) != (b.y.siValue > p.y.siValue),
               p.x.siValue < (b.x.siValue-a.x.siValue) * (p.y.siValue-a.y.siValue) / (b.y.siValue-a.y.siValue) + a.x.siValue { inside.toggle() }
        }
        return inside
    }
    /// A routing anchor must actually touch the copper, including concave outlines.
    var connectionPosition: PCBPoint {
        let zero = PCBPoint(x: .init(siValue: 0), y: .init(siValue: 0))
        guard shape == .custom, !Self.contains(zero, in: outlinePoints), let first = outlinePoints.first else { return position }
        let p = rotated(first)
        return .init(x: .init(siValue: position.x.siValue+p.x.siValue), y: .init(siValue: position.y.siValue+p.y.siValue))
    }
    /// Reaches the corners of every copper layer's shape.
    var boundingRadius: Double {
        PadStackLayer.allCases.map { copper(on: $0) }.map { hypot($0.width.siValue, $0.height.siValue) / 2 }.max() ?? 0
    }

    var topCopper: PadCopperShape {
        .init(shape: shape, width: width, height: height, cornerRadiusRatio: cornerRadiusRatio, outline: outline)
    }
    func copper(on layer: PadStackLayer) -> PadCopperShape {
        switch layer {
        case .top: topCopper
        case .inner: inner ?? topCopper
        case .bottom: bottom ?? topCopper
        }
    }
    /// Whether the pad has copper on a pad-stack layer. An unplated through-hole pad whose copper
    /// on a layer is no larger than its hole has none there, as in Altium's pad stack: a soldered
    /// ring on one side of a locating hole (Würth's WA-SMSI spacer 9774080360R).
    func hasCopper(on layer: PadStackLayer) -> Bool {
        guard hasCopper else { return false }
        guard kind == .throughHole, let drill, !drill.plated else { return true }
        let copper = copper(on: layer)
        return copper.width.siValue > drill.width.siValue + 1e-9 || copper.height.siValue > drill.height.siValue + 1e-9
    }
    /// This pad with one layer's copper as its own shape, so single-shape
    /// geometry (paths, clearance, containment) applies to that layer.
    func onLayer(_ layer: PadStackLayer) -> FootprintPad {
        let copper = copper(on: layer)
        var result = self
        result.shape = copper.shape; result.width = copper.width; result.height = copper.height
        result.cornerRadiusRatio = copper.cornerRadiusRatio; result.outline = copper.outline
        result.inner = nil; result.bottom = nil
        return result
    }

    /// The copper boundary as a closed pad-local polygon, before rotation. Curves
    /// are sampled on the true outline, so the polygon lies within `tolerance` inside it.
    func copperBoundary(tolerance: Double = 0.000001) -> [PCBPoint] {
        let w = width.siValue / 2, h = height.siValue / 2
        func point(_ x: Double, _ y: Double) -> PCBPoint { .init(x: .init(siValue: x), y: .init(siValue: y)) }
        func steps(_ radius: Double, _ sweep: Double) -> Int {
            guard radius > tolerance else { return 1 }
            let step = 2 * acos(max(-1, min(1, 1 - tolerance / radius)))
            return min(4096, max(1, Int(ceil(sweep / max(step, 1e-6)))))
        }
        switch shape {
        case .rectangle:
            return [point(-w, -h), point(w, -h), point(w, h), point(-w, h)]
        case .roundedRectangle, .obround:
            let r = min(w, h) * 2 * (shape == .obround ? 0.5 : min(0.5, max(0, cornerRadiusRatio ?? 0.2)))
            guard r > tolerance else { return [point(-w, -h), point(w, -h), point(w, h), point(-w, h)] }
            let n = steps(r, .pi / 2)
            let corners = [(w - r, -h + r, -Double.pi / 2), (w - r, h - r, 0), (-w + r, h - r, Double.pi / 2), (-w + r, -h + r, Double.pi)]
            return corners.flatMap { cx, cy, start in
                (0...n).map { i in
                    let a = start + Double.pi / 2 * Double(i) / Double(n)
                    return point(cx + r * cos(a), cy + r * sin(a))
                }
            }
        case .circle, .oval:
            // The flattest part of an ellipse has the largest radius of curvature.
            let curvature = max(w, h) * max(w, h) / max(min(w, h), 1e-12)
            let n = max(16, steps(curvature, 2 * .pi))
            return (0..<n).map { i in
                let a = 2 * Double.pi * Double(i) / Double(n)
                return point(w * cos(a), h * sin(a))
            }
        case .custom:
            return outlinePoints
        }
    }

    var geometryProblems: [String] {
        var issues = maskRule?.problems ?? []
        if let expansion = maskExpansion, !expansion.siValue.isFinite {
            issues.append("Solder-mask expansion must be finite")
        }
        if (maskShape == nil) != (maskReferenceExpansion == nil) {
            issues.append("A separate solder-mask shape needs its documented reference expansion")
        }
        if let expansion = maskReferenceExpansion, !expansion.siValue.isFinite {
            issues.append("Solder-mask reference expansion must be finite")
        }
        if let maskShape {
            var mask = self
            mask.shape = maskShape.shape; mask.width = maskShape.width; mask.height = maskShape.height
            mask.cornerRadiusRatio = maskShape.cornerRadiusRatio; mask.outline = maskShape.outline; mask.drill = nil
            issues += mask.layerProblems(checkingDimensions: true).map { "Solder-mask opening: " + $0 }
        }
        if let a = rotationDegrees, !a.isFinite { issues.append("Pad rotation must be finite") }
        switch kind {
        case .smd:
            if drill != nil { issues.append("A surface-mount pad cannot have a hole") }
            if inner != nil || bottom != nil { issues.append("Only through-hole pads have inner and bottom copper shapes") }
            return issues + layerProblems(checkingDimensions: false)
        case .throughHole:
            if copperSide != nil { issues.append("A through-hole pad has copper on both sides; copper side applies to SMD pads") }
            if let drill, !(drill.width.siValue.isFinite && drill.height.siValue.isFinite && drill.width.siValue > 0 && drill.height.siValue > 0) {
                return issues + ["Hole width and height must be finite and positive"]
            }
            if drill == nil { issues.append("A through-hole pad needs a hole") }
            if !hasCopper { return issues }
            issues += layerProblems(checkingDimensions: false)
            if inner != nil { issues += onLayer(.inner).layerProblems(checkingDimensions: true).map { "Inner copper: " + $0 } }
            if bottom != nil { issues += onLayer(.bottom).layerProblems(checkingDimensions: true).map { "Bottom copper: " + $0 } }
            return issues
        }
    }
}

private extension FootprintPad {
    /// Problems of this pad's own shape, and of its hole within that shape.
    func layerProblems(checkingDimensions: Bool) -> [String] {
        let finite = width.siValue.isFinite && height.siValue.isFinite && width.siValue > 0 && height.siValue > 0
        if checkingDimensions {
            guard finite else { return ["Copper width and height must be finite and positive"] }
            if let ratio = cornerRadiusRatio, !ratio.isFinite || !(0...0.5).contains(ratio) {
                return ["Corner radius ratio must be between 0 and 0.5"]
            }
        }
        // Invalid top dimensions are reported with the pad itself.
        guard finite else { return [] }
        if shape == .custom {
            let issues = customOutlineProblems
            guard issues.isEmpty else { return issues }
        }
        guard let drill, !holeFits(drill) else { return [] }
        return [drill.plated ? "A plated hole must lie inside the copper, with copper all around it"
                             : "A hole must lie within the pad's copper outline"]
    }

    var customOutlineProblems: [String] {
        guard let edges = outline, !edges.isEmpty, edges.count <= 256 else { return ["Custom pads require a closed outline of 1–256 edges"] }
        var issues: [String] = []
        func finite(_ p: PCBPoint) -> Bool { p.x.siValue.isFinite && p.y.siValue.isFinite }
        func distance(_ a: PCBPoint, _ b: PCBPoint) -> Double { hypot(a.x.siValue-b.x.siValue, a.y.siValue-b.y.siValue) }
        for (i, edge) in edges.enumerated() {
            guard finite(edge.start), finite(edge.end), edge.center.map(finite) ?? true else { return ["Outline coordinates must be finite"] }
            if distance(edge.end, edges[(i + 1) % edges.count].start) > 1e-9 { issues.append("Custom pad outline must be closed and contiguous") }
            if let c = edge.center {
                if edge.clockwise == nil || distance(edge.start, c) < 1e-9 || abs(distance(edge.start,c)-distance(edge.end,c)) > 1e-8 {
                    issues.append("Circular arcs require equal nonzero radii and an explicit direction")
                }
            } else if distance(edge.start, edge.end) < 1e-9 { issues.append("Outline edge has zero length") }
        }
        guard issues.isEmpty else { return issues }
        let points = outlinePoints
        if points.contains(where: { abs($0.x.siValue) > width.siValue / 2 + 1e-8 || abs($0.y.siValue) > height.siValue / 2 + 1e-8 }) { issues.append("Custom outline exceeds its declared pad bounds") }
        guard points.count <= 4096 else { return issues + ["Custom outline exceeds the supported geometry complexity"] }
        func cross(_ a: PCBPoint, _ b: PCBPoint, _ c: PCBPoint) -> Double {
            (b.x.siValue-a.x.siValue)*(c.y.siValue-a.y.siValue) - (b.y.siValue-a.y.siValue)*(c.x.siValue-a.x.siValue)
        }
        for i in points.indices {
            let a = points[i], b = points[(i+1)%points.count]
            for j in points.indices where j > i + 1 && !(i == 0 && j == points.count - 1) {
                let c = points[j], d = points[(j+1)%points.count]
                let abC = cross(a,b,c), abD = cross(a,b,d), cdA = cross(c,d,a), cdB = cross(c,d,b)
                let overlap = max(min(a.x.siValue,b.x.siValue),min(c.x.siValue,d.x.siValue)) <= min(max(a.x.siValue,b.x.siValue),max(c.x.siValue,d.x.siValue)) + 1e-12
                    && max(min(a.y.siValue,b.y.siValue),min(c.y.siValue,d.y.siValue)) <= min(max(a.y.siValue,b.y.siValue),max(c.y.siValue,d.y.siValue)) + 1e-12
                if overlap && abC * abD <= 0 && cdA * cdB <= 0 { return issues + ["Custom outline must not intersect itself"] }
            }
        }
        let area = points.indices.reduce(0.0) { sum, i in
            let a = points[i], b = points[(i + 1) % points.count]
            return sum + a.x.siValue * b.y.siValue - b.x.siValue * a.y.siValue
        }
        if abs(area) < 1e-18 { issues.append("Custom outline must enclose copper area") }
        return issues
    }

    /// A plated hole needs a copper ring all round; an unplated one may be as
    /// large as the pad, allowing for the boundary's flattening tolerance.
    func holeFits(_ drill: PadDrill) -> Bool {
        let boundary = copperBoundary()
        guard boundary.count > 2 else { return false }
        let line = drill.centreLine
        let a = (line.start.x.siValue, line.start.y.siValue), b = (line.end.x.siValue, line.end.y.siValue)
        guard Self.contains(line.start, in: boundary), Self.contains(line.end, in: boundary) else { return false }
        return boundary.indices.allSatisfy { i in
            let c = boundary[i], d = boundary[(i + 1) % boundary.count]
            let gap = Self.segmentDistance(a, b, (c.x.siValue, c.y.siValue), (d.x.siValue, d.y.siValue))
            return drill.plated ? gap > line.radius + 1e-9 : gap >= line.radius - 0.000002
        }
    }
}

extension FootprintPad {
    static func segmentDistance(_ a: (Double, Double), _ b: (Double, Double), _ c: (Double, Double), _ d: (Double, Double)) -> Double {
        func cross(_ o: (Double, Double), _ p: (Double, Double), _ q: (Double, Double)) -> Double {
            (p.0 - o.0) * (q.1 - o.1) - (p.1 - o.1) * (q.0 - o.0)
        }
        func toSegment(_ p: (Double, Double), _ s: (Double, Double), _ e: (Double, Double)) -> Double {
            let dx = e.0 - s.0, dy = e.1 - s.1, squared = dx * dx + dy * dy
            let t = squared > 0 ? max(0, min(1, ((p.0 - s.0) * dx + (p.1 - s.1) * dy) / squared)) : 0
            return hypot(p.0 - s.0 - t * dx, p.1 - s.1 - t * dy)
        }
        let d1 = cross(c, d, a), d2 = cross(c, d, b), d3 = cross(a, b, c), d4 = cross(a, b, d)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { return 0 }
        return min(toSegment(a, c, d), toSegment(b, c, d), toSegment(c, a, b), toSegment(d, a, b))
    }
}
