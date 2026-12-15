import Foundation

/// What a keep-away intent keeps the owner away from.
public enum IntentTarget: Codable, Hashable, Sendable {
    case component(ComponentID)
    case net(NetID)

    // Written as `component: cmp_…` or `net: net_…`.
    private enum CodingKeys: String, CodingKey { case component, net }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try container.decodeIfPresent(ComponentID.self, forKey: .component) { self = .component(id) }
        else { self = .net(try container.decode(NetID.self, forKey: .net)) }
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .component(let id): try container.encode(id, forKey: .component)
        case .net(let id): try container.encode(id, forKey: .net)
        }
    }
}

public enum KeepAwayReason: String, Codable, Hashable, Sendable {
    /// Coupling from switching nodes, inductors or clocks.
    case noise
    /// Heat from a dissipating part.
    case thermal
}

/// How a net is wired between its pads.
public enum NetTopology: Codable, Hashable, Sendable {
    /// The shortest tree; the default.
    case steiner
    /// Every branch starts at this port of the owner.
    case star(portID: LogicalPortID)
    /// Through the pads in this order.
    case chain(endpoints: [NetEndpoint])
    /// These sense pads join the owner's pad on their own trace, apart from the
    /// current path.
    case kelvin(sense: [NetEndpoint])
    /// From the pin to the owner (a decoupling capacitor) and only then to the
    /// via or plane.
    case pinFirst
}

extension PlacementIntent.Kind {
    /// Components the intent names, each with the ports it names on them.
    public var componentReferences: [(component: ComponentID, ports: [LogicalPortID])] {
        func endpoints(_ list: [NetEndpoint]) -> [(component: ComponentID, ports: [LogicalPortID])] {
            list.map { ($0.componentID, [$0.portID]) }
        }
        switch self {
        case let .near(id, port): return [(id, port.map { [$0] } ?? [])]
        case let .betweenPorts(id, ports), let .decouples(id, ports, _): return [(id, ports)]
        case let .hotLoop(list): return endpoints(list)
        case let .keepAway(.component(id), _, _), let .sameSide(id), let .matched(id): return [(id, [])]
        case let .group(ids): return ids.map { ($0, []) }
        case let .topology(_, .chain(list)), let .topology(_, .kelvin(list)): return endpoints(list)
        default: return []
        }
    }

    public var netReferences: [NetID] {
        switch self {
        case let .avoidNet(id), let .keepAway(.net(id), _, _), let .topology(id, _): [id]
        case let .minimizeLoopArea(ids): ids
        default: []
        }
    }

    /// The intent with every reference passed through the maps. A map returning
    /// nil drops that reference; the intent is nil once it no longer means anything.
    public func mapped(component: (ComponentID) -> ComponentID?, net: (NetID) -> NetID?) -> Self? {
        func endpoint(_ e: NetEndpoint) -> NetEndpoint? { component(e.componentID).map { .init(componentID: $0, portID: e.portID) } }
        func unique<T: Hashable>(_ list: [T]) -> [T] { var seen: Set<T> = []; return list.filter { seen.insert($0).inserted } }
        switch self {
        case let .near(id, port): return component(id).map { .near(componentID: $0, portID: port) }
        case let .betweenPorts(id, ports): return component(id).map { .betweenPorts(componentID: $0, portIDs: ports) }
        case let .avoidNet(id): return net(id).map { .avoidNet($0) }
        case let .minimizeLoopArea(ids):
            let kept = unique(ids.compactMap(net))
            return kept.isEmpty ? nil : .minimizeLoopArea(netIDs: kept)
        case let .decouples(id, ports, rank): return component(id).map { .decouples(componentID: $0, portIDs: ports, rank: rank) }
        case let .hotLoop(list):
            let kept = list.compactMap(endpoint)
            return kept.count == list.count ? .hotLoop(endpoints: kept) : nil
        case .edge, .accessible, .heatSource, .heatSensitive, .stressSensitive: return self
        case let .matched(id): return component(id).map { .matched(componentID: $0) }
        case let .keepAway(.component(id), distance, reason): return component(id).map { .keepAway(from: .component($0), distance: distance, reason: reason) }
        case let .keepAway(.net(id), distance, reason): return net(id).map { .keepAway(from: .net($0), distance: distance, reason: reason) }
        case let .group(ids):
            let kept = unique(ids.compactMap(component))
            return kept.isEmpty ? nil : .group(componentIDs: kept)
        case let .sameSide(id): return component(id).map { .sameSide(componentID: $0) }
        case let .topology(id, topology):
            guard let id = net(id) else { return nil }
            switch topology {
            case let .chain(list):
                let kept = list.compactMap(endpoint)
                return kept.count == list.count ? .topology(netID: id, topology: .chain(endpoints: kept)) : nil
            case let .kelvin(list):
                let kept = list.compactMap(endpoint)
                return kept.isEmpty ? nil : .topology(netID: id, topology: .kelvin(sense: kept))
            default: return .topology(netID: id, topology: topology)
            }
        }
    }

