import BoardModel
import Intent

/// How a board with unrouted connections is scored.
public enum ScoreMode: String, Sendable, CaseIterable {
    /// An unfinished board is unusable: any unrouted connection makes the board score 0.
    case strict
    /// Unfinished boards are scored and ranked: board = quality × completion factor.
    case partial
}

public struct MetricScore: Sendable {
    public var id: String
    public var name: String
    public var value: Double
    public var unit: String
    public var reference: String?
    /// Nil when the metric applies but could not be judged.
    public var score: Double?
    public var reason: String?
}

public struct ObjectScore: Sendable {
    public var id: String
    public var kind: String
    public var name: String
    public var category: String
    public var weight: Double
    public var score: Double?
    /// Share of this object's metric weight that was assessed.
    public var coverage: Double
    /// Rise in the category score if this object scored 10.
    public var gain: Double
    /// Rise in the board score, in the scoring mode, if this object scored 10.
    public var boardGain: Double
    public var metrics: [MetricScore]
}

public struct CategoryScore: Sendable {
    public enum Status: String, Sendable { case assessed, notApplicable = "not_applicable", notAssessable = "not_assessable" }
    public var id: String
    public var name: String
    public var weight: Double
    public var status: Status
    public var reason: String?
    public var score: Double?
    public var coverage: Double
    /// Rise in the board score if this category scored 10.
    public var gain: Double
    public var objects: [ObjectScore]
}

public struct Finding: Sendable {
    public enum Severity: String, Sendable { case major, minor, info }
    public var rule: String
    public var category: String
    public var severity: Severity
    public var confidence: Double
    public var fingerprint: String
    public var object: String
    public var pins: [String]
    public var location: Location?
    public var measured: [(key: String, value: Double)]
    public var score: Double?
    public var message: String
    public var inferredIntent: Bool
}

public struct Completion: Sendable {
    /// Connections the netlist needs: for each net, its pads minus one.
    public var connections: Int
    public var unrouted: Int
    public var unroutedNets: Int
    public var fraction: Double
    /// Partial mode's multiplier on quality, from the rubric's completion curve.
    public var factor: Double
    public var complete: Bool { unrouted == 0 }
}

public struct BoardScore: Sendable {
    public enum Status: String, Sendable {
        case scored
        /// Strict mode, unrouted connections remain: the board scores 0.
        case incomplete
        case notAssessable = "not_assessable"
    }
    public var mode: ScoreMode
    public var status: Status
    /// The board's score in this mode.
    public var board: Double?
    /// The routed copper's quality, before completion is considered.
    public var quality: Double?
    public var coverage: Double
    public var completion: Completion
    public var categories: [CategoryScore]
    public var findings: [Finding]
    /// The largest improvements available, biggest first: completing the routing, then categories.
    public var gains: [(item: String, gain: Double)]
    public var viaClasses: [ViaClass: Int]
    /// Physical values the stackup did not declare and the rubric supplied, in words.
    public var assumptions: [String] = []

    /// The board score each mode gives, so one report answers both questions.
    public func board(in mode: ScoreMode) -> Double? {
        guard let quality else { return nil }
        switch mode {
        case .strict: return completion.complete ? quality : 0
        case .partial: return quality * completion.factor
        }
    }
}

