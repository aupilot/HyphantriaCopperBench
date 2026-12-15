import Foundation
import Synchronization

/// Optional authored symbol geometry in the existing schematic coordinate system.
/// Terminals reference logical ports; editing graphics never renumbers package pins.
public struct SymbolDrawing: Codable, Hashable, Sendable {
    public var pins: [SymbolPin]
    public var graphics: [SymbolGraphic]
}

/// A drawn pin of a logical port. A symbol may draw one port several times, as
/// datasheets draw a chip's GND pins; every copy is the same electrical port.
public struct SymbolPin: Codable, Hashable, Sendable {
    public var portID: LogicalPortID
    public var terminal: SchematicPoint
    public var body: SchematicPoint
    public var label: SchematicPoint
    /// The physical pin a repeated copy stands for, shown as its number when the
    /// component's part maps that pin to the port. Copies without one take the
    /// port's remaining pins in drawing order.
    public var packagePin: PackagePinID?
}

public struct SymbolGraphic: Codable, Hashable, Sendable {
    /// `region` is footprint artwork only: a filled area bounded by `FootprintGraphic.outline`.
    public enum Kind: String, Codable, CaseIterable, Sendable { case line, rectangle, circle, arc, text, region }
    public var id: String
    public var kind: Kind
    public var text: String?
    public var textHeight: Double?
    /// Rectangle corners; line endpoints; circle center and a point on its radius.
    public var start: SchematicPoint
    public var end: SchematicPoint
}

public extension Project {
    func libraryGeometryIssues() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        for package in packages {
            if let body = package.body {
                let dimensions = [body.width, body.length] + [body.height, body.widthMinimum, body.widthMaximum, body.lengthMinimum,
                                                              body.lengthMaximum, body.heightMinimum, body.heightMaximum,
                                                              body.diameter, body.key?.width, body.key?.length].compactMap { $0 }
                if dimensions.contains(where: { !$0.siValue.isFinite || $0.siValue <= 0 }) || body.key.map({ !$0.angle.isFinite || body.diameter == nil }) == true {
                    issues.append(.init(.invalidGeometry, object: package.id.rawValue, message: "Package body dimensions must be finite and positive, and only a round body has a key"))
                }
                for (nominal, lower, upper) in [(body.width, body.widthMinimum, body.widthMaximum), (body.length, body.lengthMinimum, body.lengthMaximum)]
                    + (body.height.map { [($0, body.heightMinimum, body.heightMaximum)] } ?? []) {
                    if lower.map({ $0.siValue > nominal.siValue }) == true || upper.map({ $0.siValue < nominal.siValue }) == true {
                        issues.append(.init(.invalidGeometry, object: package.id.rawValue, message: "Package nominal dimensions must lie within their documented bounds"))
                    }
                }
            }
        }
        for device in devices {
            let drawings = device.units.compactMap { unit in
                unit.symbol.map { ($0, Set(unit.ports.map(\.id))) }
            } + (device.symbol.map { [($0, device.logicalPortIDs)] } ?? [])
            for (drawing, ports) in drawings {
                issues += drawing.validationIssues(ports: ports, object: device.id.rawValue)
            }
        }
        for component in components {
            guard let drawing = component.sheetSymbolDrawing else { continue }
            if component.referencedSheetID == nil {
                issues.append(.init(.invalidGeometry, object: component.id.rawValue, message: "Sheet artwork requires a sheet instance"))
            }
            // Stale port IDs are allowed: changing the source sheet's port set
            // makes device(for:) use its complete generated symbol instead.
            issues += drawing.validationIssues(ports: nil, object: component.id.rawValue)
        }
        return issues
    }

}

/// Physical footprint artwork. Coordinates and stroke widths retain explicit units.
public struct FootprintGraphic: Codable, Hashable, Sendable {
    public var id: String
    public var layer: FootprintLayer
    public var kind: SymbolGraphic.Kind
    public var text: String?
    public var textHeight: Length?
    public var start: PCBPoint
    public var end: PCBPoint
    public var width: Length
    /// A region's closed boundary in footprint coordinates, straight and arc edges, as a custom
    /// pad's (a documented stencil aperture round a hole: Würth 9774080360R). `start` and `end`
    /// are then the corners of its bounds.
    public var outline: [PadOutlineEdge]?
    /// A region's boundary as a polygon, arcs sampled; empty for any other kind.
    public var regionPoints: [PCBPoint] { kind == .region ? (outline ?? []).flatMap { $0.flattened().dropLast() } : [] }
}

