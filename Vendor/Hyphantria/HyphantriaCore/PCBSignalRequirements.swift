import Foundation

/// Electrical intent is independent of copper, UI selection and routing algorithms.
/// Saved sections retain compatibility with older documents. PCB measurement detects
/// the full path through series components automatically, starting from the first net.
public struct SignalPathSection: Codable, Hashable, Sendable {
    public var netID: NetID
    public var source: NetEndpoint?
    public var destination: NetEndpoint?
    public init(netID: NetID, source: NetEndpoint? = nil, destination: NetEndpoint? = nil) {
        self.netID = netID; self.source = source; self.destination = destination
    }
}
public struct SignalPath: Codable, Hashable, Sendable, Identifiable {
    public var id: SignalPathID
    public var name: String
    public var sections: [SignalPathSection]
    public var impedance: Resistance?
    public var impedanceTolerancePercent: Double
    public var profileID: ImpedanceProfileID?
    public var maximumLength: Length?
    public var annotationOffset: SchematicPoint?
}
public struct DifferentialPair: Codable, Hashable, Sendable, Identifiable {
    public var id: DifferentialPairID
    public var name: String
    public var positive: SignalPathID
    public var negative: SignalPathID
    public var impedance: Resistance
    public var impedanceTolerancePercent: Double
    public var profileID: ImpedanceProfileID?
}
public struct LengthMatchGroup: Codable, Hashable, Sendable, Identifiable {
    public var id: SignalGroupID
    public var name: String
    public var members: [SignalPathID]
    public var tolerance: Length
    /// Nil follows the longest completed member. This is recomputed after repairs.
    public var targetLength: Length?
    /// Reserved explicitly for delay-based requirements; never interpreted as length.
    public var delayTolerance: Time?
}
public struct SignalRequirements: Codable, Hashable, Sendable {
    public var paths: [SignalPath] = []
    public var pairs: [DifferentialPair] = []
    public var groups: [LengthMatchGroup] = []
    public init() {}


}

