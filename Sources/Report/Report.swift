import CopperJSON
import BoardModel
import CopperHash
import Intent
import Scoring

public enum CopperBench {
    /// The report's tool name and the binary's.
    public static let name = "copperbench"
    /// The name printed for people.
    public static let displayName = "Hyphantria CopperBench"
    public static let version = "0.5.2"
    /// Version of the report's JSON layout.
    public static let schema = "copperbench.report/0.5"
}

/// Facts about one run; the only report block allowed to differ between identical runs.
public struct RunInfo: Sendable {
    public var timestamp: String
    public var durationMilliseconds: Int
    public var host: String
    public init(timestamp: String, durationMilliseconds: Int, host: String) {
        self.timestamp = timestamp; self.durationMilliseconds = durationMilliseconds; self.host = host
    }
}

public enum ReportBuilder {
    /// The canonical report. Without a score (milestone 1 callers and tests) the scoring blocks are null or empty.
    public static func report(board: Board, connectivity: ConnectivityResult, intent: IntentStatus? = nil, score: BoardScore? = nil,
                              rubric: Rubric? = nil, rubricSource: RubricSource = .init(origin: "built-in"),
                              run: RunInfo?) -> JSON {
        var fields: [String: JSON] = [
            "schema": .string(CopperBench.schema),
            "tool": .object(["name": .string(CopperBench.name), "version": .string(CopperBench.version)]),
            "rubric": rubric.map { ScoreReport.rubric($0, source: rubricSource) } ?? .null,
            "intent": intent.map(intentBlock) ?? .null,
            "input": input(board: board, connectivity: connectivity),
            "score": score.map(ScoreReport.score) ?? .null,
            "categories": score.map { ScoreReport.categories($0, rubric: rubric) } ?? .array([]),
            "objects": score.map(ScoreReport.objects) ?? .array([]),
            "findings": score.map(ScoreReport.findings) ?? .array([]),
        ]
        if let run {
            fields["run"] = .object([
                "timestamp": .string(run.timestamp),
                "duration_ms": .int(run.durationMilliseconds),
                "host": .string(run.host),
            ])
        }
        return .object(fields)
    }

    /// Where the run's intent came from and what it holds, in counts; the intent file has the entries.
    static func intentBlock(_ status: IntentStatus) -> JSON {
        let intent = status.intent
        func counts<T: Hashable & RawRepresentable>(_ values: [T]) -> JSON where T.RawValue == String {
            .object(Dictionary(grouping: values, by: \.rawValue).mapValues { .int($0.count) })
        }
        let parts = intent.parts.values.filter { !$0.isEmpty }
        return .object([
            "file": .optional(status.fileName),
            "file_sha256": .optional(status.fileSHA256),
            "rules_version": .string(IntentInference.version),
            "netlist_matches": .bool(status.netlistMatches),
            "nets": .object([
                "total": .int(intent.nets.count),
                "by_role": counts(intent.nets.values.map(\.role)),
                "by_current": counts(intent.nets.values.map(\.current)),
                "by_source": counts(intent.nets.values.map(\.source)),
            ]),
            "parts": .object([
                "with_intent": .int(parts.count),
                "by_role": counts(parts.compactMap(\.role)),
                "by_heat": counts(parts.compactMap(\.heat)),
                "by_source": counts(parts.map(\.source)),
            ]),
            "low_confidence": .object([
                "nets": .array(intent.lowConfidenceNets.map(JSON.string)),
                "parts": .array(intent.lowConfidenceParts.map(JSON.string)),
            ]),
            "dropped": .array(status.dropped.map(JSON.string)),
            "removed": .array(status.removed.map(JSON.string)),
            "file_rules_version": .optional(status.staleRulesVersion),
        ])
    }

    /// SHA-256 over the sorted list of files the importer read and their own SHA-256.
    public static func contentHash(_ source: Source) -> String {
        SHA256.hex(source.files.sorted { $0.path < $1.path }.map { "\($0.path)\t\($0.sha256)\n" }.joined())
    }

    /// SHA-256 over every net with pads and its pad names, both in natural order.
    /// Unchanged when copper moves; changes when a connection is added, removed or renamed.
    public static func netlistHash(_ board: Board) -> String { SHA256.hex(board.netlistText) }

