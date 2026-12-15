import BoardModel
import CopperJSON
import Scoring

/// `--explain`, `--category` and `--object`: what a category or an object scored, what that score is made of and
/// what it costs its parent, and the summary's category table. Rendered from the report alone, like the summary, so
/// it can never disagree with it.
///
/// Costs are gains if fixed, the rise in the parent's score if the item scored 10. Object and category gains are
/// the report's own. The gains of single metrics are not in the report, so they are worked out here from the
/// report's rounded scores with the same power mean; they are shown only when that recomputation gives back the
/// reported score.
public enum ScoreExplain {
    public struct NotFound: Error, CustomStringConvertible {
        /// "category" or "part or net".
        public let what: String
        public let name: String
        public let close: [String]
        public var description: String {
            "no \(what) named '\(name)'" + (close.isEmpty ? "" : what == "category"
                ? ". The categories are " + close.joined(separator: ", ") + "."
                : ". Did you mean: " + close.joined(separator: ", ") + "?")
        }
    }

    /// Object ids as the lists show them: hierarchical net names without their sheet path ("net:/Power/+5V" →
    /// "net:+5V"), except where two different objects would then read the same.
    static func shortNames(_ objects: [JSON]) -> [String: String] {
        let ids = Set(objects.compactMap { $0["id"]?.string })
        var owners: [String: Set<String>] = [:]
        for id in ids { owners[Explainer.shortened(id), default: []].insert(id) }
        return Dictionary(uniqueKeysWithValues: ids.map { id in
            let short = Explainer.shortened(id)
            return (id, owners[short]!.count == 1 ? short : id)
        })
    }

    /// The category table: weight, share, score, coverage, objects and what each category costs the board.
    public static func table(_ report: JSON, style st: Style = .plain) -> [String] {
        Explainer(report: report, all: false, st: st).table()
    }

    /// The named categories, then the named objects; with neither, every assessed category.
    /// `all` lists every object of a category, not only the costliest. Each section starts with a blank line.
    public static func render(_ report: JSON, categories: [String] = [], objects: [String] = [], all: Bool = false,
                              style st: Style = .plain) throws -> String {
        let e = Explainer(report: report, all: all, st: st)
        var sections: [[String]] = []
        if categories.isEmpty && objects.isEmpty {
            sections = e.categories.filter { $0["status"]?.string == "assessed" }.map(e.category)
        }
        for name in categories {
            guard let c = e.category(named: name) else {
                throw NotFound(what: "category", name: name, close: e.categories.compactMap { $0["id"]?.string })
            }
            sections.append(e.category(c))
        }
        for name in objects {
            let found = e.objects(named: name)
            guard !found.isEmpty else { throw NotFound(what: "part or net", name: name, close: e.close(to: name)) }
            sections += found.map(e.object)
        }
        return sections.map { "\n" + $0.joined(separator: "\n") + "\n" }.joined()
    }
}

/// The report, indexed once, and the renderings of its parts.
private struct Explainer {
    let report: JSON
    let all: Bool
    let st: Style
    let categories: [JSON]
    let objects: [JSON]
    let findings: [JSON]
    let p: Double
    let floor: Double
    /// Metric weights by "category/metric", from the built-in rubric when the report used it; otherwise every metric counts 1.
    let metricWeights: [String: Double]
    /// Metric names and units by "category/metric", from the report's categories.
    let metricNames: [String: (name: String, unit: String)]
    /// A strict report of an unfinished board scores 0 whatever its categories score, so costs are shown on quality.
    let qualityOnly: Bool
    /// Object ids as listed: hierarchical net names without their sheet path ("net:/Power/+5V" → "net:+5V") when
    /// that leaves no two objects of a kind with the same name.
    let shortIDs: [String: String]

