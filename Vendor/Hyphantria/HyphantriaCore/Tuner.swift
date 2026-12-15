import Foundation

/// An adjustable engineering parameter of the circuit — an output voltage, a
/// UVLO threshold, a switching frequency — linked to the components that set it.
///
/// A Tuner is a small constraint system rather than a one-way formula: one
/// relation ties the parameter to N component values, and whichever quantity is
/// unknown is solved from the others. With a target, the designated solved
/// component is calculated from the fixed ones; with every component known, the
/// effective parameter follows. Extracted and user-created Tuners share this
/// model and engine; `origin` is only metadata.
///
/// Three kinds of state stay apart. The schematic's component values are
/// authoritative and change only through an explicit apply. The working state —
/// target, proposed values and which component is solved — is what the
/// engineer experiments with. `TunerComponent.synced` remembers what the
/// schematic held when the two last agreed, which is how a later manual edit is
/// recognised rather than overwritten. Validation, the effective value and the
/// synchronisation state are derived (`Project.evaluate(_:)`), never stored.
public struct Tuner: Codable, Hashable, Sendable, Identifiable {
    public enum Origin: String, Codable, Hashable, Sendable { case extracted, user }

    public var id: TunerID
    public var name: String
    public var description: String?
    public var origin: Origin
    public var parameter: TunerParameter
    public var constants: [TunerConstant]
    public var components: [TunerComponent]
    public var inputs: [TunerInput]
    /// A sizing recommendation computed from engineering inputs. Nil for a user target.
    public var targetExpression: String?
    /// Accepted relative nominal deviation, not manufacturing tolerance or a relaxed safety limit.
    public var tolerance: Double?
    public enum SelectionRule: String, Codable, Hashable, Sendable { case nearest, atLeast, atMost }
    public var selectionRule: SelectionRule
    /// One equation, `left = right`, in SI units over the parameter symbol, the
    /// component roles and the constants. `TunerExpression` defines the syntax.
    public var relation: String
    /// The role calculated from the target and the fixed components. Nil only
    /// for a Tuner without components.
    public var solvedRole: String?
    /// Results the same component values also determine, such as an inductor's
    /// peak and RMS current. They never drive the solve; one may set its role's
    /// operating stress on Apply, which the part checks compare with the ratings.
    public var outputs: [TunerOutput]
    public var provenance: [Provenance]

