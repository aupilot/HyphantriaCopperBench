import BoardModel

/// What a net is for. One role per net; see `IntentInference` for the order in which rules claim a net.
public enum NetRole: String, Sendable, CaseIterable {
    case ground
    case powerRail = "power_rail"
    case switchingNode = "switching_node"
    case diffPair = "diff_pair"
    case currentSense = "current_sense"
    case highCurrent = "high_current"
    case clock
    case highSpeed = "high_speed"
    case sensitiveAnalog = "sensitive_analog"
    case signal
}

/// What a part is for, when it is one of the parts the categories care about.
public enum PartRole: String, Sendable, CaseIterable {
    case switchingRegulator = "switching_regulator"
    case linearRegulator = "linear_regulator"
    case powerFET = "power_fet"
    case motorDriver = "motor_driver"
    case currentSenseResistor = "current_sense_resistor"
    case fuse
    case decouplingCapacitor = "decoupling_capacitor"
    case bulkCapacitor = "bulk_capacitor"
    /// A capacitor at a connector's supply pins, filtering what enters or leaves the board; it serves no IC pin.
    case filterCapacitor = "filter_capacitor"
    case crystal
    case connector
}

/// Heat a part gives off, or heat it should be kept from.
public enum HeatRole: String, Sendable, CaseIterable {
    case source, sensitive
}

/// Current is a class, not amperes: fuse, regulator and FET ratings are ceilings rather than the actual draw.
public enum CurrentClass: String, Sendable, CaseIterable, Comparable {
    /// Carries no supply current.
    case signal
    case under0_5A = "under_0.5A"
    case from0_5To2A = "0.5-2A"
    case from2To5A = "2-5A"
    case over5A = "over_5A"

    public init(amperes: Double) {
        switch amperes {
        case ..<0.5: self = .under0_5A
        case ..<2: self = .from0_5To2A
        case ...5: self = .from2To5A
        default: self = .over5A
        }
    }

    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

/// Who made an entry. A higher source wins: user over ai over rules.
public enum IntentSource: String, Sendable, CaseIterable, Comparable {
    case rules, ai, user
    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

public struct NetIntent: Sendable, Equatable {
    public var role: NetRole
    public var current: CurrentClass
    /// The other net of a differential pair.
    public var partner: String?
    /// 0…1: how sure the source is of the role.
    public var confidence: Double
    public var source: IntentSource
    /// The rules that fired, in words.
    public var evidence: [String]
    /// Short hash of the net's pads; an entry whose net changed is inferred again.
    public var fingerprint: String

    public init(role: NetRole, current: CurrentClass, partner: String? = nil, confidence: Double, source: IntentSource = .rules,
                evidence: [String], fingerprint: String) {
        self.role = role; self.current = current; self.partner = partner; self.confidence = confidence
        self.source = source; self.evidence = evidence; self.fingerprint = fingerprint
    }

    /// The conclusion without its provenance: what a hand edit changes.
    func sameConclusion(as other: NetIntent) -> Bool {
        role == other.role && current == other.current && partner == other.partner && confidence == other.confidence
    }
}

public struct PartIntent: Sendable, Equatable {
    public var role: PartRole?
    public var heat: HeatRole?
    public var current: CurrentClass?
    /// For a decoupling capacitor: the IC pad it serves.
    public var decouples: String?
    public var confidence: Double
    public var source: IntentSource
    public var evidence: [String]
    /// Short hash of the part's footprint, value, part number and pad nets.
    public var fingerprint: String

    public init(role: PartRole? = nil, heat: HeatRole? = nil, current: CurrentClass? = nil, decouples: String? = nil,
                confidence: Double = 1, source: IntentSource = .rules, evidence: [String] = [], fingerprint: String) {
        self.role = role; self.heat = heat; self.current = current; self.decouples = decouples
        self.confidence = confidence; self.source = source; self.evidence = evidence; self.fingerprint = fingerprint
    }

    /// True when no rule said anything about the part.
    public var isEmpty: Bool { role == nil && heat == nil && current == nil && decouples == nil }

    func sameConclusion(as other: PartIntent) -> Bool {
        role == other.role && heat == other.heat && current == other.current && decouples == other.decouples
            && confidence == other.confidence
    }
}

/// The intent of every net with pads and every placed part.
public struct DesignIntent: Sendable, Equatable {
    public var netlistHash: String
    public var nets: [String: NetIntent]
    public var parts: [String: PartIntent]

    public init(netlistHash: String, nets: [String: NetIntent], parts: [String: PartIntent]) {
        self.netlistHash = netlistHash; self.nets = nets; self.parts = parts
    }

    /// Entries below this confidence are listed for review.
    public static let lowConfidence = 0.7

    public var lowConfidenceNets: [String] {
        nets.filter { $0.value.confidence < Self.lowConfidence }.keys.sorted(by: NaturalOrder.less)
    }

    public var lowConfidenceParts: [String] {
        parts.filter { !$0.value.isEmpty && $0.value.confidence < Self.lowConfidence }.keys.sorted(by: NaturalOrder.less)
    }
}
