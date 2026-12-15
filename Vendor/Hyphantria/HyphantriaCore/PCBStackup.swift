import Foundation

/// Copper and dielectric entries follow physical order from top to bottom.
/// A dielectric entry describes the gap between two adjacent copper layers,
/// or the substrate beneath T.Cu on a single-layer board;
/// core thickness is derived, never persisted. This keeps the physical stack
/// independent of today's through-only via padstacks.
public struct PCBStackup: Codable, Hashable, Sendable {
    public var totalThickness: Length
    public var copper: [Copper]
    public var dielectrics: [Dielectric]

    public struct Copper: Codable, Hashable, Sendable {
        /// How Auto Layout uses the layer (AUTO_LAYOUT §9.1): Auto lets it
        /// choose from the schematic and placement; Signal and Plane are the
        /// user's override.
        public enum Role: String, Codable, Hashable, Sendable, CaseIterable {
            case auto, signal, plane
        }
        public var layer: String
        public var thickness: Length
        public var role: Role

        private enum CodingKeys: String, CodingKey { case layer, thickness, role }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            layer = try c.decode(String.self, forKey: .layer)
            thickness = try c.decode(Length.self, forKey: .thickness)
            role = try c.decodeIfPresent(Role.self, forKey: .role) ?? .auto
        }
        /// Auto is left out, so a stackup nobody overrode saves as before.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(layer, forKey: .layer)
            try c.encode(thickness, forKey: .thickness)
            if role != .auto { try c.encode(role, forKey: .role) }
        }
    }

    public struct Dielectric: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case prepreg, core }
        public var kind: Kind
        public var material: String
        public var dielectricConstant: Double
        /// Pressed thickness for prepreg; nil for a calculated core.
        public var thickness: Length?
    }

    public static let supportedLayerCounts = [1, 2, 4, 6, 8, 10, 12, 14, 16]
    private static let layerCountMessage = "Choose 1, 2, 4, 6, 8, 10, 12, 14 or 16 copper layers"

    private static func kinds(for count: Int) -> [Dielectric.Kind] {
        if count == 1 || count == 2 { return [.core] }
        return (0..<max(0, count - 1)).map { $0.isMultiple(of: 2) ? .prepreg : .core }
    }

    public var copperThickness: Length { .init(siValue: copper.reduce(0) { $0 + $1.thickness.siValue }) }
    public var prepregThickness: Length {
        .init(siValue: dielectrics.filter { $0.kind == .prepreg }.reduce(0) { $0 + ($1.thickness?.siValue ?? 0) })
    }
    public var coreCount: Int { dielectrics.filter { $0.kind == .core }.count }
    public var coreThickness: Length {
        .init(siValue: coreCount == 0 ? 0 : (totalThickness.siValue - copperThickness.siValue - prepregThickness.siValue) / Double(coreCount))
    }

    public func problems(copperLayers: [String]) -> [String] {
        var issues: [String] = []
        if !Self.supportedLayerCounts.contains(copper.count) { issues.append(Self.layerCountMessage) }
        if copper.first?.layer != "T.Cu" || (copper.count > 1 && copper.last?.layer != "B.Cu") {
            issues.append("Single-layer stackups require T.Cu; multilayer stackups must run from T.Cu at the top to B.Cu at the bottom")
        }
        if copper.map(\.layer) != copperLayers { issues.append("Stackup copper must match the board layers in physical order") }
        if dielectrics.map(\.kind) != Self.kinds(for: copper.count) { issues.append("Dielectrics must follow the prepreg/core arrangement for this layer count") }
        if !totalThickness.siValue.isFinite || totalThickness.siValue <= 0 { issues.append("Total thickness must be finite and positive") }
        if copper.contains(where: { !$0.thickness.siValue.isFinite || $0.thickness.siValue <= 0 }) {
            issues.append("Copper thickness must be finite and positive on every layer")
        }
        for (index, gap) in dielectrics.enumerated() {
            let name = "Dielectric gap \(index + 1)"
            if gap.material.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append("\(name) needs a material name") }
            if !gap.dielectricConstant.isFinite || gap.dielectricConstant < 1 { issues.append("\(name) needs a finite dielectric constant of at least 1") }
            if gap.kind == .prepreg {
                if gap.thickness.map({ !$0.siValue.isFinite || $0.siValue <= 0 }) != false { issues.append("\(name) needs a finite positive pressed prepreg thickness") }
            } else if gap.thickness != nil { issues.append("Core thickness must be calculated, not entered") }
        }
        if coreCount == 0 || !coreThickness.siValue.isFinite || coreThickness.siValue <= 0 {
            issues.append("Total thickness must exceed copper plus prepreg thickness, leaving a positive thickness for every core")
        }
        return issues
    }
}