    private enum CodingKeys: String, CodingKey {
        case id, name, description, origin, parameter, constants, components, relation, solvedRole, provenance, inputs, targetExpression, tolerance, selectionRule, outputs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(TunerID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        origin = try c.decode(Origin.self, forKey: .origin)
        parameter = try c.decode(TunerParameter.self, forKey: .parameter)
        constants = try c.decodeIfPresent([TunerConstant].self, forKey: .constants) ?? []
        components = try c.decodeIfPresent([TunerComponent].self, forKey: .components) ?? []
        inputs = try c.decodeIfPresent([TunerInput].self, forKey: .inputs) ?? []
        targetExpression = try c.decodeIfPresent(String.self, forKey: .targetExpression)
        selectionRule = try c.decodeIfPresent(SelectionRule.self, forKey: .selectionRule) ?? .nearest
        tolerance = try c.decodeIfPresent(Double.self, forKey: .tolerance)
        relation = try c.decode(String.self, forKey: .relation)
        solvedRole = try c.decodeIfPresent(String.self, forKey: .solvedRole)
        outputs = try c.decodeIfPresent([TunerOutput].self, forKey: .outputs) ?? []
        provenance = try c.decodeIfPresent([Provenance].self, forKey: .provenance) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encode(origin, forKey: .origin)
        try c.encode(parameter, forKey: .parameter)
        if !constants.isEmpty { try c.encode(constants, forKey: .constants) }
        try c.encode(components, forKey: .components)
        if !inputs.isEmpty { try c.encode(inputs, forKey: .inputs) }
        try c.encodeIfPresent(targetExpression, forKey: .targetExpression)
        if selectionRule != .nearest { try c.encode(selectionRule, forKey: .selectionRule) }
        try c.encodeIfPresent(tolerance, forKey: .tolerance)
        try c.encode(relation, forKey: .relation)
        try c.encodeIfPresent(solvedRole, forKey: .solvedRole)
        if !outputs.isEmpty { try c.encode(outputs, forKey: .outputs) }
        if !provenance.isEmpty { try c.encode(provenance, forKey: .provenance) }
    }
}

public struct TunerParameter: Codable, Hashable, Sendable {
    /// The name the relation uses, such as `V_UVLO`.
    public var symbol: String
    /// What the engineer reads, such as "Cutoff voltage".
    public var name: String
    public var unit: TunerUnit
    /// What the engineer asked for. Never overwritten because rounding moved
    /// the effective value.
    public var target: Double?
    /// The documented or reference-design value.
    public var defaultValue: Double?
    public var recommended: TunerRange?
    public var allowed: TunerRange?

}

/// A result calculated from a Tuner's parameter, components, constants and inputs.
public struct TunerOutput: Codable, Hashable, Sendable {
    /// The operating condition an output sets on a passive part. The part checks
    /// derive the required rating from it (`PassiveRuleInputs`).
    public enum Stress: String, Codable, CaseIterable, Hashable, Sendable {
        case workingVoltage, dissipatedPower, rmsCurrent, peakCurrent
        public var unit: TunerUnit {
            switch self {
            case .workingVoltage: .volt
            case .dissipatedPower: .watt
            case .rmsCurrent, .peakCurrent: .ampere
            }
        }
        public var quantity: TunerQuantity {
            switch self {
            case .workingVoltage: .capacitance
            case .dissipatedPower: .resistance
            case .rmsCurrent, .peakCurrent: .inductance
            }
        }
        public var title: String {
            switch self {
            case .workingVoltage: "working voltage"
            case .dissipatedPower: "dissipated power"
            case .rmsCurrent: "RMS current"
            case .peakCurrent: "peak current"
            }
        }
    }
    public var symbol: String
    public var name: String
    public var unit: TunerUnit
    /// Over the parameter, the component roles, the constants and the inputs.
    public var expression: String
    /// Nil for a displayed result only.
    public var stress: Stress?
    /// The role whose components receive `stress`.
    public var role: String?

}

public struct TunerConstant: Codable, Hashable, Sendable {
    public var symbol: String
    public var name: String?
    public var value: Double
    /// Display unit only; compound units such as Hz·Ω use `.none`.
    public var unit: TunerUnit

}

/// A physical member whose value is multiplier × the equation variable.
/// Deleted members retain their slot so the tuner reports a broken link.
public struct TunerMember: Codable, Hashable, Sendable {
    public var componentID: ComponentID?
    /// Retained on deletion to recognize a replacement by its exact reference.
    public var replacementReference: String? = nil
    public var multiplier: Double
    public var synced: Double?
    public init(componentID: ComponentID?, multiplier: Double = 1, synced: Double? = nil) {
        self.componentID = componentID; self.multiplier = multiplier; self.synced = synced
    }
}

/// One component variable of a Tuner, known to the relation by its role.
public struct TunerComponent: Codable, Hashable, Sendable {
    /// The name the relation uses, such as `R_TOP`.
    public var role: String
    /// Nil once the linked component is deleted; the Tuner then reports it.
    public var componentID: ComponentID?
    /// Retained on deletion to recognize a replacement by its exact reference.
    public var replacementReference: String? = nil
    /// Empty for legacy single-component variables. Groups use members instead
    /// of componentID and retain each physical member's sync baseline.
    public var members: [TunerMember]
    public var linkedMembers: [TunerMember] {
        if !members.isEmpty { return members }
        var member = TunerMember(componentID: componentID, synced: synced)
        member.replacementReference = replacementReference
        return [member]
    }
    public var componentIDs: [ComponentID] { linkedMembers.compactMap(\.componentID) }
    public var quantity: TunerQuantity
    public var series: StandardSeries
    public var defaultValue: Double?
    public var recommended: TunerRange?
    public var allowed: TunerRange?
    /// Working value: typed when fixed, calculated when solved. Nil when a
    /// solve found no possible value.
    public var proposed: Double?
    /// The schematic value when the Tuner and the schematic last agreed.
    public var synced: Double?

