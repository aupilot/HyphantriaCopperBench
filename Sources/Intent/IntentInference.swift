import BoardModel
import CopperHash
import Foundation

/// Rule inference of design intent: what each net and part is for, from names, pin names and types,
/// part classes and values, and what the design itself declares. Deterministic; no network or AI.
/// It never looks at copper: every routing of one netlist gets the same intent, so routings compare fairly.
public enum IntentInference {
    /// Changes whenever a rule changes, so stored rule entries from older rules are not taken for hand edits.
    public static let version = "5"
    /// A capacitor further than this from every IC pin on its rail decouples no pin, nm.
    static let decouplingReach = 25_000_000.0
    /// Capacitors of 10 µF and more on a rail are bulk capacitors; the margin keeps "10u" and "10uF" alike, whatever rounding gives.
    static let bulkFrom = 9.5e-6
    /// A connector with this many pins on one rail spreads its current: the rail carries 0.5 A or more.
    static let parallelPins = 4

    /// Roles claim a net in this order; a role declared by the design wins over every inferred one.
    public static let precedence: [NetRole] = [
        .ground, .switchingNode, .powerRail, .diffPair, .currentSense, .highCurrent, .clock, .highSpeed, .sensitiveAnalog,
    ]

    public static func infer(_ board: Board) -> DesignIntent {
        var rules = Rules(board)
        return rules.run()
    }
}

private struct Candidate {
    var role: NetRole
    var confidence: Double
    var evidence: [String]
    var declared = false
    var partner: String?
}

private struct CurrentEvidence {
    var current: CurrentClass
    var text: String
    var isDefault = false
}

private struct Rules {
    let board: Board
    let components: [String: Component]
    let padsByNet: [String: [Pad]]
    let padsByPart: [String: [Pad]]
    let nets: [String]
    let declared: [String: NetDeclaration]
    var kinds: [String: ComponentKind] = [:]
    /// Why a part without a class got one from its pins, for the evidence.
    var kindEvidence: [String: String] = [:]
    var parts: [String: PartIntent] = [:]
    var candidates: [String: [Candidate]] = [:]
    var currents: [String: CurrentEvidence] = [:]
    var roles: [String: NetRole] = [:]
    /// Regulator and motor-driver ratings in amperes, with where they came from.
    var ratings: [String: (amperes: Double, text: String)] = [:]

    /// Ratings outside this range are data errors (a "750mA" stored as 750 MA), not design facts.
    static let plausibleRating = 0.001...200.0

