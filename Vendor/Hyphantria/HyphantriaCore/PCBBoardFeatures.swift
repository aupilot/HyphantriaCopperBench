import Foundation

public struct MountingHoleID: StableIdentifier {
    public static let prefix = "hole_"
    public let rawValue: String
    public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue }
}

public struct FiducialID: StableIdentifier {
    public static let prefix = "fid_"
    public let rawValue: String
    public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue }
}

/// A drilled hole that belongs to the board, not to a component: it has no
/// designator, BoM line or pick-and-place line.
public struct PCBMountingHole: Codable, Hashable, Sendable, Identifiable {
    public var id: MountingHoleID
    public var position: PCBPoint
    public var holeDiameter: Length
    /// A plated hole carries a copper ring on every layer and may join a net.
    public var plated: Bool
    /// Plated only: the copper ring's outer diameter on the top layer.
    public var padDiameter: Length?
    /// Plated only: the ring on the bottom layer and on every inner layer; nil repeats the top.
    public var bottomPadDiameter: Length?
    public var innerPadDiameter: Length?
    /// Plated only, and optional.
    public var netID: NetID?
    /// Unplated only: the copper-free circle kept on every layer.
    public var keepoutDiameter: Length?
    /// Nil: the board house's standard tolerance.
    public var tolerance: HoleTolerance?
    private var locked: Bool?
    /// The circle no foreign copper may enter: the widest pad when plated, else the keepout.
    public var clearDiameter: Length { (plated ? PadStackLayer.allCases.compactMap(padDiameter(on:)).max { $0.siValue < $1.siValue } : keepoutDiameter) ?? holeDiameter }
    /// A plated hole's copper diameter on one layer of its stack; nil when unplated.
    public func padDiameter(on layer: PadStackLayer) -> Length? {
        guard plated else { return nil }
        let top = padDiameter ?? holeDiameter
        switch layer {
        case .top: return top
        case .inner: return innerPadDiameter ?? top
        case .bottom: return bottomPadDiameter ?? top
        }
    }
    /// A plated hole's copper diameter on a board copper layer such as "In1.Cu"; nil when unplated.
    public func padDiameter(onBoardLayer layer: String) -> Length? {
        padDiameter(on: layer == "T.Cu" ? .top : layer == "B.Cu" ? .bottom : .inner)
    }
    /// The bare copper a mask opening exposes on one side: the pad when plated, else the hole.
    public func maskCopperDiameter(top: Bool) -> Length { padDiameter(on: top ? .top : .bottom) ?? holeDiameter }
    func problems(in project: Project) -> [String] {
        var result: [String] = []
        let hole = holeDiameter.siValue
        if !position.isFinite || !hole.isFinite || hole <= 0 { result.append("A mounting hole needs a finite position and a positive hole") }
        if plated {
            if let pad = padDiameter?.siValue { if !pad.isFinite || pad <= hole { result.append("A plated hole's pad must be wider than its hole") } }
            else { result.append("A plated hole needs a pad diameter") }
            for (name, pad) in [("bottom", bottomPadDiameter), ("inner", innerPadDiameter)] {
                if let pad = pad?.siValue, !pad.isFinite || pad <= hole { result.append("A plated hole's \(name) pad must be wider than its hole") }
            }
            if keepoutDiameter != nil { result.append("Only unplated holes have a keepout") }
            if let netID, !project.nets.contains(where: { $0.id == netID }) { result.append("Net \(netID.rawValue) does not exist") }
        } else {
            if let keepout = keepoutDiameter?.siValue, !keepout.isFinite || keepout < hole { result.append("An unplated hole's keepout must be at least its hole") }
            if padDiameter != nil || bottomPadDiameter != nil || innerPadDiameter != nil || netID != nil { result.append("Only plated holes have a pad and a net") }
            if tolerance?.isPressFit == true { result.append("Only plated holes can be press-fit") }
        }
        if let tolerance, !(tolerance.plus.siValue >= 0 && tolerance.minus.siValue >= 0 && tolerance.minus.siValue < hole) {
            result.append("A hole's tolerance limits must be positive, and the minus limit smaller than the hole")
        }
        return result
    }
}

/// An optical alignment mark for assembly: bare copper in a wider solder-mask
/// opening, with no net.
public struct PCBFiducial: Codable, Hashable, Sendable, Identifiable {
    public var id: FiducialID
    public var position: PCBPoint
    public var side: PCBPlacement.Side
    public var copperDiameter: Length
    public var maskDiameter: Length
    private var locked: Bool?
    public var copperLayer: String { side == .top ? "T.Cu" : "B.Cu" }
    var problems: [String] {
        let copper = copperDiameter.siValue, mask = maskDiameter.siValue
        guard position.isFinite, copper.isFinite, mask.isFinite, copper > 0 else { return ["A fiducial needs a finite position and positive copper"] }
        return mask > copper ? [] : ["A fiducial's mask opening must be wider than its copper"]
    }
}

public struct PCBGraphicID: StableIdentifier {
    public static let prefix = "gfx_"
    public let rawValue: String
    public init?(rawValue: String) { guard rawValue.hasPrefix(Self.prefix), rawValue.count > Self.prefix.count else { return nil }; self.rawValue = rawValue }
}