    public init(role: String, componentID: ComponentID?, quantity: TunerQuantity, series: StandardSeries? = nil,
                defaultValue: Double? = nil, recommended: TunerRange? = nil, allowed: TunerRange? = nil,
                proposed: Double? = nil, synced: Double? = nil, members: [TunerMember] = []) {
        self.role = role; self.componentID = componentID; self.quantity = quantity
        self.members = members
        self.series = series ?? quantity.defaultSeries; self.defaultValue = defaultValue
        self.recommended = recommended; self.allowed = allowed; self.proposed = proposed; self.synced = synced
    }

    private enum CodingKeys: String, CodingKey {
        case role, componentID, replacementReference, members, quantity, series, defaultValue, recommended, allowed, proposed, synced
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(role: try c.decode(String.self, forKey: .role),
                  componentID: try c.decodeIfPresent(ComponentID.self, forKey: .componentID),
                  quantity: try c.decode(TunerQuantity.self, forKey: .quantity),
                  series: try c.decodeIfPresent(StandardSeries.self, forKey: .series),
                  defaultValue: try c.decodeIfPresent(Double.self, forKey: .defaultValue),
                  recommended: try c.decodeIfPresent(TunerRange.self, forKey: .recommended),
                  allowed: try c.decodeIfPresent(TunerRange.self, forKey: .allowed),
                  proposed: try c.decodeIfPresent(Double.self, forKey: .proposed),
                  synced: try c.decodeIfPresent(Double.self, forKey: .synced),
                  members: try c.decodeIfPresent([TunerMember].self, forKey: .members) ?? [])
        replacementReference = try c.decodeIfPresent(String.self, forKey: .replacementReference)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(role, forKey: .role); try c.encodeIfPresent(componentID, forKey: .componentID)
        try c.encodeIfPresent(replacementReference, forKey: .replacementReference)
        if !members.isEmpty { try c.encode(members, forKey: .members) }
        try c.encode(quantity, forKey: .quantity); try c.encode(series, forKey: .series)
        try c.encodeIfPresent(defaultValue, forKey: .defaultValue)
        try c.encodeIfPresent(recommended, forKey: .recommended); try c.encodeIfPresent(allowed, forKey: .allowed)
        try c.encodeIfPresent(proposed, forKey: .proposed); try c.encodeIfPresent(synced, forKey: .synced)
    }
}

public struct TunerRange: Codable, Hashable, Sendable {
    public var minimum: Double?
    public var maximum: Double?

}

public enum TunerUnit: String, Codable, CaseIterable, Hashable, Sendable {
    case volt = "V", ampere = "A", watt = "W", hertz = "Hz", second = "s", ohm, farad = "F", henry = "H"
    /// Dimensionless, or a compound unit named only in the Tuner's description.
    case none = "1"

}

/// The kinds of component value a Tuner can set.
public enum TunerQuantity: String, Codable, CaseIterable, Hashable, Sendable {
    case resistance, capacitance, inductance

    public init?(kind: GenericDeviceKind) {
        switch kind {
        case .resistor: self = .resistance
        case .capacitor, .polarizedCapacitor: self = .capacitance
        case .inductor: self = .inductance
        default: return nil
        }
    }

    /// Precision resistors come in E96; capacitors and inductors rarely beyond E12.
    public var defaultSeries: StandardSeries { self == .resistance ? .e96 : .e12 }

}

/// IEC 60063 preferred-number series.
public enum StandardSeries: String, Codable, CaseIterable, Hashable, Sendable {
    case e6 = "E6", e12 = "E12", e24 = "E24", e48 = "E48", e96 = "E96", e192 = "E192"

}

/// Exactly one source: another tuner's applied effective value, a net's declared voltage,
/// or an explicit editable operating condition. `value` on a linked input is its last
/// reviewed value, never a fallback when the link fails.
public struct TunerInput: Codable, Hashable, Sendable {
    public var symbol: String
    public var name: String
    public var unit: TunerUnit
    public var value: Double?
    public var tunerID: TunerID?
    public var netID: NetID?

}
