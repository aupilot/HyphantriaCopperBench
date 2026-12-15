import BoardModel
import Foundation

/// Values the stackup may leave out, from the rubric.
public struct PhysicalDefaults: Sendable, Equatable {
    public var boardThickness: Double   // mm
    public var copper: Double           // µm
    public var plating: Double          // µm
    public static let standard = PhysicalDefaults(boardThickness: 1.6, copper: 35, plating: 25)
}

/// The board's physical build: layer heights, copper and plating thickness, and the formulas that turn copper geometry
/// into resistance, thermal conductance and temperature rise. Lengths in, SI out: geometry stays in nanometres,
/// every result is in ohms, W/K or kelvin. Whatever the stackup does not declare comes from the rubric, and is listed.
struct Physical {
    static let resistivity = 1.72e-8        // Ω·m, copper at 20 °C
    static let conductivity = 390.0         // W/(m·K), copper
    static let metre = 1e-9                 // one nanometre in metres

    let boardThickness: Double              // m
    let copper: [String: Double]            // m, by layer
    let height: [String: Double]            // m below the top surface, by layer
    let plating: Double                     // m
    let outer: Set<String>
    /// What had to be assumed, in words, for the report.
    let assumptions: [String]

    init(board: Board, defaults: PhysicalDefaults) {
        var assumed: [String] = []
        let layers = board.copperLayers
        let stack = board.stackup
        if let t = stack?.totalThickness, t > 0 {
            boardThickness = Double(t) * Self.metre
        } else {
            boardThickness = defaults.boardThickness * 1e-3
            assumed.append("board thickness \(trimmed(defaults.boardThickness)) mm")
        }
        var copper: [String: Double] = [:], missingCopper = false
        for layer in layers {
            if let t = stack?.copperThickness[layer], t > 0 { copper[layer] = Double(t) * Self.metre } else {
                copper[layer] = defaults.copper * 1e-6; missingCopper = true
            }
        }
        if missingCopper { assumed.append("copper \(trimmed(defaults.copper)) µm") }
        self.copper = copper
        plating = defaults.plating * 1e-6
        assumed.append("via plating \(trimmed(defaults.plating)) µm")

        // Heights: copper and dielectric thicknesses stacked from the top when the stackup gives them all, or all but
        // one, which the board thickness then fixes (a core whose thickness is left to the fabricator's build);
        // otherwise copper layers spread evenly through the board.
        var height: [String: Double] = [:]
        var dielectrics = (stack?.dielectrics ?? []).map { $0.thickness.map { Double($0) * Self.metre } }
        if dielectrics.count == layers.count - 1, dielectrics.filter({ $0 == nil }).count == 1, let t = stack?.totalThickness, t > 0 {
            let rest = Double(t) * Self.metre - layers.reduce(0) { $0 + copper[$1]! } - dielectrics.compactMap { $0 }.reduce(0, +)
            if rest > 0 { dielectrics[dielectrics.firstIndex { $0 == nil }!] = rest }
        }
        if layers.count >= 2, dielectrics.count == layers.count - 1, dielectrics.allSatisfy({ $0 != nil }) {
            var z = 0.0
            for (i, layer) in layers.enumerated() {
                height[layer] = z
                z += copper[layer]!
                if i < dielectrics.count { z += dielectrics[i]! }
            }
        } else {
            for (i, layer) in layers.enumerated() {
                height[layer] = layers.count > 1 ? boardThickness * Double(i) / Double(layers.count - 1) : 0
            }
            if layers.count > 2 { assumed.append("inner layers evenly spaced") }
        }
        self.height = height
        outer = Set([layers.first, layers.last].compactMap { $0 })
        assumptions = assumed
    }

    func copperThickness(_ layer: String) -> Double { copper[layer] ?? copper.values.first ?? 35e-6 }

    /// Ohms per square of copper on a layer.
    func sheetResistance(_ layer: String) -> Double { Self.resistivity / copperThickness(layer) }

    /// Vertical distance between two layers, nm.
    func span(_ a: String, _ b: String) -> Double { abs((height[a] ?? 0) - (height[b] ?? 0)) / Self.metre }

    func trackResistance(length nm: Double, width wnm: Double, layer: String) -> Double {
        guard wnm > 0 else { return .infinity }
        return Self.resistivity * nm * Self.metre / (wnm * Self.metre * copperThickness(layer))
    }

    /// Cross-section of a plated barrel, m².
    func barrelArea(drill dnm: Int64) -> Double {
        let r = Double(dnm) / 2 * Self.metre
        guard r > 0 else { return 0 }
        let inner = max(0, r - plating)
        return Double.pi * (r * r - inner * inner)
    }

    func barrelResistance(span nm: Double, drill: Int64) -> Double {
        let a = barrelArea(drill: drill)
        return a > 0 ? Self.resistivity * nm * Self.metre / a : .infinity
    }

    /// Thermal conductance of a via's barrel through `span`, W/K; an unfilled barrel.
    func barrelConductance(span nm: Double, drill: Int64) -> Double {
        let a = barrelArea(drill: drill)
        return nm > 0 ? Self.conductivity * a / (nm * Self.metre) : 0
    }

    /// Spreading resistance across a pour between two contacts `distance` apart, each of size `contact`:
    /// (R□/π)·ln(1 + d/a), the resistance between two small contacts on a wide sheet.
    func pourResistance(distance nm: Double, contact: Double, layer: String) -> Double {
        sheetResistance(layer) / Double.pi * log(1 + nm / max(contact, 1))
    }

    /// IPC-2221 temperature rise of a conductor of cross-section `area` (m²) carrying `current` (A):
    /// I = k·ΔT^0.44·A^0.725 with A in mil², k = 0.048 on outer layers and 0.024 inside.
    func temperatureRise(current: Double, area: Double, outerLayer: Bool) -> Double {
        guard current > 0 else { return 0 }
        guard area > 0 else { return .infinity }
        let mil2 = area / (25.4e-6 * 25.4e-6)
        let k = outerLayer ? 0.048 : 0.024
        return pow(current / (k * pow(mil2, 0.725)), 1 / 0.44)
    }
}

func trimmed(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(x) }
