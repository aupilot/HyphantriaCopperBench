import BoardModel
import Intent

/// The intent table `copperbench intent` prints: nets and parts by role, then what needs a look.
public enum IntentTable {
    /// Roles the built-in categories do not score yet: correcting them changes no score.
    static let unscoredNetRoles: Set<NetRole> = [.sensitiveAnalog]
    static let unscoredPartRoles: Set<PartRole> = [.bulkCapacitor, .filterCapacitor]
    static let notScored = "  (not scored)"

    public static func render(_ status: IntentStatus, namesPerRole: Int = 8, style st: Style = .plain) -> String {
        let intent = status.intent
        var lines: [String] = []
        func names(_ list: [String]) -> String {
            list.count <= namesPerRole ? list.joined(separator: ", ")
                : list.prefix(namesPerRole).joined(separator: ", ") + " and \(list.count - namesPerRole) more"
        }
        func sources(_ values: [IntentSource]) -> String {
            IntentSource.allCases.compactMap { s in
                let n = values.filter { $0 == s }.count
                return n > 0 ? "\(n) \(s.rawValue)" : nil
            }.joined(separator: ", ")
        }

        let nets = intent.nets
        lines.append(st.bold("Nets: \(nets.count)") + " (\(sources(nets.values.map(\.source))))")
        let width = NetRole.allCases.map(\.rawValue.count).max()! + 2
        for role in NetRole.allCases {
            let members = nets.filter { $0.value.role == role }.keys.sorted(by: NaturalOrder.less)
            guard !members.isEmpty else { continue }
            let label = role.rawValue.padding(toLength: width, withPad: " ", startingAt: 0)
            if role == .signal {
                let carrying = members.filter { nets[$0]!.current != .signal }
                lines.append("  \(label)\(pad(members.count))" + (carrying.isEmpty ? "" : "  (\(carrying.count) with a current class)"))
                continue
            }
            var shown: [String] = []
            for net in members {
                let n = nets[net]!
                if role == .diffPair, let partner = n.partner {
                    if NaturalOrder.less(partner, net) && members.contains(partner) { continue }
                    shown.append("\(net) ↔ \(partner)")
                } else if [.powerRail, .ground, .highCurrent, .switchingNode].contains(role) {
                    shown.append("\(net) (\(n.current.rawValue))")
                } else {
                    shown.append(net)
                }
            }
            lines.append("  \(label)\(pad(members.count))  \(names(shown))" + (unscoredNetRoles.contains(role) ? st.dim(notScored) : ""))
        }

        let parts = intent.parts.filter { !$0.value.isEmpty }
        lines.append("")
        lines.append(st.bold("Parts: \(parts.count) with intent") + " (\(sources(parts.values.map(\.source))))")
        let partWidth = PartRole.allCases.map(\.rawValue.count).max()! + 2
        for role in PartRole.allCases {
            let members = parts.filter { $0.value.role == role }.keys.sorted(by: NaturalOrder.less)
            guard !members.isEmpty else { continue }
            let shown = members.map { ref -> String in
                let p = parts[ref]!
                if let target = p.decouples { return "\(ref)→\(target)" }
                if let current = p.current { return "\(ref) (\(current.rawValue))" }
                return ref
            }
            lines.append("  \(role.rawValue.padding(toLength: partWidth, withPad: " ", startingAt: 0))\(pad(members.count))  \(names(shown))"
                + (unscoredPartRoles.contains(role) ? st.dim(notScored) : ""))
        }
        for heat in HeatRole.allCases {
            let members = parts.filter { $0.value.heat == heat }.keys.sorted(by: NaturalOrder.less)
            guard !members.isEmpty else { continue }
            let label = heat == .source ? "heat source" : "heat-sensitive"
            lines.append("  \(label.padding(toLength: partWidth, withPad: " ", startingAt: 0))\(pad(members.count))  \(names(members))")
        }

        let lowNets = intent.lowConfidenceNets, lowParts = intent.lowConfidenceParts
        if !lowNets.isEmpty || !lowParts.isEmpty {
            lines.append("")
            lines.append(st.yellow("Low confidence (below \(DesignIntent.lowConfidence)): check these and correct the file where wrong"))
            for net in lowNets {
                let n = nets[net]!
                lines.append("  net \(net): \(n.role.rawValue) \(fixed(n.confidence)) · \(n.evidence.joined(separator: "; "))")
            }
            for ref in lowParts {
                let p = parts[ref]!
                let what = [p.role?.rawValue, p.heat.map { "heat \($0.rawValue)" }].compactMap { $0 }.joined(separator: ", ")
                lines.append("  part \(ref): \(what) \(fixed(p.confidence)) · \(p.evidence.joined(separator: "; "))")
            }
        }
        func entries(_ n: Int) -> String { n == 1 ? "1 entry" : "\(n) entries" }
        if !status.removed.isEmpty {
            lines += ["", "Removed by you, so given no role: \(names(status.removed))."]
        }
        if let version = status.staleRulesVersion {
            lines += ["", st.yellow("The file was written by rules v\(version); these are v\(IntentInference.version). Edits not marked \"user\" "
                + "cannot be told from the old rules' conclusions and were replaced. Writing the file refreshes it.")]
        }
        if status.adopted > 0 { lines += ["", "Kept \(entries(status.adopted)) edited by hand, now marked as user entries."] }
        if !status.dropped.isEmpty {
            lines += ["", st.yellow("Dropped \(entries(status.dropped.count)) of yours whose net or part changed or is gone: \(names(status.dropped))")]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// One net or part: its entry, then every pad with pin name, pin type and the part's class, value and number.
    public static func explain(_ name: String, board: Board, intent: DesignIntent) -> String? {
        let components = Dictionary(board.components.map { ($0.refdes, $0) }, uniquingKeysWith: { a, _ in a })
        func describe(_ pad: Pad) -> String {
            let c = components[pad.component]
            let pin = [pad.pin.map { "pin \($0)" }, pad.pinType.map(\.rawValue), pad.exposed ? "exposed" : nil].compactMap { $0 }.joined(separator: ", ")
            let part = [c?.kind?.rawValue, c?.value, c?.mpn].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return "  \(pad.name.padding(toLength: 14, withPad: " ", startingAt: 0)) \((pin.isEmpty ? "no pin data" : pin).padding(toLength: 28, withPad: " ", startingAt: 0)) \(pad.net ?? part)"
        }
        var lines: [String] = []
        if let n = intent.nets[name] {
            lines.append("net \(name): \(n.role.rawValue), \(n.current.rawValue), confidence \(fixed(n.confidence)), \(n.source.rawValue)"
                + (n.partner.map { ", partner \($0)" } ?? ""))
            for e in n.evidence { lines.append("  · \(e)") }
            let pads = board.pads.filter { $0.net == name }.sorted { NaturalOrder.less($0.name, $1.name) }
            for pad in pads {
                let c = components[pad.component]
                let pin = [pad.pin.map { "pin \($0)" }, pad.pinType.map(\.rawValue)].compactMap { $0 }.joined(separator: ", ")
                let part = [c?.kind?.rawValue ?? "no class", c?.value, c?.mpn].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                lines.append("  \(pad.name.padding(toLength: 16, withPad: " ", startingAt: 0)) \((pin.isEmpty ? "no pin data" : pin).padding(toLength: 30, withPad: " ", startingAt: 0)) \(part)")
            }
        } else if let c = components[name] {
            let p = intent.parts[name]
            let what = [p?.role?.rawValue, p?.heat.map { "heat \($0.rawValue)" }, p?.current?.rawValue, p?.decouples.map { "decouples \($0)" }]
                .compactMap { $0 }.joined(separator: ", ")
            lines.append("part \(name): \(what.isEmpty ? "no role" : what)" + (p.map { ", confidence \(fixed($0.confidence)), \($0.source.rawValue)" } ?? ""))
            lines.append("  \([c.kind?.rawValue ?? "no class", c.value, c.mpn, c.footprint].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))")
            for e in p?.evidence ?? [] { lines.append("  · \(e)") }
            for pad in board.pads.filter({ $0.component == name }).sorted(by: { NaturalOrder.less($0.name, $1.name) }) {
                lines.append(describe(pad))
            }
        } else {
            return nil
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func pad(_ n: Int) -> String { String(n).leftPadded(4) }
    static func fixed(_ x: Double) -> String { Summary.fixed(x, 2) }
}
