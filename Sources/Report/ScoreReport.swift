import BoardModel
import CopperJSON
import Scoring

/// Where the rubric came from, for the report's `rubric` block.
public struct RubricSource: Sendable {
    /// "built-in" or the file name given with --rubric.
    public var origin: String
    public init(origin: String) { self.origin = origin }
}

/// The scoring blocks of the report: rubric, score, categories, objects and findings.
enum ScoreReport {
    static func rubric(_ rubric: Rubric, source: RubricSource) -> JSON {
        .object([
            "version": .string(rubric.version),
            "sha256": .string(rubric.sha256),
            "source": .string(source.origin),
            "power_mean_p": .number(rubric.p, decimals: 3),
            "floor": .number(rubric.floor, decimals: 3),
        ])
    }

    static func score(_ s: BoardScore) -> JSON {
        let c = s.completion
        return .object([
            "mode": .string(s.mode.rawValue),
            "status": .string(s.status.rawValue),
            "board": s.board.map(JSON.score) ?? .null,
            "quality": s.quality.map(JSON.score) ?? .null,
            "coverage": .number(s.coverage, decimals: 3),
            "by_mode": .object(Dictionary(uniqueKeysWithValues: ScoreMode.allCases.map { ($0.rawValue, s.board(in: $0).map(JSON.score) ?? .null) })),
            "completion": .object([
                "connections": .int(c.connections),
                "unrouted": .int(c.unrouted),
                "unrouted_nets": .int(c.unroutedNets),
                "fraction": .number(c.fraction, decimals: 4),
                "factor": .number(c.factor, decimals: 3),
            ]),
            "gains": .array(s.gains.map { .object(["item": .string($0.item), "gain": .number($0.gain, decimals: 3)]) }),
            "via_classes": .object(Dictionary(uniqueKeysWithValues: ViaClass.allCases.map { ($0.rawValue, JSON.int(s.viaClasses[$0] ?? 0)) })),
            "assumptions": .array(s.assumptions.map(JSON.string)),
        ])
    }

    /// Each category's score, with its metrics' names and units from the rubric so readers need not load the rubric.
    static func categories(_ s: BoardScore, rubric: Rubric? = nil) -> JSON {
        .array(s.categories.map { c in
            var fields: [String: JSON] = [
                "id": .string(c.id),
                "name": .string(c.name),
                "weight": .number(c.weight, decimals: 3),
                "status": .string(c.status.rawValue),
                "score": c.score.map(JSON.score) ?? .null,
                "coverage": .number(c.coverage, decimals: 3),
                "gain": .number(c.gain, decimals: 3),
                "objects": .int(c.objects.count),
            ]
            if let reason = c.reason { fields["reason"] = .string(reason) }
            if let metrics = rubric?.category(c.id)?.metrics {
                fields["metrics"] = .array(metrics.map { .object(["id": .string($0.id), "name": .string($0.name), "unit": .string($0.unit)]) })
            }
            return .object(fields)
        })
    }

    static func objects(_ s: BoardScore) -> JSON {
        .array(s.categories.flatMap(\.objects).map { o in
            .object([
                "id": .string(o.id),
                "kind": .string(o.kind),
                "category": .string(o.category),
                "weight": .number(o.weight, decimals: 4),
                "score": o.score.map(JSON.score) ?? .null,
                "coverage": .number(o.coverage, decimals: 3),
                "gain": .number(o.gain, decimals: 3),
                "board_gain": .number(o.boardGain, decimals: 3),
                "metrics": .array(o.metrics.map { m in
                    var fields: [String: JSON] = [
                        "id": .string(m.id),
                        "value": .number(m.value, decimals: 4),
                        "score": m.score.map(JSON.score) ?? .null,
                    ]
                    if let reference = m.reference { fields["of"] = .string(reference) }
                    if let reason = m.reason { fields["reason"] = .string(reason) }
                    return .object(fields)
                }),
            ])
        })
    }

    static func findings(_ s: BoardScore) -> JSON {
        .array(s.findings.map { f in
            var fields: [String: JSON] = [
                "rule": .string(f.rule),
                "category": .string(f.category),
                "severity": .string(f.severity.rawValue),
                "confidence": .number(f.confidence, decimals: 2),
                "fingerprint": .string(f.fingerprint),
                "object": .string(f.object),
                "measured": .object(Dictionary(uniqueKeysWithValues: f.measured.map { ($0.key, JSON.number($0.value, decimals: 4)) })),
                "score": f.score.map(JSON.score) ?? .null,
                "message": .string(f.message),
                "inferred_intent": .bool(f.inferredIntent),
            ]
            if !f.pins.isEmpty { fields["pins"] = .array(f.pins.map(JSON.string)) }
            if let l = f.location { fields["location"] = location(l) }
            return .object(fields)
        })
    }

    static func location(_ l: Location) -> JSON {
        var fields: [String: JSON] = ["x_mm": .mm(l.point.x), "y_mm": .mm(l.point.y)]
        if let layer = l.layer { fields["layer"] = .string(layer) }
        if let b = l.box, b.width > 0 || b.height > 0 {
            fields["box_mm"] = .array([.mm(b.minX), .mm(b.minY), .mm(b.maxX), .mm(b.maxY)])
        }
        return .object(fields)
    }
}