public extension Project {
    /// Compact display aliases are stable across canonical save ordering; IDs and custom names stay intact.
    var netDisplayNames: [NetID: String] {
        let named = nets.compactMap { net in Self.readableNetName(net).map { (net.id, hierarchyNetDisplayNames[net.id] ?? $0) } }
        var result = Dictionary(named, uniquingKeysWith: { a, _ in a })
        let reserved = Set(named.map { $0.1 })
        var number = 0
        for candidate in nets.filter({ result[$0.id] == nil }).sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
            repeat { number += 1 } while reserved.contains("Net \(number)")
            result[candidate.id] = "Net \(number)"
        }
        return result
    }
    private static func readableNetName(_ net: Net) -> String? {
        guard let name = net.name, !name.isEmpty, name != net.id.rawValue, name != net.sourceNetID?.rawValue else { return nil }
        // Imported and hierarchy-qualified generated IDs are presentation aliases, not signal labels.
        let leaf = name.split(separator: "/").last.map(String.init) ?? name
        if leaf.hasPrefix("net_") {
            let hash = leaf.dropFirst(4)
            if hash.count >= 24 && hash.allSatisfy({ $0.isHexDigit || $0 == "-" }) { return nil }
        }
        return name
    }
    func signalRequirementIssues() -> [ValidationIssue] {
        var result: [ValidationIssue] = []
        func issue(_ object: String, _ message: String) { result.append(.init(.invalidConstraint, object: object, message: message)) }
        let requirements = signalRequirements ?? .init()
        let paths = Set(requirements.paths.map(\.id))
        var identities = Set<String>()
        let oldIDs = [id.rawValue] + nets.map(\.id.rawValue) + tracks.map(\.id.rawValue) + vias.map(\.id.rawValue)
            + components.map(\.id.rawValue) + constraints.netClasses.map(\.id.rawValue)
        identities.formUnion(oldIDs)
        let profiles = constraints.impedanceProfiles ?? []
        for id in requirements.paths.map(\.id.rawValue) + requirements.pairs.map(\.id.rawValue)
            + requirements.groups.map(\.id.rawValue) + profiles.map(\.id.rawValue) {
            if !identities.insert(id).inserted { issue(id, "Signal requirement IDs must be unique") }
        }
        var marked = Set<NetID>()
        for path in requirements.paths {
            if path.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || path.sections.isEmpty { issue(path.id.rawValue, "A signal needs a name and at least one section") }
            if path.sections.count > 1 {
                if path.sections.contains(where: { $0.source == nil || $0.destination == nil }) { issue(path.id.rawValue, "Choose explicit endpoints for each series section") }
                for (a, b) in zip(path.sections, path.sections.dropFirst()) {
                    if let end = a.destination, let start = b.source, end.componentID != start.componentID { issue(path.id.rawValue, "Series sections must meet at the same component") }
                }
            }
            for section in path.sections {
                guard let net = nets.first(where: { $0.id == section.netID }) else { issue(path.id.rawValue, "Signal section references a missing net"); continue }
                if !marked.insert(section.netID).inserted { issue(path.id.rawValue, "Each net can belong to only one signal path") }
                for endpoint in [section.source, section.destination].compactMap({ $0 }) where !net.endpoints.contains(endpoint) { issue(path.id.rawValue, "Signal endpoints must belong to their section's net") }
                if let source = section.source, source == section.destination { issue(path.id.rawValue, "Choose distinct source and destination endpoints") }
            }
            if let z = path.impedance, !z.siValue.isFinite || z.siValue <= 0 { issue(path.id.rawValue, "Impedance must be finite and positive") }
            if !path.impedanceTolerancePercent.isFinite || path.impedanceTolerancePercent <= 0 || path.impedanceTolerancePercent >= 100 { issue(path.id.rawValue, "Impedance tolerance must be between 0 and 100 percent") }
            if let max = path.maximumLength, !max.siValue.isFinite || max.siValue <= 0 { issue(path.id.rawValue, "Maximum length must be positive") }
            if let offset = path.annotationOffset, !offset.x.isFinite || !offset.y.isFinite { issue(path.id.rawValue, "Annotation position must be finite") }
        }
        var paired = Set<SignalPathID>()
        for pair in requirements.pairs {
            if pair.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pair.positive == pair.negative || !paths.contains(pair.positive) || !paths.contains(pair.negative) { issue(pair.id.rawValue, "A pair needs a name and two distinct existing signals") }
            let positive = requirements.paths.first { $0.id == pair.positive }, negative = requirements.paths.first { $0.id == pair.negative }
            if positive?.sections.count != negative?.sections.count { issue(pair.id.rawValue, "Pair members must describe corresponding signal sections") }
            for member in [pair.positive, pair.negative] where !paired.insert(member).inserted { issue(pair.id.rawValue, "A signal can belong to only one differential pair") }
            if !pair.impedance.siValue.isFinite || pair.impedance.siValue <= 0 { issue(pair.id.rawValue, "Pair impedance is invalid") }
            if !pair.impedanceTolerancePercent.isFinite || pair.impedanceTolerancePercent <= 0 || pair.impedanceTolerancePercent >= 100 { issue(pair.id.rawValue, "Impedance tolerance must be between 0 and 100 percent") }
        }
        var grouped = Set<SignalPathID>()
        for group in requirements.groups {
            if group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || group.members.count < 2 || Set(group.members).count != group.members.count || !group.members.allSatisfy(paths.contains) { issue(group.id.rawValue, "A matching group needs a name and at least two distinct signals") }
            for member in group.members where !grouped.insert(member).inserted { issue(group.id.rawValue, "A signal can belong to only one length-matching group") }
            for pair in requirements.pairs where group.members.contains(pair.positive) != group.members.contains(pair.negative) { issue(group.id.rawValue, "Include both members of a differential pair in a matching group") }
            if !group.tolerance.siValue.isFinite || group.tolerance.siValue < 0 { issue(group.id.rawValue, "Group tolerance must be finite and nonnegative") }
            if let target = group.targetLength, !target.siValue.isFinite || target.siValue <= 0 { issue(group.id.rawValue, "Group target must be positive") }
            if let delay = group.delayTolerance, !delay.siValue.isFinite || delay.siValue < 0 { issue(group.id.rawValue, "Delay tolerance must be nonnegative") }
        }
        for track in tracks {
            if let pattern = track.lengthPattern {
                if let partner = pattern.coupledTrackID,
                   partner == track.id || !tracks.contains(where: { $0.id == partner && $0.lengthPattern?.coupledTrackID == track.id }) {
                    issue(track.id.rawValue, "Coupled patterns must reference corresponding existing tracks")
                }
                do { _ = try PCBLengthMatching.points(for: pattern) }
                catch { issue(track.id.rawValue, "Invalid stored length pattern") }
            }
        }
        for profile in profiles { result += profile.issues(in: self) }
        for path in requirements.paths {
            if let id = path.profileID, !profiles.contains(where: { $0.id == id && !$0.differential }) { issue(path.id.rawValue, "Choose an existing single-ended impedance profile") }
        }
        for pair in requirements.pairs {
            if let id = pair.profileID, !profiles.contains(where: { $0.id == id && $0.differential }) { issue(pair.id.rawValue, "Choose an existing differential impedance profile") }
        }
        return result
    }
}
