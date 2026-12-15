import CopperJSON
/// The terminal summary, rendered from the report alone so it can never disagree with it.
public enum Summary {
    /// The score first, then what was read, then the breakdown. `style` only adds colour codes to this text.
    /// `objectFixes` false leaves the objects out of "Fix first", for when every category's costliest objects
    /// are explained after it.
    public static func render(_ report: JSON, style: Style = .plain, objectFixes: Bool = true) -> String {
        var lines = headline(report, style)
        lines.append("")
        lines += boardLines(report, style)
        lines += breakdown(report, style, objectFixes: objectFixes)
        return lines.joined(separator: "\n") + "\n"
    }

    /// "Score     8.91 / 10 (strict)", then coverage and rubric.
    static func headline(_ report: JSON, _ st: Style) -> [String] {
        guard let score = report["score"], score.object != nil else { return [row("Score", st.dim("not scored"), st)] }
        let mode = score["mode"]?.string ?? "?"
        let completion = score["completion"] ?? .null
        let unrouted = completion["unrouted"]?.int ?? 0
        let other = mode == "strict" ? "partial" : "strict"
        var detail: [String] = []
        switch score["status"]?.string {
        case "incomplete":
            detail.append(st.red("strict: \(count(completion["unrouted"])) of \(count(completion["connections"])) connections unrouted"))
        case "not_assessable":
            detail.append(st.red("nothing could be assessed"))
        default:
            if mode == "partial" && unrouted > 0 {
                detail.append(st.yellow("\(percent(completion["fraction"]?.double ?? 0, 1)) routed") + ", × \(fixed(completion["factor"]?.double ?? 0, 2))")
            }
        }
        if let quality = score["quality"]?.double, unrouted > 0 { detail.append("quality " + st.score(fixed(quality, 2), quality)) }
        if unrouted > 0, let alt = score["by_mode"]?[other]?.double { detail.append("\(other) " + st.score(fixed(alt, 2), alt)) }
        let value = score["board"]?.double
        let board = st.score(value.map { fixed($0, 2) } ?? "—", value, bold: true)
        let rubric = report["rubric"]?["version"]?.string ?? "?"
        return [
            row("Score", "\(board) / 10 (\(mode))" + (detail.isEmpty ? "" : " · " + detail.joined(separator: " · ")), st),
            row("", st.dim("coverage \(percent(score["coverage"]?.double ?? 0, 0)) · rubric \(rubric)"), st),
        ]
    }

    /// The product and the board read: layers, parts, nets, copper, what is unrouted, intent and assumptions.
    static func boardLines(_ report: JSON, _ st: Style) -> [String] {
        let input = report["input"] ?? .null
        let board = input["board"] ?? .null
        let format = input["format"]?.string ?? "?", version = input["format_version"]?.string ?? "?"
        var lines = ["\(st.product()) · \(st.bold(input["name"]?.string ?? "?")) " + st.dim("(\(format) \(version))")]

        var boardLine = ["\(board["copper_layers"]?.array?.count ?? 0) copper layers"]
        if let outline = board["outline"], let w = outline["width_mm"]?.double, let h = outline["height_mm"]?.double {
            boardLine.append("\(fixed(w, 1)) × \(fixed(h, 1)) mm")
        } else {
            boardLine.append("no outline")
        }
        if let t = board["thickness_mm"]?.double { boardLine.append("\(fixed(t, 2)) mm thick") }
        lines.append(row("Board", boardLine.joined(separator: " · "), st))

        let parts = board["components"] ?? .null, pads = board["pads"] ?? .null
        lines.append(row("Parts", "\(count(parts["placed"])) placed (\(count(parts["top"])) top, \(count(parts["bottom"])) bottom) · \(count(pads["total"])) pads", st))

        let nets = board["nets"] ?? .null
        lines.append(row("Nets", "\(count(nets["total"])) · \(count(nets["multi_pad"])) with 2+ pads", st))

        let tracks = board["tracks"] ?? .null, vias = board["vias"] ?? .null, zones = board["zones"] ?? .null
        let length = tracks["length_mm"]?.double ?? 0
        lines.append(row("Copper", "\(count(tracks["segments"])) track segments, \(grouped(Int64(length.rounded()))) mm · "
            + "\(count(vias["total"])) vias · \(count(zones["total"])) pours (\(count(zones["islands"])) islands)", st))

        let unrouted = board["unrouted"] ?? .null
        let connections = unrouted["connections"]?.int ?? 0
        if connections == 0 {
            lines.append(row("Unrouted", st.green("none"), st))
        } else {
            let worst = (unrouted["by_net"]?.array ?? [])
                .sorted { ($1["connections"]?.int ?? 0, $0["net"]?.string ?? "") < ($0["connections"]?.int ?? 0, $1["net"]?.string ?? "") }
                .prefix(4).map { "\($0["net"]?.string ?? "?") (\($0["connections"]?.int ?? 0))" }
            let more = (unrouted["nets"]?.int ?? 0) > 4 ? ", …" : ""
            lines.append(row("Unrouted", st.red("\(connections) connections on \(count(unrouted["nets"])) nets") + ": \(worst.joined(separator: ", "))\(more)", st))
        }

        let notes = input["notes"]?.array?.count ?? 0
        if notes > 0 { lines.append(row("Notes", "\(notes) import notes in the report", st)) }
        if let intent = report["intent"], intent.object != nil { lines.append(row("Intent", intentLine(intent, st), st)) }
        if let assumed = report["score"]?["assumptions"]?.array?.compactMap(\.string), !assumed.isEmpty {
            lines.append(row("Assumed", st.dim(assumed.joined(separator: " · ")), st))
        }
        return lines
    }

