import Assess
import BoardModel
import CopperJSON
import Foundation
import HyphantriaCore
import HyphantriaSerialization
import ImportHyphantria
import Report
import Scoring
import Testing

/// Real boards listed in Tests/boards.local.txt (git-ignored; one path per line: a Hyphantria .pcbd folder, a KiCad
/// .kicad_pcb, .kicad_pro or project folder, or an Altium .PcbDoc or .PrjPcb).
/// Expected reports live in Tests/Golden/private (git-ignored). Run with
/// COPPERBENCH_UPDATE_GOLDEN=1 to write them after reviewing a change.
enum PrivateBoards {
    static let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    static let goldenDirectory = testsDirectory.appendingPathComponent("Golden/private")

    static let paths: [String] = {
        let list = testsDirectory.appendingPathComponent("boards.local.txt")
        guard let text = try? String(contentsOf: list, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && FileManager.default.fileExists(atPath: $0) }
    }()
    static let hyphantria = paths.filter { $0.hasSuffix(".pcbd") }

    /// The golden report's file: the board's name, with its folder's for Altium boards, which are often all PCB1.
    static func golden(_ url: URL) -> URL {
        let stem = url.deletingPathExtension().lastPathComponent
        let altium = ["pcbdoc", "prjpcb"].contains(url.pathExtension.lowercased())
        let name = altium ? url.deletingLastPathComponent().lastPathComponent + " " + stem : stem
        return goldenDirectory.appendingPathComponent(name + ".json")
    }
}

@Suite(.enabled(if: !PrivateBoards.paths.isEmpty, "no boards listed in Tests/boards.local.txt"), .serialized)
struct BoardTests {
    /// Our copper connectivity agrees with Hyphantria's own ratsnest on the same project.
    @Test(arguments: PrivateBoards.hyphantria)
    func unroutedMatchesHyphantria(_ path: String) async throws {
        let url = URL(fileURLWithPath: path)
        let board = try await HyphantriaImporter.importBoard(url)
        let ours = Connectivity.analyze(board).unroutedConnections

        let loaded = try HyphantriaImporter.load(url)
        var notes: [String] = []
        let (project, _) = HyphantriaImporter.pourable(HyphantriaImporter.physical(loaded.workspace.project, notes: &notes))
        let pours = try await PCBPourCache().calculate(project)
        let theirs = PCBConnectivity.ratsnest(in: project, pours: pours).count
        #expect(ours == theirs, "\(url.lastPathComponent): CopperBench \(ours), Hyphantria \(theirs)")
    }

    /// The calibration pair: one circuit routed by Hyphantria's autorouter (42 connections short) and by hand.
    @Test func humanRoutedBMSRanksAboveAutorouted() async throws {
        guard let auto = PrivateBoards.paths.first(where: { $0.hasSuffix("/BMS.pcbd") }),
              let human = PrivateBoards.paths.first(where: { $0.hasSuffix("/BMS-human.pcbd") }) else { return }
        let a = try await Assess.run(URL(fileURLWithPath: auto), options: .init(mode: .partial)).score
        let h = try await Assess.run(URL(fileURLWithPath: human), options: .init(mode: .strict)).score
        #expect(a.status == .scored && !a.completion.complete)
        #expect(a.board(in: .strict) == 0, "an unfinished board scores 0 in strict mode")
        #expect(h.status == .scored && h.completion.complete)
        #expect((h.board(in: .partial) ?? 0) > (a.board(in: .partial) ?? 10), "finished hand routing ranks above the unfinished autoroute")
    }

    /// Two runs give byte-identical reports apart from the run block, and match the reviewed golden report.
    @Test(arguments: PrivateBoards.paths)
    func reportIsDeterministicAndMatchesGolden(_ path: String) async throws {
        let url = URL(fileURLWithPath: path)
        let first = try await Assess.run(url).report.removing(["run"]).serialized()
        let second = try await Assess.run(url).report.removing(["run"]).serialized()
        #expect(first == second, "\(url.lastPathComponent): two runs differ")

        let golden = PrivateBoards.golden(url)
        if ProcessInfo.processInfo.environment["COPPERBENCH_UPDATE_GOLDEN"] == "1" {
            try FileManager.default.createDirectory(at: PrivateBoards.goldenDirectory, withIntermediateDirectories: true)
            try Data(first.utf8).write(to: golden, options: .atomic)
            return
        }
        guard let expected = try? String(contentsOf: golden, encoding: .utf8) else {
            Issue.record("\(golden.lastPathComponent) missing; review a report and run with COPPERBENCH_UPDATE_GOLDEN=1")
            return
        }
        #expect(first == expected, "\(url.lastPathComponent) differs from its golden report")
    }
}
