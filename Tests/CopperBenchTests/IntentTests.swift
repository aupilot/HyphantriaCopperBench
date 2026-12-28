import Assess
import BoardModel
import CopperHash
import CopperJSON
import Foundation
@testable import Intent
@testable import Report
@testable import Scoring
import Testing

// MARK: - A small hand-built design: a buck regulator, an MCU with USB and a crystal, a fuse, a shunt, an ESD diode.

private func p(_ x: Double, _ y: Double) -> Point { Point(nm(mm: x), nm(mm: y)) }

private func pad(_ name: String, _ net: String?, at c: Point, pin: String? = nil, type: PinType? = nil) -> Pad {
    let h = nm(mm: 0.4)
    let ring = [Point(c.x - h, c.y - h), Point(c.x + h, c.y - h), Point(c.x + h, c.y + h), Point(c.x - h, c.y + h)]
    let parts = name.split(separator: ".")
    return Pad(name: name, component: String(parts[0]), number: String(parts[1]), net: net, kind: .smd, position: c, drill: nil,
               shapes: [LayerShape(layers: ["T.Cu"], shape: Shape(core: ring, radius: 0))], joinsLayers: false, nativeID: nil,
               pin: pin, pinType: type)
}

private func part(_ ref: String, _ kind: ComponentKind?, value: String? = nil, mpn: String? = nil, footprint: String = "",
                  values: [String: Double] = [:]) -> Component {
    Component(refdes: ref, value: value, footprint: footprint, manufacturer: nil, mpn: mpn, side: .top, position: p(0, 0),
              rotation: 0, sheet: nil, nativeID: nil, kind: kind, values: values)
}

private func design(extraPads: [Pad] = [], extraParts: [Component] = [], declared: [String: NetDeclaration] = [:],
                    pours: [String] = []) -> Board {
    let components = [
        part("U1", .ic, value: "buck", mpn: "XYZ100"),
        part("L1", .inductor, value: "4.7uH"),
        part("U2", .ic, value: "MCU", mpn: "MCU123"),
        part("C1", .capacitor, value: "100nF"),
        part("C2", .capacitor, value: "22uF"),
        part("Y1", .crystal, value: "8MHz"),
        part("F1", .fuse, value: "3A", values: ["current_rating": 3]),
        part("J1", .connector),
        part("R1", .resistor, value: "0R05"),
        part("D1", .tvs, mpn: "TPD1E05U06"),
        part("R2", .resistor, value: "10k"),
    ] + extraParts
    let pads = [
        pad("J1.1", "Net 9", at: p(0, 0)), pad("J1.2", "GND", at: p(0, 2)),
        pad("J1.3", "USB_DP", at: p(0, 4)), pad("J1.4", "USB_DN", at: p(0, 5)),
        pad("F1.1", "Net 9", at: p(3, 0)), pad("F1.2", "+12V", at: p(5, 0)),
        pad("U1.1", "+12V", at: p(10, 0), pin: "VIN"), pad("U1.2", "Net 1", at: p(10, 1), pin: "SW"),
        pad("U1.3", "GND", at: p(10, 2), pin: "GND", type: .ground), pad("U1.4", "Net 4", at: p(10, 3), pin: "FB"),
        pad("U1.5", "Net 5", at: p(10, 4), pin: "EN"),
        pad("L1.1", "Net 1", at: p(14, 1)), pad("L1.2", "+5V", at: p(16, 1)),
        pad("R1.1", "+5V", at: p(18, 1)), pad("R1.2", "+5V_LOAD", at: p(20, 1)),
        pad("C2.1", "+5V", at: p(16, 3)), pad("C2.2", "GND", at: p(16, 4)),
        pad("U2.1", "+5V_LOAD", at: p(30, 0), pin: "VDD", type: .powerIn), pad("U2.2", "GND", at: p(30, 1), pin: "VSS", type: .ground),
        pad("U2.3", "USB_DP", at: p(30, 2), pin: "PA12/USB_DP"), pad("U2.4", "USB_DN", at: p(30, 3), pin: "PA11/USB_DM"),
        pad("U2.5", "Net 15", at: p(30, 4), pin: "PH0-OSC_IN"), pad("U2.6", "+5V_LOAD", at: p(40, 0), pin: "VDD", type: .powerIn),
        pad("U2.7", "LED_EN", at: p(30, 5), pin: "PC15-OSC32_OUT"), pad("U2.8", "CELL3", at: p(30, 6), pin: "PA0"),
        pad("C1.1", "+5V_LOAD", at: p(31, 0)), pad("C1.2", "GND", at: p(31, 1)),
        pad("Y1.1", "Net 15", at: p(33, 4)), pad("Y1.2", "GND", at: p(33, 5)),
        pad("D1.1", "CELL3", at: p(35, 6)), pad("D1.2", "LED_EN", at: p(35, 7), type: .ground),
        pad("R2.1", "Net 4", at: p(12, 3)), pad("R2.2", "GND", at: p(12, 4)),
    ] + extraPads
    let netNames = Set(pads.compactMap(\.net)).sorted()
    let zones = pours.map { Zone(name: "z", layer: "T.Cu", net: $0, outline: [], fill: []) }
    return Board(source: Source(format: "test", formatVersion: "0", name: "intent", files: []), outline: nil,
                 copperLayers: ["T.Cu", "B.Cu"], stackup: nil, components: components,
                 nets: netNames.map { Net(name: $0, netClass: nil, nativeID: nil, declared: declared[$0]) },
                 pads: pads, tracks: [], vias: [], zones: zones, otherCopper: [],
                 rules: DesignRules(declared: false, clearance: .init(minimum: 0, preferred: nil), trackWidth: .init(minimum: 0, preferred: nil),
                                    minDrill: nil, minAnnularRing: nil, minHoleToHole: nil, minCopperToEdge: nil, netClasses: []))
}

