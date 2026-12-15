import Foundation

public protocol StringBackedIdentifier: Codable, Hashable, RawRepresentable, Sendable where RawValue == String {
    init?(rawValue: String)
}

public extension StringBackedIdentifier {
    init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        guard let value = Self(rawValue: rawValue) else {
            throw DecodingError.dataCorruptedError(in: try decoder.singleValueContainer(), debugDescription: "Invalid \(Self.self): \(rawValue)")
        }
        self = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public protocol StableIdentifier: StringBackedIdentifier {
    static var prefix: String { get }
    init?(rawValue: String)
}

public extension StableIdentifier {

    static func generated() -> Self {
        // Generation is deliberately isolated from persistence. Once assigned, the ID is an
        // ordinary immutable value and is never derived from a reference designator or name.
        Self(rawValue: prefix + UUID().uuidString.replacingOccurrences(of: "-", with: ""))!
    }
}

public struct ProjectID: StableIdentifier { public static let prefix = "prj_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct SheetID: StableIdentifier { public static let prefix = "sheet_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct SchematicNoteID: StableIdentifier { public static let prefix = "note_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct ComponentID: StableIdentifier { public static let prefix = "cmp_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct DeviceID: StableIdentifier { public static let prefix = "dev_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct PartID: StableIdentifier { public static let prefix = "part_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct PackageID: StableIdentifier { public static let prefix = "pkg_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct FootprintID: StableIdentifier { public static let prefix = "fp_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct NetID: StableIdentifier { public static let prefix = "net_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct WireID: StableIdentifier { public static let prefix = "wire_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct JunctionID: StableIdentifier { public static let prefix = "junc_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct ERCWaiverID: StableIdentifier { public static let prefix = "ercw_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct LabelID: StableIdentifier { public static let prefix = "label_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct TrackID: StableIdentifier { public static let prefix = "track_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct ViaID: StableIdentifier { public static let prefix = "via_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct ViaTypeID: StableIdentifier { public static let prefix = "viatype_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct NetClassID: StableIdentifier { public static let prefix = "nc_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
public struct TunerID: StableIdentifier { public static let prefix = "tun_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }

/// Logical port IDs are stable within their device definition. They are names such as `VIN`
/// rather than package pin identifiers such as `1` or `EP`.
public struct LogicalPortID: StringBackedIdentifier {
    public let rawValue: String

    public init?(rawValue: String) {
        guard !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.rawValue = rawValue
    }
}

public struct DeviceUnitID: StringBackedIdentifier {
    public let rawValue: String

    public init?(rawValue: String) {
        guard !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.rawValue = rawValue
    }
}

public struct PackagePinID: StringBackedIdentifier {
    public let rawValue: String

    public init?(rawValue: String) {
        guard !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.rawValue = rawValue
    }
}

public struct FootprintPadID: StringBackedIdentifier {
    public let rawValue: String

    public init?(rawValue: String) {
        guard !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.rawValue = rawValue
    }
}

public struct SignalPathID: StableIdentifier { public static let prefix = "sig_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }

public struct DifferentialPairID: StableIdentifier { public static let prefix = "dp_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }

public struct SignalGroupID: StableIdentifier { public static let prefix = "sg_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }

public struct ImpedanceProfileID: StableIdentifier { public static let prefix = "imp_"; public let rawValue: String; public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue } }
