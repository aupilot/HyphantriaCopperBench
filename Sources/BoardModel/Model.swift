// CopperBench's board model. Every importer produces it; nothing after an importer
// knows the source format. Coordinates and lengths are integer nanometres.
// Objects are named by design names (refdes, `U3.12`, net names); tool-native IDs
// are kept only as optional extras that nothing depends on.

/// A point in board coordinates, nanometres. Y grows the way the source tool draws it.
public struct Point: Hashable, Comparable, Sendable {
    public var x: Int64
    public var y: Int64
    public init(_ x: Int64, _ y: Int64) { self.x = x; self.y = y }
    public static func < (a: Point, b: Point) -> Bool { a.x != b.x ? a.x < b.x : a.y < b.y }
}

/// Converts millimetres to nanometres, rounding to the nearest nanometre.
@inline(__always) public func nm(mm: Double) -> Int64 { Int64((mm * 1_000_000).rounded()) }
/// Converts metres to nanometres, rounding to the nearest nanometre.
@inline(__always) public func nm(m: Double) -> Int64 { Int64((m * 1_000_000_000).rounded()) }
@inline(__always) public func mm(_ nanometres: Int64) -> Double { Double(nanometres) / 1_000_000 }

/// Copper as a core grown by a radius: one point is a disk, two points a stadium
/// (a track segment), three or more a filled polygon with rounded corners.
public struct Shape: Hashable, Sendable {
    public var core: [Point]
    public var radius: Int64
    public init(core: [Point], radius: Int64) { self.core = core; self.radius = radius }
}

/// A filled area: one outer ring and the holes inside it. Rings are closed implicitly.
public struct Region: Hashable, Sendable {
    public var outer: [Point]
    public var holes: [[Point]]
    public init(outer: [Point], holes: [[Point]] = []) { self.outer = outer; self.holes = holes }
}

public enum Side: String, Sendable { case top, bottom }

public struct Board: Sendable {
    public var source: Source
    /// Board outline; cut-outs milled through the board are its holes.
    public var outline: Region?
    /// Copper layer names in stack order, top first.
    public var copperLayers: [String]
    public var stackup: Stackup?
    public var components: [Component]
    public var nets: [Net]
    public var pads: [Pad]
    public var tracks: [TrackSegment]
    public var vias: [Via]
    public var zones: [Zone]
    /// Copper that is neither pad, track, via nor zone: plated mounting holes, fiducials, copper artwork.
    public var otherCopper: [CopperFeature]
    public var rules: DesignRules

    public init(source: Source, outline: Region?, copperLayers: [String], stackup: Stackup?, components: [Component],
                nets: [Net], pads: [Pad], tracks: [TrackSegment], vias: [Via], zones: [Zone],
                otherCopper: [CopperFeature], rules: DesignRules) {
        self.source = source; self.outline = outline; self.copperLayers = copperLayers; self.stackup = stackup
        self.components = components; self.nets = nets; self.pads = pads; self.tracks = tracks; self.vias = vias
        self.zones = zones; self.otherCopper = otherCopper; self.rules = rules
    }
}

/// Where the board came from.
public struct Source: Sendable {
    /// Importer id, e.g. `hyphantria`.
    public var format: String
    /// The source's own schema version.
    public var formatVersion: String
    /// The input's file or folder name, without directories.
    public var name: String
    /// Every file the importer read, as paths inside the input, with their SHA-256.
    public var files: [SourceFile]
    /// What the importer assumed, repaired or could not read, in a fixed order.
    public var notes: [String]
    public init(format: String, formatVersion: String, name: String, files: [SourceFile], notes: [String] = []) {
        self.format = format; self.formatVersion = formatVersion; self.name = name; self.files = files; self.notes = notes
    }
}

public struct SourceFile: Sendable {
    public var path: String
    public var sha256: String
    public init(path: String, sha256: String) { self.path = path; self.sha256 = sha256 }
}

public struct Stackup: Sendable {
    public var totalThickness: Int64?
    /// Copper thickness by layer name.
    public var copperThickness: [String: Int64]
    /// Dielectrics from top to bottom.
    public var dielectrics: [Dielectric]
    public init(totalThickness: Int64?, copperThickness: [String: Int64], dielectrics: [Dielectric]) {
        self.totalThickness = totalThickness; self.copperThickness = copperThickness; self.dielectrics = dielectrics
    }
}

public struct Dielectric: Sendable {
    public var material: String
    public var thickness: Int64?
    public var dielectricConstant: Double?
    public init(material: String, thickness: Int64?, dielectricConstant: Double?) {
        self.material = material; self.thickness = thickness; self.dielectricConstant = dielectricConstant
    }
}

public struct Component: Sendable {
    /// Reference designator, unique on the board.
    public var refdes: String
    public var value: String?
    public var footprint: String
    public var manufacturer: String?
    public var mpn: String?
    public var side: Side
    public var position: Point
    /// Counter-clockwise, degrees.
    public var rotation: Double
    /// Schematic sheet path, when the source has one.
    public var sheet: String?
    public var nativeID: String?
    /// The part's class as the source states it; nil when the source does not say.
    public var kind: ComponentKind?
    /// Values and ratings the source states, in SI units (ohm, farad, henry, ampere, volt, watt, hertz),
    /// keyed by snake_case name: resistance, capacitance, inductance, current_rating, saturation_current,
    /// forward_current, drain_current, collector_current, voltage_rating, power_rating, nominal_frequency.
    public var values: [String: Double]
    public init(refdes: String, value: String?, footprint: String, manufacturer: String?, mpn: String?, side: Side,
                position: Point, rotation: Double, sheet: String?, nativeID: String?, kind: ComponentKind? = nil,
                values: [String: Double] = [:]) {
        self.refdes = refdes; self.value = value; self.footprint = footprint; self.manufacturer = manufacturer; self.mpn = mpn
        self.side = side; self.position = position; self.rotation = rotation; self.sheet = sheet; self.nativeID = nativeID
        self.kind = kind; self.values = values
    }
}

/// A tool-neutral part class.
public enum ComponentKind: String, Sendable, CaseIterable {
    case resistor, capacitor, polarizedCapacitor = "polarized_capacitor", inductor, ferriteBead = "ferrite_bead"
    case diode, schottky, zener, tvs, led, fuse, crystal, resonator, oscillator
    /// A transistor whose type the source does not give.
    case transistor
    case bjt, mosfet, jfet, ic, connector, `switch`, transformer, relay, battery
    case testPoint = "test_point", netTie = "net_tie", mechanical, other
}

/// A pin's electrical type, as the source's symbol declares it.
public enum PinType: String, Sendable, CaseIterable {
    case input, output, bidirectional, passive
    case powerIn = "power_in", powerOut = "power_out", ground
    case openDrain = "open_drain", noConnect = "no_connect", analogIn = "analog_in", switching
}

/// What the design itself declares about a net, when the source records it.
public struct NetDeclaration: Sendable, Equatable {
    /// Tool-neutral traits: power, ground, analog, digital, high_speed, differential, sensitive, switching, high_current.
    public var traits: Set<String>
    /// Amperes; the larger of the typical and maximum current when both are stated.
    public var current: Double?
    /// Volts.
    public var voltage: Double?
    /// The other net of a differential pair.
    public var pairedWith: String?
    public init(traits: Set<String> = [], current: Double? = nil, voltage: Double? = nil, pairedWith: String? = nil) {
        self.traits = traits; self.current = current; self.voltage = voltage; self.pairedWith = pairedWith
    }
    public var isEmpty: Bool { traits.isEmpty && current == nil && voltage == nil && pairedWith == nil }
}

public struct Net: Sendable {
    /// Unique on the board.
    public var name: String
    public var netClass: String?
    public var nativeID: String?
    public var declared: NetDeclaration?
    public init(name: String, netClass: String?, nativeID: String?, declared: NetDeclaration? = nil) {
        self.name = name; self.netClass = netClass; self.nativeID = nativeID; self.declared = declared
    }
}

/// Copper on a set of layers with one outline. A plated pad with different shapes per layer has several.
public struct LayerShape: Sendable {
    /// Layer names in stack order.
    public var layers: [String]
    public var shape: Shape
    public init(layers: [String], shape: Shape) { self.layers = layers; self.shape = shape }
}

public struct Pad: Sendable {
    /// `<refdes>.<number>`, unique on the board.
    public var name: String
    public var component: String
    public var number: String
    public var net: String?
    public var kind: Kind
    /// Where routing connects, in board coordinates.
    public var position: Point
    public var drill: Int64?
    public var shapes: [LayerShape]
    /// Its copper on several layers is one conductor, joined by a plated hole.
    public var joinsLayers: Bool
    public var nativeID: String?
    /// The pin's function name from the symbol (SW, VIN, D+), when the source has one.
    public var pin: String?
    public var pinType: PinType?
    /// An exposed or thermal pad, as the source marks it.
    public var exposed: Bool
    public enum Kind: String, Sendable { case smd, throughHole = "through_hole", mechanical }
    public init(name: String, component: String, number: String, net: String?, kind: Kind, position: Point,
                drill: Int64?, shapes: [LayerShape], joinsLayers: Bool, nativeID: String?,
                pin: String? = nil, pinType: PinType? = nil, exposed: Bool = false) {
        self.name = name; self.component = component; self.number = number; self.net = net; self.kind = kind
        self.position = position; self.drill = drill; self.shapes = shapes; self.joinsLayers = joinsLayers
        self.nativeID = nativeID; self.pin = pin; self.pinType = pinType; self.exposed = exposed
    }
}

/// One straight piece of a track. An arc arrives as several pieces sharing `index`, with `arc` set.
public struct TrackSegment: Sendable {
    /// The source track the piece belongs to.
    public var track: String
    /// Segment number along that track.
    public var index: Int
    public var layer: String
    public var net: String?
    public var width: Int64
    public var start: Point
    public var end: Point
    public var arc: Bool
    public init(track: String, index: Int, layer: String, net: String?, width: Int64, start: Point, end: Point, arc: Bool) {
        self.track = track; self.index = index; self.layer = layer; self.net = net; self.width = width
        self.start = start; self.end = end; self.arc = arc
    }
    public var shape: Shape { .init(core: [start, end], radius: width / 2) }
}

public struct Via: Sendable {
    public var name: String
    public var net: String?
    public var position: Point
    public var drill: Int64
    public var diameter: Int64
    /// Copper layers it joins, in stack order.
    public var layers: [String]
    public var tentedTop: Bool
    public var tentedBottom: Bool
    public init(name: String, net: String?, position: Point, drill: Int64, diameter: Int64, layers: [String],
                tentedTop: Bool, tentedBottom: Bool) {
        self.name = name; self.net = net; self.position = position; self.drill = drill; self.diameter = diameter
        self.layers = layers; self.tentedTop = tentedTop; self.tentedBottom = tentedBottom
    }
    public var shape: Shape { .init(core: [position], radius: diameter / 2) }
}

/// A copper pour: its drawn outline and the copper it filled to.
public struct Zone: Sendable {
    public var name: String
    public var layer: String
    public var net: String?
    public var outline: [Point]
    /// Separate islands of poured copper.
    public var fill: [Region]
    public init(name: String, layer: String, net: String?, outline: [Point], fill: [Region]) {
        self.name = name; self.layer = layer; self.net = net; self.outline = outline; self.fill = fill
    }
}

public struct CopperFeature: Sendable {
    public var name: String
    public var kind: Kind
    public var net: String?
    public var layers: [String]
    public var shape: Shape
    public var joinsLayers: Bool
    public enum Kind: String, Sendable { case platedHole = "plated_hole", fiducial, artwork }
    public init(name: String, kind: Kind, net: String?, layers: [String], shape: Shape, joinsLayers: Bool) {
        self.name = name; self.kind = kind; self.net = net; self.layers = layers; self.shape = shape; self.joinsLayers = joinsLayers
    }
}

/// A minimum and the value designers aim for when there is room.
public struct DimensionRule: Sendable {
    public var minimum: Int64
    public var preferred: Int64?
    public init(minimum: Int64, preferred: Int64?) { self.minimum = minimum; self.preferred = preferred }
}

public struct DesignRules: Sendable {
    /// Whether the source declared its own rules; false means the importer's defaults.
    public var declared: Bool
    public var clearance: DimensionRule
    public var trackWidth: DimensionRule
    public var minDrill: Int64?
    public var minAnnularRing: Int64?
    public var minHoleToHole: Int64?
    public var minCopperToEdge: Int64?
    /// Hole edge to other nets' copper.
    public var minHoleToCopper: Int64?
    public var netClasses: [NetClassRule]
    public init(declared: Bool, clearance: DimensionRule, trackWidth: DimensionRule, minDrill: Int64?, minAnnularRing: Int64?,
                minHoleToHole: Int64?, minCopperToEdge: Int64?, netClasses: [NetClassRule], minHoleToCopper: Int64? = nil) {
        self.declared = declared; self.clearance = clearance; self.trackWidth = trackWidth; self.minDrill = minDrill
        self.minAnnularRing = minAnnularRing; self.minHoleToHole = minHoleToHole; self.minCopperToEdge = minCopperToEdge
        self.minHoleToCopper = minHoleToCopper
        self.netClasses = netClasses
    }
}

public struct NetClassRule: Sendable {
    public var name: String
    public var clearance: DimensionRule
    public var trackWidth: DimensionRule
    public init(name: String, clearance: DimensionRule, trackWidth: DimensionRule) {
        self.name = name; self.clearance = clearance; self.trackWidth = trackWidth
    }
}