@Suite struct IntentInferenceTests {
    let intent = IntentInference.infer(design())

    @Test func groundAndRails() {
        #expect(intent.nets["GND"]?.role == .ground)
        #expect(intent.nets["+12V"]?.role == .powerRail)
        #expect(intent.nets["+5V"]?.role == .powerRail)
        #expect(intent.nets["+5V_LOAD"]?.role == .powerRail)
        // The fuse's 3 A rating sets the class of the nets on both of its pads.
        #expect(intent.nets["+12V"]?.current == .from2To5A)
        #expect(intent.nets["Net 9"]?.current == .from2To5A)
        // Ground returns the largest load.
        #expect(intent.nets["GND"]?.current == .from2To5A)
    }

    @Test func switchingNodeNeedsSwitchPinAndInductor() {
        #expect(intent.parts["U1"]?.role == .switchingRegulator)
        #expect(intent.parts["U1"]?.confidence == 0.9)
        #expect(intent.parts["U2"]?.role == nil)
        let sw = intent.nets["Net 1"]
        #expect(sw?.role == .switchingNode)
        #expect(sw?.confidence == 0.9)
        #expect(intent.nets["Net 4"]?.role == .sensitiveAnalog)
    }

    @Test func differentialPairFromNamesAndPins() {
        let dp = intent.nets["USB_DP"]
        #expect(dp?.role == .diffPair)
        #expect(dp?.partner == "USB_DN")
        #expect(dp?.confidence == 0.9)
        #expect(intent.nets["USB_DN"]?.partner == "USB_DP")
    }

    @Test func clockFromCrystalButNotFromANamedNetOnAnOscillatorPin() {
        #expect(intent.nets["Net 15"]?.role == .clock)
        #expect(intent.nets["Net 15"]?.confidence == 0.9)
        #expect(intent.nets["LED_EN"]?.role == .signal)
    }

    @Test func oneESDGroundPinDoesNotMakeGround() {
        #expect(intent.nets["LED_EN"]?.role != .ground)
        #expect(intent.nets["CELL3"]?.role == .signal)
    }

    @Test func decouplingCapacitorServesTheNearestICPin() {
        #expect(intent.parts["C1"]?.role == .decouplingCapacitor)
        #expect(intent.parts["C1"]?.decouples == "U2.1")
        #expect(intent.parts["C2"]?.role == .bulkCapacitor)
        // 10 µF is bulk however it is written.
        for value in ["10u", "10uF", "10µF", "10 uF"] {
            let board = design(extraPads: [pad("C9.1", "+5V_LOAD", at: p(31, 3)), pad("C9.2", "GND", at: p(31, 4))],
                               extraParts: [part("C9", .capacitor, value: value)])
            #expect(IntentInference.infer(board).parts["C9"]?.role == .bulkCapacitor, "\(value)")
        }
    }

