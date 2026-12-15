import Foundation

public struct AssemblyVariantID: StableIdentifier {
    public static let prefix = "variant_"
    public let rawValue: String
    public init?(rawValue: String) {
        guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }
        self.rawValue = rawValue
    }
}

public struct AssemblyVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: AssemblyVariantID
    public var name: String
    /// Keys are physical component IDs from resolvedSheetHierarchy(), which include
    /// stable sheet-instance paths. Missing entries inherit the source population.
    public var populationOverrides: [String: Population.Default]
    /// A different part fitted in this variant (Altium's alternate part), keyed
    /// like `populationOverrides`. The part must suit the component's device.
    public var partOverrides: [String: PartID]
    /// Engineering values that differ in this variant, keyed like `populationOverrides`.
    public var requirementOverrides: [String: ComponentRequirements]

    private enum CodingKeys: String, CodingKey { case id, name, populationOverrides, partOverrides, requirementOverrides }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(AssemblyVariantID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        populationOverrides = try c.decodeIfPresent([String: Population.Default].self, forKey: .populationOverrides) ?? [:]
        partOverrides = try c.decodeIfPresent([String: PartID].self, forKey: .partOverrides) ?? [:]
        requirementOverrides = try c.decodeIfPresent([String: ComponentRequirements].self, forKey: .requirementOverrides) ?? [:]
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(populationOverrides, forKey: .populationOverrides)
        if !partOverrides.isEmpty { try c.encode(partOverrides, forKey: .partOverrides) }
        if !requirementOverrides.isEmpty { try c.encode(requirementOverrides, forKey: .requirementOverrides) }
    }
}

public extension Project {

    func isAssemblyComponent(_ component: ComponentInstance) -> Bool {
        guard !component.isHierarchySymbol && defaultSupplyName(for: component) == nil
            && !(component.device == .generic(.testPoint) && component.selectedPartID == nil)
            && component.device != .generic(.netTie) else { return false }
        // A library or imported net tie is board copper as well: nothing to buy or place.
        guard let placement = pcbPlacements.first(where: { $0.componentID == component.id }) else { return true }
        return footprints.first { $0.id == placement.footprintID }?.isNetTie != true
    }

    func assemblyVariantIssues() -> [ValidationIssue] {
        guard assemblyVariants?.isEmpty == false else { return [] }
        var issues: [ValidationIssue] = []
        var ids: Set<AssemblyVariantID> = [], names: Set<String> = []
        let physical = try? resolvedSheetHierarchy()
        let components = Dictionary((physical?.components ?? []).map { ($0.id.rawValue, $0) }, uniquingKeysWith: { a, _ in a })
        for variant in assemblyVariants ?? [] {
            let name = variant.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !ids.insert(variant.id).inserted {
                issues.append(.init(.duplicateID, object: variant.id.rawValue, message: "Assembly variant IDs must be unique"))
            }
            if name.isEmpty || name == "base design" || !names.insert(name).inserted {
                issues.append(.init(.invalidConstraint, object: variant.id.rawValue, message: "Assembly variants need unique, nonempty names other than Base Design"))
            }
            for key in Set(variant.populationOverrides.keys).union(variant.partOverrides.keys).union(variant.requirementOverrides.keys).sorted() {
                if let component = components[key], physical?.isAssemblyComponent(component) == true { continue }
                issues.append(.init(.missingReference, object: variant.id.rawValue, message: "Variant override refers to an unavailable assembly component: \(key)"))
            }
            for (key, partID) in variant.partOverrides.sorted(by: { $0.key < $1.key }) {
                guard let part = parts.first(where: { $0.id == partID }) else {
                    issues.append(.init(.missingReference, object: variant.id.rawValue, message: "Part override for \(key) refers to a missing part \(partID.rawValue)"))
                    continue
                }
                if let component = components[key], let device = physical?.device(for: component), device.id != part.deviceID,
                   device.logicalPortIDs != devices.first(where: { $0.id == part.deviceID })?.logicalPortIDs {
                    issues.append(.init(.incompatibleSelection, object: variant.id.rawValue, message: "Part override for \(component.reference) has different logical ports"))
                }
            }
        }
        return issues
    }

}