/// Inner copper only shows through-hole pads; artwork belongs to silk, paste or mask.
public enum FootprintLayer: String, Codable, CaseIterable, Sendable {
    case topCopper = "top_copper", innerCopper = "inner_copper", bottomCopper = "bottom_copper"
    case topSilk = "top_silk", bottomSilk = "bottom_silk"
    case topPaste = "top_paste", bottomPaste = "bottom_paste"
    case topMask = "top_mask", bottomMask = "bottom_mask"
    public var isTop: Bool { [.topCopper, .topSilk, .topPaste, .topMask].contains(self) }
    public var isCopper: Bool { self == .topCopper || self == .innerCopper || self == .bottomCopper }
    public var isPaste: Bool { self == .topPaste || self == .bottomPaste }
    public var isMask: Bool { self == .topMask || self == .bottomMask }
}

public extension FootprintPad {
    /// The component-side board layer; the only copper layer of an SMD pad.
    func boardCopperLayer(placement: PCBPlacement) -> String {
        if let inner = placement.copperLayer { return inner }
        return ((copperSide ?? .top) == placement.side) ? "T.Cu" : "B.Cu"
    }
    /// Through-hole pads have copper on every copper layer, a mask opening on both
    /// sides, and paste (when enabled) on the component side only.
    func appears(on layer: FootprintLayer) -> Bool {
        guard hasCopper else { return false }
        let onTop = (copperSide ?? .top) == .top
        if layer == .innerCopper { return kind == .throughHole && hasCopper(on: .inner) }
        if layer.isMask && maskEnabled == false { return false }
        if layer.isCopper && kind == .throughHole { return hasCopper(on: layer.isTop ? .top : .bottom) }
        if layer.isCopper || layer.isMask { return kind == .throughHole || layer.isTop == onTop }
        return layer.isPaste && (pasteEnabled ?? (kind == .smd)) && layer.isTop == onTop
    }
    /// This pad's copper on one board layer of a placement, nil where it has none.
    /// A bottom placement puts the footprint's top copper on B.Cu.
    func copper(onBoardLayer layer: String, placement: PCBPlacement) -> FootprintPad? {
        guard hasCopper, layer.hasSuffix(".Cu") else { return nil }
        guard kind == .throughHole else { return layer == boardCopperLayer(placement: placement) ? self : nil }
        let stack: PadStackLayer = switch layer {
        case "T.Cu": placement.side == .top ? .top : .bottom
        case "B.Cu": placement.side == .top ? .bottom : .top
        default: .inner
        }
        return hasCopper(on: stack) ? onLayer(stack) : nil
    }
    func effectiveMaskExpansion(boardExpansion: Length) -> Length {
        let preference = maskExpansion ?? boardExpansion
        return maskRule?.expansion(for: preference) ?? preference
    }
    /// The opening's base geometry and signed offset. A separately dimensioned
    /// mask shape retains its outline; otherwise the opening follows copper.
    func maskOpening(on layer: FootprintLayer, boardExpansion: Length) -> (copper: FootprintPad, expansion: Double)? {
        guard layer.isMask, appears(on: layer) else { return nil }
        var copper = kind == .throughHole ? onLayer(layer.isTop ? .top : .bottom) : self
        copper.drill = nil
        let expansion = effectiveMaskExpansion(boardExpansion: boardExpansion).siValue
        if let maskShape {
            copper.shape = maskShape.shape; copper.width = maskShape.width; copper.height = maskShape.height
            copper.cornerRadiusRatio = maskShape.cornerRadiusRatio; copper.outline = maskShape.outline
            return (copper, expansion - (maskReferenceExpansion?.siValue ?? 0))
        }
        return (copper, expansion)
    }

    func maskOpeningProblems(boardExpansion: Length) -> [String] {
        for layer in [FootprintLayer.topMask, .bottomMask] {
            guard let opening = maskOpening(on: layer, boardExpansion: boardExpansion) else { continue }
            let shape = opening.copper, e = opening.expansion
            guard e.isFinite else { return ["Solder-mask expansion must be finite"] }
            guard min(shape.width.siValue, shape.height.siValue) + 2 * e > 0 else {
                return ["Solder-mask expansion must leave a positive opening"]
            }
            if e < 0, shape.geometryProblems.isEmpty,
               let polygon = try? PCBPolygonGeometry.polygon(shape.copperBoundary(tolerance: PCBPolygonGeometry.curveTolerance)),
               let inset = try? polygon.offset(e), inset.isEmpty {
                return ["Solder-mask overlap removes the entire opening"]
            }
        }
        return []
    }
}