public enum Scorer {
    /// `intent` says what nets and parts are for; without it the rules infer it.
    public static func score(board: Board, connectivity: ConnectivityResult, rubric: Rubric, mode: ScoreMode,
                             intent: DesignIntent? = nil) throws -> BoardScore {
        let intent = intent ?? IntentInference.infer(board)
        let index = BoardIndex(board: board, connectivity: connectivity, rubric: rubric, intent: intent)
        var categories: [CategoryScore] = []
        var findings: [Finding] = []

        for category in rubric.categories {
            let evaluator = Evaluators.all.first { $0.id == category.id }
            guard let evaluator, !category.metrics.isEmpty else {
                // Older rubrics list categories later builds measure, with no metrics to score them by.
                categories.append(.init(id: category.id, name: category.name, weight: category.weight, status: .notAssessable,
                                        reason: evaluator == nil ? "not implemented yet" : "not in this rubric",
                                        score: nil, coverage: 0, gain: 0, objects: []))
                continue
            }
            var evaluations = try evaluator.evaluate(index, rubric: category)
            if let weights = category.objectWeights { weigh(&evaluations, weights, intent) }
            let (scored, categoryFindings) = try scoreCategory(category, evaluations, rubric: rubric)
            categories.append(scored)
            findings += categoryFindings
        }

        // Board quality over assessed categories.
        let assessed = categories.indices.filter { categories[$0].status == .assessed }
        let items = assessed.map { (score: categories[$0].score!, weight: categories[$0].weight) }
        let quality = Aggregate.powerMean(items, p: rubric.p, floor: rubric.floor)
        let applicableWeight = categories.filter { $0.status != .notApplicable }.reduce(0) { $0 + $1.weight }
        let coverage = applicableWeight > 0
            ? assessed.reduce(0) { $0 + categories[$1].weight * categories[$1].coverage } / applicableWeight : 0

        // Completion and the two modes.
        let connections = connectivity.nets.reduce(0) { $0 + max(0, $1.pads - 1) }
        let unrouted = connectivity.unroutedConnections
        let fraction = connections > 0 ? 1 - Double(unrouted) / Double(connections) : 1
        let completion = Completion(connections: connections, unrouted: unrouted, unroutedNets: connectivity.unroutedNets,
                                    fraction: fraction, factor: unrouted == 0 ? 1 : rubric.completionFactor(fraction))
        func boardScore(_ q: Double) -> Double {
            switch mode {
            case .strict: completion.complete ? q : 0
            case .partial: q * completion.factor
            }
        }
        let status: BoardScore.Status = quality == nil ? .notAssessable : (mode == .strict && !completion.complete ? .incomplete : .scored)
        let boardValue = quality.map(boardScore)

        // Gains on the board score.
        var gains: [(item: String, gain: Double)] = []
        if let quality, let boardValue {
            if !completion.complete { gains.append(("completion", quality - boardValue)) }
            for (k, i) in assessed.enumerated() {
                let gain = boardScore(quality + Aggregate.gain(items, at: k, p: rubric.p, floor: rubric.floor)) - boardValue
                categories[i].gain = max(0, gain)
                gains.append(("category:\(categories[i].id)", categories[i].gain))
                // An object's effect on the board: its category rises by the object's gain.
                for j in categories[i].objects.indices where categories[i].objects[j].gain > 0 {
                    var raised = items
                    raised[k].score = min(10, raised[k].score + categories[i].objects[j].gain)
                    let q = Aggregate.powerMean(raised, p: rubric.p, floor: rubric.floor) ?? quality
                    categories[i].objects[j].boardGain = max(0, boardScore(q) - boardValue)
                }
            }
        }
        gains.sort { ($1.gain, $0.item) < ($0.gain, $1.item) }

        findings += unroutedFindings(index: index, connectivity: connectivity, mode: mode)
        findings.sort { ($0.category, $0.rule, $0.fingerprint) < ($1.category, $1.rule, $1.fingerprint) }

        var viaClasses: [ViaClass: Int] = [:]
        for c in index.viaClasses { viaClasses[c, default: 0] += 1 }

        return BoardScore(mode: mode, status: status, board: boardValue, quality: quality, coverage: coverage,
                          completion: completion, categories: categories, findings: findings, gains: gains, viaClasses: viaClasses,
                          assumptions: index.physical.assumptions + index.fabRules.assumptions)
    }

    static func scoreCategory(_ category: CategoryRubric, _ evaluations: [ObjectEvaluation], rubric: Rubric) throws -> (CategoryScore, [Finding]) {
        var objects: [ObjectScore] = []
        var findings: [Finding] = []
        for evaluation in evaluations {
            var metrics: [MetricScore] = []
            var items: [(score: Double, weight: Double)] = []
            var applicable = 0.0, assessedWeight = 0.0
            for m in evaluation.measurements {
                let spec = try category.metric(m.metric)
                applicable += spec.weight
                let score = m.assessable ? spec.curve(m.value) : nil
                if let score {
                    items.append((score, spec.weight)); assessedWeight += spec.weight
                    if score < rubric.findingThreshold {
                        findings.append(finding(category: category, metric: spec, measurement: m, object: evaluation, score: score, rubric: rubric))
                    }
                }
                metrics.append(.init(id: m.metric, name: spec.name, value: m.value, unit: spec.unit, reference: m.reference,
                                     score: score, reason: m.reason))
            }
            guard applicable > 0 else { continue }
            objects.append(.init(id: evaluation.id, kind: evaluation.kind, name: evaluation.name, category: category.id,
                                 weight: evaluation.weight, score: Aggregate.powerMean(items, p: rubric.p, floor: rubric.floor),
                                 coverage: assessedWeight / applicable, gain: 0, boardGain: 0, metrics: metrics))
        }
        guard !objects.isEmpty else {
            return (.init(id: category.id, name: category.name, weight: category.weight, status: .notApplicable,
                          reason: "no objects on this board", score: nil, coverage: 0, gain: 0, objects: []), findings)
        }
        let scoredIndices = objects.indices.filter { objects[$0].score != nil }
        let items = scoredIndices.map { (score: objects[$0].score!, weight: objects[$0].weight) }
        for (k, i) in scoredIndices.enumerated() { objects[i].gain = Aggregate.gain(items, at: k, p: rubric.p, floor: rubric.floor) }
        let total = objects.reduce(0) { $0 + $1.weight }
        let coverage = total > 0 ? objects.reduce(0) { $0 + $1.weight * $1.coverage } / total : 0
        let score = Aggregate.powerMean(items, p: rubric.p, floor: rubric.floor)
        return (.init(id: category.id, name: category.name, weight: category.weight,
                      status: score == nil ? .notAssessable : .assessed,
                      reason: score == nil ? "no object could be assessed" : nil,
                      score: score, coverage: coverage, gain: 0, objects: objects), findings)
    }