    /// "212 nets (180 rules, 28 ai, 4 user) · 38 parts · 9 low-confidence · BMS.copperbench-intent.json"
    static func intentLine(_ intent: JSON, _ st: Style = .plain) -> String {
        let nets = intent["nets"] ?? .null, parts = intent["parts"] ?? .null
        let sources = ["rules", "ai", "user"].compactMap { s in nets["by_source"]?[s]?.int.map { "\($0) \(s)" } }
        let partSources = ["rules", "ai", "user"].compactMap { s in parts["by_source"]?[s]?.int.map { "\($0) \(s)" } }
        var text = "\(count(nets["total"])) nets (\(sources.joined(separator: ", "))) · \(count(parts["with_intent"])) parts"
        if partSources.count > 1 || parts["by_source"]?["rules"] == nil { text += " (\(partSources.joined(separator: ", ")))" }
        let removed = intent["removed"]?.array?.compactMap(\.string) ?? []
        if !removed.isEmpty {
            text += " · role removed by you: " + (removed.count <= 4 ? removed.joined(separator: ", ") : "\(removed.count) entries")
        }
        let low = (intent["low_confidence"]?["nets"]?.array?.count ?? 0) + (intent["low_confidence"]?["parts"]?.array?.count ?? 0)
        if low > 0 { text += " · " + st.yellow("\(low) low-confidence") }
        text += " · " + st.dim(intent["file"]?.string ?? "inferred, not saved")
        let dropped = intent["dropped"]?.array?.count ?? 0
        if dropped > 0 { text += " · " + st.yellow("\(dropped) edited entries no longer match; run copperbench intent") }
        if let version = intent["file_rules_version"]?.string {
            text += " · " + st.yellow("the file is from rules v\(version): edits not marked \"user\" are ignored; run copperbench intent to refresh it")
        }
        return text
    }

