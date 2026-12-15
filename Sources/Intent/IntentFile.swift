import BoardModel
import CopperHash
import CopperJSON

public enum IntentFileError: Error, CustomStringConvertible {
    case invalid(String)
    public var description: String {
        switch self { case .invalid(let why): "invalid intent file: \(why)" }
    }
}

/// The intent file: `<project>.copperbench-intent.json`, one entry per net with pads and per part with a role.
/// Users correct entries by editing them; an edited entry is kept, with source "user", for as long as its net
/// or part is unchanged.
public enum IntentFile {
    public static let schema = "copperbench.intent/0.1"
    static let note = "Only edited entries change anything: entries with source \"rules\" are inferred again on every run. "
        + "Correct an entry by editing it; set source to \"user\" (CopperBench also does this when it sees an edit). "
        + "To take a part's role away, delete its role (or the whole entry); a deleted net entry makes the net a plain signal. "
        + "Edits are kept while the net's pads, or the part's footprint, value, part number and pad nets, stay the same."

    /// What a file held: its intent and the rules version that wrote its rule entries.
    public struct Stored: Sendable {
        public var intent: DesignIntent
        public var rulesVersion: String?
    }

    /// The outcome of merging a stored file with fresh inference.
    public struct Merged: Sendable {
        public var intent: DesignIntent
        /// User and AI entries kept.
        public var kept: Int
        /// Rule entries changed by hand and now kept as user entries.
        public var adopted: Int
        /// User and AI entries dropped because their net or part changed or is gone.
        public var dropped: [String]
        /// Nets and parts with inferred intent that the user deleted from the file: "net X" or "part Y".
        public var removed: [String] = []
    }

    // MARK: Writing

    public static func encode(_ intent: DesignIntent) -> JSON {
        var nets: [String: JSON] = [:]
        for (name, n) in intent.nets {
            var fields: [String: JSON] = [
                "role": .string(n.role.rawValue), "current": .string(n.current.rawValue),
                "confidence": .number(n.confidence, decimals: 2), "source": .string(n.source.rawValue),
                "evidence": .array(n.evidence.map(JSON.string)), "fingerprint": .string(n.fingerprint),
            ]
            if let partner = n.partner { fields["partner"] = .string(partner) }
            nets[name] = .object(fields)
        }
        var parts: [String: JSON] = [:]
        for (name, p) in intent.parts where !p.isEmpty || p.source != .rules {
            var fields: [String: JSON] = [
                "confidence": .number(p.confidence, decimals: 2), "source": .string(p.source.rawValue),
                "evidence": .array(p.evidence.map(JSON.string)), "fingerprint": .string(p.fingerprint),
            ]
            if let role = p.role { fields["role"] = .string(role.rawValue) }
            if let heat = p.heat { fields["heat"] = .string(heat.rawValue) }
            if let current = p.current { fields["current"] = .string(current.rawValue) }
            if let decouples = p.decouples { fields["decouples"] = .string(decouples) }
            parts[name] = .object(fields)
        }
        return .object([
            "schema": .string(schema),
            "note": .string(note),
            "rules_version": .string(IntentInference.version),
            "netlist_sha256": .string(intent.netlistHash),
            "nets": .object(nets),
            "parts": .object(parts),
        ])
    }

    // MARK: Reading

    public static func decode(_ json: JSON) throws -> Stored {
        guard json.object != nil else { throw IntentFileError.invalid("the file is not a JSON object") }
        if let s = json["schema"]?.string, s != schema {
            throw IntentFileError.invalid("schema is \(s); this copperbench reads \(schema)")
        }
        var nets: [String: NetIntent] = [:]
        for (name, value) in json["nets"]?.object ?? [:] {
            let path = "nets.\(name)"
            guard value.object != nil else { throw IntentFileError.invalid("\(path) is not an object") }
            nets[name] = NetIntent(
                role: try enumValue(value["role"], NetRole.self, "\(path).role", required: true)!,
                current: try enumValue(value["current"], CurrentClass.self, "\(path).current") ?? .signal,
                partner: value["partner"]?.string,
                confidence: try confidence(value["confidence"], path),
                source: try enumValue(value["source"], IntentSource.self, "\(path).source") ?? .user,
                evidence: value["evidence"]?.array?.compactMap(\.string) ?? [],
                fingerprint: value["fingerprint"]?.string ?? "")
        }
        var parts: [String: PartIntent] = [:]
        for (name, value) in json["parts"]?.object ?? [:] {
            let path = "parts.\(name)"
            guard value.object != nil else { throw IntentFileError.invalid("\(path) is not an object") }
            parts[name] = PartIntent(
                role: try enumValue(value["role"], PartRole.self, "\(path).role"),
                heat: try enumValue(value["heat"], HeatRole.self, "\(path).heat"),
                current: try enumValue(value["current"], CurrentClass.self, "\(path).current"),
                decouples: value["decouples"]?.string,
                confidence: try confidence(value["confidence"], path),
                source: try enumValue(value["source"], IntentSource.self, "\(path).source") ?? .user,
                evidence: value["evidence"]?.array?.compactMap(\.string) ?? [],
                fingerprint: value["fingerprint"]?.string ?? "")
        }
        return Stored(intent: DesignIntent(netlistHash: json["netlist_sha256"]?.string ?? "", nets: nets, parts: parts),
                      rulesVersion: json["rules_version"]?.string)
    }

