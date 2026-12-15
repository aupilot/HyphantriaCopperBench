import CopperHash
import CopperJSON
import Intent

public enum RubricError: Error, CustomStringConvertible {
    case invalid(String)
    public var description: String {
        switch self { case .invalid(let why): "invalid rubric: \(why)" }
    }
}

/// A piecewise-linear map from a measured value to a 0–10 score, flat beyond its end anchors.
public struct Curve: Sendable, Equatable {
    public var anchors: [(x: Double, score: Double)]

    public init(_ anchors: [(Double, Double)]) { self.anchors = anchors.map { (x: $0.0, score: $0.1) } }

    public static func == (a: Curve, b: Curve) -> Bool {
        a.anchors.count == b.anchors.count && zip(a.anchors, b.anchors).allSatisfy { $0.x == $1.x && $0.score == $1.score }
    }

    public func callAsFunction(_ x: Double) -> Double {
        guard let first = anchors.first, let last = anchors.last else { return 0 }
        if x <= first.x { return first.score }
        if x >= last.x { return last.score }
        for (a, b) in zip(anchors, anchors.dropFirst()) where x <= b.x {
            return a.score + (b.score - a.score) * (x - a.x) / (b.x - a.x)
        }
        return last.score
    }
}

public struct MetricRubric: Sendable {
    public var id: String
    public var name: String
    public var unit: String
    public var weight: Double
    public var curve: Curve
}

public struct CategoryRubric: Sendable {
    public var id: String
    public var name: String
    public var weight: Double
    public var metrics: [MetricRubric]
    public var parameters: [String: Double]
    /// How much each object counts in the category, from its design intent. Nil: every object counts 1.
    public var objectWeights: ObjectWeights? = nil

    public func metric(_ id: String) throws -> MetricRubric {
        guard let m = metrics.first(where: { $0.id == id }) else { throw RubricError.invalid("\(self.id) has no metric \(id)") }
        return m
    }
    public func parameter(_ name: String) throws -> Double {
        guard let v = parameters[name] else { throw RubricError.invalid("\(id) has no parameter \(name)") }
        return v
    }
}

/// Object weight = importance from the object's intent × its confidence. Only categories whose metrics depend on
/// intent use it, so that one weak guess cannot sink the board.
public struct ObjectWeights: Sendable {
    public enum Basis: String, Sendable {
        case netRole = "net_role", currentClass = "current_class"
        /// Keys the evaluator gives its objects (a fab rule, a placement object type).
        case objectType = "object_type"
    }
    public var basis: Basis
    /// Importance by role, current class or object type; keys are NetRole or CurrentClass raw values, or the evaluator's own.
    public var weights: [String: Double]
    public var defaultWeight: Double
    public var timesConfidence: Bool
}

/// Fabrication limits for the rules a board does not declare, mm. The report names the profile when it fills a rule.
public struct FabProfile: Sendable, Equatable {
    public var name: String
    public var clearance: Double
    public var trackWidth: Double
    public var holeToCopper: Double
    public var annularRing: Double
    public var holeToHole: Double
    public var copperToEdge: Double
    /// What most fabs offer as their fine option.
    public static let genericFine = FabProfile(name: "generic-fine", clearance: 0.1, trackWidth: 0.1, holeToCopper: 0.2,
                                               annularRing: 0.1, holeToHole: 0.4, copperToEdge: 0.2)
}

/// Everything that turns measurements into scores. A report names the rubric version it used;
/// changing any value means a new version.
public struct Rubric: Sendable {
    public var version: String
    /// SHA-256 of the rubric text, so two reports can tell whether they used the same file.
    public var sha256: String
    public var p: Double
    public var floor: Double
    public var findingThreshold: Double
    public var majorBelow: Double
    public var minorBelow: Double
    public var completionFactor: Curve
    public var thermalPadMinArea: Double
    /// How far from a hot pad a via of its net still counts as thermal, mm.
    public var thermalViaReach: Double = 0
    /// Board, copper and plating thickness used where the stackup says nothing.
    public var physical: PhysicalDefaults = .standard
    /// The current that stands for each current class in estimates, A.
    public var classCurrents: [CurrentClass: Double] = Rubric.defaultClassCurrents
    public static let defaultClassCurrents: [CurrentClass: Double] = [.signal: 0, .under0_5A: 0.25, .from0_5To2A: 1, .from2To5A: 3, .over5A: 8]
    /// Fills the fab rules a board leaves out.
    public var fabProfile: FabProfile = .genericFine
    public var categories: [CategoryRubric]

