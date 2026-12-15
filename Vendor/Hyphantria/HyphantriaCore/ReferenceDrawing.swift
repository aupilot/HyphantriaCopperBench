import Foundation

public extension GenericDeviceKind {
    /// Resolve declared functional names, not package numbering, to a built-in interface.
    func canonicalPorts(_ ports: [LogicalPort]) -> [LogicalPortID: LogicalPortID]? {
        guard ports.count == portNames.count else { return nil }
        if Set(ports.map(\.id)) == logicalPorts { return Dictionary(uniqueKeysWithValues: ports.map { ($0.id, $0.id) }) }
        if [.resistor, .capacitor, .inductor, .ferriteBead, .fuse, .crystal, .bidirectionalTVS, .jumper, .switchSPST, .pushbutton].contains(self) {
            return Dictionary(uniqueKeysWithValues: zip(ports.sorted { $0.id.rawValue < $1.id.rawValue }, portNames).map { ($0.0.id, LogicalPortID(rawValue: $0.1)!) })
        }
        let aliases: [String: [String]] = [
            "+": ["+", "P", "POS", "POSITIVE", "PLUS", "BAT+"], "-": ["-", "N", "NEG", "NEGATIVE", "MINUS", "GND", "BAT-"],
            "A": [.diode,.led,.schottky,.zener,.tvs,.photodiode].contains(self) ? ["A","ANODE"] : ["A","IN","INPUT","IN1"],
            "K": ["K","CATHODE"], "B": [.npn,.pnp].contains(self) ? ["B","BASE"] : ["B","IN2"],
            "C": [.npn,.pnp].contains(self) ? ["C","COLLECTOR"] : ["C","COM","COMMON"],
            "E": ["E","EMITTER"], "G": ["G","GATE"], "D": ["D","DRAIN"], "S": ["S","SOURCE"],
            "IN+": ["IN+","INP","INPLUS","NONINVERTING"], "IN-": ["IN-","INN","INMINUS","INVERTING"],
            "OUT": ["OUT","OUTPUT","Y"], "Y": ["Y","OUT","OUTPUT"],
            "V+": ["V+","VCC","VDD","VS+"], "V-": ["V-","VEE","VSS","GND","VS-"],
            "NO": ["NO","NORMALLYOPEN"], "NC": ["NC","NORMALLYCLOSED"], "COIL1": ["COIL1","A1"], "COIL2": ["COIL2","A2"]
        ]
        // Sources print a terminal's sign with typographic characters as often as with
        // ASCII: "−" (minus sign), "–", "＋".
        func key(_ text: String) -> String {
            String(text.uppercased().compactMap { character -> Character? in
                switch character {
                case "_", " ": return nil
                case "\u{2212}", "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{FE63}", "\u{FF0D}": return "-"
                case "\u{FF0B}", "\u{FE62}": return "+"
                default: return character
                }
            })
        }
        var mapping: [LogicalPortID: LogicalPortID] = [:]
        for name in portNames {
            let accepted = Set((aliases[name] ?? [name]).map(key))
            let matches = ports.filter { accepted.contains(key($0.name)) || accepted.contains(key($0.id.rawValue)) }
            guard matches.count == 1, mapping[matches[0].id] == nil else { return nil }
            mapping[matches[0].id] = LogicalPortID(rawValue: name)!
        }
        return mapping
    }

    /// Part types a library device may declare as its own type, the class each
    /// belongs to, and the designator a type takes when it is not its class's. An
    /// array is one package of several discrete elements (a dual or complementary
    /// transistor, a diode pair, a resistor network): it sits with its elements'
    /// class, whose parameters each element has, and is never an IC.
    static let memberTypes: [String: (kind: GenericDeviceKind, prefix: String?)] = [
        "potentiometer": (.resistor, nil), "trimmer": (.resistor, nil), "thermistor": (.resistor, nil), "varistor": (.resistor, nil),
        "resistor_array": (.resistor, "RN"), "capacitor_array": (.capacitor, nil),
        "diode_array": (.diode, nil), "transistor_array": (.npn, nil), "mosfet_array": (.nmos, nil),
        "optocoupler": (.diode, nil),
        "buzzer": (.other, "BZ"), "speaker": (.other, "LS"), "microphone": (.other, "MK"), "antenna": (.other, "AE"),
        "mounting_hole": (.mechanical, "H"), "fiducial": (.mechanical, "FID")
    ]

    /// A declared type spelled as the vocabulary spells it: lower case, underscores.
    static func typeKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
    }

    static func recognized(_ name: String) -> GenericDeviceKind? {
        let key = typeKey(name)
        if let exact = GenericDeviceKind(rawValue: key) { return exact }
        if let member = memberTypes[key] { return member.kind }
        switch key {
        case "resistor", "r": return .resistor
        case "capacitor", "c": return .capacitor
        case "inductor", "l": return .inductor
        case "diode": return .diode
        case "schottky_diode": return .schottky
        case "zener_diode": return .zener
        case "tvs_diode", "unidirectional_tvs": return .tvs
        case "tvs_bidirectional": return .bidirectionalTVS
        case "electrolytic", "electrolytic_capacitor": return .polarizedCapacitor
        case "switch", "spst": return .switchSPST
        case "spdt": return .switchSPDT
        case "button", "push_button": return .pushbutton
        case "opamp", "operational_amplifier": return .opAmp
        case "n_channel_mosfet", "nmosfet": return .nmos
        case "p_channel_mosfet", "pmosfet": return .pmos
        case "led", "light_emitting_diode": return .led
        case "test_point", "testpoint": return .testPoint
        case "nettie", "net_tie_no_bom": return .netTie
        default: return nil
        }
    }
}