    /// The category table, what to fix first, and the findings by severity.
    static func breakdown(_ report: JSON, _ st: Style, objectFixes: Bool = true) -> [String] {
        guard let score = report["score"], score.object != nil else { return [] }
        var lines: [String] = []
        let completion = score["completion"] ?? .null
        let unrouted = completion["unrouted"]?.int ?? 0

        lines.append("")
        lines += ScoreExplain.table(report, style: st)
        let categories = report["categories"]?.array ?? []

        // What to fix first: completion, then objects by their effect on the board score.
        var fixes: [(gain: Double, plain: String, text: String, detail: String?)] = []
        if unrouted > 0, let g = (score["gains"]?.array ?? []).first(where: { $0["item"]?.string == "completion" })?["gain"]?.double {
            let text = "route the \(count(completion["unrouted"])) missing connections on \(count(completion["unrouted_nets"])) nets"
            fixes.append((g, text, st.red(text), nil))
        }
        let names = Dictionary(categories.map { ($0["id"]?.string ?? "", $0["name"]?.string ?? "") }, uniquingKeysWith: { a, _ in a })
        // A finding's sentence says best what a metric measured: "372.7 mm of track (52.86% of the track length) is
        // within 10% of the track width rule of 0.15 mm".
        var sentences: [String: String] = [:]
        for f in report["findings"]?.array ?? [] {
            guard let object = f["object"]?.string, let rule = f["rule"]?.string, let message = f["message"]?.string else { continue }
            sentences["\(object)|\(rule)"] = sentences["\(object)|\(rule)"] ?? message
        }
        var metricNames: [String: (name: String, unit: String)] = [:]
        for c in categories {
            for m in c["metrics"]?.array ?? [] {
                guard let id = m["id"]?.string, let name = m["name"]?.string else { continue }
                metricNames["\(c["id"]?.string ?? "")/\(id)"] = (name, m["unit"]?.string ?? "")
            }
        }
        for o in objectFixes ? report["objects"]?.array ?? [] : [] {
            guard let g = o["board_gain"]?.double, g >= 0.005 else { continue }
            let worst = (o["metrics"]?.array ?? []).filter { $0["score"]?.double != nil }
                .min { ($0["score"]?.double ?? 10) < ($1["score"]?.double ?? 10) }
            let category = o["category"]?.string ?? ""
            let head = "\(names[category] ?? "?"): \(o["id"]?.string ?? "?")"
            var detail: String?
            if let m = worst {
                // The worst metric in words, then its score: the finding's sentence, else
                // "Near the rule: 52.9% · rule 0.15 mm (declared) · scores 3.1/10".
                let id = m["id"]?.string ?? "?", s = m["score"]?.double ?? 0
                let named = metricNames["\(category)/\(id)"]
                var parts = ["\(named?.name ?? id): \(measured(m["value"]?.double ?? 0, unit: named?.unit ?? ""))"]
                if let of = m["of"]?.string, !of.isEmpty { parts.append(of) }
                if let sentence = sentences["\(o["id"]?.string ?? "")|\(category).\(id)"] { parts = [sentence] }
                detail = st.dim(parts.joined(separator: " · ") + " · scores ") + st.score(fixed(s, 1), s) + st.dim("/10")
            }
            fixes.append((g, head, head, detail))
        }
        fixes.sort { ($1.gain, $0.plain) < ($0.gain, $1.plain) }
        if !fixes.isEmpty {
            lines.append("")
            lines.append(st.bold("Fix first") + st.dim(" (rise in the board score if fixed)"))
            for f in fixes.prefix(6) {
                lines.append("  " + st.green("+\(fixed(f.gain, 2).leftPadded(4))") + "  \(f.text)" + (f.detail.map { st.dim(" · ") + $0 } ?? ""))
            }
        }

        let findings = report["findings"]?.array ?? []
        if !findings.isEmpty {
            var bySeverity: [String: Int] = [:]
            for f in findings { bySeverity[f["severity"]?.string ?? "?", default: 0] += 1 }
            lines.append("")
            let counts = ["major", "minor", "info"].compactMap { s in bySeverity[s].map { st.severity("\($0) \(s)", s) } }
            lines.append(row("Findings", counts.joined(separator: " · "), st))
        }
        return lines
    }

    static func percent(_ fraction: Double, _ decimals: Int) -> String { fixed(fraction * 100, decimals) + "%" }

    /// A metric value in its rubric unit: "52.9%", "1.00×", "31.4 mm", "12% of length".
    static func measured(_ value: Double, unit: String) -> String {
        func number(_ v: Double) -> String {
            if v == v.rounded() && abs(v) < 1e9 { return fixed(v, 0) }
            return fixed(v, abs(v) >= 100 ? 0 : abs(v) >= 10 ? 1 : 2)
        }
        switch unit {
        case "": return number(value)
        case "%": return number(value) + "%"
        case "×", "ratio": return fixed(value, 2) + (unit == "×" ? "×" : "")
        case _ where unit.hasPrefix("fraction of "): return number(value * 100) + "% of " + unit.dropFirst("fraction of ".count)
        case _ where unit.hasPrefix("×"): return fixed(value, 2) + unit
        default: return number(value) + " " + unit
        }
    }

    /// A labelled line; the label is padded before it is styled, so columns line up with colour on or off.
    static func row(_ label: String, _ text: String, _ st: Style = .plain) -> String {
        st.bold(label) + String(repeating: " ", count: max(1, 10 - label.count)) + text
    }

    static func count(_ value: JSON?) -> String { grouped(value?.int ?? 0) }

    /// 12345 → "12,345", the same on every platform and locale.
    static func grouped(_ n: Int64) -> String {
        let digits = String(n.magnitude)
        var out = ""
        for (i, c) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out += "," }
            out.append(c)
        }
        return (n < 0 ? "-" : "") + out
    }

    public static func fixed(_ value: Double, _ decimals: Int) -> String {
        let s = JSON.format(value, decimals: decimals)
        guard decimals > 0 else { return s }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        let fraction = parts.count > 1 ? String(parts[1]) : ""
        return String(parts[0]) + "." + fraction + String(repeating: "0", count: decimals - fraction.count)
    }
}

extension String {
    func leftPadded(_ width: Int) -> String { count >= width ? self : String(repeating: " ", count: width - count) + self }
}
