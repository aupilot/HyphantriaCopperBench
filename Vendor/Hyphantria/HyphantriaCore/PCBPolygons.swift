import Foundation

public struct PolygonID: StableIdentifier {
    public static let prefix = "poly_"
    public let rawValue: String
    public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue }
}

/// Array order is pour order. Generated copper is never the editable boundary.
public struct PCBPolygon: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case copper, silk, mask, keepout, outline, cutout }
    public static let outlineLayer = "Edge.Cuts"
    /// Altium's board cutout: an opening milled through the board, part of its edge.
    public static let cutoutLayer = "Cutout"
    public var id: PolygonID
    public var layer: String
    public var netID: NetID?
    public var boundary: [PCBPoint]
    /// DXF-style bulge per vertex (see `PCBArcGeometry`); nil means every edge is straight.
    public var bulges: [Double]?
    /// What a keepout keeps out. Nil means both copper and components.
    public var keepoutScope: KeepoutScope?
    /// Saved only when set.
    private var locked: Bool?
    private var automatic: Bool?
    /// A pour the automatic router made and may regenerate freely. Editing it
    /// by hand makes it the user's, and the router then keeps it.
    public var isAutomatic: Bool {
        get { automatic ?? false }
        set { automatic = newValue ? true : nil }
    }
    public enum KeepoutScope: String, Codable, CaseIterable, Hashable, Sendable {
        case all, copper, components
        /// A pour cutout (Altium's polygon pour cutout): only pours stay out;
        /// tracks and pads may cross it.
        case pours
    }
    public init(id: PolygonID = .generated(), layer: String, netID: NetID? = nil, boundary: [PCBPoint], bulges: [Double]? = nil,
                keepoutScope: KeepoutScope? = nil) {
        self.id = id; self.layer = layer; self.netID = netID; self.boundary = boundary
        self.bulges = bulges?.contains { $0 != 0 } == true ? bulges : nil
        self.keepoutScope = keepoutScope == .all ? nil : keepoutScope
    }
    /// The ring that clipping, validation and drawing use: arcs replaced by chords.
    public var flattened: [PCBPoint] { PCBArcGeometry.flatten(boundary, bulges: bulges) }
    public var kind: Kind {
        if layer == Self.outlineLayer { return .outline }
        if layer == Self.cutoutLayer { return .cutout }
        if layer.hasSuffix(".Cu") { return .copper }
        if layer.hasSuffix(".Silk") { return .silk }
        if layer.hasSuffix(".Mask") { return .mask }
        return .keepout
    }
    public static func keepoutLayer(for copper: String) -> String { String(copper.dropLast(3)) + ".Keepout" }
    /// Whether pours on this copper layer flow round it: copper keepouts and pour cutouts.
    public func excludesPours(_ copper: String) -> Bool {
        kind == .keepout && keepoutScope != .components && (layer == "Keepout" || layer == Self.keepoutLayer(for: copper))
    }
    public func validate(in project: Project) throws {
        func fail(_ message: String) throws { throw ValidationIssue(.invalidGeometry, object: id.rawValue, message: message) }
        guard project.polygonLayers.contains(layer) else { try fail("Polygon layer does not exist"); return }
        if kind == .copper {
            guard let netID, project.nets.contains(where: { $0.id == netID }) else { try fail("Copper polygons require an existing net"); return }
        } else if netID != nil { try fail("Only copper polygons have a net") }
        if keepoutScope != nil && kind != .keepout { try fail("Only keepouts have a keepout scope") }
        if isAutomatic && kind != .copper && keepoutScope != .pours { try fail("Only copper pours and pour cutouts are made automatically") }
        try validateGeometry()
    }
    /// Shape checks that need no project: the flattened ring must enclose an area and not cross itself.
    public func validateGeometry() throws {
        func fail(_ message: String) throws { throw ValidationIssue(.invalidGeometry, object: id.rawValue, message: message) }
        if let bulges, bulges.count != boundary.count || !bulges.allSatisfy(\.isFinite) {
            try fail("Polygon arcs need one finite bulge per vertex"); return
        }
        let points = try flattened.map(PCBIntegerPoint.init)
        guard points.count >= 3, Set(points).count == points.count, abs(PCBPolygonGeometry.signedArea(points)) >= 1 else {
            try fail("A polygon needs at least three distinct vertices enclosing an area"); return
        }
        func orientation(_ a: PCBIntegerPoint, _ b: PCBIntegerPoint, _ c: PCBIntegerPoint) -> Double {
            Double(b.x - a.x) * Double(c.y - a.y) - Double(b.y - a.y) * Double(c.x - a.x)
        }
        for i in points.indices { for j in points.indices where j > i + 1 && !(i == 0 && j == points.count - 1) {
            let a = points[i], b = points[(i + 1) % points.count], c = points[j], d = points[(j + 1) % points.count]
            if max(a.x, b.x) >= min(c.x, d.x), max(c.x, d.x) >= min(a.x, b.x), max(a.y, b.y) >= min(c.y, d.y), max(c.y, d.y) >= min(a.y, b.y),
               orientation(a, b, c) * orientation(a, b, d) <= 0, orientation(c, d, a) * orientation(c, d, b) <= 0 {
                try fail("Polygon edges must not cross or touch themselves")
            }
        } }
    }
}