    public func category(_ id: String) -> CategoryRubric? { categories.first { $0.id == id } }

    public static func load(_ text: String) throws -> Rubric {
        let root: JSON
        do { root = try JSON.parse(text) } catch { throw RubricError.invalid("\(error)") }
        func number(_ value: JSON?, _ path: String) throws -> Double {
            guard let d = value?.double, d.isFinite else { throw RubricError.invalid("\(path) must be a number") }
            return d
        }
        func string(_ value: JSON?, _ path: String) throws -> String {
            guard let s = value?.string, !s.isEmpty else { throw RubricError.invalid("\(path) must be a non-empty string") }
            return s
        }
        func curve(_ value: JSON?, _ path: String) throws -> Curve {
            guard let points = value?.array, points.count >= 2 else { throw RubricError.invalid("\(path) needs at least two anchors") }
            var anchors: [(Double, Double)] = []
            for (i, point) in points.enumerated() {
                guard let pair = point.array, pair.count == 2 else { throw RubricError.invalid("\(path)[\(i)] must be [x, score]") }
                let x = try number(pair[0], "\(path)[\(i)][0]"), y = try number(pair[1], "\(path)[\(i)][1]")
                if let last = anchors.last, x <= last.0 { throw RubricError.invalid("\(path) anchors must increase in x") }
                anchors.append((x, y))
            }
            return Curve(anchors)
        }
        func objectWeights(_ value: JSON?, _ path: String) throws -> ObjectWeights? {
            guard let value, !value.isNull else { return nil }
            let byText = try string(value["by"], "\(path).by")
            guard let basis = ObjectWeights.Basis(rawValue: byText) else {
                throw RubricError.invalid("\(path).by must be net_role, current_class or object_type")
            }
            let keys: Set<String>? = switch basis {
            case .netRole: Set(NetRole.allCases.map(\.rawValue))
            case .currentClass: Set(CurrentClass.allCases.map(\.rawValue))
            case .objectType: nil
            }
            var weights: [String: Double] = [:]
            for (key, w) in value["weights"]?.object ?? [:] {
                if let keys, !keys.contains(key) {
                    throw RubricError.invalid("\(path).weights.\(key) is not a \(basis == .netRole ? "net role" : "current class")")
                }
                weights[key] = try number(w, "\(path).weights.\(key)")
                guard weights[key]! >= 0 else { throw RubricError.invalid("\(path).weights.\(key) must not be negative") }
            }
            let fallback = value["default"] == nil ? 1 : try number(value["default"], "\(path).default")
            return ObjectWeights(basis: basis, weights: weights, defaultWeight: fallback,
                                 timesConfidence: value["times_confidence"]?.bool ?? true)
        }

        func physicalDefaults(_ value: JSON?) throws -> PhysicalDefaults {
            guard let value, !value.isNull else { return .standard }
            let d = PhysicalDefaults(
                boardThickness: try number(value["board_thickness_mm"], "physical.board_thickness_mm"),
                copper: try number(value["copper_um"], "physical.copper_um"),
                plating: try number(value["plating_um"], "physical.plating_um"))
            guard d.boardThickness > 0, d.copper > 0, d.plating > 0 else { throw RubricError.invalid("physical values must be positive") }
            return d
        }

        func fabProfile(_ value: JSON?) throws -> FabProfile {
            guard let value, !value.isNull else { return .genericFine }
            func mm(_ key: String) throws -> Double {
                let v = try number(value[key], "fab_profile.\(key)")
                guard v > 0 else { throw RubricError.invalid("fab_profile.\(key) must be positive") }
                return v
            }
            return FabProfile(name: try string(value["name"], "fab_profile.name"), clearance: try mm("clearance_mm"),
                              trackWidth: try mm("track_width_mm"), holeToCopper: try mm("hole_to_copper_mm"), annularRing: try mm("annular_ring_mm"),
                              holeToHole: try mm("hole_to_hole_mm"), copperToEdge: try mm("copper_to_edge_mm"))
        }

        func classCurrents(_ value: JSON?) throws -> [CurrentClass: Double] {
            guard let value, !value.isNull else { return defaultClassCurrents }
            var result = defaultClassCurrents
            for (key, v) in value.object ?? [:] where key != "note" {
                guard let c = CurrentClass(rawValue: key) else { throw RubricError.invalid("class_currents_A.\(key) is not a current class") }
                result[c] = try number(v, "class_currents_A.\(key)")
            }
            return result
        }

        let version = try string(root["version"], "version")
        let p = try number(root["power_mean_p"], "power_mean_p")
        guard p < 0 else { throw RubricError.invalid("power_mean_p must be negative") }
        let floor = try number(root["floor"], "floor")
        let completion = try curve(root["completion"]?["factor"], "completion.factor")
        guard completion.anchors.allSatisfy({ (0...1).contains($0.score) }) else {
            throw RubricError.invalid("completion.factor values must lie in 0…1")
        }

        var categories: [CategoryRubric] = []
        for (ci, c) in (root["categories"]?.array ?? []).enumerated() {
            let path = "categories[\(ci)]"
            let id = try string(c["id"], "\(path).id")
            guard !categories.contains(where: { $0.id == id }) else { throw RubricError.invalid("category \(id) appears twice") }
            var metrics: [MetricRubric] = []
            for (mi, m) in (c["metrics"]?.array ?? []).enumerated() {
                let mpath = "\(id).metrics[\(mi)]"
                let metric = MetricRubric(
                    id: try string(m["id"], "\(mpath).id"), name: try string(m["name"], "\(mpath).name"),
                    unit: try string(m["unit"], "\(mpath).unit"), weight: m["weight"] == nil ? 1 : try number(m["weight"], "\(mpath).weight"),
                    curve: try curve(m["curve"], "\(mpath).curve"))
                guard metric.curve.anchors.allSatisfy({ (0...10).contains($0.score) }) else {
                    throw RubricError.invalid("\(mpath).curve scores must lie in 0…10")
                }
                metrics.append(metric)
            }
            var parameters: [String: Double] = [:]
            for (key, value) in c["parameters"]?.object ?? [:] where key != "note" {
                parameters[key] = try number(value, "\(id).parameters.\(key)")
            }
            let weight = try number(c["weight"], "\(path).weight")
            guard weight >= 0 else { throw RubricError.invalid("\(path).weight must not be negative") }
            categories.append(.init(id: id, name: try string(c["name"], "\(path).name"), weight: weight,
                                    metrics: metrics, parameters: parameters, objectWeights: try objectWeights(c["object_weights"], "\(id).object_weights")))
        }
        guard !categories.isEmpty else { throw RubricError.invalid("no categories") }

        return Rubric(
            version: version, sha256: SHA256.hex(text), p: p, floor: floor,
            findingThreshold: try number(root["finding_threshold"], "finding_threshold"),
            majorBelow: try number(root["severity"]?["major_below"], "severity.major_below"),
            minorBelow: try number(root["severity"]?["minor_below"], "severity.minor_below"),
            completionFactor: completion,
            thermalPadMinArea: try number(root["via_classes"]?["thermal_pad_min_area_mm2"], "via_classes.thermal_pad_min_area_mm2"),
            thermalViaReach: root["via_classes"]?["thermal_via_reach_mm"] == nil ? 0
                : try number(root["via_classes"]?["thermal_via_reach_mm"], "via_classes.thermal_via_reach_mm"),
            physical: try physicalDefaults(root["physical"]),
            classCurrents: try classCurrents(root["class_currents_A"]),
            fabProfile: try fabProfile(root["fab_profile"]),
            categories: categories)
    }

    /// The rubric built into this binary.
    public static func builtIn() -> Rubric {
        // The embedded text is checked against rubric/<version>.json by the tests. A multi-line
        // literal drops the file's final newline; adding it back keeps the SHA-256 equal to the file's.
        try! load(builtInText)
    }

    public static var builtInText: String { DefaultRubric.text + "\n" }
    public static var builtInFileName: String { DefaultRubric.file }
}
