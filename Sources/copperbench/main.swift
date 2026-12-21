import Assess
import BoardModel
import CopperJSON
import Foundation
import Intent
import Report
import Scoring
#if os(Windows)
import WinSDK
#endif

// Exit codes: 0 success; 1 board score below --min-score; 2 import, input or usage error;
// 3 invalid rubric or intent file.
enum Exit {
    static let ok: Int32 = 0
    static let belowMinimum: Int32 = 1
    static let input: Int32 = 2
    static let rubric: Int32 = 3
}

let usage = """
    \(CopperBench.displayName) \(CopperBench.version): scores the placement and routing quality of a PCB.

    Usage:
      copperbench [assess] <project> [options]
      copperbench intent <project> [--intent <file>] [--dry-run] [--explain <net or part>]...
      copperbench diff <before.json> <after.json>
      copperbench rubric
      copperbench --version | --help

    <project> is a Hyphantria .pcbd folder; a KiCad board: its .kicad_pcb, its .kicad_pro or a folder
    holding one KiCad project; or an Altium board: its .PcbDoc, its .PrjPcb or a folder holding one
    Altium project.

    assess (the default command): scores the board, writes the JSON report and prints a summary.
      -e, --explain           After the summary, explain every category: its metrics, what fixing each
                              is worth and the objects that cost it most.
      -c, --category <name>   Explain this category only (thermal, "power integrity", dfm-margin).
                              Repeatable.
      --object <name>         Explain one part, net or pair (U8, GND, CANH) in every category that
                              scores it. Repeatable.
      --all                   List every object of an explained category, not only the costliest.
      --mode strict|partial   strict (default): a board with unrouted connections scores 0.
                              partial: an unfinished board is scored as routing quality × a completion
                              factor, so two autorouters can be ranked before either finishes. The report
                              carries both; --mode picks the headline and what --min-score checks.
      --min-score <0-10>      Exit with status 1 if the board score is below this.
      --rubric <file>         Score with this rubric instead of the built-in one (copperbench rubric).
      --intent <file>         The design intent file: what each net and part is for (rails and their
                              currents, pairs, decoupling capacitors…).
                              Default: <project name>.copperbench-intent.json beside the project.
                              Written when missing, otherwise read and never rewritten.
                              Only your edits count: entries with "source": "rules" are inferred again
                              on every run. To correct one, edit it (or set "source": "user"). To take
                              a part's role away, such as a capacitor that filters a connector rather
                              than decoupling an IC, delete its role or its whole entry.
      --no-intent-file        Infer intent and use it without reading or writing a file.
      -o, --out <file>        Report path; "-" writes it to standard output.
                              Default: <project name>.copperbench.json in the current directory.
      -q, --quiet             Print no summary.

    intent: infers what each net and part is for, merges that with the intent file (keeping your edits
    for nets and parts that have not changed), writes the file and prints the table by role. Roles
    marked "not scored" change no score yet. Run it after a CopperBench update that changes the rules,
    so the file's rule entries are refreshed.
      --intent <file>         The intent file, as above.
      --dry-run               Print the table without writing the file.
      --explain <name>        Show one net's or part's entry with its pads, pin names and part classes.
                              Repeatable.

    diff: compares two reports: scores, completion and findings matched by fingerprint.
    rubric: prints the built-in rubric, a starting point for --rubric.

    Every command takes --color auto|always|never. auto (the default) colours output to a terminal,
    unless NO_COLOR is set or TERM is dumb.

    Exit status: 0 done; 1 below --min-score; 2 input or usage error; 3 invalid rubric or intent file.

    """

func fail(_ message: String, _ code: Int32 = Exit.input) -> Never {
    fflush(nil)
    FileHandle.standardError.write(Data("copperbench: \(message)\n".utf8))
    exit(code)
}

var arguments = Array(CommandLine.arguments.dropFirst())

/// --color, taken out of the arguments before any command reads them.
enum ColourChoice: String { case auto, always, never }
var colourChoice = ColourChoice.auto
if let i = arguments.firstIndex(where: { $0 == "--color" || $0 == "--colour" || $0.hasPrefix("--color=") }) {
    let text: String
    if let eq = arguments[i].firstIndex(of: "=") {
        text = String(arguments[i][arguments[i].index(after: eq)...]); arguments.remove(at: i)
    } else {
        guard i + 1 < arguments.count else { fail("--color needs auto, always or never") }
        text = arguments[i + 1]; arguments.removeSubrange(i...(i + 1))
    }
    guard let choice = ColourChoice(rawValue: text) else { fail("--color must be auto, always or never, not '\(text)'") }
    colourChoice = choice
}

