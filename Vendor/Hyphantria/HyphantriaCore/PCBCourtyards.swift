import Foundation

public extension FootprintMounting {
    var problems: [String] {
        var result: [String] = []
        if let height = heightAboveBoard?.siValue, !height.isFinite || height <= 0 {
            result.append("Mounting height above the PCB must be finite and positive")
        }
        let limits = [heightAboveBoardMinimum, heightAboveBoardMaximum].compactMap { $0?.siValue }
        if limits.contains(where: { !$0.isFinite || $0 <= 0 }) || heightAboveBoard == nil && !limits.isEmpty
            || heightAboveBoardMinimum.map({ $0.siValue > heightAboveBoard?.siValue ?? .infinity }) == true
            || heightAboveBoardMaximum.map({ $0.siValue < heightAboveBoard?.siValue ?? -.infinity }) == true {
            result.append("Mounting height limits must be positive and contain the height above the PCB")
        }
        if let edge = boardEdge, !edge.start.isFinite || !edge.end.isFinite || edge.start == edge.end
            || [edge.start.x.siValue, edge.start.y.siValue, edge.end.x.siValue, edge.end.y.siValue].contains(where: { abs($0) > 10 }) {
            result.append("A mounting board edge needs two distinct finite points")
        }
        for ring in cutouts ?? [] {
            do { try PCBPolygon(layer: PCBPolygon.outlineLayer, boundary: ring).validateGeometry() }
            catch { result.append("Invalid mounting cutout: \(error)") }
        }
        return result
    }

}