    /// Weight = importance × confidence, from the object's intent entry; findings on such objects rest on inferred
    /// intent unless a user wrote the entry. Objects with no entry take the default importance.
    static func weigh(_ evaluations: inout [ObjectEvaluation], _ weights: ObjectWeights, _ intent: DesignIntent?) {
        for i in evaluations.indices {
            let e = evaluations[i]
            var key = e.weightKey, confidence = 1.0, source: IntentSource?
            // A differential pair takes its first net's entry; both nets carry the same role.
            let netName = e.kind == "pair" ? e.name.components(separatedBy: SignalIntegrity.pairSeparator).first : (e.kind == "net" ? e.name : nil)
            if let netName, let n = intent?.nets[netName] {
                key = key ?? (weights.basis == .netRole ? n.role.rawValue : n.current.rawValue)
                confidence = n.confidence; source = n.source
            } else if ["part", "connector", "crystal"].contains(e.kind), let p = intent?.parts[e.name] {
                if weights.basis == .currentClass { key = key ?? p.current?.rawValue }
                confidence = p.confidence; source = p.source
            }
            // The evaluator's own weight is the object's share of its type (1 unless it says otherwise).
            evaluations[i].weight = e.weight * (key.flatMap { weights.weights[$0] } ?? weights.defaultWeight) * (weights.timesConfidence ? confidence : 1)
            evaluations[i].inferredIntent = source.map { $0 != .user } ?? false
        }
    }

    static func severity(_ score: Double, _ rubric: Rubric) -> Finding.Severity {
        score < rubric.majorBelow ? .major : (score < rubric.minorBelow ? .minor : .info)
    }

    static func finding(category: CategoryRubric, metric: MetricRubric, measurement m: Measurement, object: ObjectEvaluation,
                        score: Double, rubric: Rubric) -> Finding {
        let rule = "\(category.id).\(metric.id)"
        var location = m.locations.first ?? object.location
        if m.locations.count > 1, let box = Box(m.locations.map(\.point)) { location?.box = box }
        // Fingerprints name the rule, the object and a layer, never coordinates, so findings
        // survive small moves and diff can match them across revisions. A net-level finding sums
        // over all its layers, so its layer field stays empty: moving a corner to another layer
        // changes the finding, not its identity.
        return Finding(rule: rule, category: category.id, severity: severity(score, rubric), confidence: 1,
                       fingerprint: "\(rule)|\(object.name)|", object: object.id, pins: [], location: location,
                       measured: [(metric.id, m.value)], score: score, message: m.message, inferredIntent: object.inferredIntent)
    }

    /// One finding per net with unrouted connections, in either mode.
    static func unroutedFindings(index: BoardIndex, connectivity: ConnectivityResult, mode: ScoreMode) -> [Finding] {
        connectivity.nets.filter { $0.unrouted > 0 }.map { net in
            let pins = net.groups.map { $0[0] }
            let positions = net.groups.flatMap { $0 }.compactMap { name in index.board.pads.first { $0.name == name }?.position }
            let point = index.board.pads.first { $0.name == net.groups[1][0] }?.position ?? positions.first ?? Point(0, 0)
            let consequence = mode == .strict ? "; the board scores 0 until it is routed" : ""
            return Finding(rule: "completion.unrouted", category: "completion", severity: .major, confidence: 1,
                           fingerprint: "completion.unrouted|\(net.net)|", object: "net:\(net.net)", pins: pins,
                           location: Location(layer: nil, point: point, box: Box(positions)),
                           measured: [("unrouted_connections", Double(net.unrouted)), ("copper_groups", Double(net.groups.count))],
                           score: nil,
                           message: "\(net.net) needs \(plural(net.unrouted, "more connection")) to join its \(net.groups.count) copper groups\(consequence)",
                           inferredIntent: false)
        }
    }
}