/// The style for text written to a file descriptor: 1 standard output, 2 standard error.
@MainActor func style(for descriptor: Int32) -> Style {
    switch colourChoice {
    case .always: return Style(colour: true)
    case .never: return .plain
    case .auto:
        let environment = ProcessInfo.processInfo.environment
        if let v = environment["NO_COLOR"], !v.isEmpty { return .plain }
        if environment["TERM"] == "dumb" { return .plain }
        #if os(Windows)
        return Style(colour: enableVirtualTerminal(descriptor))
        #else
        return Style(colour: isatty(descriptor) != 0)
        #endif
    }
}

#if os(Windows)
/// Whether the descriptor is a console that now shows ANSI colour: Windows consoles do only with virtual-terminal
/// processing on. False for a pipe or file, whose handle has no console mode.
func enableVirtualTerminal(_ descriptor: Int32) -> Bool {
    let handle = GetStdHandle(descriptor == 2 ? STD_ERROR_HANDLE : STD_OUTPUT_HANDLE)
    var mode: DWORD = 0
    guard GetConsoleMode(handle, &mode) else { return false }
    return SetConsoleMode(handle, mode | DWORD(ENABLE_VIRTUAL_TERMINAL_PROCESSING))
}
#endif

if arguments.contains(where: { $0 == "--help" || $0 == "-h" }) {
    print(usage, terminator: "")
    exit(Exit.ok)
}
guard let command = arguments.first else {
    FileHandle.standardError.write(Data(usage.utf8))
    exit(Exit.input)
}
// Assessing is the default: anything that is not one of the other commands is the project or an option.
// "assess" is still accepted before the project.
if ["--version", "-V", "version", "--help", "-h", "help", "rubric", "diff", "intent", "assess"].contains(command) {
    arguments.removeFirst()
}

switch command {
case "--version", "-V", "version":
    print("\(style(for: 1).product()) (report \(CopperBench.schema), rubric \(Rubric.builtIn().version))")
    exit(Exit.ok)
case "--help", "-h", "help":
    print(usage, terminator: "")
    exit(Exit.ok)
case "rubric":
    guard arguments.isEmpty else { fail("rubric takes no arguments") }
    print(Rubric.builtInText, terminator: "")
    exit(Exit.ok)
case "diff":
    guard arguments.count == 2 else { fail("diff needs two reports. Run 'copperbench --help'.") }
    func load(_ path: String) -> JSON {
        guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
        do { return try JSON.parse(String(decoding: data, as: UTF8.self)) } catch { fail("\(path): \(error)") }
    }
    let before = load(arguments[0]), after = load(arguments[1])
    for (path, report) in [(arguments[0], before), (arguments[1], after)] where report["score"]?.object == nil {
        fail("\(path) has no score; it was written by an older copperbench. Assess the board again.")
    }
    print(ReportDiff.render(before: before, after: after, beforeName: arguments[0], afterName: arguments[1], style: style(for: 1)),
          terminator: "")
    exit(Exit.ok)
case "intent":
    var project: String?, intentPath: String?, dryRun = false, explain: [String] = []
    var i = 0
    while i < arguments.count {
        switch arguments[i] {
        case "--intent":
            i += 1
            guard i < arguments.count else { fail("--intent needs a value") }
            intentPath = arguments[i]
        case "--dry-run": dryRun = true
        case "--explain":
            i += 1
            guard i < arguments.count else { fail("--explain needs a net or part name") }
            explain.append(arguments[i])
        case let a where a.hasPrefix("-"): fail("unknown option '\(a)'. Run 'copperbench --help'.")
        case let a:
            guard project == nil else { fail("expected one project, got '\(project!)' and '\(a)'") }
            project = a
        }
        i += 1
    }
    guard let project else { fail("intent needs a project. Run 'copperbench --help'.") }
    let url = URL(fileURLWithPath: project).standardizedFileURL
    let file = intentPath.map { IntentOption.file(URL(fileURLWithPath: $0)) } ?? IntentOption.beside(url)
    let status: IntentStatus, board: Board
    do {
        board = try await Assess.importBoard(url)
        status = try Assess.resolveIntent(board: board, option: file, rewrite: !dryRun, write: !dryRun)
    } catch let error as IntentFileError { fail(String(describing: error), Exit.rubric) } catch { fail(String(describing: error)) }
    let st = style(for: 1)
    print("\(st.product()) · design intent for \(st.bold(board.source.name))\n")
    if explain.isEmpty {
        print(IntentTable.render(status, style: st), terminator: "")
    } else {
        for name in explain {
            guard let text = IntentTable.explain(name, board: board, intent: status.intent) else { fail("no net or part named '\(name)'") }
            print(text, terminator: "")
        }
    }
    if case .file(let fileURL) = file, !dryRun { print(st.bold("Written:") + " \(fileURL.path)") }
    exit(Exit.ok)
default:
    break
}