    /// A rule the intent breaks on its own, regardless of the project.
    public var shapeProblem: String? {
        switch self {
        case let .betweenPorts(_, ports) where Set(ports).count < 2: "Between ports requires at least two distinct logical ports."
        case let .minimizeLoopArea(ids) where ids.isEmpty || Set(ids).count != ids.count: "Choose one or more distinct nets for the loop."
        case let .decouples(_, ports, rank) where ports.isEmpty || rank < 1: "Decoupling needs at least one port and a rank of 1 or more."
        case let .hotLoop(list) where list.count < 2 || Set(list).count != list.count: "A hot loop needs at least two distinct pads."
        case let .keepAway(_, distance?, _) where !(distance.siValue.isFinite && distance.siValue > 0): "Keep-away distance must be positive."
        case let .group(ids) where ids.isEmpty: "A group needs at least one other part."
        case let .heatSource(power?) where !(power.siValue.isFinite && power.siValue >= 0): "Dissipated power must be finite and nonnegative."
        case let .topology(_, .chain(list)) where list.count < 2: "A chain needs at least two pads."
        case let .topology(_, .kelvin(list)) where list.isEmpty: "A Kelvin connection needs at least one sense pad."
        default: nil
        }
    }
}

/// What a device's datasheet says about its own layout: the layout section's
/// rules and the layout-example figure, read once per device and kept with the
/// device in the shared library (§6.4 of AUTO_LAYOUT.md). Parts are named by
/// what they connect to, so the guidance applies to any project using the device.
public struct DeviceLayoutGuidance: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Hashable, Sendable {
        case extracted
        /// The datasheet has no layout guidance; asking again would cost tokens for nothing.
        case notFound = "not_found"
    }
    /// A supporting part: its class and the device ports it connects to directly.
    public struct PartReference: Codable, Hashable, Sendable {
        public var partClass: String
        public var ports: [LogicalPortID]
    }
    public struct Rule: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Hashable, Sendable {
            case near, betweenPorts = "between_ports", keepAway = "keep_away", sameSide = "same_side"
        }
        public var kind: Kind
        public var part: PartReference
        /// The device ports the part sits near or between, or whose nets it keeps away from.
        public var targetPorts: [LogicalPortID]
        public var strength: IntentStrength
        /// The datasheet's requirement, shortened.
        public var text: String
        public var page: Int?
        /// Projects that turned this rule off as wrong, so other projects using
        /// the device are warned. Anyone who finds the rule sound clears it.
        public var disabledIn: [ProjectMark]?
    }
    /// A project that turned a datasheet rule off.
    public struct ProjectMark: Codable, Hashable, Sendable {
        public var projectID: String
        public var projectName: String
    }
    /// One part of the layout-example figure, relative to the device body's centre.
    public struct ArrangedPart: Codable, Hashable, Sendable {
        public var part: PartReference
        public var x: Length
        public var y: Length
        public var rotationDegrees: Double?
        public var bottom: Bool?
    }
    public var status: Status
    /// SHA-256 of the document read.
    public var source: String?
    public var pages: [Int]
    public var rules: [Rule]
    public var arrangement: [ArrangedPart]
    /// Requirements outside the vocabulary, such as thermal vias under the exposed pad.
    public var notes: [String]
    public var vocabularyVersion: Int
}

