import Foundation

/// The major datasheet parameters an engineer uses when choosing a part, declared
/// once per device class.
///
/// This is a closed registry: a parameter identifier that is not listed here is
/// rejected wherever specifications are supplied, so serialized keys stay stable
/// and requirement checking stays deterministic. The same table drives the part
/// inspector, datasheet extraction and metadata validation, so a class cannot
/// acquire a parameter in one of those places and not the others.
public struct DeviceParameter: Sendable {
    /// Storage and the physical dimension its text is parsed against. The unit
    /// shown for `number` is documentation only; the value is a plain ratio.
    ///
    /// Key paths into an immutable `Sendable` value type carry no shared state;
    /// the standard library simply does not model that conformance yet.
    public enum Field: @unchecked Sendable {
        case voltage(WritableKeyPath<PartSpecifications, SourcedValue<Voltage>?>)
        case current(WritableKeyPath<PartSpecifications, SourcedValue<Current>?>)
        case resistance(WritableKeyPath<PartSpecifications, SourcedValue<Resistance>?>)
        case capacitance(WritableKeyPath<PartSpecifications, SourcedValue<Capacitance>?>)
        case inductance(WritableKeyPath<PartSpecifications, SourcedValue<Inductance>?>)
        case power(WritableKeyPath<PartSpecifications, SourcedValue<Power>?>)
        case frequency(WritableKeyPath<PartSpecifications, SourcedValue<Frequency>?>)
        case time(WritableKeyPath<PartSpecifications, SourcedValue<Time>?>)
        case charge(WritableKeyPath<PartSpecifications, SourcedValue<Charge>?>)
        case length(WritableKeyPath<PartSpecifications, SourcedValue<Length>?>)
        case tolerance(WritableKeyPath<PartSpecifications, SourcedValue<Tolerance>?>)
        case number(WritableKeyPath<PartSpecifications, SourcedValue<Double>?>, unit: String)
        case text(WritableKeyPath<PartSpecifications, SourcedValue<String>?>)
    }

    /// Stable serialized key, matching the field's snake_case name in `parts.yaml`.
    public var id: String
    public var label: String
    public var field: Field
    /// Short engineering meaning. Shown in the inspector and supplied to extraction
    /// so a parameter is recovered under its documented definition, not a guess.
    public var detail: String
    /// Unit to read the value back in, when the dimension's canonical unit is
    /// awkward for this quantity — a 620 nm wavelength is not "0.00062mm" to an
    /// engineer. Storage and serialization stay canonical; this is display only.
    public var display: (scale: Double, unit: String)?

    public init(_ id: String, _ label: String, _ field: Field, _ detail: String,
                display: (scale: Double, unit: String)? = nil) {
        self.id = id; self.label = label; self.field = field; self.detail = detail
        self.display = display
    }

    /// Only a plain number may be negative; every physical rating stored here is
    /// a magnitude, so a negative one is malformed rather than meaningful.
    public var allowsNegative: Bool {
        if case .number = field { return true }
        return false
    }

    public func value(in specifications: PartSpecifications) -> SourcedText? {
        func read<T>(_ path: WritableKeyPath<PartSpecifications, SourcedValue<T>?>, _ describe: (T) -> String, _ magnitude: (T) -> Double?) -> SourcedText? {
            specifications[keyPath: path].map { .init(text: describe($0.value), magnitude: magnitude($0.value), provenance: $0.provenance) }
        }
        func quantity<D>(_ path: WritableKeyPath<PartSpecifications, SourcedValue<Quantity<D>>?>) -> SourcedText? {
            read(path, { value in
                guard let display else { return Self.describe(value) }
                return Self.number(value.siValue / display.scale) + " " + display.unit
            }, \.siValue)
        }
        switch field {
        case .voltage(let path): return quantity(path)
        case .current(let path): return quantity(path)
        case .resistance(let path): return quantity(path)
        case .capacitance(let path): return quantity(path)
        case .inductance(let path): return quantity(path)
        case .power(let path): return quantity(path)
        case .frequency(let path): return quantity(path)
        case .time(let path): return quantity(path)
        case .charge(let path): return quantity(path)
        case .length(let path): return quantity(path)
        case .tolerance(let path):
            // ±5 %, or −10/+50 % when the sides differ; a crystal reads in ppm.
            let (scale, unit) = display ?? (0.01, "%")
            return read(path, { tolerance in
                (tolerance.isSymmetric ? "±" + Self.number(tolerance.plus / scale)
                    : "\u{2212}" + Self.number(tolerance.minus / scale) + "/+" + Self.number(tolerance.plus / scale)) + " " + unit
            }, \.worstCase)
        case .number(let path, let unit): return read(path, { Self.number($0) + (unit.isEmpty ? "" : " " + unit) }, { $0 })
        case .text(let path): return read(path, { $0 }, { _ in nil })
        }
    }