    init(report: JSON, all: Bool, st: Style) {
        self.report = report; self.all = all; self.st = st
        categories = report["categories"]?.array ?? []
        objects = report["objects"]?.array ?? []
        findings = report["findings"]?.array ?? []
        p = report["rubric"]?["power_mean_p"]?.double ?? -0.5
        floor = report["rubric"]?["floor"]?.double ?? 0.5
        var weights: [String: Double] = [:]
        var names: [String: (String, String)] = [:]
        let builtIn = Rubric.builtIn()
        if report["rubric"]?["sha256"]?.string == builtIn.sha256 {
            for c in builtIn.categories { for m in c.metrics { weights["\(c.id)/\(m.id)"] = m.weight } }
        }
        // Reports from before metric names were written: take the names from the built-in rubric.
        for c in builtIn.categories { for m in c.metrics { names["\(c.id)/\(m.id)"] = (m.name, m.unit) } }
        metricWeights = weights
        for c in categories {
            for m in c["metrics"]?.array ?? [] {
                guard let id = m["id"]?.string else { continue }
                names["\(c["id"]?.string ?? "")/\(id)"] = (m["name"]?.string ?? id, m["unit"]?.string ?? "")
            }
        }
        metricNames = names
        shortIDs = ScoreExplain.shortNames(objects)
        qualityOnly = report["score"]?["mode"]?.string == "strict" && (report["score"]?["completion"]?["unrouted"]?.int ?? 0) > 0
    }

    // MARK: Finding the target

    /// A category by id or name, in any case, with spaces, hyphens or underscores.
    func category(named target: String) -> JSON? {
        let key = Self.normalized(target)
        return categories.first { Self.normalized($0["id"]?.string ?? "") == key || Self.normalized($0["name"]?.string ?? "") == key }
    }

    /// An object by its id ("part:U8") or its name ("U8", "GND", "CANH / CANL"), in every category that scores it.
    /// A net name also finds the pair it belongs to.
    func objects(named target: String) -> [JSON] {
        for exact in [true, false] {
            let same: (String) -> Bool = exact ? { $0 == target } : { $0.lowercased() == target.lowercased() }
            let found = objects.filter { o in
                guard let id = o["id"]?.string else { return false }
                let short = display(id)
                if same(id) || same(Self.name(id)) || same(short) || same(Self.name(short)) { return true }
                return o["kind"]?.string == "pair"
                    && (Self.name(id).components(separatedBy: " / ") + Self.name(short).components(separatedBy: " / ")).contains(where: same)
            }
            if !found.isEmpty { return found }
        }
        return []
    }

    /// Up to eight object ids for the not-found message: names that start with the target, then ids
    /// that contain it, each in natural order.
    func close(to target: String) -> [String] {
        let t = target.lowercased()
        let ids = Set(objects.compactMap { $0["id"]?.string }).sorted(by: NaturalOrder.less)
        let starting = ids.filter { Self.name($0).lowercased().hasPrefix(t) }
        let containing = ids.filter { $0.lowercased().contains(t) && !Self.name($0).lowercased().hasPrefix(t) }
        return Array((starting + containing).prefix(8))
    }

    static func normalized(_ s: String) -> String {
        s.lowercased().map { $0 == " " || $0 == "-" ? "_" : $0 }.reduce(into: "") { $0.append($1) }
    }

    /// "net:/Power/+5V" → "net:+5V"; "pair:/Hs/D_N / /Hs/D_P" → "pair:D_N / D_P". KiCad's hierarchical names start
    /// with "/"; the last segment is the net's own name.
    static func shortened(_ id: String) -> String {
        guard let colon = id.firstIndex(of: ":") else { return id }
        let kind = id[...colon]
        let names = id[id.index(after: colon)...].components(separatedBy: " / ").map { n -> String in
            guard n.hasPrefix("/"), let leaf = n.split(separator: "/").last, !leaf.isEmpty else { return n }
            return String(leaf)
        }
        return kind + names.joined(separator: " / ")
    }

    func display(_ id: String) -> String { shortIDs[id] ?? id }

    /// "part:U8" → "U8".
    static func name(_ id: String) -> String {
        guard let colon = id.firstIndex(of: ":") else { return id }
        return String(id[id.index(after: colon)...])
    }

    // MARK: Category table