    @Test func decouplingNeedsAnICInReachAndNoNearerTransistor() {
        let board = design(extraPads: [
            // 40 mm from the nearest IC pin on its rail.
            pad("C9.1", "+5V_LOAD", at: p(80, 0)), pad("C9.2", "GND", at: p(80, 1)),
            // Beside a transistor on +12V, far from the regulator's input pin.
            pad("Q9.1", "+12V", at: p(60, 10)), pad("Q9.2", "Net 99", at: p(60, 12)),
            pad("C8.1", "+12V", at: p(61, 10)), pad("C8.2", "GND", at: p(61, 11)),
        ], extraParts: [part("C9", .capacitor, value: "100nF"), part("C8", .capacitor, value: "100nF"), part("Q9", .mosfet)])
        let intent = IntentInference.infer(board)
        #expect(intent.parts["C9"]?.role == .decouplingCapacitor && intent.parts["C9"]?.decouples == nil)
        #expect(intent.parts["C9"]?.evidence.contains { $0.contains("decouples no pin") } == true)
        #expect(intent.parts["C8"]?.role == .decouplingCapacitor && intent.parts["C8"]?.decouples == nil)
        #expect(intent.parts["C8"]?.evidence.contains { $0.contains("bypasses its power stage") } == true)
    }

    /// C9 sits beside a three-pin part on U2's rail, 20 mm from U2: the part it serves, or nil when it goes elsewhere.
    private func served(by ref: String, value: String? = nil, mpn: String? = nil, footprint: String = "", pins: [String?] = [nil, nil, nil],
                        types: [PinType?] = [nil, nil, nil], third: String = "GND") -> String? {
        let board = design(extraPads: [
            pad("\(ref).1", "Net 50", at: p(50, 0), pin: pins[0], type: types[0]),
            pad("\(ref).2", "+5V_LOAD", at: p(50, 1), pin: pins[1], type: types[1]),
            pad("\(ref).3", third, at: p(50, 2), pin: pins[2], type: types[2]),
            pad("C9.1", "+5V_LOAD", at: p(51, 1)), pad("C9.2", "GND", at: p(51, 2)),
        ], extraParts: [part(ref, nil, value: value, mpn: mpn, footprint: footprint), part("C9", .capacitor, value: "100nF")])
        return IntentInference.infer(board).parts["C9"]?.decouples
    }

    @Test func threePinICWithNoClassIsServedByTheCapacitorBesideIt() {
        // Any one clue will do: active pin types, regulator pin names, or a semiconductor package.
        #expect(served(by: "REG1", footprint: "custom", pins: ["OUTPUT", "INPUT", "COMMON"], types: [.powerIn, .powerIn, .powerIn]) == "REG1.2")
        #expect(served(by: "REG1", footprint: "custom", pins: ["OUT", "IN", "GND"], types: [.passive, .passive, .passive]) == "REG1.2")
        #expect(served(by: "LV1", footprint: "custom", types: [.openDrain, .powerIn, .ground]) == "LV1.2")
        for footprint in ["SOT23-3", "Pedals SMD:SOT23-3", "Package_TO_SOT_THT:TO-92_Inline", "SC-70", "DPAK"] {
            #expect(served(by: "REG1", value: "78L05", footprint: footprint) == "REG1.2", "\(footprint)")
        }
    }

    @Test func threePinPartsThatAreNotICsAreNotServed() {
        // The capacitor goes to the nearest real IC pin instead, 11 mm away.
        let elsewhere = "U2.6"
        #expect(served(by: "RV1", value: "10k", footprint: "Potentiometer_THT:Bourns_3296W") == elsewhere)
        #expect(served(by: "JP5", value: "Header, 3x1", footprint: "CON_SAMTEC_TSW-103-07-F-S") == elsewhere)
        #expect(served(by: "SERVO1", footprint: "custom", pins: ["SIG", "VCC", "GND"], types: [.passive, .powerIn, .powerIn]) == elsewhere)
        // Named as a header, it is a connector, and the capacitor filters it.
        #expect(served(by: "SERVO1", footprint: "HDR-3", pins: ["SIG", "VCC", "GND"], types: [.passive, .powerIn, .powerIn]) == nil)
        #expect(served(by: "FET1", value: "IRLML6402TRPbF", footprint: "SOT23") == elsewhere)
        #expect(served(by: "M1", footprint: "SOT23", pins: ["G", "D", "S"]) == elsewhere)
        #expect(served(by: "ZD1", mpn: "BAT54S", footprint: "SOT23") == elsewhere)
        // No ground pin: a pass element, not a load.
        #expect(served(by: "REG1", footprint: "SOT23", third: "Net 51") == elsewhere)
    }

    /// A part with an unfamiliar reference on +5V_LOAD, 20 mm from U2, with C9 beside it.
    private func unfamiliar(_ ref: String, value: String? = nil, footprint: String = "", nets: [String], pins: [String]? = nil,
                            type: PinType? = nil) -> DesignIntent {
        let pads = nets.enumerated().map { i, net in
            pad("\(ref).\(i + 1)", net, at: p(60, Double(i)), pin: pins?[i], type: type)
        }
        return IntentInference.infer(design(extraPads: pads + [pad("C9.1", "+5V_LOAD", at: p(61, 0)), pad("C9.2", "GND", at: p(61, 1))],
                                            extraParts: [part(ref, nil, value: value, footprint: footprint), part("C9", .capacitor, value: "100nF")]))
    }

