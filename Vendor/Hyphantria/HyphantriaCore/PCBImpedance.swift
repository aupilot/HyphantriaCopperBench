import Foundation

public struct PCBImpedanceLayer: Codable, Hashable, Sendable, Identifiable {
    public var layer: String
    public var referenceLayers: [String]
    public var referenceNetID: NetID?
    public var preferredGap: Length
    /// Fabricator supplied widths bypass the analytical model, including for striplines.
    public var specifiedWidth: Length?
    public var id: String { layer }
}
public struct PCBImpedanceProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: ImpedanceProfileID
    public var name: String
    public var differential: Bool
    /// Nil retains a legacy document's signal target until its profile is edited.
    public var targetImpedance: Resistance?
    public var layers: [PCBImpedanceLayer]
    /// Nil inherits the board's differential-pair check settings.
    public var differentialPairChecks: PCBDifferentialCheckRules?
    /// Allowed deviation of the estimated impedance from the target, in percent. Nil uses the default.
    public var impedanceTolerancePercent: Double?
    public func issues(in project: Project) -> [ValidationIssue] {
        var result: [ValidationIssue] = []
        func issue(_ message: String) { result.append(.init(.invalidConstraint, object: id.rawValue, message: message)) }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || layers.isEmpty { issue("An impedance profile needs a name and at least one routing layer") }
        if let targetImpedance, !targetImpedance.siValue.isFinite || targetImpedance.siValue <= 0 { issue("Target impedance must be finite and positive") }
        if Set(layers.map(\.layer)).count != layers.count { issue("Profile routing layers must be distinct") }
        if differentialPairChecks?.isValid == false { issue("Differential-pair check limits are invalid") }
        if let tolerance = impedanceTolerancePercent, !tolerance.isFinite || tolerance <= 0 || tolerance >= 100 {
            issue("Impedance tolerance must be between 0 and 100 %")
        }
        for entry in layers {
            if !project.copperLayers.contains(entry.layer) || entry.referenceLayers.isEmpty
                || Set(entry.referenceLayers).count != entry.referenceLayers.count
                || entry.referenceLayers.contains(entry.layer)
                || !entry.referenceLayers.allSatisfy(project.copperLayers.contains) { issue("Choose distinct existing signal and reference layers") }
            if let net = entry.referenceNetID, !project.nets.contains(where: { $0.id == net }) { issue("Reference net does not exist") }
            if !entry.preferredGap.siValue.isFinite || entry.preferredGap.siValue <= 0 { issue("Pair gap must be finite and positive") }
            if let width = entry.specifiedWidth, !width.siValue.isFinite || width.siValue <= 0 { issue("Specified width must be finite and positive") }
        }
        return result
    }
}