    static func input(board: Board, connectivity: ConnectivityResult) -> JSON {
        .object([
            "format": .string(board.source.format),
            "format_version": .string(board.source.formatVersion),
            "name": .string(board.source.name),
            "files": .array(board.source.files.map { .object(["path": .string($0.path), "sha256": .string($0.sha256)]) }),
            "content_sha256": .string(contentHash(board.source)),
            "netlist_sha256": .string(netlistHash(board)),
            "notes": .array(board.source.notes.map(JSON.string)),
            "board": stats(board: board, connectivity: connectivity),
        ])
    }

    static func stats(board: Board, connectivity: ConnectivityResult) -> JSON {
        var outline: JSON = .null
        if let region = board.outline, let box = region.box {
            let area = abs(Geometry.signedArea(region.outer)) - region.holes.reduce(0) { $0 + abs(Geometry.signedArea($1)) }
            outline = .object([
                "width_mm": .mm(box.width), "height_mm": .mm(box.height),
                "area_mm2": .number(area / 1e12, decimals: 2), "cutouts": .int(region.holes.count),
            ])
        }

        let padsWithNet = board.pads.filter { $0.net != nil }
        let padCounts = Dictionary(grouping: padsWithNet, by: { $0.net! }).mapValues(\.count)

        var lengthByLayer: [String: Double] = [:]
        for s in board.tracks {
            let dx = Double(s.end.x - s.start.x), dy = Double(s.end.y - s.start.y)
            lengthByLayer[s.layer, default: 0] += (dx * dx + dy * dy).squareRoot()
        }
        let totalLength = board.copperLayers.reduce(0.0) { $0 + (lengthByLayer[$1] ?? 0) }
            + lengthByLayer.filter { !board.copperLayers.contains($0.key) }.values.reduce(0, +)

        let unroutedNets = connectivity.nets.filter { $0.unrouted > 0 }
        return .object([
            "copper_layers": .array(board.copperLayers.map(JSON.string)),
            "outline": outline,
            "thickness_mm": board.stackup?.totalThickness.map(JSON.mm) ?? .null,
            "stackup_declared": .bool(board.stackup != nil),
            "rules_declared": .bool(board.rules.declared),
            "components": .object([
                "placed": .int(board.components.count),
                "top": .int(board.components.filter { $0.side == .top }.count),
                "bottom": .int(board.components.filter { $0.side == .bottom }.count),
            ]),
            "pads": .object([
                "total": .int(board.pads.count),
                "smd": .int(board.pads.filter { $0.kind == .smd }.count),
                "through_hole": .int(board.pads.filter { $0.kind == .throughHole }.count),
                "mechanical": .int(board.pads.filter { $0.kind == .mechanical }.count),
                "with_net": .int(padsWithNet.count),
            ]),
            "nets": .object([
                "total": .int(board.nets.count),
                "with_pads": .int(padCounts.count),
                "multi_pad": .int(padCounts.values.filter { $0 > 1 }.count),
            ]),
            "tracks": .object([
                "tracks": .int(Set(board.tracks.map(\.track)).count),
                "segments": .int(board.tracks.count),
                "length_mm": .number(totalLength / 1e6, decimals: 3),
                "length_mm_by_layer": .object(lengthByLayer.mapValues { .number($0 / 1e6, decimals: 3) }),
            ]),
            "vias": .object([
                "total": .int(board.vias.count),
                "sizes": .array(viaSizes(board)),
            ]),
            "zones": .object([
                "total": .int(board.zones.count),
                "islands": .int(board.zones.reduce(0) { $0 + $1.fill.count }),
                "unfilled": .int(board.zones.filter { $0.fill.isEmpty }.count),
            ]),
            "unrouted": .object([
                "connections": .int(connectivity.unroutedConnections),
                "nets": .int(unroutedNets.count),
                "by_net": .array(unroutedNets.map { .object(["net": .string($0.net), "connections": .int($0.unrouted)]) }),
            ]),
        ])
    }

    static func viaSizes(_ board: Board) -> [JSON] {
        struct Size: Hashable { let drill: Int64; let diameter: Int64 }
        let counts = Dictionary(grouping: board.vias, by: { Size(drill: $0.drill, diameter: $0.diameter) }).mapValues(\.count)
        return counts.keys.sorted { ($0.drill, $0.diameter) < ($1.drill, $1.diameter) }.map {
            .object(["drill_mm": .mm($0.drill), "diameter_mm": .mm($0.diameter), "count": .int(counts[$0]!)])
        }
    }
}