    /// Engineering notation: 120 pF, not 1.2e-10 F. Only dimensions whose
    /// canonical unit is the unprefixed SI one take a prefix — `mm` already
    /// carries its own, and would otherwise read "600 µmm".
    private static func describe<D>(_ value: Quantity<D>) -> String {
        let scaled = value.siValue / D.canonicalScale
        guard D.canonicalScale == 1, scaled != 0, scaled.isFinite else {
            return number(scaled) + " " + D.canonicalUnit
        }
        let prefixes = [(1e-12, "p"), (1e-9, "n"), (1e-6, "µ"), (1e-3, "m"), (1, ""), (1e3, "k"), (1e6, "M"), (1e9, "G")]
        let magnitude = abs(scaled)
        let step = prefixes.last { magnitude >= $0.0 } ?? prefixes[0]
        return number(scaled / step.0) + " " + step.1 + D.canonicalUnit
    }
    /// Twelve significant digits, not the seventeen serialization keeps: enough
    /// for any datasheet figure, and it hides the tail that scaling leaves
    /// behind (1.2e-10 / 1e-12 is 119.99999999999999, which should read 120).
    private static func number(_ value: Double) -> String {
        value == 0 ? "0" : String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

/// A formatted parameter value with the source it came from. `magnitude` is the
/// value in the parameter's canonical unit, absent for a textual parameter.
public struct SourcedText: Hashable, Sendable {
    public var text: String
    public var magnitude: Double?
    public var provenance: Provenance
    public init(text: String, magnitude: Double? = nil, provenance: Provenance) {
        self.text = text; self.magnitude = magnitude; self.provenance = provenance
    }
}

public enum DeviceParameters {
    /// Parameters an engineer selects on, ordered as they are reviewed. Classes
    /// with no orderable electrical characteristics (test points, ground and
    /// power symbols) deliberately have none.
    public static func parameters(for kind: GenericDeviceKind) -> [DeviceParameter] {
        switch kind {
        case .resistor: resistor
        case .capacitor, .polarizedCapacitor: capacitor
        case .inductor: inductor
        case .ferriteBead: ferriteBead
        case .diode, .schottky: diode
        case .zener: zener
        case .tvs, .bidirectionalTVS: tvs
        case .led: led
        case .photodiode: photodiode
        case .npn, .pnp: bipolar
        case .nmos, .pmos: mosfet
        case .njfet, .pjfet: jfet
        case .crystal: crystal
        case .resonator: resonator
        case .fuse: fuse
        case .cell: cell
        case .switchSPST, .switchSPDT, .pushbutton: switchContacts
        case .relay: relay
        case .transformer: transformer
        case .connector2, .connector3, .connector4, .connector, .jumper: connector
        case .testPoint, .netTie, .ground, .power, .port, .other, .mechanical: []
        case .opAmp, .comparator, .andGate, .nandGate, .orGate, .norGate, .xorGate, .inverter, .buffer: []
        }
    }

    /// The parameters that make up the short value written beside a symbol: a
    /// zener's voltage, a capacitor's capacitance and voltage rating. The first
    /// identifies the part; the second qualifies it where engineers expect one.
    public static func headlineParameterIDs(for kind: GenericDeviceKind) -> [String] {
        switch kind {
        case .resistor: ["resistance"]
        case .capacitor, .polarizedCapacitor: ["capacitance", "voltage_rating"]
        case .inductor: ["inductance", "current_rating"]
        case .ferriteBead: ["impedance", "impedance_frequency"]
        case .diode, .schottky: ["reverse_voltage", "forward_current"]
        case .zener: ["zener_voltage", "power_rating"]
        case .tvs, .bidirectionalTVS: ["standoff_voltage", "peak_pulse_power"]
        case .led: ["dominant_wavelength", "forward_current"]
        case .photodiode: ["peak_wavelength"]
        case .npn, .pnp: ["collector_emitter_voltage", "collector_current"]
        case .nmos, .pmos: ["drain_source_voltage", "drain_current"]
        case .njfet, .pjfet: ["drain_source_voltage", "drain_saturation_current"]
        case .crystal, .resonator: ["nominal_frequency", "load_capacitance"]
        case .fuse: ["current_rating", "voltage_rating"]
        case .cell: ["nominal_voltage", "capacity"]
        case .relay: ["coil_voltage", "current_rating"]
        case .switchSPST, .switchSPDT, .pushbutton: ["current_rating", "voltage_rating"]
        case .transformer: ["power_rating", "isolation_voltage"]
        case .connector2, .connector3, .connector4, .connector, .jumper: ["current_rating"]
        case .testPoint, .netTie, .ground, .power, .port, .other, .mechanical: []
        case .opAmp, .comparator, .andGate, .nandGate, .orGate, .norGate, .xorGate, .inverter, .buffer: []
        }
    }

    /// Every parameter any class supports, without duplicates, ordered by identifier.
    public static let all: [DeviceParameter] = {
        var seen: Set<String> = []
        return GenericDeviceKind.allCases.flatMap { parameters(for: $0) }
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.id < $1.id }
    }()

    public static func parameter(id: String) -> DeviceParameter? { all.first { $0.id == id } }

    private static let resistor: [DeviceParameter] = [
        .init("resistance", "Resistance", .resistance(\.resistance), "Nominal resistance."),
        .init("tolerance", "Tolerance", .tolerance(\.tolerance), "Resistance tolerance."),
        .init("power_rating", "Power rating", .power(\.powerRating), "Maximum continuous dissipation at the rated ambient temperature."),
        .init("voltage_rating", "Working voltage", .voltage(\.voltageRating), "Maximum continuous working voltage across the element."),
        .init("temperature_coefficient", "Temperature coefficient", .number(\.temperatureCoefficient, unit: "ppm/K"), "Resistance drift with temperature.")
    ]
    private static let capacitor: [DeviceParameter] = [
        .init("capacitance", "Capacitance", .capacitance(\.capacitance), "Nominal capacitance."),
        .init("tolerance", "Tolerance", .tolerance(\.tolerance), "Capacitance tolerance."),
        .init("voltage_rating", "Voltage rating", .voltage(\.voltageRating), "Maximum continuous DC working voltage."),
        .init("dielectric", "Dielectric", .text(\.dielectric), "Dielectric class, for example X7R, C0G or aluminium electrolytic."),
        .init("esr", "ESR", .resistance(\.esr), "Equivalent series resistance at the documented frequency."),
        .init("ripple_current", "Ripple current", .current(\.rippleCurrent), "Maximum RMS ripple current.")
    ]
    private static let inductor: [DeviceParameter] = [
        .init("inductance", "Inductance", .inductance(\.inductance), "Nominal inductance."),
        .init("tolerance", "Tolerance", .tolerance(\.tolerance), "Inductance tolerance."),
        .init("saturation_current", "Saturation current", .current(\.saturationCurrent), "Current at the documented inductance drop."),
        .init("current_rating", "RMS current rating", .current(\.currentRating), "Maximum continuous RMS current, usually set by self-heating."),
        .init("dcr", "DCR", .resistance(\.dcr), "DC winding resistance."),
        .init("self_resonant_frequency", "Self-resonant frequency", .frequency(\.selfResonantFrequency), "Frequency above which the part is no longer inductive.")
    ]
    private static let ferriteBead: [DeviceParameter] = [
        .init("impedance", "Impedance", .resistance(\.impedance), "Impedance magnitude at the characterising frequency."),
        .init("impedance_frequency", "Impedance frequency", .frequency(\.impedanceFrequency), "Frequency at which the impedance is quoted, commonly 100 MHz."),
        .init("current_rating", "DC current rating", .current(\.currentRating), "Maximum continuous DC current."),
        .init("dcr", "DCR", .resistance(\.dcr), "DC resistance.")
    ]
    private static let diode: [DeviceParameter] = [
        .init("forward_voltage", "Forward voltage", .voltage(\.forwardVoltage), "Forward drop at the quoted test current."),
        .init("forward_voltage_test_current", "Forward voltage test current", .current(\.forwardVoltageTestCurrent), "Current at which the forward drop is quoted."),
        .init("forward_current", "Continuous forward current", .current(\.forwardCurrent), "Maximum average forward current."),
        .init("peak_forward_current", "Peak forward current", .current(\.peakForwardCurrent), "Peak repetitive forward current."),
        .init("reverse_voltage", "Reverse voltage", .voltage(\.reverseVoltage), "Maximum repetitive peak reverse voltage."),
        .init("reverse_leakage_current", "Reverse leakage", .current(\.reverseLeakageCurrent), "Reverse current at the rated reverse voltage."),
        .init("junction_capacitance", "Junction capacitance", .capacitance(\.junctionCapacitance), "Total capacitance at the documented bias."),
        .init("reverse_recovery_time", "Reverse recovery time", .time(\.reverseRecoveryTime), "Reverse recovery time; omit for Schottky parts that do not specify it.")
    ]
    private static let zener: [DeviceParameter] = [
        .init("zener_voltage", "Zener voltage", .voltage(\.zenerVoltage), "Nominal breakdown voltage at the test current."),
        .init("tolerance", "Tolerance", .tolerance(\.tolerance), "Zener voltage tolerance."),
        .init("zener_test_current", "Test current", .current(\.zenerTestCurrent), "Current at which the zener voltage is quoted."),
        .init("zener_impedance", "Zener impedance", .resistance(\.zenerImpedance), "Dynamic impedance at the test current."),
        .init("power_rating", "Power rating", .power(\.powerRating), "Maximum continuous dissipation."),
        .init("reverse_leakage_current", "Reverse leakage", .current(\.reverseLeakageCurrent), "Leakage below breakdown, at the quoted standoff voltage.")
    ]
    private static let tvs: [DeviceParameter] = [
        .init("standoff_voltage", "Reverse standoff voltage", .voltage(\.standoffVoltage), "Maximum voltage the part may see continuously without conducting."),
        .init("breakdown_voltage", "Breakdown voltage", .voltage(\.breakdownVoltage), "Breakdown voltage at the quoted test current."),
        .init("clamping_voltage", "Clamping voltage", .voltage(\.clampingVoltage), "Clamping voltage at the peak pulse current."),
        .init("peak_pulse_current", "Peak pulse current", .current(\.peakPulseCurrent), "Peak pulse current for the documented waveform, usually 8/20 µs or 10/1000 µs."),
        .init("peak_pulse_power", "Peak pulse power", .power(\.peakPulsePower), "Peak pulse power dissipation for the documented waveform."),
        .init("junction_capacitance", "Junction capacitance", .capacitance(\.junctionCapacitance), "Capacitance presented to the protected line.")
    ]
    private static let led: [DeviceParameter] = [
        .init("forward_voltage", "Forward voltage", .voltage(\.forwardVoltage), "Forward drop at the quoted test current."),
        .init("forward_voltage_test_current", "Forward voltage test current", .current(\.forwardVoltageTestCurrent), "Current at which the forward drop is quoted."),
        .init("forward_current", "Continuous forward current", .current(\.forwardCurrent), "Maximum continuous forward current."),
        .init("peak_forward_current", "Peak forward current", .current(\.peakForwardCurrent), "Peak pulsed forward current."),
        .init("reverse_voltage", "Reverse voltage", .voltage(\.reverseVoltage), "Maximum reverse voltage."),
        .init("dominant_wavelength", "Dominant wavelength", .length(\.dominantWavelength), "Emitted dominant wavelength.", display: (1e-9, "nm")),
        .init("luminous_intensity", "Luminous intensity", .number(\.luminousIntensity, unit: "mcd"), "Luminous intensity at the quoted test current.")
    ]
    private static let photodiode: [DeviceParameter] = [
        .init("reverse_voltage", "Reverse voltage", .voltage(\.reverseVoltage), "Maximum reverse bias."),
        .init("dark_current", "Dark current", .current(\.darkCurrent), "Reverse current with no illumination, at the quoted bias."),
        .init("responsivity", "Responsivity", .number(\.responsivity, unit: "A/W"), "Photocurrent per incident optical power at the peak wavelength."),
        .init("peak_wavelength", "Peak wavelength", .length(\.peakWavelength), "Wavelength of maximum sensitivity.", display: (1e-9, "nm")),
        .init("junction_capacitance", "Junction capacitance", .capacitance(\.junctionCapacitance), "Terminal capacitance at the documented bias.")
    ]
    private static let bipolar: [DeviceParameter] = [
        .init("collector_emitter_voltage", "Collector-emitter voltage", .voltage(\.collectorEmitterVoltage), "Maximum collector-emitter voltage with the base open."),
        .init("collector_current", "Collector current", .current(\.collectorCurrent), "Maximum continuous collector current."),
        .init("current_gain", "Current gain", .number(\.currentGain, unit: "hFE"), "DC current gain at the documented collector current."),
        .init("saturation_voltage", "Saturation voltage", .voltage(\.saturationVoltage), "Collector-emitter saturation voltage at the documented currents."),
        .init("power_rating", "Power dissipation", .power(\.powerRating), "Maximum continuous dissipation at the rated temperature."),
        .init("transition_frequency", "Transition frequency", .frequency(\.transitionFrequency), "Gain-bandwidth product.")
    ]
    private static let mosfet: [DeviceParameter] = [
        .init("drain_source_voltage", "Drain-source voltage", .voltage(\.drainSourceVoltage), "Maximum drain-source voltage."),
        .init("drain_current", "Drain current", .current(\.drainCurrent), "Maximum continuous drain current at the documented case temperature."),
        .init("on_resistance", "On resistance", .resistance(\.onResistance), "Drain-source on resistance at the quoted gate drive."),
        .init("on_resistance_gate_voltage", "On resistance at gate voltage", .voltage(\.onResistanceGateVoltage), "Gate-source voltage at which the on resistance is quoted."),
        .init("gate_threshold_voltage", "Gate threshold voltage", .voltage(\.gateThresholdVoltage), "Gate-source threshold voltage."),
        .init("gate_source_voltage", "Gate-source voltage limit", .voltage(\.gateSourceVoltage), "Maximum gate-source voltage."),
        .init("total_gate_charge", "Total gate charge", .charge(\.totalGateCharge), "Gate charge for the documented drive conditions.", display: (1e-9, "nC")),
        .init("power_rating", "Power dissipation", .power(\.powerRating), "Maximum continuous dissipation at the rated temperature.")
    ]
    private static let jfet: [DeviceParameter] = [
        .init("drain_source_voltage", "Drain-source voltage", .voltage(\.drainSourceVoltage), "Maximum drain-source voltage."),
        .init("drain_saturation_current", "Drain saturation current", .current(\.drainSaturationCurrent), "Zero-gate-voltage drain current."),
        .init("pinch_off_voltage", "Pinch-off voltage", .voltage(\.pinchOffVoltage), "Gate-source cut-off voltage."),
        .init("transconductance", "Transconductance", .number(\.transconductance, unit: "S"), "Forward transfer conductance at the documented bias."),
        .init("power_rating", "Power dissipation", .power(\.powerRating), "Maximum continuous dissipation.")
    ]
    private static let crystal: [DeviceParameter] = [
        .init("nominal_frequency", "Nominal frequency", .frequency(\.nominalFrequency), "Specified resonant frequency."),
        .init("tolerance", "Frequency tolerance", .tolerance(\.tolerance), "Frequency tolerance at 25 °C.", display: (1e-6, "ppm")),
        .init("load_capacitance", "Load capacitance", .capacitance(\.loadCapacitance), "Load capacitance the frequency is specified into."),
        .init("esr", "ESR", .resistance(\.esr), "Equivalent series resistance."),
        .init("frequency_stability", "Frequency stability", .number(\.frequencyStability, unit: "ppm"), "Frequency drift over the operating temperature range."),
        .init("drive_level", "Drive level", .power(\.driveLevel), "Maximum drive level.")
    ]
    private static let resonator: [DeviceParameter] = [
        .init("nominal_frequency", "Nominal frequency", .frequency(\.nominalFrequency), "Specified resonant frequency."),
        .init("tolerance", "Frequency tolerance", .tolerance(\.tolerance), "Frequency tolerance at 25 °C."),
        .init("load_capacitance", "Built-in load capacitance", .capacitance(\.loadCapacitance), "Integrated load capacitance per terminal, if present.")
    ]
    private static let fuse: [DeviceParameter] = [
        .init("current_rating", "Rated current", .current(\.currentRating), "Continuous current rating."),
        .init("voltage_rating", "Voltage rating", .voltage(\.voltageRating), "Maximum interrupting voltage."),
        .init("breaking_capacity", "Breaking capacity", .current(\.breakingCapacity), "Maximum fault current the part can interrupt safely."),
        .init("melting_integral", "Melting I²t", .number(\.meltingIntegral, unit: "A²s"), "Pre-arcing energy, used to survive inrush."),
        .init("blow_characteristic", "Blow characteristic", .text(\.blowCharacteristic), "Fast-acting, time-lag or another documented class.")
    ]
    private static let cell: [DeviceParameter] = [
        .init("nominal_voltage", "Nominal voltage", .voltage(\.nominalVoltage), "Nominal terminal voltage."),
        .init("capacity", "Capacity", .charge(\.capacity), "Rated capacity.", display: (3.6, "mAh")),
        .init("chemistry", "Chemistry", .text(\.chemistry), "Cell chemistry, for example lithium-manganese or NiMH."),
        .init("maximum_discharge_current", "Maximum discharge current", .current(\.maximumDischargeCurrent), "Maximum continuous discharge current.")
    ]
    private static let switchContacts: [DeviceParameter] = [
        .init("current_rating", "Contact current rating", .current(\.currentRating), "Maximum switched current at the rated voltage."),
        .init("voltage_rating", "Contact voltage rating", .voltage(\.voltageRating), "Maximum switched voltage."),
        .init("contact_resistance", "Contact resistance", .resistance(\.contactResistance), "Initial contact resistance."),
        .init("mechanical_life", "Mechanical life", .number(\.mechanicalLife, unit: "operations"), "Rated number of actuations.")
    ]
    private static let relay: [DeviceParameter] = [
        .init("coil_voltage", "Coil voltage", .voltage(\.coilVoltage), "Nominal coil operating voltage."),
        .init("coil_resistance", "Coil resistance", .resistance(\.coilResistance), "Nominal coil resistance."),
        .init("current_rating", "Contact current rating", .current(\.currentRating), "Maximum switched current at the rated voltage."),
        .init("voltage_rating", "Contact voltage rating", .voltage(\.voltageRating), "Maximum switched voltage."),
        .init("mechanical_life", "Mechanical life", .number(\.mechanicalLife, unit: "operations"), "Rated number of operations.")
    ]
    private static let transformer: [DeviceParameter] = [
        .init("turns_ratio", "Turns ratio", .number(\.turnsRatio, unit: "primary:secondary"), "Primary-to-secondary turns ratio."),
        .init("inductance", "Primary inductance", .inductance(\.inductance), "Open-circuit primary inductance."),
        .init("power_rating", "Rated power", .power(\.powerRating), "Continuous throughput power."),
        .init("isolation_voltage", "Isolation voltage", .voltage(\.isolationVoltage), "Winding-to-winding isolation rating."),
        .init("dcr", "Winding DCR", .resistance(\.dcr), "DC resistance of the primary winding.")
    ]
    private static let connector: [DeviceParameter] = [
        .init("current_rating", "Contact current rating", .current(\.currentRating), "Maximum continuous current per contact."),
        .init("voltage_rating", "Voltage rating", .voltage(\.voltageRating), "Maximum working voltage between contacts."),
        .init("pitch", "Pitch", .length(\.pitch), "Contact-to-contact spacing."),
        .init("mechanical_life", "Mating cycles", .number(\.mechanicalLife, unit: "cycles"), "Rated number of mating cycles.")
    ]
}
