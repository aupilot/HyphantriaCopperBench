import Foundation

public extension DeviceParameter {

    /// The value with engineering symbols. Schematic labels omit spaces by default.
    func labelText(in specifications: PartSpecifications, compact: Bool = true) -> String? {
        guard let text = value(in: specifications)?.text else { return nil }
        if case .text = field { return text }
        let label = text.replacingOccurrences(of: "ohm", with: "Ω")
        return compact ? label.replacingOccurrences(of: " ", with: "") : label
    }

}

public extension DeviceParameters {
    /// A class's parameter as that class declares it, so a crystal's tolerance
    /// reads in ppm while a resistor's reads in percent.
    static func parameter(id: String, for kind: GenericDeviceKind) -> DeviceParameter? {
        parameters(for: kind).first { $0.id == id }
    }

    /// The text derived from a component's requirements: its headline values,
    /// then each critical qualifier in the class's review order. A tolerance
    /// belongs to the nominal value it qualifies, so it is written against it:
    /// "90.9kΩ±0.1%", "220µF 16V NP0".
    static func label(for kind: GenericDeviceKind, requirements: ComponentRequirements) -> String? {
        let headline = headlineParameterIDs(for: kind)
        var words: [String] = []
        var primary: Int?
        for (index, id) in headline.enumerated() {
            guard let text = parameter(id: id, for: kind)?.labelText(in: requirements.values) else { continue }
            if index == 0 { primary = words.count }
            words.append(text)
        }
        for parameter in parameters(for: kind) where !headline.contains(parameter.id) && requirements.critical.contains(parameter.id) {
            guard let text = parameter.labelText(in: requirements.values) else { continue }
            if parameter.id == "tolerance", let primary { words[primary] += text } else { words.append(text) }
        }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

}

// MARK: - Printed values

// MARK: - Project

public extension Project {
    /// The text beside a component's symbol: the engineer's own, else derived.
    /// A supply symbol names its net; a passive reads by the values derived from
    /// its requirements; anything else (an IC, connector, transistor, diode,
    /// crystal) by its exact part number; a mechanical part shows nothing.
    func valueText(for component: ComponentInstance) -> String? {
        if let text = component.schematicText { return text.isEmpty ? nil : text }
        if let fallback = defaultSupplyName(for: component) { return supplyNetName(of: component) ?? fallback }
        let kind = deviceClass(of: component)
        // Mechanical parts carry nothing worth printing beside the symbol.
        if let kind, kind.hasNoSchematicText { return nil }
        let partNumber = parts.first { $0.id == component.selectedPartID }?.manufacturerPartNumber ?? component.requestedPartNumber
        // Passives read by their values; everything else by its part number.
        let label = kind.flatMap { DeviceParameters.parameters(for: $0).isEmpty ? nil : DeviceParameters.label(for: $0, requirements: component.requirements) }
        if let kind, kind.isLabelledByValue { return label ?? partNumber }
        if let text = partNumber ?? label { return text }
        guard let name = device(for: component)?.name, !name.isEmpty, name != component.reference else { return nil }
        return name
    }

    /// The name of the net a supply symbol stands on.
    func supplyNetName(of component: ComponentInstance) -> String? {
        guard let name = nets.first(where: { $0.endpoints.contains { $0.componentID == component.id } })?.name,
              !name.isEmpty else { return nil }
        return name
    }

}


public extension GenericDeviceKind {
    /// Passives, printed beside the symbol by their engineering values.
    var isLabelledByValue: Bool { isStandardPassive || self == .polarizedCapacitor }
    /// Mechanical and board-only parts, printed with no text beside the symbol.
    var hasNoSchematicText: Bool { [.mechanical, .testPoint, .netTie].contains(self) }
}