/// A board text's outline font. Omitted on older projects, which use regular Arial.
public struct PCBTextFont: Codable, Hashable, Sendable {
    public var name: String
    public var bold: Bool
    public var italic: Bool
}

/// Editable board artwork. Closed contours and polylines can include circular arcs.
public struct PCBGraphic: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case line, text, region }
    /// Editor-only artwork; never a physical board or fabrication layer.
    public static let scrapbookLayer = "Scrapbook"
    public static let layers = ["T.Silk", "B.Silk", "T.Mask", "B.Mask", scrapbookLayer]
    public var id: PCBGraphicID
    public var kind: Kind
    public var layer: String
    public var netID: NetID?
    /// A line's vertices; a text's one point is the centre of its letters.
    public var points: [PCBPoint]
    /// DXF-style bulge per line vertex (see `PCBArcGeometry`); nil means straight.
    public var bulges: [Double]?
    /// Stroke width. A closed region with no width is filled.
    public var width: Length?
    public var text: String?
    public var font: PCBTextFont?
    /// Additional mirroring relative to the layer's normal reading direction.
    public var mirrored: Bool?
    /// Letter height of a text.
    public var height: Length?
    /// Counter-clockwise, about the text's centre. Text on the bottom reads from below.
    public var rotationDegrees: Double?
    private var locked: Bool?

    // CopperBench: silk glyph outlines (CoreText) are not built; text has no copper geometry.

    public func geometry() throws -> PCBPolygonGeometry {
        if kind == .text { return PCBPolygonGeometry() }
        if let width { return try .stroke(path, width: width.siValue) }
        return try .polygon(path)
    }
    public func bulge(at index: Int) -> Double { bulges?.indices.contains(index) == true ? bulges![index] : 0 }
    /// One edge of a line with its arc replaced by chords.
    public func segmentPath(_ index: Int) -> [PCBPoint] {
        let a = points[index], b = points[index + 1], bulge = bulge(at: index)
        // The closing edge b → a is straight, so the ring is the arc from a to b.
        return bulge == 0 ? [a, b] : PCBArcGeometry.flatten([a, b], bulges: [bulge, 0])
    }
    /// The line with its arcs replaced by chords, as an open polyline.
    public var path: [PCBPoint] {
        if kind == .region {
            let ring = PCBArcGeometry.flatten(points, bulges: bulges)
            if width != nil, let first = ring.first { return ring + [first] }
            return ring
        }
        guard kind == .line, points.count > 1, bulges != nil else { return points }
        return points.indices.dropLast().flatMap { segmentPath($0).dropLast() } + [points[points.count - 1]]
    }
    func problems(in project: Project) -> [String] {
        guard project.artworkLayers.contains(layer) else { return ["Board artwork needs an editable artwork layer"] }
        if let netID, !project.copperLayers.contains(layer) || !project.nets.contains(where: { $0.id == netID }) {
            return ["Board artwork can use an existing net on a copper layer"]
        }
        guard points.allSatisfy(\.isFinite) else { return ["Board graphics need finite points"] }
        switch kind {
        case .region:
            var result: [String] = []
            do { try PCBPolygon(layer: layer, boundary: points, bulges: bulges).validateGeometry() }
            catch { result.append("A closed artwork shape needs a valid boundary") }
            if let width, !width.siValue.isFinite || width.siValue <= 0 { result.append("Artwork outlines need a positive width") }
            return result
        case .line:
            var result: [String] = []
            if points.count < 2 { result.append("A board line needs at least two points") }
            if let width = width?.siValue { if !width.isFinite || width <= 0 { result.append("A board line needs a positive width") } }
            else { result.append("A board line needs a width") }
            if let bulges, bulges.count != points.count || !bulges.allSatisfy(\.isFinite) { result.append("Board line arcs need one finite bulge per vertex") }
            if text != nil || height != nil || font != nil || mirrored != nil { result.append("Only board text has letters") }
            return result
        case .text:
            var result: [String] = []
            if points.count != 1 { result.append("Board text has one position") }
            if (text ?? "").trimmingCharacters(in: .whitespaces).isEmpty { result.append("Board text needs letters") }
            if let height = height?.siValue { if !height.isFinite || height <= 0 { result.append("Board text needs a positive height") } }
            else { result.append("Board text needs a height") }
            if rotationDegrees?.isFinite == false { result.append("Board text rotation must be finite") }
            if let font, font.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append("Board text needs a font name") }
            if bulges != nil || width != nil { result.append("Board text has no line width or arcs") }
            return result
        }
    }
}

public extension Project {
    var artworkLayers: [String] { copperLayers + PCBGraphic.layers }

    var pcbGraphics: [PCBGraphic] {
        get { graphics ?? [] }
        set { graphics = newValue.isEmpty ? nil : newValue }
    }
    var pcbHoles: [PCBMountingHole] {
        get { holes ?? [] }
        set { holes = newValue.isEmpty ? nil : newValue }
    }
    var pcbFiducials: [PCBFiducial] {
        get { fiducials ?? [] }
        set { fiducials = newValue.isEmpty ? nil : newValue }
    }
}