    static func enumValue<E: RawRepresentable & CaseIterable>(_ value: JSON?, _ type: E.Type, _ path: String,
                                                              required: Bool = false) throws -> E? where E.RawValue == String {
        guard let value, !value.isNull else {
            if required { throw IntentFileError.invalid("\(path) is missing") }
            return nil
        }
        guard let text = value.string, let result = E(rawValue: text) else {
            let allowed = E.allCases.map(\.rawValue).joined(separator: ", ")
            throw IntentFileError.invalid("\(path) must be one of \(allowed)")
        }
        return result
    }

    static func confidence(_ value: JSON?, _ path: String) throws -> Double {
        guard let value, !value.isNull else { return 1 }
        guard let c = value.double, (0...1).contains(c) else { throw IntentFileError.invalid("\(path).confidence must be a number from 0 to 1") }
        return c
    }

    // MARK: Merging

    /// Fresh rule entries, except where the stored file holds a user or AI entry for an unchanged net or part.
    /// A stored rule entry that differs from what the same rules version infers was edited by hand: it is kept as a user entry.
    public static func merge(_ stored: Stored?, fresh: DesignIntent) -> Merged {
        guard let stored else { return Merged(intent: fresh, kept: 0, adopted: 0, dropped: []) }
        let sameRules = stored.rulesVersion == IntentInference.version
        var result = fresh, kept = 0, adopted = 0, dropped: [String] = [], removed: [String] = []

        for (name, old) in stored.intent.nets {
            guard let new = fresh.nets[name] else {
                if old.source != .rules { dropped.append("net \(name)") }
                continue
            }
            let unchanged = old.fingerprint.isEmpty || old.fingerprint == new.fingerprint
            var entry = old
            if entry.source == .rules, sameRules, unchanged, !entry.sameConclusion(as: new) { entry.source = .user; adopted += 1 }
            guard entry.source != .rules else { continue }
            if unchanged {
                entry.fingerprint = new.fingerprint
                result.nets[name] = entry; kept += 1
            } else {
                dropped.append("net \(name)")
            }
        }
        for (name, old) in stored.intent.parts {
            guard let new = fresh.parts[name] else {
                if old.source != .rules { dropped.append("part \(name)") }
                continue
            }
            let unchanged = old.fingerprint.isEmpty || old.fingerprint == new.fingerprint
            var entry = old
            if entry.source == .rules, sameRules, unchanged, !entry.sameConclusion(as: new) { entry.source = .user; adopted += 1 }
            guard entry.source != .rules else { continue }
            if unchanged {
                entry.fingerprint = new.fingerprint
                result.parts[name] = entry; kept += 1
                if entry.isEmpty && !new.isEmpty { removed.append("part \(name)") }
            } else {
                dropped.append("part \(name)")
            }
        }
        // An entry missing from a file written by these rules for this very netlist was deleted by hand: the part loses its
        // role and the net becomes a plain signal. Parts with no role are left out of the file, so their absence means nothing.
        if sameRules, stored.intent.netlistHash == fresh.netlistHash {
            for (name, new) in fresh.nets where stored.intent.nets[name] == nil {
                result.nets[name] = NetIntent(role: .signal, current: .signal, confidence: 1, source: .user,
                                              evidence: ["removed from the intent file"], fingerprint: new.fingerprint)
                removed.append("net \(name)")
            }
            for (name, new) in fresh.parts where stored.intent.parts[name] == nil && !new.isEmpty {
                result.parts[name] = PartIntent(source: .user, evidence: ["removed from the intent file"], fingerprint: new.fingerprint)
                removed.append("part \(name)")
            }
        }
        return Merged(intent: result, kept: kept, adopted: adopted, dropped: dropped.sorted(by: NaturalOrder.less),
                      removed: removed.sorted(by: NaturalOrder.less))
    }
}

/// The intent a run used and where it came from, for the report and the summary.
public struct IntentStatus: Sendable {
    public var intent: DesignIntent
    /// The intent file's name, without folders; nil when the intent was inferred and not saved.
    public var fileName: String?
    /// SHA-256 of the intent file as read or written.
    public var fileSHA256: String?
    /// False when the file was made for another netlist; its entries were then matched net by net.
    public var netlistMatches: Bool
    public var kept: Int
    public var adopted: Int
    public var dropped: [String]
    /// Nets and parts the user deleted from the file, so they have no inferred role: "net X" or "part Y".
    public var removed: [String] = []
    /// The rules version that wrote the file, when it differs from these rules: hand edits not marked "user" are then
    /// indistinguishable from older rules' conclusions and are replaced.
    public var staleRulesVersion: String?
    /// True when this run wrote the file. Not part of the report: a run that writes the file and one that
    /// reads it back must give the same report.
    public var written: Bool

    public init(intent: DesignIntent, fileName: String? = nil, fileSHA256: String? = nil, netlistMatches: Bool = true,
                kept: Int = 0, adopted: Int = 0, dropped: [String] = [], written: Bool = false) {
        self.intent = intent; self.fileName = fileName; self.fileSHA256 = fileSHA256; self.netlistMatches = netlistMatches
        self.kept = kept; self.adopted = adopted; self.dropped = dropped; self.written = written
    }
}
