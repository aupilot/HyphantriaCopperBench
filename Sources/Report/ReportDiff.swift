import CopperJSON

/// `copperbench diff`: two reports side by side. Findings are matched by fingerprint
/// (rule, object, layer), so they survive small moves between revisions.
public enum ReportDiff {
    public static func render(before a: JSON, after b: JSON, beforeName: String, afterName: String, style st: Style = .plain) -> String {
        var lines: [String] = []
        let nameA = a["input"]?["name"]?.string ?? beforeName, nameB = b["input"]?["name"]?.string ?? afterName
        lines.append("\(st.product()) diff · \(st.bold(nameA)) → \(st.bold(nameB))")

        // Warnings first: anything that makes the numbers less comparable.
        if a["rubric"]?["sha256"]?.string != b["rubric"]?["sha256"]?.string {
            lines.append(st.yellow("Warning: the reports use different rubrics (\(a["rubric"]?["version"]?.string ?? "?") and "
                + "\(b["rubric"]?["version"]?.string ?? "?")); score changes mix rubric and board changes."))
        }
        if a["input"]?["netlist_sha256"]?.string != b["input"]?["netlist_sha256"]?.string {
            lines.append(st.yellow("Note: the netlists differ, so these are not two routings of the same circuit."))
        }
        let modeA = a["score"]?["mode"]?.string ?? "?", modeB = b["score"]?["mode"]?.string ?? "?"
        if modeA != modeB {
            lines.append(st.yellow("Note: the headline scores use different modes (\(modeA), \(modeB)); both modes are compared below."))
        }
        lines.append("")

        // Scores in both modes, then quality and completion.
        let width = 20
        func pad(_ s: String) -> String { s.padding(toLength: width, withPad: " ", startingAt: 0) }
        lines.append(st.dim(pad("") + "before".leftPadded(8) + "after".leftPadded(8) + "change".leftPadded(9)))
        /// `lowerIsBetter` flips the colour of a change, for counts of unrouted connections.
        func line(_ label: String, _ x: Double?, _ y: Double?, decimals: Int = 2, unit: String = "", lowerIsBetter: Bool = false) {
            let sx = x.map { Summary.fixed($0, decimals) + unit } ?? "—", sy = y.map { Summary.fixed($0, decimals) + unit } ?? "—"
            var change = "", d = 0.0
            if let x, let y {
                // The change between the values as shown, so the three columns always agree.
                d = (Double(Summary.fixed(y, decimals)) ?? y) - (Double(Summary.fixed(x, decimals)) ?? x)
                let shown = Summary.fixed(abs(d), decimals)
                change = Double(shown) == 0 ? "=" : (d > 0 ? "+" : "−") + shown + unit
                if Double(shown) == 0 { d = 0 }
            }
            let padded = change.leftPadded(9)
            let coloured = d == 0 ? st.dim(padded) : (d > 0) != lowerIsBetter ? st.green(padded) : st.red(padded)
            lines.append(pad(label) + sx.leftPadded(8) + sy.leftPadded(8) + coloured)
        }
        for mode in ["strict", "partial"] {
            line("Board (\(mode))", a["score"]?["by_mode"]?[mode]?.double, b["score"]?["by_mode"]?[mode]?.double)
        }
        line("Quality", a["score"]?["quality"]?.double, b["score"]?["quality"]?.double)
        line("Coverage", (a["score"]?["coverage"]?.double).map { $0 * 100 }, (b["score"]?["coverage"]?.double).map { $0 * 100 },
             decimals: 0, unit: "%")
        line("Unrouted", (a["score"]?["completion"]?["unrouted"]?.double), (b["score"]?["completion"]?["unrouted"]?.double), decimals: 0,
             lowerIsBetter: true)

        let categoriesA = a["categories"]?.array ?? [], categoriesB = b["categories"]?.array ?? []
        var ids: [String] = categoriesA.compactMap { $0["id"]?.string }
        for c in categoriesB { if let id = c["id"]?.string, !ids.contains(id) { ids.append(id) } }
        for id in ids {
            let ca = categoriesA.first { $0["id"]?.string == id }, cb = categoriesB.first { $0["id"]?.string == id }
            guard ca?["score"]?.double != nil || cb?["score"]?.double != nil else { continue }
            line("  " + (cb?["name"]?.string ?? ca?["name"]?.string ?? id), ca?["score"]?.double, cb?["score"]?.double)
        }

        // Findings by fingerprint.
        func index(_ r: JSON) -> [String: JSON] {
            Dictionary((r["findings"]?.array ?? []).compactMap { f in f["fingerprint"]?.string.map { ($0, f) } }, uniquingKeysWith: { x, _ in x })
        }
        let fa = index(a), fb = index(b)
        let rank = ["major": 0, "minor": 1, "info": 2]
        func order(_ x: JSON, _ y: JSON) -> Bool {
            (rank[x["severity"]?.string ?? ""] ?? 3, x["score"]?.double ?? 10, x["fingerprint"]?.string ?? "")
                < (rank[y["severity"]?.string ?? ""] ?? 3, y["score"]?.double ?? 10, y["fingerprint"]?.string ?? "")
        }
        let new = fb.keys.filter { fa[$0] == nil }.map { fb[$0]! }.sorted(by: order)
        let resolved = fa.keys.filter { fb[$0] == nil }.map { fa[$0]! }.sorted(by: order)
        let kept = fb.keys.filter { fa[$0] != nil }
        let worse = kept.filter { (fb[$0]?["score"]?.double ?? 10) < (fa[$0]?["score"]?.double ?? 10) - 0.005 }.count
        let better = kept.filter { (fb[$0]?["score"]?.double ?? 10) > (fa[$0]?["score"]?.double ?? 10) + 0.005 }.count
        lines.append("")
        lines.append(st.bold("Findings") + "  \(new.count) new · \(resolved.count) resolved · \(kept.count) in both (\(worse) worse, \(better) better)")
        /// New findings are bad news (red sign), resolved ones good (green).
        func show(_ list: [JSON], _ sign: String) {
            for f in list.prefix(8) {
                let severity = f["severity"]?.string
                let mark = sign == "+" ? st.red(sign) : st.green(sign)
                lines.append("  \(mark) \(st.severity((severity ?? "?").padding(toLength: 5, withPad: " ", startingAt: 0), severity)) \(f["message"]?.string ?? "?")")
            }
            if list.count > 8 { lines.append(st.dim("    … and \(list.count - 8) more")) }
        }
        show(new, "+")
        show(resolved, "−")
        return lines.joined(separator: "\n") + "\n"
    }
}