public extension FootprintKeepout {
    var problems: [String] {
        var result: [String] = []
        if id.isEmpty { result.append("A footprint keepout needs a stable ID") }
        if !boundary.allSatisfy(\.isFinite) { result.append("A footprint keepout needs finite vertices"); return result }
        do { try PCBPolygon(layer: "Keepout", boundary: boundary).validateGeometry() }
        catch { result.append("Invalid footprint keepout: \((error as? ValidationIssue)?.message ?? String(describing: error))") }
        return result
    }
    /// The keepout layer this area uses for a part on `side`.
    func boardLayer(side: PCBPlacement.Side) -> String {
        switch effectiveLayers {
        case .all: "Keepout"
        case .componentSide: side == .top ? "T.Keepout" : "B.Keepout"
        case .oppositeSide: side == .top ? "B.Keepout" : "T.Keepout"
        }
    }
}

/// A footprint keepout where one placement puts it on the board.
public struct PCBFootprintKeepout: Sendable, Hashable {
    public var componentID: ComponentID
    public var keepoutID: String
    /// Board coordinates and layer. Its ID is derived from the component and keepout,
    /// and names no polygon of the project.
    public var polygon: PCBPolygon
}

public extension PCBPlacement {
    func boardKeepout(_ keepout: FootprintKeepout) -> PCBFootprintKeepout {
        let id = PolygonID(rawValue: "poly_fp_\(componentID.rawValue)_\(keepout.id)") ?? .generated()
        return .init(componentID: componentID, keepoutID: keepout.id,
                     polygon: .init(id: id, layer: keepout.boardLayer(side: side), boundary: keepout.boundary.map(boardPoint(for:)),
                                    keepoutScope: keepout.scope))
    }
}

public extension Project {
    /// Every placed footprint keepout, in placement order. A footprint keepout applies to
    /// everything on the board but its own part: other parts' copper and bodies, tracks,
    /// vias and pours.
    func footprintKeepouts() -> [PCBFootprintKeepout] {
        let keepouts = Dictionary(footprints.compactMap { footprint in
            footprint.keepouts.flatMap { $0.isEmpty ? nil : (footprint.id, $0.filter(\.problems.isEmpty)) }
        }, uniquingKeysWith: { first, _ in first })
        guard !keepouts.isEmpty else { return [] }
        return pcbPlacements.flatMap { placement in
            (keepouts[placement.footprintID] ?? []).map(placement.boardKeepout)
        }
    }
}

public extension Project {
    var pcbPolygons: [PCBPolygon] {
        get { polygons ?? [] }
        set { polygons = newValue.isEmpty ? nil : newValue }
    }
    var polygonLayers: [String] {
        copperLayers + ["T.Silk", "B.Silk", "T.Mask", "B.Mask", "Keepout"] + copperLayers.map(PCBPolygon.keepoutLayer) + [PCBPolygon.cutoutLayer]
    }
    /// Openings milled through the board, in drawing order.
    var boardCutouts: [PCBPolygon] { pcbPolygons.filter { $0.kind == .cutout } }
    /// Board material: the outline less its cutouts; nil without an outline.
    func boardMaterial() throws -> PCBPolygonGeometry? {
        guard let outline = pcbBoard?.outline.flattened, outline.count >= 3 else { return nil }
        let board = try PCBPolygonGeometry.polygon(outline)
        let cutouts = try boardCutouts.map { try PCBPolygonGeometry.polygon($0.flattened) }
        return cutouts.isEmpty ? board : try board.subtracting(.union(cutouts))
    }
    func polygonClearance(between first: NetID?, and second: NetID?) -> Double {
        let rules = constraints.dfm ?? .standard
        return max(rules.effectivePolygonClearance.siValue, rules.minClearance.siValue,
                   routingClearance(for: first), routingClearance(for: second))
    }
}