    init(_ board: Board) {
        self.board = board
        components = Dictionary(board.components.map { ($0.refdes, $0) }, uniquingKeysWith: { a, _ in a })
        var byNet: [String: [Pad]] = [:], byPart: [String: [Pad]] = [:]
        for pad in board.pads where pad.kind != .mechanical {
            byPart[pad.component, default: []].append(pad)
            if let net = pad.net { byNet[net, default: []].append(pad) }
        }
        padsByNet = byNet.mapValues { $0.sorted { NaturalOrder.less($0.name, $1.name) } }
        padsByPart = byPart.mapValues { $0.sorted { NaturalOrder.less($0.name, $1.name) } }
        nets = byNet.keys.sorted(by: NaturalOrder.less)
        declared = Dictionary(board.nets.compactMap { n in n.declared.map { (n.name, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    mutating func run() -> DesignIntent {
        for c in board.components {
            kinds[c.refdes] = Names.kind(of: c)
            if kinds[c.refdes] == nil, let pins = Names.oscillatorPins(padsByPart[c.refdes] ?? []) {
                kinds[c.refdes] = .oscillator
                kindEvidence[c.refdes] = "pins \(pins)"
            }
            if kinds[c.refdes] == nil || kinds[c.refdes] == .other, let clue = Names.connectorClue(c, padsByPart[c.refdes] ?? []) {
                kinds[c.refdes] = .connector
                kindEvidence[c.refdes] = clue
            }
        }
        independentPartRoles()
        for net in nets { netCandidates(net) }
        differentialPairs()
        currentClasses()
        chooseRoles()
        dependentPartRoles()
        powerPaths()
        return assemble()
    }

    // MARK: Parts that need no net roles

    mutating func independentPartRoles() {
        for c in board.components {
            let ref = c.refdes, kind = kinds[ref]
            var intent = PartIntent(fingerprint: "")
            if let entry = PartTable.lookup(c.mpn) ?? PartTable.lookup(c.value) {
                intent.role = entry.role; intent.confidence = 0.9
                intent.evidence.append("part table: \(entry.prefix) rated \(Names.amperes(entry.current))")
                ratings[ref] = (entry.current, "\(ref) \(entry.prefix) rated \(Names.amperes(entry.current))")
            } else if kind == .fuse {
                intent.role = .fuse; intent.confidence = c.kind == .fuse ? 0.95 : 0.8
                intent.evidence.append(c.kind == .fuse ? "part class fuse" : "reference prefix F")
            } else if kind == .crystal || kind == .resonator || kind == .oscillator {
                intent.role = .crystal; intent.confidence = c.kind != nil ? 0.95 : 0.85
                intent.evidence.append(c.kind != nil ? "part class \(kind!.rawValue)" : (kindEvidence[ref] ?? "reference prefix"))
            } else if kind == .connector {
                intent.role = .connector; intent.confidence = c.kind == .connector ? 0.95 : 0.8
                intent.evidence.append(c.kind == .connector ? "part class connector" : (kindEvidence[ref] ?? "reference prefix"))
            } else if kind == .resistor, let ohms = Names.resistance(c), ohms > 0, ohms <= 0.1 {
                intent.role = .currentSenseResistor; intent.confidence = ohms <= 0.02 ? 0.9 : 0.8
                intent.evidence.append("resistor of \(Names.ohms(ohms))")
                let amperes = 0.1 / ohms
                ratings[ref] = (amperes, "shunt \(ref) of \(Names.ohms(ohms)): about \(Names.amperes(amperes)) at 100 mV")
            } else if Names.hasPrefix(c.mpn ?? c.value, PartTable.motorDriverPrefixes) {
                intent.role = .motorDriver; intent.confidence = 0.8
                intent.evidence.append("part number \(c.mpn ?? c.value ?? "")")
            } else if kind == .ic || kind == nil || kind == .other {
                let pads = padsByPart[ref] ?? []
                let switchPads = pads.filter { Names.isSwitchPin($0.pin) || $0.pinType == .switching }
                let withInductor = switchPads.first { pad in
                    (padsByNet[pad.net ?? ""] ?? []).contains { kinds[$0.component] == .inductor }
                }
                if let pad = withInductor {
                    intent.role = .switchingRegulator; intent.confidence = 0.9
                    intent.evidence.append("switch pin \(pad.name) (\(pad.pin ?? "")) drives an inductor")
                } else if let pad = switchPads.first {
                    intent.role = .switchingRegulator; intent.confidence = 0.6
                    intent.evidence.append("switch pin \(pad.name) (\(pad.pin ?? "")), no inductor on its net")
                } else if Names.isLinearRegulator(pads) {
                    intent.role = .linearRegulator; intent.confidence = 0.7
                    intent.evidence.append("pins IN, OUT and GND or ADJ on a small part")
                } else if Names.mentionsLDO(c) {
                    intent.role = .linearRegulator; intent.confidence = 0.6
                    intent.evidence.append("value or part number names an LDO")
                }
            }
            if let role = intent.role, [.switchingRegulator, .linearRegulator, .motorDriver].contains(role), ratings[ref] == nil,
               let rated = c.values["current_rating"], Self.plausibleRating.contains(rated) {
                ratings[ref] = (rated, "\(ref) rated \(Names.amperes(rated))")
            }
            if intent.role == .fuse, let rated = c.values["current_rating"] ?? Names.parseAmperes(c.value) {
                if Self.plausibleRating.contains(rated) {
                    ratings[ref] = (rated, "fuse \(ref) rated \(Names.amperes(rated))")
                } else {
                    intent.evidence.append("rating \(Names.amperes(rated)) ignored as implausible")
                }
            }
            parts[ref] = intent
        }
    }

    // MARK: Net candidates

    mutating func add(_ net: String, _ role: NetRole, _ confidence: Double, _ evidence: [String], declared: Bool = false,
                      partner: String? = nil) {
        candidates[net, default: []].append(.init(role: role, confidence: confidence, evidence: evidence, declared: declared, partner: partner))
    }

    mutating func netCandidates(_ net: String) {
        let pads = padsByNet[net] ?? []
        if let d = declared[net] {
            let mapping: [(String, NetRole)] = [
                ("ground", .ground), ("power", .powerRail), ("switching", .switchingNode), ("differential", .diffPair),
                ("high_current", .highCurrent), ("high_speed", .highSpeed), ("analog", .sensitiveAnalog), ("sensitive", .sensitiveAnalog),
            ]
            for (trait, role) in mapping where d.traits.contains(trait) && role != .diffPair {
                add(net, role, 1, ["declared trait \(trait)"], declared: true)
            }
        }

        // Ground. One part's ground pin is weak evidence: an ESD diode's GND pin sits on whatever net it protects
        // against. Ground pins count from two parts, or from one IC that is not a protection part.
        let groundName = Names.isGround(net)
        let groundPinsAll = pads.filter { $0.pinType == .ground }
        let groundParts = Set(groundPinsAll.map(\.component))
        let groundPins = groundParts.count >= 2 || groundParts.contains(where: { part in
            kinds[part] == .ic && (padsByPart[part]?.count ?? 0) >= 5 && !Names.hasPrefix(components[part]?.mpn, PartTable.protectionPrefixes)
        }) ? groundPinsAll : []
        if groundName || !groundPins.isEmpty {
            var evidence: [String] = []
            if groundName { evidence.append("name") }
            if !groundPins.isEmpty { evidence.append("ground pins \(Names.list(groundPins))") }
            add(net, .ground, groundName && !groundPins.isEmpty ? 0.95 : groundName ? 0.85 : 0.7, evidence)
        }

        // Power rail. A net with one pad (KiCad's unconnected-(…)) carries nothing, whatever its name.
        if !groundName, pads.count >= 2 {
            let powerName = Names.isPower(net)
            let supplyPins = pads.filter { $0.pinType == .powerIn }
            let outputPins = pads.filter { pad in
                pad.pinType == .powerOut || (Names.isOutputPin(pad.pin) && [.switchingRegulator, .linearRegulator].contains(parts[pad.component]?.role))
            }
            var evidence: [String] = []
            if powerName { evidence.append("name") }
            if !outputPins.isEmpty { evidence.append("regulator or supply output \(Names.list(outputPins))") }
            if !supplyPins.isEmpty { evidence.append("supply pins \(Names.list(supplyPins))") }
            let others = (outputPins.isEmpty ? 0 : 1) + (supplyPins.isEmpty ? 0 : 1)
            let confidence: Double = powerName ? (others > 0 ? 0.95 : 0.8)
                : others >= 2 ? 0.85 : !outputPins.isEmpty ? 0.8 : !supplyPins.isEmpty ? 0.6 : 0
            if confidence > 0 { add(net, .powerRail, confidence, evidence) }
        }

        // Switching node: a regulator's switch pin and an inductor.
        let switchPads = pads.filter { (Names.isSwitchPin($0.pin) || $0.pinType == .switching) && parts[$0.component]?.role == .switchingRegulator }
        let inductors = pads.filter { kinds[$0.component] == .inductor }
        if !switchPads.isEmpty {
            add(net, .switchingNode, inductors.isEmpty ? 0.6 : 0.9,
                ["switch pin \(Names.list(switchPads))"] + (inductors.isEmpty ? [] : ["inductor \(Names.list(inductors))"]))
        } else if Names.hasSwitchToken(net), !inductors.isEmpty {
            add(net, .switchingNode, 0.7, ["name", "inductor \(Names.list(inductors))"])
        }

        // Current sense: a sense amplifier's input fed only through resistors and capacitors.
        let sensePads = pads.filter { Names.isSensePin($0.pin) && kinds[$0.component] != .resistor && kinds[$0.component] != .capacitor }
        let resistors = pads.filter { kinds[$0.component] == .resistor }
        let rest = pads.filter { p in !sensePads.contains { $0.name == p.name } && ![.resistor, .capacitor].contains(kinds[p.component]) }
        if !sensePads.isEmpty, !resistors.isEmpty, rest.isEmpty {
            add(net, .currentSense, 0.8, ["sense pins \(Names.list(sensePads))", "through \(Names.list(resistors))"])
        } else if Names.hasSenseToken(net), !resistors.isEmpty, rest.isEmpty {
            add(net, .currentSense, 0.6, ["name", "through \(Names.list(resistors))"])
        }

        // Clock
        let crystalPads = pads.filter { parts[$0.component]?.role == .crystal }
        let icPads = pads.filter { kinds[$0.component] == .ic || kinds[$0.component] == nil }
        if !crystalPads.isEmpty, !icPads.isEmpty {
            add(net, .clock, 0.9, ["crystal \(Names.list(crystalPads)) to \(Names.list(icPads))"])
        } else if Names.hasClockToken(net) {
            add(net, .clock, 0.75, ["name"])
        } else if Names.isAutoName(net), let pad = icPads.first(where: { Names.hasClockToken($0.pin ?? "") }) {
            add(net, .clock, 0.7, ["clock pin \(pad.name) (\(pad.pin!))"])
        }

        // Other high-speed
        if Names.hasHighSpeedToken(net) {
            add(net, .highSpeed, 0.7, ["name"])
        } else if Names.isAutoName(net), let pad = icPads.first(where: { Names.hasHighSpeedToken($0.pin ?? "") }) {
            add(net, .highSpeed, 0.6, ["pin \(pad.name) (\(pad.pin!))"])
        }

        // Sensitive analog
        let analogPins = pads.filter { $0.pinType == .analogIn }
        let feedbackPins = pads.filter {
            Names.isFeedbackPin($0.pin) && [.switchingRegulator, .linearRegulator].contains(parts[$0.component]?.role)
        }
        if !feedbackPins.isEmpty {
            add(net, .sensitiveAnalog, 0.8, ["regulator feedback \(Names.list(feedbackPins))"])
        } else if !analogPins.isEmpty {
            add(net, .sensitiveAnalog, 0.75, ["analog input pins \(Names.list(analogPins))"])
        } else if Names.hasAnalogToken(net) {
            add(net, .sensitiveAnalog, 0.6, ["name"])
        }
    }

    /// Pairs from three clues: the design's own pairing; net names ending in +/-, _P/_N, DP/DM and the like;
    /// and pins of one part whose names pair the same way. Both name and pin clues → 0.9, one → 0.6.
    mutating func differentialPairs() {
        var pairs: [Set<String>: (declared: Bool, name: Bool, pin: [String], sensePins: Bool)] = [:]
        for (net, d) in declared {
            guard let other = d.pairedWith, padsByNet[other] != nil, padsByNet[net] != nil else { continue }
            pairs[[net, other], default: (false, false, [], false)].declared = true
        }
        // Supplies and returns are never signal pairs.
        // Nor are nets with one pad, which carry nothing (KiCad's unconnected-(…)).
        let excluded = Set(nets.filter { n in
            (padsByNet[n]?.count ?? 0) < 2 || candidates[n]?.contains { [.ground, .powerRail, .highCurrent].contains($0.role) } == true
        })
        let byUpper = Dictionary(nets.filter { !excluded.contains($0) }.map { (Names.base($0).uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        for (upper, net) in byUpper {
            guard let other = Names.pairPartner(upper, among: byUpper) else { continue }
            // PACK+/PACK-, BAT+/BAT-: terminals, not a pair. A +/- name pairs only for a link (D+, TX+) or sensing.
            if let stem = Names.signStem(upper), !Names.isSensePairName(upper), !Names.isLinkStem(stem) { continue }
            pairs[[net, other], default: (false, false, [], false)].name = true
        }
        for (part, pads) in padsByPart where [.ic, .connector, nil, .other].contains(kinds[part]) {
            let named = pads.filter { $0.pin != nil && $0.net != nil && !excluded.contains($0.net!) }
            var byPin: [String: Pad] = [:]
            for pad in named { for name in Names.pinAlternates(pad.pin!) where byPin[name] == nil { byPin[name] = pad } }
            let pinNames = Dictionary(uniqueKeysWithValues: byPin.keys.map { ($0, $0) })
            for (pin, pad) in byPin {
                guard let otherPin = Names.pairPartner(pin, among: pinNames, pins: true),
                      let otherPad = byPin[otherPin], otherPad.net != pad.net,
                      NaturalOrder.less(pad.name, otherPad.name) else { continue }
                let sense = Names.isSensePairName(pin) && Names.isSensePairName(otherPin)
                // +/- pins on an IC are usually amplifier or comparator inputs; they pair only for sensing or a known link.
                if kinds[part] != .connector, pin.hasSuffix("+") || pin.hasSuffix("-"), !sense, !Names.isLinkStem(String(pin.dropLast())) {
                    continue
                }
                pairs[[pad.net!, otherPad.net!], default: (false, false, [], false)].pin.append("\(pad.name)/\(otherPad.name)")
                if sense { pairs[[pad.net!, otherPad.net!]]!.sensePins = true }
            }
        }
        // A net that pairs with several others is a shared reference or bias, not one half of a pair.
        var partners: [String: Int] = [:]
        for (key, clue) in pairs where !clue.declared { for net in key { partners[net, default: 0] += 1 } }
        pairs = pairs.filter { key, clue in clue.declared || key.allSatisfy { partners[$0, default: 0] <= 1 } }
        for (key, clue) in pairs {
            let both = key.sorted(by: NaturalOrder.less)
            guard both.count == 2 else { continue }
            var evidence: [String] = []
            if clue.declared { evidence.append("declared pair") }
            if clue.name { evidence.append("names \(both[0])/\(both[1])") }
            let pins = Array(Set(clue.pin)).sorted(by: NaturalOrder.less)
            if !pins.isEmpty { evidence.append("pins \(pins.prefix(2).joined(separator: ", "))") }
            let confidence = clue.declared ? 1 : clue.name && !pins.isEmpty ? 0.9 : 0.6
            // A pair named for sensing (SNSP/SNSN, CS+/CS-) is a Kelvin connection, not a signal pair.
            let role: NetRole = !clue.declared && (clue.sensePins || both.allSatisfy(Names.isSensePairName)) ? .currentSense : .diffPair
            let pairConfidence = role == .currentSense ? max(confidence, 0.75) : confidence
            add(both[0], role, pairConfidence, evidence, declared: clue.declared, partner: both[1])
            add(both[1], role, pairConfidence, evidence, declared: clue.declared, partner: both[0])
        }
    }

    // MARK: Current

    mutating func raise(_ net: String?, _ current: CurrentClass, _ text: String) {
        guard let net else { return }
        if let old = currents[net], old.current >= current { return }
        currents[net] = .init(current: current, text: text)
    }

    mutating func currentClasses() {
        for (net, d) in declared {
            if let amperes = d.current { raise(net, CurrentClass(amperes: amperes), "declared \(Names.amperes(amperes))") }
            else if d.traits.contains("high_current") { raise(net, .from0_5To2A, "declared trait high_current") }
        }
        for c in board.components {
            guard let rating = ratings[c.refdes], let role = parts[c.refdes]?.role else { continue }
            let pads = padsByPart[c.refdes] ?? []
            let current = CurrentClass(amperes: rating.amperes)
            switch role {
            case .fuse, .currentSenseResistor:
                for pad in pads { raise(pad.net, current, rating.text) }
            case .switchingRegulator, .linearRegulator:
                for pad in pads where Names.isOutputPin(pad.pin) || pad.pinType == .powerOut || Names.isSwitchPin(pad.pin) {
                    raise(pad.net, current, rating.text)
                }
            case .motorDriver:
                for pad in pads where Names.isMotorOutputPin(pad.pin) { raise(pad.net, current, rating.text) }
            default: break
            }
            parts[c.refdes]?.current = current
        }
        railCurrents()
    }

    /// Rails no rating speaks for: the output of a switcher, a connector feeding many pins, USB VBUS; then each
    /// regulator's input carries what its output does. Without one of these a rail stays under 0.5 A.
    mutating func railCurrents() {
        let rails = Set(nets.filter { n in candidates[n]?.contains { $0.role == .powerRail } == true })
        var switcherOutputs: [String: [String]] = [:]
        // A switcher's output: the far side of the inductor on its switch pin.
        for c in board.components where parts[c.refdes]?.role == .switchingRegulator {
            let rated = ratings[c.refdes]?.text
            for sw in (padsByPart[c.refdes] ?? []) where Names.isSwitchPin(sw.pin) || sw.pinType == .switching {
                for l in (padsByNet[sw.net ?? ""] ?? []) where kinds[l.component] == .inductor {
                    for out in (padsByPart[l.component] ?? []) where out.net != sw.net {
                        guard let net = out.net, rails.contains(net) else { continue }
                        switcherOutputs[c.refdes, default: []].append(net)
                        // A rating is the part's ceiling, not the rail's draw: an output found this way is taken as 0.5-2A.
                        raise(net, .from0_5To2A, "output of switching regulator \(c.refdes) through \(l.component), "
                            + (rated.map { "assumed 0.5-2A (\($0) is a ceiling)" } ?? "default for a switcher"))
                    }
                }
            }
        }
        for net in rails.sorted(by: NaturalOrder.less) {
            let pads = padsByNet[net] ?? []
            let byConnector = Dictionary(grouping: pads.filter { parts[$0.component]?.role == .connector }, by: \.component)
            if let (ref, list) = byConnector.filter({ $0.value.count >= IntentInference.parallelPins })
                .min(by: { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : NaturalOrder.less($0.key, $1.key) }) {
                raise(net, .from0_5To2A, "\(list.count) pins of connector \(ref) in parallel")
            }
            if Names.tokens(net).contains("VBUS"), let pad = pads.first(where: { parts[$0.component]?.role == .connector }) {
                raise(net, .from0_5To2A, "USB VBUS at connector \(pad.name)")
            }
        }
        // Upstream: a regulator's input carries what its output does (a switcher's, one class less).
        for _ in 0..<3 {
            for c in board.components where [.linearRegulator, .switchingRegulator].contains(parts[c.refdes]?.role) {
                let pads = padsByPart[c.refdes] ?? []
                let outputs = pads.filter { Names.isOutputPin($0.pin) || $0.pinType == .powerOut }.compactMap(\.net)
                    + (switcherOutputs[c.refdes] ?? [])
                guard let out = outputs.filter({ rails.contains($0) }).compactMap({ n in currents[n].map { (n, $0.current) } })
                    .max(by: { $0.1 < $1.1 }) else { continue }
                var carried = out.1
                if parts[c.refdes]?.role == .switchingRegulator, let i = CurrentClass.allCases.firstIndex(of: carried) {
                    carried = CurrentClass.allCases[max(CurrentClass.allCases.firstIndex(of: .under0_5A)!, i - 1)]
                }
                for pad in pads where PartFacts.isInputPin(pad.pin) || pad.pinType == .powerIn {
                    guard let net = pad.net, net != out.0, rails.contains(net), !(Names.isGround(net)) else { continue }
                    raise(net, carried, "feeds \(c.refdes), whose output \(Names.base(out.0)) carries \(out.1.rawValue)")
                }
            }
        }
    }

    // MARK: Roles

    mutating func chooseRoles() {
        for net in nets {
            var list = candidates[net] ?? []
            if let current = currents[net], current.current >= .from0_5To2A {
                list.append(.init(role: .highCurrent, confidence: 0.7, evidence: ["current \(current.current.rawValue): \(current.text)"]))
            }
            if list.contains(where: \.declared) { list = list.filter(\.declared) }
            let role = IntentInference.precedence.first { r in list.contains { $0.role == r } } ?? .signal
            roles[net] = role
        }
    }

    // MARK: Parts that need net roles

    /// Whether a capacitor on one of the part's rails can serve it: its class is IC, or it has no class, joins three
    /// nets or more and is either a part of four pads or more, or a smaller one on ground that its pins or package show
    /// to be an IC (a three-pin regulator or supervisor). Without the last, a capacitor beside REG1 would go to a
    /// far-off U1. Jumpers, and parts whose pins are all passive and unnamed (resistor networks, buttons), are not ICs.
    func isIC(_ ref: String) -> Bool {
        let kind = kinds[ref], pads = padsByPart[ref] ?? []
        if kind == .ic { return true }
        guard kind == nil || kind == .other, let c = components[ref] else { return false }
        let nets = Set(pads.compactMap(\.net))
        guard nets.count >= 3, !Names.isJumper(c), !Names.hasOnlyPlainPins(pads) else { return false }
        return pads.count >= 4 || (nets.contains { roles[$0] == .ground } && Names.isSmallIC(c, pads))
    }

    mutating func dependentPartRoles() {
        for c in board.components {
            let ref = c.refdes, kind = kinds[ref], pads = padsByPart[ref] ?? []
            var intent = parts[ref]!
            let nets = Set(pads.compactMap(\.net))
            if intent.role == nil, kind == .mosfet || (kind == .transistor && pads.contains { Names.isGatePin($0.pin) }) {
                var evidence: [String] = []
                if let id = c.values["drain_current"], id >= 2 { evidence.append("drain current \(Names.amperes(id))") }
                if Names.isPowerPackage(c.footprint) { evidence.append("package \(c.footprint)") }
                let powered = pads.filter { !Names.isGatePin($0.pin) && [.powerRail, .highCurrent].contains(roles[$0.net ?? ""]) }
                if !powered.isEmpty { evidence.append("on supply nets \(Names.list(powered))") }
                if !evidence.isEmpty {
                    intent.role = .powerFET; intent.confidence = evidence.count >= 2 ? 0.85 : 0.7; intent.evidence += evidence
                    let carried = pads.filter { !Names.isGatePin($0.pin) }.compactMap { currents[$0.net ?? ""]?.current }.max()
                    if let carried { intent.current = carried }
                }
            }
            if intent.role == nil, kind == .capacitor || kind == .polarizedCapacitor, nets.count == 2 {
                let rail = nets.first { roles[$0] == .powerRail || roles[$0] == .highCurrent }, ground = nets.first { roles[$0] == .ground }
                if let rail, ground != nil {
                    let farads = Names.capacitance(c)
                    if kind == .polarizedCapacitor || (farads ?? 0) >= IntentInference.bulkFrom {
                        intent.role = .bulkCapacitor; intent.confidence = 0.85
                        intent.evidence.append(kind == .polarizedCapacitor ? "polarized, \(rail) to ground" : "\(Names.farads(farads!)), \(rail) to ground")
                    } else {
                        intent.role = .decouplingCapacitor; intent.confidence = farads == nil ? 0.6 : 0.9
                        intent.evidence.append("\(farads.map(Names.farads) ?? "value unknown"), \(rail) to ground")
                        // The pin it serves: the nearest IC pin on the rail, unless a power transistor on the rail is
                        // nearer (then it bypasses a power stage) or the IC is out of reach.
                        let from = pads.first { $0.net == rail }!.position
                        let candidates = (padsByNet[rail] ?? []).filter { kinds[$0.component] == .mosfet || isIC($0.component) }
                        func closest(_ list: [Pad]) -> Pad? {
                            list.min { a, b in
                                let da = Names.distance(a.position, from), db = Names.distance(b.position, from)
                                return da != db ? da < db : NaturalOrder.less(a.name, b.name)
                            }
                        }
                        let nearest = closest(candidates)
                        // Nearer a connector's pin than any IC pin: it filters what the connector carries.
                        let connector = closest((padsByNet[rail] ?? []).filter { parts[$0.component]?.role == .connector })
                        if let connector, nearest.map({ Names.distance(connector.position, from) < Names.distance($0.position, from) }) ?? true {
                            intent.role = .filterCapacitor; intent.confidence = 0.8
                            intent.evidence.append("nearest pin on \(rail) is connector pin \(connector.name), \(Names.millimetres(Names.distance(connector.position, from)))"
                                + (nearest.map { "; nearest IC pin \($0.name) is \(Names.millimetres(Names.distance($0.position, from)))" } ?? ""))
                        } else if let nearest {
                            let d = Names.distance(nearest.position, from)
                            if kinds[nearest.component] == .mosfet {
                                intent.evidence.append("nearest part on \(rail) is transistor \(nearest.component), \(Names.millimetres(d)): bypasses its power stage")
                            } else if d > IntentInference.decouplingReach {
                                intent.evidence.append("nearest IC pin on \(rail) is \(nearest.name), \(Names.millimetres(d)): beyond \(Names.millimetres(IntentInference.decouplingReach)), so it decouples no pin")
                            } else {
                                intent.decouples = nearest.name
                                intent.evidence.append("nearest IC pin on \(rail): \(nearest.name), \(Names.millimetres(d))")
                            }
                        } else {
                            intent.evidence.append("no IC pin on \(rail)")
                        }
                    }
                }
            }
            // Heat
            if let role = intent.role, [.switchingRegulator, .linearRegulator, .powerFET, .motorDriver, .currentSenseResistor].contains(role) {
                intent.heat = .source
            } else if kind == .resistor, pads.count >= 2,
                      pads.allSatisfy({ (currents[$0.net ?? ""]?.current ?? .signal) >= .from0_5To2A && roles[$0.net ?? ""] != .ground }) {
                intent.heat = .source; intent.confidence = min(intent.isEmpty ? 1 : intent.confidence, 0.6)
                intent.evidence.append("resistor in a path of \(currents[pads[0].net!]!.current.rawValue)")
            } else if let (confidence, why) = Names.heatSensitivity(c, kind: kind, role: intent.role) {
                intent.heat = .sensitive
                intent.confidence = intent.role == nil ? confidence : min(intent.confidence, max(confidence, intent.confidence))
                intent.evidence.append("heat-sensitive: \(why)")
            }
            parts[ref] = intent
        }
    }

    /// The drain and source nets of a power FET that no other rule claimed: a bridge's phase or source node.
    /// Only for FETs whose gate pin is known, so an unnamed pinout cannot mark its gate net.
    mutating func powerPaths() {
        for c in board.components where parts[c.refdes]?.role == .powerFET {
            let pads = padsByPart[c.refdes] ?? []
            guard pads.contains(where: { Names.isGatePin($0.pin) }) else { continue }
            for pad in pads where !Names.isGatePin(pad.pin) {
                guard let net = pad.net, roles[net] == .signal, !(declared[net]?.isEmpty == false) else { continue }
                roles[net] = .highCurrent
                add(net, .highCurrent, 0.6, ["power FET \(c.refdes) \(pad.pin ?? pad.number)"])
            }
        }
    }

    // MARK: Assembly

    func assemble() -> DesignIntent {
        var netIntents: [String: NetIntent] = [:]
        // Ground returns what the rails and power paths carry.
        let loads = nets.compactMap { net -> CurrentClass? in
            switch roles[net] {
            case .powerRail: currents[net]?.current ?? .under0_5A
            case .highCurrent, .switchingNode: currents[net]?.current ?? .from0_5To2A
            default: nil
            }
        }
        for net in nets {
            let role = roles[net]!
            let chosen = (candidates[net] ?? []).filter { $0.role == role }
            var evidence = chosen.flatMap(\.evidence)
            var confidence = chosen.map(\.confidence).max() ?? (role == .highCurrent ? 0.7 : 0.8)
            if role == .highCurrent, chosen.isEmpty, let c = currents[net] { evidence.append("current \(c.current.rawValue): \(c.text)") }
            if role == .signal { evidence = ["no other rule matched"] }
            var current: CurrentClass
            switch role {
            case .ground:
                current = max(currents[net]?.current ?? .under0_5A, loads.max() ?? .under0_5A)
                evidence.append("current: the largest of the rails and power paths")
            case .powerRail:
                if let c = currents[net] { current = c.current; evidence.append("current: \(c.text)") }
                else { current = .under0_5A; evidence.append("current: default for a rail") }
            case .switchingNode, .highCurrent:
                if let c = currents[net] { current = c.current; if role == .switchingNode { evidence.append("current: \(c.text)") } }
                else { current = .from0_5To2A; evidence.append("current: default for a \(role == .switchingNode ? "switching node" : "power path")") }
            default:
                current = currents[net]?.current ?? .signal
                if let c = currents[net], role != .highCurrent { evidence.append("current: \(c.text)") }
            }
            if role == .signal, current != .signal { confidence = 0.6 }
            netIntents[net] = NetIntent(role: role, current: current, partner: chosen.compactMap(\.partner).first,
                                        confidence: confidence, evidence: Names.unique(evidence),
                                        fingerprint: Names.fingerprint("\(net)\t" + (padsByNet[net] ?? []).map(\.name).joined(separator: " ")))
        }
        var partIntents: [String: PartIntent] = [:]
        for c in board.components {
            var intent = parts[c.refdes]!
            intent.evidence = Names.unique(intent.evidence)
            if intent.isEmpty { intent.confidence = 1 }
            let nets = (padsByPart[c.refdes] ?? []).map { "\($0.number)=\($0.net ?? "")" }.joined(separator: " ")
            intent.fingerprint = Names.fingerprint([c.footprint, c.value ?? "", c.mpn ?? "", kinds[c.refdes]?.rawValue ?? "", nets].joined(separator: "\t"))
            partIntents[c.refdes] = intent
        }
        return DesignIntent(netlistHash: SHA256.hex(board.netlistText), nets: netIntents, parts: partIntents)
    }
}