public extension FootprintDefinition {
    /// Copper contacts on a common layer. The caller decides whether the two
    /// package pins are electrically the same connection.
    func contactingPadPairs() -> [(FootprintPadID, FootprintPadID)] {
        // Validation asks this of every footprint on every edit, while footprints
        // rarely change, so answers are kept by pad set.
        if let cached = Self.contactingPairsCache.withLock({ $0[pads] }) { return cached }
        let pairs = computedContactingPadPairs()
        Self.contactingPairsCache.withLock { cache in
            if cache.count > 4096 { cache.removeAll() }
            cache[pads] = pairs
        }
        return pairs
    }
    private static let contactingPairsCache = Mutex<[[FootprintPad]: [(FootprintPadID, FootprintPadID)]]>([:])

    private func computedContactingPadPairs() -> [(FootprintPadID, FootprintPadID)] {
        let outlines = pads.map(\.footprintOutlines)
        return pads.indices.flatMap { i in
            pads.indices.filter { $0 > i }.compactMap { j in
                let a = pads[i], b = pads[j]
                guard hypot(a.position.x.siValue - b.position.x.siValue,
                            a.position.y.siValue - b.position.y.siValue) <= a.boundingRadius + b.boundingRadius + 1e-9,
                      Self.copperGap(outlines[i], outlines[j]) <= 1e-9 else { return nil }
                return (a.id, b.id)
            }
        }
    }


    /// The least distance between two pads' copper on any layer they share.
    private static func copperGap(_ a: [PadStackLayer: [PCBPoint]], _ b: [PadStackLayer: [PCBPoint]]) -> Double {
        a.compactMap { layer, outline in b[layer].map { distance(outline, $0) } }.min() ?? .infinity
    }

    /// Zero when the outlines touch, overlap or nest.
    private static func distance(_ a: [PCBPoint], _ b: [PCBPoint]) -> Double {
        guard let first = a.first, let other = b.first else { return .infinity }
        if FootprintPad.contains(first, in: b) || FootprintPad.contains(other, in: a) { return 0 }
        func xy(_ p: PCBPoint) -> (Double, Double) { (p.x.siValue, p.y.siValue) }
        var best = Double.infinity
        for i in a.indices {
            for k in b.indices {
                best = min(best, FootprintPad.segmentDistance(xy(a[i]), xy(a[(i + 1) % a.count]), xy(b[k]), xy(b[(k + 1) % b.count])))
            }
        }
        return best
    }
}

private extension FootprintPad {
    /// Copper outlines by layer, in footprint coordinates.
    var footprintOutlines: [PadStackLayer: [PCBPoint]] {
        let layers: [PadStackLayer] = kind == .throughHole ? PadStackLayer.allCases.filter(hasCopper(on:)) : [(copperSide ?? .top) == .top ? .top : .bottom]
        return Dictionary(uniqueKeysWithValues: layers.map { layer in
            (layer, (kind == .throughHole ? onLayer(layer) : self).copperBoundary().map { point in
                let p = rotated(point)
                return PCBPoint(x: .init(siValue: position.x.siValue + p.x.siValue), y: .init(siValue: position.y.siValue + p.y.siValue))
            })
        })
    }
}

private extension SymbolDrawing {
    func validationIssues(ports: Set<LogicalPortID>?, object: String) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        func issue(_ message: String) {
            issues.append(.init(.invalidGeometry, object: object, message: message))
        }
        if ports.map({ Set(self.pins.map(\.portID)) != $0 }) == true {
            issue("Authored symbols must draw every logical port")
        }
        let copies = Dictionary(grouping: self.pins, by: \.portID).values.filter { $0.count > 1 }
        if copies.contains(where: { Set($0.map(\.terminal)).count != $0.count }) {
            issue("Copies of a repeated pin must have distinct terminals")
        }
        if Set(self.graphics.map(\.id)).count != self.graphics.count || self.graphics.contains(where: { $0.id.isEmpty }) {
            issue("Symbol graphic IDs must be nonempty and unique within the device")
        }
        let points = self.pins.flatMap { [$0.terminal, $0.body, $0.label] }
            + self.graphics.flatMap { [$0.start, $0.end] }
        if points.contains(where: { !$0.x.isFinite || !$0.y.isFinite || abs($0.x) > 1_000_000 || abs($0.y) > 1_000_000 }) {
            issue("Symbol coordinates must be finite and within the supported drawing extent")
        }
        for graphic in self.graphics {
            if graphic.kind == .text, (graphic.text ?? "").isEmpty || graphic.textHeight.map({ !$0.isFinite || $0 <= 0 }) == true {
                issue("Symbol text needs content and a finite positive height")
            }
            if (graphic.kind != .text && graphic.start == graphic.end) || (graphic.kind == .rectangle && (graphic.start.x == graphic.end.x || graphic.start.y == graphic.end.y)) {
                issue("Symbol graphics must have nonzero extent")
            }
        }
        return issues
    }
}
