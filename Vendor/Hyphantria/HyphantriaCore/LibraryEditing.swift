import Foundation

/// Definitions start at version 1, including bundled definitions without a version field.
@propertyWrapper
public struct DefinitionVersion: Codable, Hashable, Sendable {
    public var wrappedValue: Int
    public init(wrappedValue: Int = 1) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        wrappedValue = try container.decode(Int.self)
        guard wrappedValue > 0, wrappedValue < Int.max else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Definition versions must be positive integers below Int.max.")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

extension KeyedDecodingContainer {
    public func decode(_ type: DefinitionVersion.Type, forKey key: Key) throws -> DefinitionVersion {
        try decodeIfPresent(type, forKey: key) ?? .init()
    }
}

public extension Project {

    /// Bind a replacement's physical mapping by polarity while keeping the
    /// schematic's logical IDs. Values and ratings remain the engineer's choice.
    func polarizedCapacitorPortMapping(for component: ComponentInstance, part: PartDefinition,
                                      from library: Project? = nil) -> [LogicalPortID: LogicalPortID]? {
        guard deviceClass(of: component) == .polarizedCapacitor,
              let candidate = (library ?? self).devices.first(where: { $0.id == part.deviceID }),
              candidate.deviceClass == .polarizedCapacitor, candidate.units.count == 1,
              let candidatePorts = GenericDeviceKind.polarizedCapacitor.canonicalPorts(candidate.units[0].ports) else { return nil }
        let ownPorts: [LogicalPortID: LogicalPortID]
        switch component.device {
        case .generic(.polarizedCapacitor):
            ownPorts = Dictionary(uniqueKeysWithValues: GenericDeviceKind.polarizedCapacitor.logicalPorts.map { ($0, $0) })
        case .definition(let id):
            guard let device = devices.first(where: { $0.id == id }), device.units.count == 1,
                  let mapping = GenericDeviceKind.polarizedCapacitor.canonicalPorts(device.units[0].ports) else { return nil }
            ownPorts = mapping
        default: return nil
        }
        let inverse = Dictionary(uniqueKeysWithValues: candidatePorts.map { ($0.value, $0.key) })
        return ownPorts.mapValues { inverse[$0]! }
    }

    /// The device class a component belongs to, whether it is drawn as a generic
    /// symbol or resolved to a library definition that declares that class.
    func deviceClass(of component: ComponentInstance) -> GenericDeviceKind? {
        switch component.device {
        case .generic(let kind): kind
        case .sheet: nil
        case .definition(let id): devices.first { $0.id == id }.flatMap { GenericDeviceKind.recognized($0.type) }
        }
    }

}

public extension DeviceDefinition {
    /// The class this device's declared type belongs to; nil for an IC.
    var deviceClass: GenericDeviceKind? { GenericDeviceKind.recognized(type) }
}
