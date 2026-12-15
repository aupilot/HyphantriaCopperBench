/// "1 zone", "3 zones": for importers' notes.
public func counted(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

/// Makes names unique in order: the first keeps its name, later ones get `~2`, `~3`, …
public func uniqued(_ names: [String]) -> [String] {
    var seen: [String: Int] = [:]
    let taken = Set(names)
    return names.map { name in
        let count = seen[name, default: 0] + 1
        seen[name] = count
        guard count > 1 else { return name }
        var n = count, candidate = "\(name)~\(n)"
        while taken.contains(candidate) { n += 1; candidate = "\(name)~\(n)" }
        return candidate
    }
}