    func table() -> [String] {
        var lines: [String] = []
        let totalWeight = categories.filter { $0["status"]?.string == "assessed" }.reduce(0) { $0 + ($1["weight"]?.double ?? 0) }
        let width = max(16, categories.map { ($0["name"]?.string ?? "").count }.max() ?? 0) + 2
        lines.append(st.dim("  " + "Category".padding(toLength: width, withPad: " ", startingAt: 0)
            + "weight".leftPadded(7) + "share".leftPadded(7) + "score".leftPadded(7) + "coverage".leftPadded(10) + "objects".leftPadded(9)
            + (qualityOnly ? "costs quality" : "costs board").leftPadded(15)))
        for c in categories {
            let name = (c["name"]?.string ?? "?").padding(toLength: width, withPad: " ", startingAt: 0)
            let weight = c["weight"]?.double ?? 0
            guard c["status"]?.string == "assessed" else {
                lines.append(st.dim("  " + name + number(weight).leftPadded(7) + "—".leftPadded(7) + "—".leftPadded(7) + "   "
                    + (c["reason"]?.string ?? c["status"]?.string ?? "")))
                continue
            }
            let s = c["score"]?.double
            lines.append("  " + name + number(weight).leftPadded(7)
                + percent(totalWeight > 0 ? weight / totalWeight : 0).leftPadded(7)
                + st.score(fixed(s ?? 0).leftPadded(7), s)
                + percent(c["coverage"]?.double ?? 0).leftPadded(10)
                + Summary.count(c["objects"]).leftPadded(9)
                + cost(categoryCost(c), width: 15))
        }
        lines.append(st.dim(qualityOnly
            ? "  costs quality: the rise in quality if that category scored 10 (the strict board score stays 0 until every connection is routed)"
            : "  costs board: the rise in the board score if that category scored 10 · -e explains each category, -c <name> one"))
        return lines
    }

    // MARK: Category

    func category(_ c: JSON) -> [String] {
        let id = c["id"]?.string ?? "?", name = c["name"]?.string ?? id
        guard c["status"]?.string == "assessed", let score = c["score"]?.double else {
            return [st.bold(name) + "  " + st.dim("not scored: " + (c["reason"]?.string ?? c["status"]?.string ?? "?"))]
        }
        let members = objects.filter { $0["category"]?.string == id }
        let totalWeight = categories.filter { $0["status"]?.string == "assessed" }.reduce(0) { $0 + ($1["weight"]?.double ?? 0) }
        var lines = [st.bold(name) + "  " + st.score(fixed(score), score, bold: true) + " / 10"
            + st.dim(" · weight \(number(c["weight"]?.double ?? 0)) of \(number(totalWeight)) · coverage \(percent(c["coverage"]?.double ?? 0))")
            + " · costs \(parent) " + cost(categoryCost(c))]

        // What the category is made of: objects by kind, and how their scores spread.
        var kinds: [String: Int] = [:]
        for o in members { kinds[o["kind"]?.string ?? "?", default: 0] += 1 }
        let kindText = kinds.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.value) \(plural($0.key, $0.value))" }.joined(separator: ", ")
        lines.append(st.dim("  Weighted power mean of \(members.count) objects (\(kindText))."))
        let scores = members.compactMap { $0["score"]?.double }
        let good = scores.filter { $0 >= 8 }.count, fair = scores.filter { $0 >= 6 && $0 < 8 }.count, poor = scores.filter { $0 < 6 }.count
        var spread = [st.green("\(good) at 8 or more"), st.yellow("\(fair) from 6 to 8"), st.red("\(poor) under 6")]
        if members.count > scores.count { spread.append(st.dim("\(members.count - scores.count) not assessed")) }
        lines.append("  Object scores: " + spread.joined(separator: " · "))

        // Each metric: where it was measured, how it scored, and what fixing it everywhere would be worth.
        var metricIDs = (c["metrics"]?.array ?? []).compactMap { $0["id"]?.string }
        for o in members {
            for m in o["metrics"]?.array ?? [] { if let mid = m["id"]?.string, !metricIDs.contains(mid) { metricIDs.append(mid) } }
        }
        if !metricIDs.isEmpty {
            lines.append("")
            let base = recomputedCategory(id, members, fixing: nil)
            let nameWidth = max(6, metricIDs.map { label(id, $0).count }.max() ?? 0) + 2
            lines.append(st.dim("  " + "Metric".padding(toLength: nameWidth, withPad: " ", startingAt: 0) + "objects".leftPadded(8)
                + "mean".leftPadded(7)
                + (base != nil ? "category".leftPadded(10) + (qualityOnly ? "quality" : "board").leftPadded(8) : "")))
            for m in metricIDs {
                let measured = members.compactMap { o -> (id: String, score: Double)? in
                    guard let metric = (o["metrics"]?.array ?? []).first(where: { $0["id"]?.string == m }), let s = metric["score"]?.double else { return nil }
                    return (o["id"]?.string ?? "?", s)
                }
                let name = label(id, m).padding(toLength: nameWidth, withPad: " ", startingAt: 0)
                guard !measured.isEmpty else {
                    lines.append(st.dim("  " + name + "0".leftPadded(8) + "     —"))
                    continue
                }
                let mean = measured.reduce(0) { $0 + $1.score } / Double(measured.count)
                var line = "  " + name + Summary.count(.int(Int64(measured.count))).leftPadded(8) + st.score(fixed(mean).leftPadded(7), mean)
                if let base, let raised = recomputedCategory(id, members, fixing: m) {
                    let g = max(0, raised - base)
                    line += cost(g, width: 10) + cost(boardGain(category: id, from: c["score"]?.double ?? base, by: g), width: 8)
                }
                lines.append(line)
            }
            if base != nil { lines.append(st.dim("  category, \(qualityOnly ? "quality" : "board"): the rise in each if that metric scored 10 on every object.")) }
        }

