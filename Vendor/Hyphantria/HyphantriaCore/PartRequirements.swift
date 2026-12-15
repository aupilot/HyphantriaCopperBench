import Foundation
import Synchronization

/// Manufacturer specifications are evidence, separate from what the circuit needs.
/// An absent value means unknown, never a zero rating or an automatic pass.
///
/// One flat record holds every supported parameter so existing documents keep
/// decoding unchanged and a part that belongs to several families (a diode that
/// is also characterised as a TVS, say) needs no duplicate storage. Which
/// parameters actually apply to a device class is declared once in
/// `DeviceParameters`, which drives the inspector, extraction and validation.
/// Fields are shared where the engineering quantity is the same: `powerRating`
/// is a transistor's dissipation, `inductance` a transformer's primary winding,
/// `tolerance` a crystal's frequency tolerance.
public struct PartSpecifications: Codable, Hashable, Sendable {
    // Passives
    public var resistance: SourcedValue<Resistance>?
    public var capacitance: SourcedValue<Capacitance>?
    public var inductance: SourcedValue<Inductance>?
    public var tolerance: SourcedValue<Tolerance>?
    public var voltageRating: SourcedValue<Voltage>?
    public var currentRating: SourcedValue<Current>?
    public var saturationCurrent: SourcedValue<Current>?
    public var powerRating: SourcedValue<Power>?
    public var dcr: SourcedValue<Resistance>?
    public var dielectric: SourcedValue<String>?
    public var temperatureCoefficient: SourcedValue<Double>?
    public var esr: SourcedValue<Resistance>?
    public var rippleCurrent: SourcedValue<Current>?
    public var selfResonantFrequency: SourcedValue<Frequency>?
    public var impedance: SourcedValue<Resistance>?
    public var impedanceFrequency: SourcedValue<Frequency>?

    // Diodes, LEDs and photodiodes
    public var forwardVoltage: SourcedValue<Voltage>?
    public var forwardVoltageTestCurrent: SourcedValue<Current>?
    public var forwardCurrent: SourcedValue<Current>?
    public var peakForwardCurrent: SourcedValue<Current>?
    public var reverseVoltage: SourcedValue<Voltage>?
    public var reverseLeakageCurrent: SourcedValue<Current>?
    public var junctionCapacitance: SourcedValue<Capacitance>?
    public var reverseRecoveryTime: SourcedValue<Time>?
    public var zenerVoltage: SourcedValue<Voltage>?
    public var zenerTestCurrent: SourcedValue<Current>?
    public var zenerImpedance: SourcedValue<Resistance>?
    public var standoffVoltage: SourcedValue<Voltage>?
    public var breakdownVoltage: SourcedValue<Voltage>?
    public var clampingVoltage: SourcedValue<Voltage>?
    public var peakPulseCurrent: SourcedValue<Current>?
    public var peakPulsePower: SourcedValue<Power>?
    public var dominantWavelength: SourcedValue<Length>?
    public var luminousIntensity: SourcedValue<Double>?
    public var darkCurrent: SourcedValue<Current>?
    public var responsivity: SourcedValue<Double>?
    public var peakWavelength: SourcedValue<Length>?

    // Transistors
    public var collectorEmitterVoltage: SourcedValue<Voltage>?
    public var collectorCurrent: SourcedValue<Current>?
    public var currentGain: SourcedValue<Double>?
    public var saturationVoltage: SourcedValue<Voltage>?
    public var transitionFrequency: SourcedValue<Frequency>?
    public var drainSourceVoltage: SourcedValue<Voltage>?
    public var drainCurrent: SourcedValue<Current>?
    public var onResistance: SourcedValue<Resistance>?
    public var onResistanceGateVoltage: SourcedValue<Voltage>?
    public var gateThresholdVoltage: SourcedValue<Voltage>?
    public var gateSourceVoltage: SourcedValue<Voltage>?
    public var totalGateCharge: SourcedValue<Charge>?
    public var drainSaturationCurrent: SourcedValue<Current>?
    public var pinchOffVoltage: SourcedValue<Voltage>?
    public var transconductance: SourcedValue<Double>?

    // Frequency devices
    public var nominalFrequency: SourcedValue<Frequency>?
    public var loadCapacitance: SourcedValue<Capacitance>?
    public var frequencyStability: SourcedValue<Double>?
    public var driveLevel: SourcedValue<Power>?

    // Protection and power sources
    public var breakingCapacity: SourcedValue<Current>?
    public var meltingIntegral: SourcedValue<Double>?
    public var blowCharacteristic: SourcedValue<String>?
    public var nominalVoltage: SourcedValue<Voltage>?
    public var capacity: SourcedValue<Charge>?
    public var chemistry: SourcedValue<String>?
    public var maximumDischargeCurrent: SourcedValue<Current>?

    // Electromechanical and interconnect
    public var contactResistance: SourcedValue<Resistance>?
    public var mechanicalLife: SourcedValue<Double>?
    public var coilVoltage: SourcedValue<Voltage>?
    public var coilResistance: SourcedValue<Resistance>?
    public var turnsRatio: SourcedValue<Double>?
    public var isolationVoltage: SourcedValue<Voltage>?
    public var pitch: SourcedValue<Length>?