    @Test func connectorsWithUnfamiliarReferencesAreFiltered() {
        let two = ["+5V_LOAD", "+5V_LOAD", "GND", "GND"], four = ["+5V_LOAD", "GND", "Net 60", "Net 61"]
        let cases: [(String, DesignIntent)] = [
            ("X10", unfamiliar("X10", value: "TERM BLK PCB LEVER 3.5MM 2POS", nets: two)),
            ("BUS1", unfamiliar("BUS1", value: "BUSPCI_5V", nets: four, pins: ["+5V", "GND", "AD0", "AD1"], type: .bidirectional)),
            ("EXT1", unfamiliar("EXT1", footprint: "OLIMEX_Connectors-FP:HN1x16", nets: four)),
            ("DC", unfamiliar("DC", footprint: "J_JST-XH-02", nets: ["+5V_LOAD", "GND"])),
            // Nothing names these; their pins tell.
            ("X11", unfamiliar("X11", nets: two)),
            ("EXT2", unfamiliar("EXT2", nets: four, pins: ["1", "2", "P3", "4"], type: .passive)),
        ]
        for (ref, intent) in cases {
            #expect(intent.parts[ref]?.role == .connector, "\(ref)")
            #expect(intent.parts["C9"]?.role == .filterCapacitor && intent.parts["C9"]?.decouples == nil, "\(ref)")
        }
    }

    @Test func partsThatOnlyResembleConnectorsAreNotTaken() {
        let four = ["+5V_LOAD", "GND", "Net 60", "Net 61"]
        // A module with named pins, or with no pin data at all, is still served.
        let module = unfamiliar("A1", nets: four, pins: ["VSYS", "GND", "GP0", "GP1"], type: .passive)
        #expect(module.parts["A1"]?.role == nil && module.parts["C9"]?.decouples == "A1.1")
        #expect(unfamiliar("A1", nets: four).parts["C9"]?.decouples == "A1.1")
        // "3-terminal" is a regulator, not a terminal block.
        let regulator = unfamiliar("REG1", value: "REG 3-TERMINAL 100MA", footprint: "SOT23-3", nets: ["+5V_LOAD", "GND", "Net 60"])
        #expect(regulator.parts["REG1"]?.role == nil && regulator.parts["C9"]?.decouples == "REG1.1")
        // A jumper and a resistor network are neither connector nor IC.
        for intent in [unfamiliar("JP2", value: "Header, 2x2", nets: four),
                       unfamiliar("RR1", nets: ["+5V_LOAD", "Net 60", "Net 61", "Net 62"], pins: ["COM", "1", "2", "3"], type: .passive)] {
            #expect(intent.parts["JP2"]?.role == nil && intent.parts["RR1"]?.role == nil)
            #expect(intent.parts["C9"]?.role == .decouplingCapacitor && intent.parts["C9"]?.decouples == "U2.6")
        }
    }

    @Test func oscillatorFoundByItsPins() {
        let board = design(extraPads: [
            pad("Z1.1", "OSC_EN", at: p(90, 0), pin: "EN"), pad("Z1.2", "GND", at: p(91, 0), pin: "GND"),
            pad("Z1.3", "CLK_40M", at: p(91, 1), pin: "OUT"), pad("Z1.4", "+3V3", at: p(90, 1), pin: "VCC"),
            // Four pins without an output: not an oscillator.
            pad("Z2.1", "A1", at: p(95, 0), pin: "EN"), pad("Z2.2", "GND", at: p(96, 0), pin: "GND"),
            pad("Z2.3", "A2", at: p(96, 1), pin: "IN"), pad("Z2.4", "+3V3", at: p(95, 1), pin: "VCC"),
        ], extraParts: [part("Z1", nil), part("Z2", nil)])
        let intent = IntentInference.infer(board)
        #expect(intent.parts["Z1"]?.role == .crystal)
        #expect(intent.parts["Z1"]?.evidence.contains("pins EN, GND, OUT, VCC") == true)
        #expect(intent.parts["Z2"]?.role == nil)
    }

    @Test func shuntAndFuse() {
        let shunt = intent.parts["R1"]
        #expect(shunt?.role == .currentSenseResistor)
        #expect(shunt?.heat == .source)
        // 100 mV across 50 mΩ: 2 A.
        #expect(shunt?.current == .from2To5A)
        #expect(intent.parts["F1"]?.role == .fuse)
        #expect(intent.parts["R2"]?.isEmpty == true)
    }