var projectPath: String?
var outPath: String?
var quiet = false
var mode = ScoreMode.strict
var minScore: Double?
var rubricPath: String?
var intentPath: String?
var noIntentFile = false
var explainAll = false, explainCategories: [String] = [], explainObjects: [String] = [], listAll = false
var index = 0
@MainActor func value(of option: String) -> String {
    index += 1
    guard index < arguments.count else { fail("\(option) needs a value") }
    return arguments[index]
}
while index < arguments.count {
    let argument = arguments[index]
    switch argument {
    case "--out", "-o":
        outPath = value(of: argument)
    case "--quiet", "-q":
        quiet = true
    case "--mode":
        let text = value(of: argument)
        guard let m = ScoreMode(rawValue: text) else { fail("--mode must be strict or partial, not '\(text)'") }
        mode = m
    case "--min-score":
        let text = value(of: argument)
        guard let v = Double(text), (0...10).contains(v) else { fail("--min-score must be a number from 0 to 10, not '\(text)'") }
        minScore = v
    case "--rubric":
        rubricPath = value(of: argument)
    case "--intent":
        intentPath = value(of: argument)
    case "--no-intent-file":
        noIntentFile = true
    case "--explain", "-e":
        explainAll = true
    case "--category", "-c":
        explainCategories.append(value(of: argument))
    case "--object":
        explainObjects.append(value(of: argument))
    case "--all":
        listAll = true
    default:
        if argument.hasPrefix("-") && argument != "-" { fail("unknown option '\(argument)'. Run 'copperbench --help'.") }
        guard projectPath == nil else { fail("expected one project, got '\(projectPath!)' and '\(argument)'") }
        projectPath = argument
    }
    index += 1
}
guard let projectPath else { fail("no project given. Run 'copperbench --help'.") }
let explaining = explainAll || !explainCategories.isEmpty || !explainObjects.isEmpty
if quiet && explaining { fail("--quiet prints nothing, so it cannot be used with --explain, --category or --object") }
if listAll && !explaining { fail("--all lists the objects of explained categories; add --explain or --category") }
if noIntentFile && intentPath != nil { fail("--intent and --no-intent-file cannot be used together") }

let url = URL(fileURLWithPath: projectPath).standardizedFileURL
var options = AssessOptions(mode: mode)
options.intent = noIntentFile ? .inferOnly : intentPath.map { .file(URL(fileURLWithPath: $0)) } ?? .beside(url)
if let rubricPath {
    guard let data = FileManager.default.contents(atPath: rubricPath) else { fail("cannot read rubric \(rubricPath)", Exit.rubric) }
    do { options.rubric = try Rubric.load(String(decoding: data, as: UTF8.self)) } catch { fail("\(rubricPath): \(error)", Exit.rubric) }
    options.rubricSource = RubricSource(origin: URL(fileURLWithPath: rubricPath).lastPathComponent)
}

let assessment: Assessment
do { assessment = try await Assess.run(url, options: options) } catch let error as RubricError {
    fail(String(describing: error), Exit.rubric)
} catch let error as IntentFileError {
    fail(String(describing: error), Exit.rubric)
} catch { fail(String(describing: error)) }

let text = assessment.report.serialized()
let destination = outPath ?? (url.deletingPathExtension().lastPathComponent + ".copperbench.json")
if destination == "-" {
    print(text, terminator: "")
} else {
    do { try Data(text.utf8).write(to: URL(fileURLWithPath: destination), options: .atomic) } catch {
        fail("cannot write \(destination): \(error.localizedDescription)")
    }
}
if !quiet {
    // With the report on standard output, the summary goes to standard error.
    let st = style(for: destination == "-" ? 2 : 1)
    // -e lists every category's costliest objects, so "Fix first" would only repeat them.
    var summary = Summary.render(assessment.report, style: st, objectFixes: !(explainAll && explainCategories.isEmpty && explainObjects.isEmpty))
    var explainError: String?
    if explaining {
        do {
            summary += try ScoreExplain.render(assessment.report, categories: explainCategories, objects: explainObjects, all: listAll, style: st)
        } catch { explainError = String(describing: error) }
    }
    if destination != "-" { summary += "\n" + st.bold("Report:") + " \(destination)\n" }
    if assessment.intent.written, case .file(let file) = options.intent {
        summary += st.bold("Intent:") + " wrote \(file.path); " + st.yellow("review and correct it, then assess again") + "\n"
    }
    if destination == "-" { FileHandle.standardError.write(Data(summary.utf8)) } else { print(summary, terminator: "") }
    if let explainError { fail(explainError) }
}
if let minScore {
    // Compare the value the report shows, so a printed 6.995 → "7.00" never fails --min-score 7.
    let shown = assessment.report["score"]?["board"]?.double
    guard let shown, shown >= minScore else {
        let what = shown.map { Summary.fixed($0, 2) } ?? "not assessable"
        FileHandle.standardError.write(Data("copperbench: board score \(what) is below --min-score \(Summary.fixed(minScore, 2))\n".utf8))
        exit(Exit.belowMinimum)
    }
}
exit(Exit.ok)