        // The objects that cost the category most.
        let ranked = members.sorted {
            ($1["gain"]?.double ?? 0, $0["score"]?.double ?? 10, $0["id"]?.string ?? "") < ($0["gain"]?.double ?? 0, $1["score"]?.double ?? 10, $1["id"]?.string ?? "")
        }
        // Only what moves the board by 0.005 or more; when nothing does, the few lowest scores.
        let costly = ranked.filter { objectCost($0) >= 0.005 }
        let shown = all ? ranked : costly.isEmpty ? Array(ranked.prefix(3)) : Array(costly.prefix(10))
        lines.append("")
        lines.append(st.bold(all ? "Objects" : costly.isEmpty ? "Lowest-scoring objects" : "Objects costing the most")
            + st.dim(" (rise in \(parent) if fixed, score, worst metric)"))
        let idWidth = min(34, (shown.map { display($0["id"]?.string ?? "").count }.max() ?? 0) + 2)
        for o in shown {
            let s = o["score"]?.double
            var line = "  " + cost(objectCost(o), width: 6) + "  "
                + clipped(display(o["id"]?.string ?? "?"), idWidth - 2).padding(toLength: idWidth, withPad: " ", startingAt: 0)
                + st.score((s.map { fixed($0) } ?? "—").leftPadded(5), s)
            if let worst = worstMetric(o, category: id) { line += st.dim("  " + worst) }
            lines.append(line)
        }
        let rest = ranked.count - shown.count
        if rest > 0 {
            lines.append(st.dim("  … \(rest) more" + (all || costly.count > shown.count ? "" : costly.isEmpty ? "" : " each costing under 0.005")
                + "; --all lists them, --object <name> shows one."))
        }