    public init() {}
}

/// Explicit operating conditions: net voltage alone does not determine voltage
/// across a capacitor, and net current alone does not determine resistor power.
public struct PassiveRuleInputs: Codable, Hashable, Sendable {
    public var workingVoltage: SourcedValue<Voltage>?
    public var dissipatedPower: SourcedValue<Power>?
    public var rmsCurrent: SourcedValue<Current>?
    public var peakCurrent: SourcedValue<Current>?
    public var voltageMultiplier: SourcedValue<Double>?
    public var powerMultiplier: SourcedValue<Double>?
    public var currentMultiplier: SourcedValue<Double>?
}

public extension Project {

    /// Malformed metadata is rejected at import/load/edit; rating mismatches are
    /// derived checks, so a changed requirement can expose a now-unsuitable part.
    func partMetadataIssues() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        func invalid(_ id: String, _ message: String) { issues.append(.init(.invalidConstraint, object: id, message: message)) }
        func source(_ p: Provenance?, _ id: String) {
            if let page = p?.page, page <= 0 { invalid(id, "Source page must be positive") }
        }
        func value(_ v: Double?, _ id: String, _ name: String, upper: Double? = nil) {
            if let v, !v.isFinite || v < 0 || (upper != nil && v > upper!) { invalid(id, "\(name) must be finite and nonnegative\(upper.map { ", at most \($0)" } ?? "")") }
        }
        func sourced<D>(_ v: SourcedValue<Quantity<D>>?, _ id: String, _ name: String) {
            value(v?.value.siValue, id, name); source(v?.provenance, id)
        }
        // Every registered parameter is checked, so a class gaining a parameter
        // cannot quietly bypass validation.
        func reading(_ s: PartSpecifications, _ id: String) {
            for message in Self.specificationProblems(s) { invalid(id, message) }
        }
        for c in components {
            let r = c.requirements, id = c.id.rawValue
            reading(r.values, id)
            if let unknown = r.critical.first(where: { DeviceParameters.parameter(id: $0) == nil }) {
                invalid(id, "‘\(unknown)’ is not a known engineering parameter")
            }
            if let rule = r.rules {
                sourced(rule.workingVoltage, id, "Working voltage"); sourced(rule.dissipatedPower, id, "Dissipated power")
                sourced(rule.rmsCurrent, id, "RMS current"); sourced(rule.peakCurrent, id, "Peak current")
                for factor in [rule.voltageMultiplier, rule.powerMultiplier, rule.currentMultiplier].compactMap({ $0 }) {
                    if !factor.value.isFinite || factor.value < 1 { invalid(id, "Margin multipliers must be finite and at least 1") }
                    source(factor.provenance, id)
                }
                let products = [(rule.workingVoltage?.value.siValue, rule.voltageMultiplier?.value ?? 1.5),
                                (rule.dissipatedPower?.value.siValue, rule.powerMultiplier?.value ?? 2),
                                (rule.rmsCurrent?.value.siValue, rule.currentMultiplier?.value ?? 1.2),
                                (rule.peakCurrent?.value.siValue, rule.currentMultiplier?.value ?? 1.2)]
                if products.contains(where: { input, factor in input.map { !($0 * factor).isFinite } ?? false }) {
                    invalid(id, "Derived rule rating exceeds the supported numeric range")
                }
            }
        }
        for p in parts {
            guard let s = p.specifications else { continue }
            reading(s, p.id.rawValue)
        }
        return issues
    }

    /// What is wrong with one set of specifications, in order. Reading every
    /// parameter formats its text, and validation runs on every edit while most
    /// specifications are unchanged, so answers are kept by value.
    private static func specificationProblems(_ s: PartSpecifications) -> [String] {
        if let cached = specificationProblemsCache.withLock({ $0[s] }) { return cached }
        var problems: [String] = []
        func value(_ v: Double?, _ name: String, upper: Double? = nil) {
            if let v, !v.isFinite || v < 0 || (upper != nil && v > upper!) { problems.append("\(name) must be finite and nonnegative\(upper.map { ", at most \($0)" } ?? "")") }
        }
        value(s.tolerance?.value.minus, "Tolerance below nominal", upper: 1)
        value(s.tolerance?.value.plus, "Tolerance above nominal")
        for parameter in DeviceParameters.all {
            guard let reading = parameter.value(in: s) else { continue }
            if let page = reading.provenance.page, page <= 0 { problems.append("Source page must be positive") }
            if let magnitude = reading.magnitude {
                if !magnitude.isFinite || (magnitude < 0 && !parameter.allowsNegative) {
                    problems.append("\(parameter.label) must be finite\(parameter.allowsNegative ? "" : " and nonnegative")")
                }
            } else if reading.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problems.append("\(parameter.label) cannot be empty")
            }
        }
        specificationProblemsCache.withLock { cache in
            if cache.count > 8192 { cache.removeAll() }
            cache[s] = problems
        }
        return problems
    }
    private static let specificationProblemsCache = Mutex<[PartSpecifications: [String]]>([:])
}