    @Test func declaredDataWins() {
        let b = design(declared: ["LED_EN": NetDeclaration(traits: ["high_speed"]), "CELL3": NetDeclaration(current: 6)])
        let i = IntentInference.infer(b)
        #expect(i.nets["LED_EN"]?.role == .highSpeed)
        #expect(i.nets["LED_EN"]?.confidence == 1)
        #expect(i.nets["CELL3"]?.role == .highCurrent)
        #expect(i.nets["CELL3"]?.current == .over5A)
    }

    @Test func copperDoesNotChangeIntent() {
        let poured = IntentFile.encode(IntentInference.infer(design(pours: ["CELL3", "LED_EN", "+5V"]))).serialized()
        #expect(poured == IntentFile.encode(intent).serialized())
    }

    @Test func powerFETDrainAndSourceArePowerPaths() {
        let fet = part("Q1", .mosfet, mpn: "FET1", footprint: "LFPAK56")
        let pads = [pad("Q1.1", "LED_EN", at: p(50, 0), pin: "G"), pad("Q1.2", "PHASE_A", at: p(50, 1), pin: "D"),
                    pad("Q1.3", "GND", at: p(50, 2), pin: "S")]
        let i = IntentInference.infer(design(extraPads: pads, extraParts: [fet]))
        #expect(i.parts["Q1"]?.role == .powerFET)
        #expect(i.nets["PHASE_A"]?.role == .highCurrent)
        #expect(i.nets["PHASE_A"]?.current == .from0_5To2A)
        #expect(i.nets["LED_EN"]?.role == .signal)
    }

    @Test func inferenceIsDeterministic() {
        let a = IntentFile.encode(IntentInference.infer(design())).serialized()
        let b = IntentFile.encode(IntentInference.infer(design())).serialized()
        #expect(a == b)
    }
}

@Suite struct IntentNameTests {
    @Test func values() {
        #expect(Names.quantity("4k7", units: ["", "r"]) == 4700)
        #expect(Names.quantity("0R1", units: ["", "r"]) == 0.1)
        #expect(Names.quantity("R010", units: ["", "r"]) == 0.01)
        #expect(Names.quantity("10mR", units: ["", "r"]).map { abs($0 - 0.01) < 1e-12 } == true)
        #expect(Names.quantity("100nF", units: ["", "f"]).map { abs($0 - 1e-7) < 1e-18 } == true)
        #expect(Names.quantity("4u7", units: ["", "f"]).map { abs($0 - 4.7e-6) < 1e-15 } == true)
        #expect(Names.parseAmperes("500mA") == 0.5)
        #expect(Names.parseAmperes("2A") == 2)
        #expect(Names.parseAmperes("MCU") == nil)
    }

    /// A USB port: a 5 V input on a connector, a current-limited switch to VBUS, and capacitors at each connector.
    func usbPort() -> DesignIntent {
        IntentInference.infer(design(extraPads: [
            pad("J7.1", "+5V_IN", at: p(60, 0)), pad("J7.2", "GND", at: p(60, 2)),
            pad("C7.1", "+5V_IN", at: p(61, 0)), pad("C7.2", "GND", at: p(61, 1)),
            pad("U4.1", "+5V_IN", at: p(70, 0), pin: "IN", type: .powerIn), pad("U4.2", "GND", at: p(70, 1), pin: "GND", type: .ground),
            pad("U4.3", "VBUS", at: p(70, 2), pin: "OUT", type: .powerOut),
            pad("J5.1", "VBUS", at: p(90, 0)), pad("J5.2", "GND", at: p(90, 1)),
            pad("C5.1", "VBUS", at: p(88, 0)), pad("C5.2", "GND", at: p(88, 1)),
            // An M.2-style socket: four pins on one rail.
            pad("J6.1", "+3V3_M2", at: p(100, 0)), pad("J6.2", "+3V3_M2", at: p(100, 1)),
            pad("J6.3", "+3V3_M2", at: p(100, 2)), pad("J6.4", "+3V3_M2", at: p(100, 3)),
            pad("U2.9", "+3V3_M2", at: p(30, 9), pin: "VDD", type: .powerIn),
            // A button named like power, and a power-named pad that goes nowhere.
            pad("J7.3", "PWR_BUT", at: p(60, 4)), pad("U2.10", "PWR_BUT", at: p(30, 10), pin: "PB1"),
            pad("U2.11", "+3V3_NC", at: p(30, 11), pin: "PB2"),
        ], extraParts: [part("J5", .connector), part("J6", .connector), part("J7", .connector), part("U4", .ic, value: "switch"),
                        part("C5", .capacitor, value: "1uF"), part("C7", .capacitor, value: "100nF")]))
    }