        let mine = findings.filter { $0["category"]?.string == id }
        if !mine.isEmpty {
            lines.append("")
            lines.append(st.bold("Findings") + "  " + severityCounts(mine))
        }
        return lines
    }

    // MARK: Object

    func object(_ o: JSON) -> [String] {
        let id = o["id"]?.string ?? "?", categoryID = o["category"]?.string ?? "?"
        let category = categories.first { $0["id"]?.string == categoryID }
        let categoryName = category?["name"]?.string ?? categoryID
        let s = o["score"]?.double
        let siblings = objects.filter { $0["category"]?.string == categoryID && $0["score"]?.double != nil }
        let siblingWeight = siblings.reduce(0) { $0 + ($1["weight"]?.double ?? 0) }
        let weight = o["weight"]?.double ?? 0

        var lines = [st.bold(id) + st.dim(" in ") + st.bold(categoryName) + "  " + st.score(s.map { fixed($0) } ?? "—", s, bold: true) + " / 10"]
        var facts = ["weight \(number(weight))" + (siblingWeight > 0 ? " (\(percent(weight / siblingWeight, 1)) of the category)" : "")]
        if let c = o["coverage"]?.double, c < 1 { facts.append("coverage \(percent(c))") }
        lines.append(st.dim("  " + facts.joined(separator: " · ")))
        lines.append("  Costs \(categoryName) " + cost(o["gain"]?.double ?? 0) + " and \(parent) " + cost(objectCost(o))
            + st.dim(" (rise if it scored 10)"))

        let metrics = o["metrics"]?.array ?? []
        let scored = metrics.filter { $0["score"]?.double != nil }
        lines.append("")
        lines.append(st.dim(scored.count == 1 ? "  Its score is its one metric's:" : "  Weighted power mean of \(scored.count) metric scores:"))
        let items = metricItems(o, category: categoryID)
        let consistent = items.flatMap { Aggregate.powerMean($0, p: p, floor: floor) }.map { abs($0 - (s ?? -1)) <= 0.015 } ?? false
        func value(_ m: JSON) -> String {
            Summary.measured(m["value"]?.double ?? 0, unit: metricNames["\(categoryID)/\(m["id"]?.string ?? "")"]?.unit ?? "")
        }
        let nameWidth = (metrics.map { label(categoryID, $0["id"]?.string ?? "?").count }.max() ?? 0) + 2
        let valueWidth = (scored.map { value($0).count }.max() ?? 0) + 2
        var k = 0
        for m in metrics {
            let name = label(categoryID, m["id"]?.string ?? "?").padding(toLength: nameWidth, withPad: " ", startingAt: 0)
            guard let ms = m["score"]?.double else {
                lines.append(st.dim("  " + name + "not assessed" + (m["reason"]?.string.map { ": " + $0 } ?? "")))
                continue
            }
            var line = "  " + name + value(m).padding(toLength: valueWidth, withPad: " ", startingAt: 0) + st.score(fixed(ms).leftPadded(5), ms)
            if consistent, let items, scored.count > 1 {
                line += "  " + cost(Aggregate.gain(items, at: k, p: p, floor: floor), width: 5) + st.dim(" if 10")
            }
            if let of = m["of"]?.string, !of.isEmpty { line += st.dim("  " + of) }
            lines.append(line)
            k += 1
        }

        let mine = findings.filter { $0["object"]?.string == id && ($0["category"]?.string == categoryID) }
        if !mine.isEmpty {
            lines.append("")
            lines.append(st.bold("Findings"))
            for f in mine { lines.append(findingLine(f)) }
        }
        // Unrouted connections belong to no category; show them with the net's first entry.
        if o["kind"]?.string == "net", objects.first(where: { $0["id"]?.string == id })?["category"]?.string == categoryID {
            let open = findings.filter { $0["object"]?.string == id && $0["category"]?.string == "completion" }
            if !open.isEmpty {
                lines.append("")
                lines.append(st.bold("Completion"))
                for f in open { lines.append(findingLine(f)) }
            }
        }
        return lines
    }

    // MARK: Arithmetic

    /// The object's assessed metric scores with their rubric weights, in report order; nil when any weight is unknown.
    func metricItems(_ o: JSON, category: String, fixing: String? = nil) -> [(score: Double, weight: Double)]? {
        (o["metrics"]?.array ?? []).compactMap { m -> (score: Double, weight: Double)? in
            guard let s = m["score"]?.double, let mid = m["id"]?.string else { return nil }
            return (mid == fixing ? 10 : s, metricWeights["\(category)/\(mid)"] ?? 1)
        }
    }

    /// The category's score worked out again from its objects' metric scores, with one metric scoring 10 everywhere.
    /// Objects whose recomputed score does not match the report keep their reported score. Nil when the
    /// recomputation without a fixed metric does not give back the reported category score.
    func recomputedCategory(_ id: String, _ members: [JSON], fixing metric: String?) -> Double? {
        let items = members.compactMap { o -> (score: Double, weight: Double)? in
            guard let reported = o["score"]?.double else { return nil }
            let weight = o["weight"]?.double ?? 0
            guard let own = metricItems(o, category: id).flatMap({ Aggregate.powerMean($0, p: p, floor: floor) }),
                  abs(own - reported) <= 0.015 else { return (reported, weight) }
            let raised = metricItems(o, category: id, fixing: metric).flatMap { Aggregate.powerMean($0, p: p, floor: floor) } ?? own
            return (metric == nil ? own : raised, weight)
        }
        guard let value = Aggregate.powerMean(items, p: p, floor: floor) else { return nil }
        if metric == nil, let reported = categories.first(where: { $0["id"]?.string == id })?["score"]?.double, abs(value - reported) > 0.015 {
            return nil
        }
        return value
    }

    var parent: String { qualityOnly ? "quality" : "the board" }

    /// What a category costs the board, or quality when the strict board is 0.
    func categoryCost(_ c: JSON) -> Double {
        guard qualityOnly else { return c["gain"]?.double ?? 0 }
        guard let s = c["score"]?.double, let id = c["id"]?.string else { return 0 }
        return boardGain(category: id, from: s, by: 10 - s)
    }

    /// What an object costs the board, or quality when the strict board is 0.
    func objectCost(_ o: JSON) -> Double {
        guard qualityOnly else { return o["board_gain"]?.double ?? 0 }
        let id = o["category"]?.string ?? ""
        guard let s = categories.first(where: { $0["id"]?.string == id })?["score"]?.double else { return 0 }
        return boardGain(category: id, from: s, by: o["gain"]?.double ?? 0)
    }

    /// The board's rise when category `id` rises by `gain`, in the report's mode; quality's when the strict board is 0.
    func boardGain(category id: String, from score: Double, by gain: Double) -> Double {
        guard gain > 0 else { return 0 }
        func board(_ raised: Double?) -> Double? {
            let items = categories.compactMap { c -> (score: Double, weight: Double)? in
                guard c["status"]?.string == "assessed", let s = c["score"]?.double else { return nil }
                return (c["id"]?.string == id ? (raised ?? s) : s, c["weight"]?.double ?? 0)
            }
            guard let q = Aggregate.powerMean(items, p: p, floor: floor) else { return nil }
            let completion = report["score"]?["completion"] ?? .null
            if qualityOnly || (completion["unrouted"]?.int ?? 0) == 0 { return q }
            return report["score"]?["mode"]?.string == "partial" ? q * (completion["factor"]?.double ?? 1) : 0
        }
        guard let before = board(nil), let after = board(min(10, score + gain)) else { return 0 }
        return max(0, after - before)
    }

    // MARK: Text

    /// A metric's name, else its id.
    func label(_ category: String, _ metric: String) -> String { metricNames["\(category)/\(metric)"]?.name ?? metric }

    /// The object's lowest-scoring metric: "Decap path 22.3 mm, 6.33".
    func worstMetric(_ o: JSON, category: String) -> String? {
        let scored = (o["metrics"]?.array ?? []).filter { $0["score"]?.double != nil }
        guard scored.count > 0, let m = scored.min(by: { ($0["score"]?.double ?? 10) < ($1["score"]?.double ?? 10) }) else { return nil }
        let named = metricNames["\(category)/\(m["id"]?.string ?? "")"]
        var text = (named?.name ?? m["id"]?.string ?? "?") + " " + Summary.measured(m["value"]?.double ?? 0, unit: named?.unit ?? "")
        if scored.count > 1 { text += " scores " + fixed(m["score"]?.double ?? 0) }
        if let of = m["of"]?.string, !of.isEmpty { text += ", " + of }
        return text
    }

    func findingLine(_ f: JSON) -> String {
        let severity = f["severity"]?.string
        var text = "  " + st.severity((severity ?? "?").padding(toLength: 6, withPad: " ", startingAt: 0), severity) + (f["message"]?.string ?? "?")
        var place: [String] = []
        if let l = f["location"], let x = l["x_mm"]?.double, let y = l["y_mm"]?.double {
            place.append("at (\(JSON.format(x, decimals: 3)), \(JSON.format(y, decimals: 3))) mm" + (l["layer"]?.string.map { " on \($0)" } ?? ""))
        }
        if let pins = f["pins"]?.array?.compactMap(\.string), !pins.isEmpty {
            place.append("pins " + pins.prefix(6).joined(separator: ", ") + (pins.count > 6 ? ", …" : ""))
        }
        if f["inferred_intent"]?.bool == true { place.append("rests on inferred intent") }
        if !place.isEmpty { text += st.dim(" · " + place.joined(separator: " · ")) }
        return text
    }

    func severityCounts(_ list: [JSON]) -> String {
        var counts: [String: Int] = [:]
        for f in list { counts[f["severity"]?.string ?? "?", default: 0] += 1 }
        return ["major", "minor", "info"].compactMap { s in counts[s].map { st.severity("\($0) \(s)", s) } }.joined(separator: " · ")
    }

    /// A gain: green "+0.34" when it is worth fixing, dim otherwise.
    func cost(_ gain: Double, width: Int = 0) -> String {
        let text = ("+" + fixed(gain)).leftPadded(width)
        return gain >= 0.005 ? st.green(text) : st.dim(text)
    }

    func fixed(_ x: Double) -> String { Summary.fixed(x, 2) }
    func percent(_ x: Double, _ decimals: Int = 0) -> String { Summary.percent(x, decimals) }
    /// A number with no more decimals than it needs: 20, 2.7, 0.0096, −0.5.
    func number(_ x: Double) -> String {
        let s = JSON.format(x, decimals: 4)
        return s.hasPrefix("-") ? "−" + s.dropFirst() : s
    }
    func clipped(_ s: String, _ width: Int) -> String { s.count <= width ? s : String(s.prefix(width - 1)) + "…" }
    func plural(_ kind: String, _ n: Int) -> String { n == 1 || kind.hasSuffix("s") ? kind : kind + "s" }
}