/// How Auto Layout runs for this project (§12 of AUTO_LAYOUT.md).
public struct AutoLayoutSettings: Codable, Hashable, Sendable {
    public enum Effort: String, Codable, CaseIterable, Hashable, Sendable { case quick, normal, thorough }
    public enum AIUse: String, Codable, CaseIterable, Hashable, Sendable {
        case off
        /// Ask AI about missing datasheet guidance and unrecognised circuits at the start.
        case intents
    }
    public var effort: Effort
    public var aiUse: AIUse
    /// Off, only the parts not yet on the board are placed.
    public var allowMovingUnlockedParts: Bool
    /// On, routing treats all existing copper as locked for the run; off, it
    /// keeps existing unlocked routes unless they are in the way.
    public var lockExistingRoutes: Bool
    /// On, vias beneath component bodies carry no extra routing cost; off,
    /// routing prefers sites outside component bodies.
    public var allowViasUnderComponents: Bool
    /// How tightly parts and tracks pack (decided 2026-10-13). Low leaves about
    /// 1 mm more between parts and spreads tracks to their preferred widths and
    /// clearances; high packs parts closer and uses the minimums more readily.
    public enum Density: String, Codable, CaseIterable, Hashable, Sendable { case low, medium, high }
    public var density: Density
    /// On, the copies of a reused schematic sheet (channels; Altium's rooms)
    /// get one arrangement and one routing, laid out once and copied; off,
    /// every copy is placed and routed as independent parts (2026-11-10).
    public var reuseChannels: Bool
    /// On, pause to compare starting layouts; off, use the best placement score.
    public var chooseStartingLayout: Bool
    public var placeConnectors: Bool
    /// On, placed connectors stay where they are even when unlocked; off, unlocked
    /// connectors move like other unlocked parts (locked ones never move).
    public var preserveUnlockedConnectors: Bool
    /// On, ICs and large parts may also sit at 45°, 135° and so on; off, every
    /// part turns in 90° steps (added 2026-12-04, off by default).
    public var allowDiagonalRotations: Bool
    public var addMountingHoles: Bool
    public enum MountingHoleSize: String, Codable, CaseIterable, Hashable, Sendable {
        case m2 = "M2", m2_5 = "M2.5", m3 = "M3"

    }
    public var mountingHoleSize: MountingHoleSize
    public init(effort: Effort = .normal, aiUse: AIUse = .intents, allowMovingUnlockedParts: Bool = true, lockExistingRoutes: Bool = false,
                density: Density = .medium, allowViasUnderComponents: Bool = true, reuseChannels: Bool = true,
                chooseStartingLayout: Bool = true, placeConnectors: Bool = true, preserveUnlockedConnectors: Bool = true, allowDiagonalRotations: Bool = false,
                addMountingHoles: Bool = true, mountingHoleSize: MountingHoleSize = .m3) {
        self.effort = effort; self.aiUse = aiUse; self.allowMovingUnlockedParts = allowMovingUnlockedParts
        self.lockExistingRoutes = lockExistingRoutes; self.density = density
        self.allowViasUnderComponents = allowViasUnderComponents
        self.reuseChannels = reuseChannels
        self.chooseStartingLayout = chooseStartingLayout
        self.placeConnectors = placeConnectors
        self.preserveUnlockedConnectors = preserveUnlockedConnectors
        self.allowDiagonalRotations = allowDiagonalRotations
        self.addMountingHoles = addMountingHoles
        self.mountingHoleSize = mountingHoleSize
    }
    private enum CodingKeys: String, CodingKey { case effort, aiUse, allowMovingUnlockedParts, lockExistingRoutes, density, allowViasUnderComponents, reuseChannels, chooseStartingLayout, placeConnectors, preserveUnlockedConnectors, allowDiagonalRotations, addMountingHoles, mountingHoleSize }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(effort: try c.decodeIfPresent(Effort.self, forKey: .effort) ?? .normal,
                  aiUse: try c.decodeIfPresent(AIUse.self, forKey: .aiUse) ?? .intents,
                  allowMovingUnlockedParts: try c.decodeIfPresent(Bool.self, forKey: .allowMovingUnlockedParts) ?? true,
                  lockExistingRoutes: try c.decodeIfPresent(Bool.self, forKey: .lockExistingRoutes) ?? false,
                  density: try c.decodeIfPresent(Density.self, forKey: .density) ?? .medium,
                  allowViasUnderComponents: try c.decodeIfPresent(Bool.self, forKey: .allowViasUnderComponents) ?? true,
                  reuseChannels: try c.decodeIfPresent(Bool.self, forKey: .reuseChannels) ?? true,
                  chooseStartingLayout: try c.decodeIfPresent(Bool.self, forKey: .chooseStartingLayout) ?? true,
                  placeConnectors: try c.decodeIfPresent(Bool.self, forKey: .placeConnectors) ?? true,
                  preserveUnlockedConnectors: try c.decodeIfPresent(Bool.self, forKey: .preserveUnlockedConnectors) ?? true,
                  allowDiagonalRotations: try c.decodeIfPresent(Bool.self, forKey: .allowDiagonalRotations) ?? false,
                  addMountingHoles: try c.decodeIfPresent(Bool.self, forKey: .addMountingHoles) ?? true,
                  mountingHoleSize: try c.decodeIfPresent(MountingHoleSize.self, forKey: .mountingHoleSize) ?? .m3)
    }
}