    @Test func capacitorsAtConnectorsFilterThem() {
        let intent = usbPort()
        #expect(intent.parts["C5"]?.role == .filterCapacitor)
        #expect(intent.parts["C5"]?.decouples == nil)
        #expect(intent.parts["C5"]?.evidence.contains { $0.contains("connector pin J5.1") } == true)
        #expect(intent.parts["C7"]?.role == .filterCapacitor)
        // A capacitor nearer an IC pin than any connector still decouples it.
        #expect(intent.parts["C1"]?.role == .decouplingCapacitor)
    }

    @Test func railsTakeTheirCurrentFromWhatFeedsThem() {
        let intent = usbPort()
        #expect(intent.nets["VBUS"]?.current == .from0_5To2A)
        #expect(intent.nets["VBUS"]?.evidence.contains("current: USB VBUS at connector J5.1") == true)
        #expect(intent.nets["+3V3_M2"]?.current == .from0_5To2A)
        #expect(intent.nets["+3V3_M2"]?.evidence.contains("current: 4 pins of connector J6 in parallel") == true)
        // The switch's input carries what its output does.
        #expect(intent.nets["+5V_IN"]?.current == .from0_5To2A)
        #expect(intent.nets["+5V_IN"]?.evidence.contains { $0.contains("feeds U4") } == true)
        // A rail nothing speaks for stays under 0.5 A.
        let plain = IntentInference.infer(design(extraPads: [
            pad("U2.9", "+3V3", at: p(30, 9), pin: "VDD", type: .powerIn), pad("J6.1", "+3V3", at: p(100, 0)),
        ], extraParts: [part("J6", .connector)]))
        #expect(plain.nets["+3V3"]?.current == .under0_5A)
    }

    @Test func switcherOutputsCarryHalfAnAmpOrMore() {
        // Without the shunt on its output, the buck's +5V has only the switcher to go by.
        var board = design()
        board.components.removeAll { $0.refdes == "R1" }
        board.pads.removeAll { $0.component == "R1" }
        let intent = IntentInference.infer(board)
        #expect(intent.nets["+5V"]?.current == .from0_5To2A)
        #expect(intent.nets["+5V"]?.evidence.contains { $0.contains("output of switching regulator U1 through L1") } == true)
    }

    @Test func buttonsAndLonePadsAreNotRails() {
        let intent = usbPort()
        #expect(intent.nets["PWR_BUT"]?.role == .signal)
        #expect(intent.nets["+3V3_NC"]?.role == .signal)
    }

