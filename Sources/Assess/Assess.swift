import CopperJSON
import BoardModel
import Foundation
import CopperHash
import ImportAltium
import ImportHyphantria
import ImportKiCad
import Intent
import Report
import Scoring

public enum AssessError: Error, CustomStringConvertible {
    case unsupportedInput(String)
    case importFailed(String)

    public var description: String {
        switch self {
        case .unsupportedInput(let path):
            "\(path): unsupported input. This build reads Hyphantria projects (a .pcbd folder containing project.yaml), "
                + "KiCad boards (a .kicad_pcb, its .kicad_pro, or a folder holding one KiCad project) "
                + "and Altium boards (a .PcbDoc, its .PrjPcb, or a folder holding one Altium project)."
        case .importFailed(let why): why
        }
    }
}

/// Where a run's design intent comes from.
public enum IntentOption: Sendable {
    /// Infer it, and read or write no file.
    case inferOnly
    /// Use this intent file, merged with fresh inference for nets and parts that changed. A missing file is written.
    case file(URL)

    /// `<project name>.copperbench-intent.json` beside the project: beside a Hyphantria `.pcbd` folder, or beside a
    /// KiCad board's `.kicad_pcb` file or an Altium board's `.PcbDoc` (also when the input is its project or folder).
    public static func beside(_ project: URL) -> IntentOption {
        let anchor = HyphantriaImporter.canImport(project) ? project
            : KiCadImporter.locate(project)?.pcb ?? AltiumImporter.locate(project) ?? project
        return .file(anchor.deletingLastPathComponent().appendingPathComponent(anchor.deletingPathExtension().lastPathComponent + ".copperbench-intent.json"))
    }
}

public struct AssessOptions: Sendable {
    public var mode: ScoreMode
    public var rubric: Rubric
    public var rubricSource: RubricSource
    public var intent: IntentOption
    public init(mode: ScoreMode = .strict, rubric: Rubric = .builtIn(), rubricSource: RubricSource = .init(origin: "built-in"),
                intent: IntentOption = .inferOnly) {
        self.mode = mode; self.rubric = rubric; self.rubricSource = rubricSource; self.intent = intent
    }
}

public struct Assessment: Sendable {
    public var board: Board
    public var connectivity: ConnectivityResult
    public var intent: IntentStatus
    public var score: BoardScore
    /// The canonical report, including the `run` block.
    public var report: JSON
}

public enum Assess {
    /// Reads the input, analyses it and builds the report. `assess` makes no network or AI calls.
    public static func run(_ url: URL, options: AssessOptions = .init(), now: Date = Date()) async throws -> Assessment {
        let started = Date()
        let board = try await importBoard(url)
        let intent = try resolveIntent(board: board, option: options.intent, rewrite: false)
        let connectivity = Connectivity.analyze(board)
        let score = try Scorer.score(board: board, connectivity: connectivity, rubric: options.rubric, mode: options.mode,
                                     intent: intent.intent)
        let run = RunInfo(timestamp: timestamp(now), durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000),
                          host: host)
        let report = ReportBuilder.report(board: board, connectivity: connectivity, intent: intent, score: score,
                                          rubric: options.rubric, rubricSource: options.rubricSource, run: run)
        return Assessment(board: board, connectivity: connectivity, intent: intent, score: score, report: report)
    }

    /// Reads a Hyphantria project, a KiCad board or an Altium board, whichever the input is.
    public static func importBoard(_ url: URL) async throws -> Board {
        do {
            if HyphantriaImporter.canImport(url) { return try await HyphantriaImporter.importBoard(url) }
            if KiCadImporter.canImport(url) { return try await KiCadImporter.importBoard(url) }
            if AltiumImporter.canImport(url) { return try await AltiumImporter.importBoard(url) }
        } catch {
            throw AssessError.importFailed(String(describing: error))
        }
        throw AssessError.unsupportedInput(url.path)
    }

    /// Infers intent and merges it with the intent file, if there is one. A missing file is written; with `rewrite`
    /// (the `intent` command) an existing one is replaced by the merged result too. Throws `IntentFileError`.
    public static func resolveIntent(board: Board, option: IntentOption, rewrite: Bool, write: Bool = true) throws -> IntentStatus {
        let fresh = IntentInference.infer(board)
        guard case .file(let url) = option else { return IntentStatus(intent: fresh) }
        var status = IntentStatus(intent: fresh, fileName: url.lastPathComponent)
        var stored: IntentFile.Stored?
        if let data = FileManager.default.contents(atPath: url.path) {
            let json: JSON
            do { json = try JSON.parse(String(decoding: data, as: UTF8.self)) } catch {
                throw IntentFileError.invalid("\(url.lastPathComponent): \(error)")
            }
            do { stored = try IntentFile.decode(json) } catch let error as IntentFileError {
                throw IntentFileError.invalid("\(url.lastPathComponent): \(String(describing: error).replacingOccurrences(of: "invalid intent file: ", with: ""))")
            }
            status.fileSHA256 = SHA256.hex(data)
            status.netlistMatches = stored!.intent.netlistHash == fresh.netlistHash
            let hasRuleEntries = stored!.intent.nets.values.contains { $0.source == .rules } || stored!.intent.parts.values.contains { $0.source == .rules }
            if hasRuleEntries, let version = stored!.rulesVersion, version != IntentInference.version { status.staleRulesVersion = version }
        }
        let merged = IntentFile.merge(stored, fresh: fresh)
        status.intent = merged.intent
        status.kept = merged.kept; status.adopted = merged.adopted; status.dropped = merged.dropped
        status.removed = merged.removed
        if write && (stored == nil || rewrite) {
            let text = IntentFile.encode(merged.intent).serialized()
            do { try Data(text.utf8).write(to: url, options: .atomic) } catch {
                throw AssessError.importFailed("cannot write intent file \(url.path): \(error.localizedDescription)")
            }
            status.fileSHA256 = SHA256.hex(Data(text.utf8))
            status.netlistMatches = true
            status.staleRulesVersion = nil
            status.written = true
        }
        return status
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static var host: String {
        #if os(macOS)
        let os = "macos"
        #elseif os(Linux)
        let os = "linux"
        #elseif os(Windows)
        let os = "windows"
        #else
        let os = "other"
        #endif
        #if arch(arm64)
        return os + "-arm64"
        #elseif arch(x86_64)
        return os + "-x86_64"
        #else
        return os
        #endif
    }
}
