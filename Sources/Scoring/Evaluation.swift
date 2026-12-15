import BoardModel

/// One metric measured on one object, before the rubric turns it into a score.
struct Measurement {
    var metric: String
    var value: Double
    /// What the value is compared with, in words (for example "estimate 20.3 mm").
    var reference: String?
    /// False when the metric applies but the data to judge it is missing; it then lowers coverage.
    var assessable: Bool = true
    var reason: String?
    /// Where the problems are, worst or first first. Empty for whole-object values.
    var locations: [Location] = []
    var message: String
}

/// An object a category scores (a net or a part) and its measurements.
struct ObjectEvaluation {
    var kind: String
    var name: String
    var weight: Double
    var measurements: [Measurement]
    /// True when the weight rests on inferred (not user-confirmed) design intent.
    var inferredIntent = false
    /// The key to look up in the rubric's importance table, when the evaluator knows better than the intent entry
    /// (a heat source's class taken from the nets on its pads).
    var weightKey: String?
    /// Used for findings whose measurement has no location of its own.
    var location: Location?
    var id: String { "\(kind):\(name)" }
}

protocol CategoryEvaluator {
    static var id: String { get }
    static func evaluate(_ index: BoardIndex, rubric: CategoryRubric) throws -> [ObjectEvaluation]
}

enum Evaluators {
    /// Categories this build measures. The rest of the rubric's categories are reported as not assessed.
    nonisolated(unsafe) static let all: [any CategoryEvaluator.Type] = [PowerIntegrity.self, SignalIntegrity.self, Thermal.self, Placement.self, DFMMargin.self, RoutingEconomy.self, Craft.self]
}

func formatMM(_ nanometres: Double, _ decimals: Int = 1) -> String {
    if decimals == 0 { return String(Int((nanometres / 1e6).rounded())) }
    let s = (nanometres / 1e6 * pow10(decimals)).rounded() / pow10(decimals)
    return String(describing: s)
}

private func pow10(_ n: Int) -> Double { (0..<n).reduce(1.0) { a, _ in a * 10 } }

func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
