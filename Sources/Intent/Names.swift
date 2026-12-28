import BoardModel
import CopperHash
import Foundation

/// Name, pin-name and value tests used by the intent rules. Names are compared in upper case, after any
/// hierarchical sheet prefix ("/power/+3V3" → "+3V3").
enum Names {
    static func base(_ name: String) -> String {
        name.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? name
    }

    static func tokens(_ name: String) -> [String] {
        base(name).uppercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // MARK: Part class

    static func kind(of c: Component) -> ComponentKind? {
        if let kind = c.kind { return kind }
        let prefix = String(c.refdes.uppercased().prefix { $0.isLetter })
        switch prefix {
        case "R", "RN", "RT", "TH", "NTC": return .resistor
        case "C", "CP": return .capacitor
        case "L": return .inductor
        case "FB", "FL": return .ferriteBead
        case "D", "CR", "DZ": return .diode
        case "LED": return .led
        case "F", "FU": return .fuse
        case "Y", "XTAL": return .crystal
        case "OSC": return .oscillator
        case "X": return mentionsFrequency(c.value) ? .crystal : nil
        case "Q": return .transistor
        case "U", "IC": return .ic
        case "J", "P", "CN", "CON", "USB": return .connector
        case "SW", "S", "BTN": return .switch
        case "K", "RL", "RLY": return .relay
        case "BT", "BAT": return .battery
        case "TP": return .testPoint
        case "T": return .transformer
        default: return nil
        }
    }

    /// A clock oscillator by its pins: four pads, one an output, one a supply, one ground, and the fourth an enable,
    /// standby or no-connect pin. Returns the pin names, or nil.
    static func oscillatorPins(_ pads: [Pad]) -> String? {
        guard pads.count == 4 else { return nil }
        let names = pads.map { ($0.pin ?? "").uppercased() }
        func has(_ set: Set<String>) -> Bool { names.contains { set.contains($0) } }
        let output: Set<String> = ["OUT", "OUTPUT", "CLKOUT", "CLK_OUT", "FOUT", "F_OUT", "CLK"]
        let supply: Set<String> = ["VCC", "VDD", "V+", "VIN"]
        let ground: Set<String> = ["GND", "VSS", "V-"]
        let control: Set<String> = ["EN", "OE", "E/D", "ST", "STBY", "/ST", "TRI", "NC", "INH", "E", "OE/ST"]
        guard has(output), has(supply), has(ground), has(control) else { return nil }
        return names.sorted().joined(separator: ", ")
    }

    /// Why a part whose reference prefix says nothing (X10, BUS1, EXT1) is a connector, or nil. Either its value, part
    /// number or footprint says so, or its pins do: four pads or more on power and ground that join nothing else, or
    /// that are all passive and named by number only. A capacitor beside it filters what it carries.
    static func connectorClue(_ c: Component, _ pads: [Pad]) -> String? {
        guard !isJumper(c) else { return nil }
        for text in [c.value, c.mpn, c.footprint] {
            if let match = text?.uppercased().firstMatch(of: connectorWord)?.output[2].substring { return "named as a connector (\(match))" }
        }
        if let v = c.value?.uppercased(), v.contains("SOCKET"), !["DIP", "DIL", "PLCC"].contains(where: v.contains) { return "named as a connector (SOCKET)" }
        let nets = Set(pads.compactMap(\.net))
        guard pads.count >= 4, nets.contains(where: isGround), nets.contains(where: { !isGround($0) && isPower($0) }),
              quantity(c.value, units: ["f"]) == nil else { return nil }
        if nets.count == 2, pads.allSatisfy({ $0.net != nil }) { return "\(pads.count) pads on \(nets.sorted(by: NaturalOrder.less).joined(separator: " and ")) only" }
        return hasOnlyPlainPins(pads) ? "\(pads.count) passive pins named by number only" : nil
    }

    /// Words and makers that name a connector. Not TERMINAL alone: a regulator is a "3-terminal" part.
    nonisolated(unsafe) static let connectorWord = try! Regex(
        #"(^|[^A-Z])(CONN(ECTORS?)?(?![A-Z])|(PIN_?)?(HEADER|HDR)(?![A-Z])|PIN_?SOCKET|RECEPTACLE|RCPT|TERM(INAL)?[ _-]?(BLK|BLOCK|STRIP)|TERM (PWR|REDCUBE)"#
            + #"|BUS[ _]?(PCI|ISA|AGP)|CARD[ _]?EDGE|PCB_?EDGE|JACK|D-?SUB|DB(9|15|25|37)(?![0-9])|MOLEX|SAMTEC|AMPHENOL|HARTING|WAGO|JST|HIROSE|HARWIN|PHOENIX)"#)

    static func isJumper(_ c: Component) -> Bool {
        ["JP", "JMP", "SJ", "SB"].contains(String(c.refdes.uppercased().prefix { $0.isLetter }))
            || [c.value, c.mpn, c.footprint].contains { $0?.uppercased().contains("JUMPER") == true }
    }

    /// Every pin is typed passive and none has a name that says what it does: 1, P9, M2, or none at all.
    static func hasOnlyPlainPins(_ pads: [Pad]) -> Bool {
        !pads.isEmpty && pads.allSatisfy { pad in
            pad.pinType == .passive && (pad.pin.map { $0 == pad.number || $0.uppercased().wholeMatch(of: plainPin) != nil } ?? true)
        }
    }
    nonisolated(unsafe) static let plainPin = try! Regex("([A-Z]{0,2}[0-9]+([_~][0-9]+)?|COM|NC|SH|SHIELD)?")

    static func mentionsFrequency(_ value: String?) -> Bool {
        guard let v = value?.uppercased() else { return false }
        return v.contains("MHZ") || v.contains("KHZ")
    }

    static func mentionsLDO(_ c: Component) -> Bool {
        [c.value, c.mpn].compactMap { $0?.uppercased() }.contains { $0.contains("LDO") }
    }

    static func hasPrefix(_ text: String?, _ prefixes: [String]) -> Bool {
        guard let t = text?.uppercased(), !t.isEmpty else { return false }
        return prefixes.contains { t.hasPrefix($0) }
    }

    // MARK: Net names

    static let groundTokens: Set<String> = ["VSS", "VSSA", "VSSIO", "VEE", "0V", "EARTH", "CHASSIS", "SHIELD"]

    static func isGround(_ net: String) -> Bool {
        tokens(net).contains { $0.hasPrefix("GND") || $0.hasSuffix("GND") || groundTokens.contains($0) }
    }

    static let powerTokens: Set<String> = [
        "VCC", "VDD", "VIN", "VBUS", "VBAT", "VBATT", "VSYS", "VMOT", "VM", "VPP", "VIO", "VOUT", "VS", "VCORE", "VREG",
        "VSUP", "VMAIN", "VDDA", "VCCA", "VDDIO", "VCCIO", "VLED", "VAA", "VDC", "VAUX", "VPWR", "VCHG", "PWR", "POWER",
        "BAT", "BATT", "VCAP", "VDDCORE", "VUSB", "PACK",
    ]
    /// Tokens that make a power-like name a control or measurement net instead (PWR_EN, VBAT_SENSE).
    static let notPowerTokens: Set<String> = [
        "EN", "ENABLE", "PG", "PGOOD", "GOOD", "DET", "DETECT", "CTRL", "FAULT", "ALERT", "INT", "STAT", "SENSE",
        "SNS", "MON", "REF", "VREF", "FB", "ADC", "DIV", "LED", "ON", "OFF", "OK", "SW", "SEL", "ID", "CC",
        "BUT", "BTN", "BUTTON", "KEY", "OVERRIDE",
    ]
    nonisolated(unsafe) static let voltagePattern = try! Regex(#"(^|[^A-Z0-9.])[+-]?P?[0-9]+([.,][0-9]+)?V[0-9]*($|[^A-Z0-9])"#)

    static func isPower(_ net: String) -> Bool {
        let upper = base(net).uppercased()
        let toks = tokens(net)
        if toks.contains(where: notPowerTokens.contains) { return false }
        if upper.hasPrefix("+") { return true }
        if upper.firstMatch(of: voltagePattern) != nil { return true }
        return toks.contains { t in powerTokens.contains(t) || t.hasPrefix("VCC") || t.hasPrefix("VDD") }
    }

    static func hasSwitchToken(_ net: String) -> Bool {
        tokens(net).contains { ["SW", "LX", "PHASE", "SWNODE"].contains($0) }
    }

    static func hasSenseToken(_ net: String) -> Bool {
        tokens(net).contains { t in ["SENSE", "SNS", "ISNS", "ISEN", "ISENSE", "IMON", "SHUNT", "CSA"].contains(t) }
    }

    static let senseStems = ["SNS", "SENSE", "ISNS", "ISEN", "SHUNT", "IMON", "KELVIN"]

    /// SNSP, G_SNSN, CS+, ISenA+_B, AISENP: a sense word, alone or inside a token.
    static func isSensePairName(_ name: String) -> Bool {
        tokens(name).contains { t in ["CS", "CSP", "CSN"].contains(t) || senseStems.contains { t.contains($0) } }
    }

    /// Stems whose +/- pins carry a differential link: D+/D-, TX+/TX-, CLK+/CLK-, CAN+.
    static func isLinkStem(_ stem: String) -> Bool {
        let s = stem.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return ["D", "DATA", "DP"].contains(s) || ["USB", "TX", "RX", "CLK", "CAN", "LVDS", "HDMI", "MIPI", "DIFF", "RS485", "RS422", "A", "B"]
            .contains { s == $0 || s.hasPrefix($0) && s.dropFirst($0.count).allSatisfy(\.isNumber) || s.hasSuffix("_" + $0) }
    }

    /// The part of a name before its polarity sign: "TX+" → TX, "ISENA-_B" → ISENA; nil without a sign.
    static func signStem(_ upper: String) -> String? {
        if upper.hasSuffix("+") || upper.hasSuffix("-") { return String(upper.dropLast()) }
        guard let i = upper.lastIndex(where: { $0 == "+" || $0 == "-" }), i != upper.startIndex else { return nil }
        return String(upper[..<i])
    }

    /// A net name the design tool made up (Net 27, N$12, Net-(U1-Pad3)): it says nothing about the net.
    static func isAutoName(_ net: String) -> Bool {
        let u = base(net).uppercased()
        return u.wholeMatch(of: autoNamePattern) != nil || u.hasPrefix("NET-(")
    }
    nonisolated(unsafe) static let autoNamePattern = try! Regex(#"(NET|N\$?)[ _-]?[0-9]+"#)

    static func hasClockToken(_ name: String) -> Bool {
        tokens(name).contains { t in
            t.hasPrefix("CLK") || t.hasSuffix("CLK") || t.hasPrefix("XTAL") || t.hasPrefix("OSC")
                || ["SCK", "XIN", "XOUT", "XI", "XO", "HSE", "LSE", "MCO"].contains(t)
        }
    }

    static let highSpeedPrefixes = ["USB", "ULPI", "ETH", "RGMII", "RMII", "MII", "MDI", "HDMI", "LVDS", "MIPI", "DDR", "SDIO",
                                    "SDMMC", "EMMC", "QSPI", "OSPI", "PCIE", "SATA"]

    /// Slow sideband and management lines of fast interfaces: HDMI_CEC, ETH_LED, RMII_MDIO, USB_VBUS.
    static let slowTokens: Set<String> = [
        "LED", "LEDG", "LEDY", "LEDA", "LEDB", "CEC", "HOTPLUG", "HPD", "SCL", "SDA", "DDC", "MDC", "MDIO", "INT", "IRQ", "RST", "RESET",
        "EN", "PWR", "DET", "CD", "WP", "ID", "VBUS", "OC", "FAULT", "FLT", "CC1", "CC2", "SBU1", "SBU2", "WAKE", "CLKREQ", "PERST",
    ]

    static func hasHighSpeedToken(_ name: String) -> Bool {
        let toks = tokens(name)
        if toks.contains(where: { slowTokens.contains($0) || ($0.hasPrefix("N") && slowTokens.contains(String($0.dropFirst()))) }) { return false }
        return toks.contains { t in highSpeedPrefixes.contains { t.hasPrefix($0) } || t == "CSI" || t == "DSI" }
    }

    static let digitalTokens: Set<String> = [
        "SCL", "SDA", "SCK", "SCLK", "MISO", "MOSI", "CS", "NCS", "TX", "RX", "TXD", "RXD", "UART", "SPI", "I2C", "EN", "CLK", "INT", "IRQ",
        "RST", "RESET", "PWM", "GPIO", "DRDY", "ALERT", "CTRL", "SDI", "SDO", "DOUT", "DIN",
    ]

    static func hasAnalogToken(_ net: String) -> Bool {
        let toks = tokens(net)
        if toks.contains(where: digitalTokens.contains) { return false }
        return toks.contains { t in
            ["AIN", "ADC", "VREF", "ANALOG", "AUDIO", "MIC", "NTC", "THERM"].contains { t.hasPrefix($0) } || t == "REF"
                || (t.count >= 3 && t.hasPrefix("AN") && t.dropFirst(2).allSatisfy(\.isNumber))
        }
    }

    // MARK: Pin names

    /// A pin's name and each of its alternate functions: "PA12/USB_DP" → PA12/USB_DP, PA12, USB_DP;
    /// "PH0-OSC_IN" → PH0-OSC_IN, PH0, OSC_IN. Upper case.
    static func pinAlternates(_ pin: String) -> [String] {
        let full = pin.uppercased().trimmingCharacters(in: .whitespaces)
        var names = [full]
        for part in full.split(separator: "/") {
            let piece = part.trimmingCharacters(in: .whitespaces)
            let inner = piece.dropFirst().dropLast()
            if inner.contains("-") {
                names += piece.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            } else if !piece.isEmpty {
                names.append(piece)
            }
        }
        return unique(names)
    }

    static func pinTokens(_ pin: String?) -> [String] {
        (pin ?? "").uppercased().split { !$0.isLetter && !$0.isNumber && $0 != "+" && $0 != "-" }.map(String.init)
    }

    static func isSwitchPin(_ pin: String?) -> Bool {
        pinTokens(pin).contains { ["SW", "SW1", "SW2", "LX", "LX1", "LX2", "PH", "PHASE", "SWA", "SWB"].contains($0) }
    }

    static func isOutputPin(_ pin: String?) -> Bool {
        pinTokens(pin).contains { ["VOUT", "OUT", "VO", "OUTPUT"].contains($0) }
    }

    static func isFeedbackPin(_ pin: String?) -> Bool {
        pinTokens(pin).contains { ["FB", "VFB", "ADJ", "FB+", "FB-"].contains($0) }
    }

    static let sensePins: Set<String> = [
        "CSP", "CSN", "CS+", "CS-", "SENSE", "SENSE+", "SENSE-", "SNS", "SNSP", "SNSN", "ISNS", "ISENSE", "ISEN", "IS+", "IS-",
        "SRP", "SRN", "RS+", "RS-", "RSP", "RSN", "IN+", "IN-", "INP", "INN", "VIN+", "VIN-", "ISENP", "ISENN", "CSA",
    ]

    static func isSensePin(_ pin: String?) -> Bool {
        guard let pin else { return false }
        return sensePins.contains(pin.uppercased()) || pinTokens(pin).contains(where: sensePins.contains)
    }

    static func isMotorOutputPin(_ pin: String?) -> Bool {
        pinTokens(pin).contains { t in ["OUT", "AOUT", "BOUT", "MOUT"].contains { t.hasPrefix($0) } }
    }

    static func isGatePin(_ pin: String?) -> Bool {
        pinTokens(pin).contains { $0 == "G" || $0 == "GATE" }
    }

    /// A small part (at most 8 pads) with pins named IN and OUT, and GND or ADJ, and no switch pin. Whole pin names
    /// only: an MCU's PH0-OSC_IN is not a regulator input.
    static func isLinearRegulator(_ pads: [Pad]) -> Bool {
        guard pads.count <= 8, !pads.contains(where: { isSwitchPin($0.pin) }) else { return false }
        let names = Set(pads.compactMap { $0.pin?.uppercased() }.flatMap { $0.split(separator: "/").map(String.init) })
        return !names.isDisjoint(with: ["VIN", "IN", "VI", "INPUT"]) && !names.isDisjoint(with: ["VOUT", "OUT", "VO", "OUTPUT"])
            && !names.isDisjoint(with: ["GND", "ADJ", "VSS"])
    }

    /// A part of three pads with no class that is an IC rather than a potentiometer, header or discrete: pins of a
    /// linear regulator, every pin typed as an active one, or a semiconductor package. Any one will do, since a board
    /// file may give no pin names or types.
    static func isSmallIC(_ c: Component, _ pads: [Pad]) -> Bool {
        let words = [c.refdes, c.value ?? "", c.mpn ?? "", c.footprint].joined(separator: " ").uppercased()
        let discrete = PartTable.discretePrefixes + PartTable.protectionPrefixes
        if hasPrefix(c.mpn, discrete) || hasPrefix(c.value, discrete) || discreteWords.contains(where: words.contains) { return false }
        let pins = Set(pads.compactMap { $0.pin?.uppercased() })
        if pins.count >= 2, discretePins.contains(where: pins.isSubset) { return false }
        if isLinearRegulator(pads) { return true }
        let types = pads.map(\.pinType)
        if types.contains(where: { $0 == .powerIn || $0 == .powerOut }), types.allSatisfy({ $0 != nil && $0 != .passive && $0 != .noConnect }) {
            return true
        }
        return c.footprint.uppercased().contains(smallPackage)
    }

    static let discreteWords = ["FET", "NPN", "PNP", "TRANSISTOR", "DIODE", "SCHOTTKY", "ZENER", "TVS"]
    /// Pin names of transistors and diode pairs.
    static let discretePins: [Set<String>] = [["G", "D", "S"], ["B", "C", "E"], ["A", "K", "A1", "A2", "K1", "K2", "COM"]]
    /// Packages three-lead semiconductors come in: SOT23, SOT-89, SC-70, TO-92, TO-252, DPAK.
    nonisolated(unsafe) static let smallPackage = try! Regex(#"(^|[^A-Z0-9])((SOT|SC|TO)[-_ ]?[0-9]{2,3}($|[^0-9])|D2?PAK)"#)

    static let powerPackages = ["DPAK", "D2PAK", "TO-220", "TO220", "TO-263", "TO263", "TO-252", "TO252", "SO-8", "SO8", "SOIC-8",
                                "SOIC8", "POWERPAK", "LFPAK", "SON", "DFN", "TDSON", "PQFN", "TOLL", "SOT-223", "SOT223", "PDFN"]

    static func isPowerPackage(_ footprint: String) -> Bool {
        let f = footprint.uppercased()
        return powerPackages.contains { f.contains($0) }
    }

    // MARK: Differential pairs

    static let pairSuffixes: [(String, String)] = [("+", "-"), ("_P", "_N"), ("_DP", "_DM"), ("DP", "DM"), ("P", "N")]
    static let canSuffixes: [(String, String)] = [("_H", "_L"), ("H", "L")]
    /// Pin bases that pair by name but are not differential pairs to route: amplifier inputs, supplies, sense inputs.
    static let notPairBases: Set<String> = ["IN", "V", "VIN", "VS", "BAT", "VBAT", "REF", "VREF", "FB", "OUT", "VOUT", "SUPPLY", "VCC",
                                            "VDD", "RS", "SR"]
    /// Amplifier and comparator inputs: INA-, IN1+, 2IN-.
    nonisolated(unsafe) static let amplifierInput = try! Regex(#"[0-9]?[A-D]?IN[A-D0-9]?"#)

    /// The name in `among` (upper-cased key → original) that pairs with `upper`, if any.
    static func pairPartner(_ upper: String, among: [String: String], pins: Bool = false) -> String? {
        // A polarity sign inside the name: ISENA+_B and ISENA-_B.
        let plus = upper.filter { $0 == "+" }.count, minus = upper.filter { $0 == "-" }.count
        if plus + minus == 1, !upper.hasSuffix("+"), !upper.hasSuffix("-"), !upper.hasPrefix("+"), !upper.hasPrefix("-") {
            let swapped = plus == 1 ? upper.replacingOccurrences(of: "+", with: "-") : upper.replacingOccurrences(of: "-", with: "+")
            if let other = among[swapped] { return other }
        }
        let suffixes = pairSuffixes + (upper.contains("CAN") ? canSuffixes : [])
        for (a, b) in suffixes {
            for (mine, theirs) in [(a, b), (b, a)] where upper.hasSuffix(mine) {
                let stem = String(upper.dropLast(mine.count))
                guard stem.count >= (mine.count == 1 && mine != "+" && mine != "-" ? 2 : 1) else { continue }
                let bare = stem.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
                if pins, notPairBases.contains(bare) || bare.wholeMatch(of: amplifierInput) != nil { continue }
                if let other = among[stem + theirs] { return other }
            }
        }
        return nil
    }

    // MARK: Values

    /// Parses engineering notation: 10k, 4k7, 0R1, R010, 10mR, 100nF, 4u7, 2A, 500mA, 1.5 A. `units` lists the suffixes
    /// allowed after the number (lower case); the first word of the text is read.
    static func quantity(_ text: String?, units: Set<String>) -> Double? {
        guard let word = text?.split(whereSeparator: { $0 == " " || $0 == "/" }).first else { return nil }
        let chars = Array(word)
        var i = 0
        var whole = ""
        while i < chars.count, chars[i].isNumber || chars[i] == "." { whole.append(chars[i]); i += 1 }
        var multiplier = 1.0, marker = false
        if i < chars.count {
            switch chars[i] {
            case "p": multiplier = 1e-12; marker = true
            case "n": multiplier = 1e-9; marker = true
            case "u", "µ", "μ": multiplier = 1e-6; marker = true
            case "m": multiplier = 1e-3; marker = true
            case "k", "K": multiplier = 1e3; marker = true
            case "M": multiplier = 1e6; marker = true
            case "G": multiplier = 1e9; marker = true
            case "R", "r": marker = true
            default: break
            }
        }
        if marker { i += 1 }
        var fraction = ""
        if marker { while i < chars.count, chars[i].isNumber { fraction.append(chars[i]); i += 1 } }
        let rest = String(chars[i...]).lowercased()
        guard units.contains(rest) else { return nil }
        if whole.isEmpty && fraction.isEmpty { return nil }
        let number = fraction.isEmpty ? Double(whole.isEmpty ? "0" : whole) : Double((whole.isEmpty ? "0" : whole) + "." + fraction)
        return number.map { $0 * multiplier }
    }

    static func resistance(_ c: Component) -> Double? {
        c.values["resistance"] ?? quantity(c.value, units: ["", "r", "ohm", "ohms", "ω", "Ω"])
    }

    static func capacitance(_ c: Component) -> Double? {
        c.values["capacitance"] ?? quantity(c.value, units: ["", "f"])
    }

    static func parseAmperes(_ text: String?) -> Double? { quantity(text, units: ["a"]) }

    // MARK: Heat sensitivity

    static func heatSensitivity(_ c: Component, kind: ComponentKind?, role: PartRole?) -> (Double, String)? {
        let words = [c.footprint, c.value ?? "", c.mpn ?? ""].joined(separator: " ").uppercased()
        if role == .crystal { return (0.8, "crystal or oscillator") }
        if kind == .polarizedCapacitor {
            return ["ELEC", "ALU", "ELECTROLYTIC"].contains(where: words.contains) ? (0.8, "electrolytic capacitor")
                : (0.5, "polarized capacitor, possibly electrolytic")
        }
        if hasPrefix(c.mpn, PartTable.referencePrefixes) { return (0.8, "voltage reference \(c.mpn!)") }
        if hasPrefix(c.mpn, PartTable.temperatureSensorPrefixes) {
            return (0.3, "temperature sensor \(c.mpn!), often placed to measure a hot part")
        }
        if kind == .resistor, ["RT", "TH", "NTC"].contains(String(c.refdes.uppercased().prefix { $0.isLetter }))
            || words.contains("NTC") || words.contains("PTC") {
            return (0.8, "thermistor")
        }
        return nil
    }

    // MARK: Formatting

    static func list(_ pads: [Pad]) -> String {
        let names = pads.map(\.name)
        return names.count <= 3 ? names.joined(separator: ", ") : names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) more"
    }

    static func amperes(_ a: Double) -> String { a < 1 ? "\(trim(a * 1000)) mA" : "\(trim(a)) A" }
    static func ohms(_ r: Double) -> String { r < 1 ? "\(trim(r * 1000)) mΩ" : "\(trim(r)) Ω" }
    static func farads(_ f: Double) -> String {
        f >= 1e-6 ? "\(trim(f * 1e6)) µF" : f >= 1e-9 ? "\(trim(f * 1e9)) nF" : "\(trim(f * 1e12)) pF"
    }
    static func millimetres(_ nm: Double) -> String { "\(trim(nm / 1e6, decimals: 1)) mm" }

    static func trim(_ x: Double, decimals: Int = 3) -> String {
        let scale = pow(10.0, Double(decimals))
        let rounded = (x * scale).rounded() / scale
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    static func distance(_ a: Point, _ b: Point) -> Double {
        let dx = Double(a.x - b.x), dy = Double(a.y - b.y)
        return (dx * dx + dy * dy).squareRoot()
    }

    static func unique(_ list: [String]) -> [String] {
        var seen: Set<String> = []
        return list.filter { seen.insert($0).inserted }
    }

    static func fingerprint(_ text: String) -> String { String(SHA256.hex(text).prefix(12)) }
}

/// Pin and part tests the scoring rules share with inference.
public enum PartFacts {
    /// The part's class as the design gives it, or from its reference prefix (R, C, L, Q, U…).
    public static func kind(of c: Component) -> ComponentKind? { Names.kind(of: c) }
    /// VOUT, OUT, VO: a regulator's output.
    public static func isOutputPin(_ pin: String?) -> Bool { Names.isOutputPin(pin) }
    /// SW, LX, PH: a switching regulator's switch pin.
    public static func isSwitchPin(_ pin: String?) -> Bool { Names.isSwitchPin(pin) }
    /// PVIN, VIN, IN: a regulator's power input.
    public static func isInputPin(_ pin: String?) -> Bool {
        Names.pinTokens(pin).contains { ["VIN", "PVIN", "IN", "VI", "PVIN1", "PVIN2", "VIN1", "VIN2", "PVINA", "PVINB", "INPUT"].contains($0) }
    }
    /// PVIN: the power stage's own input, where a part has a separate one.
    public static func isPowerStageInputPin(_ pin: String?) -> Bool { Names.pinTokens(pin).contains { $0.hasPrefix("PVIN") } }
    /// TG, BG, HO, LO, DH, DL: a controller's gate drive, so its switches are separate parts.
    public static func isGateDrivePin(_ pin: String?) -> Bool {
        Names.pinTokens(pin).contains { ["TG", "BG", "HG", "LG", "HO", "LO", "DH", "DL", "GH", "GL", "UG", "HDRV", "LDRV", "HGATE", "LGATE",
                                         "TG1", "BG1", "TG2", "BG2", "HO1", "LO1", "HO2", "LO2", "GATE"].contains($0) }
    }
}
