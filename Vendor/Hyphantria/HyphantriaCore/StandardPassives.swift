import Foundation

public enum StandardPassiveSize: String, Codable, CaseIterable, Sendable {
    case s0201 = "0201", s0402 = "0402", s0603 = "0603", s0805 = "0805"
    case s1206 = "1206", s1210 = "1210", s1812 = "1812", s2512 = "2512"

}

public struct PassiveDefaults: Codable, Hashable, Sendable {
    public var resistor: StandardPassiveSize
    public var capacitor: StandardPassiveSize

}

public extension GenericDeviceKind {
    /// Two-terminal chip parts that come in the standard imperial sizes.
    static let standardPassives: [GenericDeviceKind] = [.resistor, .capacitor, .inductor, .ferriteBead, .fuse]
    var isStandardPassive: Bool { Self.standardPassives.contains(self) }
}

public extension Project {
    /// Explicit assignment wins; selected parts must agree with it (validated).
    func physicalPackageID(for component: ComponentInstance) -> PackageID? {
        component.selectedPackageID ?? parts.first { $0.id == component.selectedPartID }?.packageID
    }

    /// Assigned generic chip passives and copper testpoints use their logical
    /// port numbers as physical pin identifiers.
    func physicalPinMap(for component: ComponentInstance) -> [LogicalPortID: [PackagePinID]] {
        if let part = parts.first(where: { $0.id == component.selectedPartID }) {
            let mapping = polarizedCapacitorPortMapping(for: component, part: part)
            var result = mapping.map { ports in ports.mapValues { part.pinMap[$0] ?? [] } } ?? part.pinMap
            guard let override = component.pinMapOverride else { return result }
            for (port, pins) in override {
                guard let portID = LogicalPortID(rawValue: port) else { continue }
                result[portID] = pins.compactMap(PackagePinID.init(rawValue:))
            }
            return result
        }
        guard case .generic(let kind) = component.device,
              component.selectedPackageID != nil else { return [:] }
        if kind == .testPoint {
            return [LogicalPortID(rawValue: "1")!: [PackagePinID(rawValue: "1")!]]
        }
        if kind == .netTie {
            return [LogicalPortID(rawValue: "1")!: [PackagePinID(rawValue: "1")!],
                    LogicalPortID(rawValue: "2")!: [PackagePinID(rawValue: "2")!]]
        }
        guard kind.isStandardPassive else { return [:] }
        return [LogicalPortID(rawValue: "1")!: [PackagePinID(rawValue: "1")!],
                LogicalPortID(rawValue: "2")!: [PackagePinID(rawValue: "2")!]]
    }

}