    @Test func powerAndGroundNames() {
        for name in ["+3V3", "3.3V", "VCC_IO", "/power/+5V", "VBAT", "+V_FLT", "PACK-"] { #expect(Names.isPower(name), "\(name)") }
        for name in ["PWR_EN", "VBAT_SENSE", "3V3_PG", "SDA", "PWR_BUT", "SD_VDD_Override"] { #expect(!Names.isPower(name), "\(name)") }
        for name in ["GND", "AGND", "GND_ISO", "VSS", "PGND"] { #expect(Names.isGround(name), "\(name)") }
        #expect(!Names.isGround("SIGNAL"))
    }

    @Test func pairs() {
        let nets = ["USB_DP": "USB_DP", "USB_DN": "USB_DN", "ISENA+_B": "ISenA+_B", "ISENA-_B": "ISenA-_B"]
        #expect(Names.pairPartner("USB_DP", among: nets) == "USB_DN")
        #expect(Names.pairPartner("ISENA+_B", among: nets) == "ISenA-_B")
        let pins = ["INA+": "INA+", "INA-": "INA-", "CANH": "CANH", "CANL": "CANL"]
        #expect(Names.pairPartner("INA+", among: pins, pins: true) == nil)
        #expect(Names.pairPartner("CANH", among: pins, pins: true) == "CANL")
        #expect(Names.isSensePairName("G_SNSN") && Names.isSensePairName("AISENP"))
        #expect(Names.isAutoName("Net 27") && Names.isAutoName("N$3") && !Names.isAutoName("NET_EN"))
    }
}

// MARK: - The intent file

@Suite struct IntentFileTests {
    let board = design()
    var fresh: DesignIntent { IntentInference.infer(board) }

    func stored(_ edit: (inout DesignIntent) -> Void, rules: String? = IntentInference.version) throws -> IntentFile.Stored {
        var i = fresh
        edit(&i)
        var json = IntentFile.encode(i)
        if rules != IntentInference.version, case .object(var fields) = json {
            fields["rules_version"] = rules.map(JSON.string) ?? .null
            json = .object(fields)
        }
        return try IntentFile.decode(JSON.parse(json.serialized()))
    }

    @Test func roundTrip() throws {
        let decoded = try IntentFile.decode(JSON.parse(IntentFile.encode(fresh).serialized()))
        #expect(decoded.rulesVersion == IntentInference.version)
        #expect(decoded.intent.netlistHash == fresh.netlistHash)
        for (name, net) in fresh.nets { #expect(decoded.intent.nets[name] == net, "\(name)") }
        // Parts with nothing to say are left out of the file.
        #expect(decoded.intent.parts["R2"] == nil)
        #expect(decoded.intent.parts["C1"] == fresh.parts["C1"])
    }

    @Test func userEntriesSurviveWhileTheirNetIsUnchanged() throws {
        let s = try stored { $0.nets["LED_EN"]?.role = .clock; $0.nets["LED_EN"]?.source = .user }
        let merged = IntentFile.merge(s, fresh: fresh)
        #expect(merged.intent.nets["LED_EN"]?.role == .clock)
        #expect(merged.intent.nets["LED_EN"]?.source == .user)
        #expect(merged.kept == 1 && merged.adopted == 0 && merged.dropped.isEmpty)
    }

    @Test func handEditedRuleEntriesBecomeUserEntries() throws {
        let s = try stored { $0.nets["CELL3"]?.role = .sensitiveAnalog }
        let merged = IntentFile.merge(s, fresh: fresh)
        #expect(merged.intent.nets["CELL3"]?.role == .sensitiveAnalog)
        #expect(merged.intent.nets["CELL3"]?.source == .user)
        #expect(merged.adopted == 1)
    }

    @Test func ruleEntriesFromOtherRulesAreReplaced() throws {
        let s = try stored({ $0.nets["CELL3"]?.role = .sensitiveAnalog }, rules: "0")
        let merged = IntentFile.merge(s, fresh: fresh)
        #expect(merged.intent.nets["CELL3"]?.role == .signal)
        #expect(merged.adopted == 0)
    }

    @Test func entriesForChangedOrMissingNetsAreDropped() throws {
        let s = try stored {
            $0.nets["LED_EN"]?.source = .user; $0.nets["LED_EN"]?.role = .clock; $0.nets["LED_EN"]?.fingerprint = "old"
            $0.nets["GONE"] = NetIntent(role: .clock, current: .signal, confidence: 1, source: .user, evidence: [], fingerprint: "x")
        }
        let merged = IntentFile.merge(s, fresh: fresh)
        #expect(merged.intent.nets["LED_EN"]?.role == .signal)
        #expect(merged.intent.nets["GONE"] == nil)
        #expect(merged.dropped == ["net GONE", "net LED_EN"])
    }

    @Test func deletedEntriesTakeTheRoleAway() throws {
        let s = try stored { $0.parts["C1"] = nil; $0.nets["USB_DP"] = nil }
        let merged = IntentFile.merge(s, fresh: fresh)
        #expect(merged.intent.parts["C1"]?.role == nil && merged.intent.parts["C1"]?.decouples == nil)
        #expect(merged.intent.parts["C1"]?.source == .user)
        #expect(merged.intent.nets["USB_DP"]?.role == .signal && merged.intent.nets["USB_DP"]?.source == .user)
        #expect(merged.removed == ["net USB_DP", "part C1"])
        // Written back, the part stays role-less and is still listed as removed.
        let again = IntentFile.merge(try IntentFile.decode(JSON.parse(IntentFile.encode(merged.intent).serialized())), fresh: fresh)
        #expect(again.intent.parts["C1"]?.role == nil && again.intent.parts["C1"]?.source == .user)
        #expect(again.removed == ["part C1"])
        // Deleting only the role does the same.
        let roleless = IntentFile.merge(try stored { $0.parts["C1"]?.role = nil; $0.parts["C1"]?.decouples = nil }, fresh: fresh)
        #expect(roleless.intent.parts["C1"]?.role == nil && roleless.removed == ["part C1"])
    }

    @Test func deletionsCountOnlyForTheSameRulesAndNetlist() throws {
        let otherRules = IntentFile.merge(try stored({ $0.parts["C1"] = nil }, rules: "0"), fresh: fresh)
        #expect(otherRules.intent.parts["C1"]?.role == .decouplingCapacitor && otherRules.removed.isEmpty)
        var s = try stored { $0.parts["C1"] = nil }
        s.intent.netlistHash = "another netlist"
        let otherNetlist = IntentFile.merge(s, fresh: fresh)
        #expect(otherNetlist.intent.parts["C1"]?.role == .decouplingCapacitor && otherNetlist.removed.isEmpty)
    }

    @Test func invalidFilesAreRejected() throws {
        #expect(throws: IntentFileError.self) { try IntentFile.decode(JSON.parse(#"{"nets": {"A": {"role": "clok"}}}"#)) }
        #expect(throws: IntentFileError.self) { try IntentFile.decode(JSON.parse(#"{"nets": {"A": {"role": "clock", "confidence": 2}}}"#)) }
        #expect(throws: IntentFileError.self) { try IntentFile.decode(JSON.parse(#"{"schema": "copperbench.intent/9"}"#)) }
        // A minimal hand-written entry is enough: source defaults to user, confidence to 1.
        let ok = try IntentFile.decode(JSON.parse(#"{"nets": {"A": {"role": "clock"}}}"#))
        #expect(ok.intent.nets["A"]?.source == .user && ok.intent.nets["A"]?.confidence == 1)
    }

    @Test func assessWritesAMissingFileAndReadsItBack() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("copperbench-intent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("design.copperbench-intent.json")
        let first = try Assess.resolveIntent(board: board, option: .file(url), rewrite: false)
        #expect(first.written && FileManager.default.fileExists(atPath: url.path))
        let second = try Assess.resolveIntent(board: board, option: .file(url), rewrite: false)
        #expect(!second.written && second.netlistMatches && second.fileSHA256 == first.fileSHA256)
        // Reports from the run that wrote the file and the run that read it agree.
        let c = Connectivity.analyze(board)
        let a = ReportBuilder.report(board: board, connectivity: c, intent: first, run: nil).serialized()
        let b = ReportBuilder.report(board: board, connectivity: c, intent: second, run: nil).serialized()
        #expect(a == b)
        #expect(IntentOption.beside(URL(fileURLWithPath: "/x/BMS.pcbd")).path == "/x/BMS.copperbench-intent.json")
    }
}

private extension IntentOption {
    var path: String? { if case .file(let url) = self { url.path } else { nil } }
}

// MARK: - Weights and the report

@Suite struct IntentScoringTests {
    @Test func objectWeightsAreImportanceTimesConfidence() throws {
        let weights = ObjectWeights(basis: .netRole, weights: ["clock": 3, "power_rail": 2], defaultWeight: 1, timesConfidence: true)
        let intent = DesignIntent(netlistHash: "", nets: [
            "CLK": NetIntent(role: .clock, current: .signal, confidence: 0.5, evidence: [], fingerprint: ""),
            "VCC": NetIntent(role: .powerRail, current: .under0_5A, confidence: 1, source: .user, evidence: [], fingerprint: ""),
        ], parts: [:])
        var evaluations = ["CLK", "VCC", "OTHER"].map { ObjectEvaluation(kind: "net", name: $0, weight: 1, measurements: []) }
        Scorer.weigh(&evaluations, weights, intent)
        #expect(evaluations.map(\.weight) == [1.5, 2, 1])
        #expect(evaluations.map(\.inferredIntent) == [true, false, false])
    }

    @Test func rubricReadsObjectWeights() throws {
        var text = Rubric.builtInText
        let anchor = #""id": "routing_economy","#
        #expect(text.contains(anchor))
        text = text.replacingOccurrences(of: anchor, with: anchor + #" "object_weights": {"by": "net_role", "weights": {"clock": 2}},"#)
        let rubric = try Rubric.load(text)
        let w = rubric.categories.first { $0.id == "routing_economy" }?.objectWeights
        #expect(w?.basis == .netRole && w?.weights["clock"] == 2 && w?.timesConfidence == true)
        let bad = text.replacingOccurrences(of: #""clock": 2"#, with: #""clok": 2"#)
        #expect(throws: RubricError.self) { try Rubric.load(bad) }
    }

    @Test func reportAndSummaryDescribeIntent() throws {
        let board = design()
        let status = IntentStatus(intent: IntentInference.infer(board))
        let r = ReportBuilder.report(board: board, connectivity: Connectivity.analyze(board), intent: status, run: nil)
        let block = r["intent"]
        #expect(block?["nets"]?["total"]?.int == Int64(status.intent.nets.count))
        #expect(block?["nets"]?["by_role"]?["diff_pair"]?.int == 2)
        #expect(block?["file"]?.isNull == true)
        #expect(Summary.render(r).contains("Intent    \(status.intent.nets.count) nets (\(status.intent.nets.count) rules)"))
        #expect(Summary.render(r).contains("inferred, not saved"))
        let table = IntentTable.render(status), coloured = IntentTable.render(status, style: Style(colour: true))
        #expect(coloured != table && Style.strip(coloured) == table)
    }
}
