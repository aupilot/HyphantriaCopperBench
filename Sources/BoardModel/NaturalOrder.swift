/// Orders names so `R2` comes before `R10` and `U3.2` before `U3.12`: runs of digits
/// compare by value, everything else by Unicode scalar. Ties fall back to plain string
/// order, so the order is total and the same on every platform.
public enum NaturalOrder {
    public static func less(_ a: String, _ b: String) -> Bool {
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        var i = 0, j = 0
        while i < x.count && j < y.count {
            if isDigit(x[i]) && isDigit(y[j]) {
                let si = i, sj = j
                while i < x.count && isDigit(x[i]) { i += 1 }
                while j < y.count && isDigit(y[j]) { j += 1 }
                let da = trimZeros(x[si..<i]), db = trimZeros(y[sj..<j])
                if da.count != db.count { return da.count < db.count }
                for (p, q) in zip(da, db) where p != q { return p.value < q.value }
            } else {
                if x[i] != y[j] { return x[i].value < y[j].value }
                i += 1; j += 1
            }
        }
        if (x.count - i) != (y.count - j) { return (x.count - i) < (y.count - j) }
        return a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars) { $0.value < $1.value }
    }

    private static func isDigit(_ s: Unicode.Scalar) -> Bool { s.value >= 48 && s.value <= 57 }
    private static func trimZeros(_ s: ArraySlice<Unicode.Scalar>) -> ArraySlice<Unicode.Scalar> {
        var t = s
        while t.count > 1, t.first?.value == 48 { t = t.dropFirst() }
        return t
    }
}

extension Board {
    /// Pad names by net, both in natural order.
    public var padsByNet: [String: [String]] {
        var byNet: [String: [String]] = [:]
        for pad in pads { if let net = pad.net { byNet[net, default: []].append(pad.name) } }
        return byNet.mapValues { $0.sorted(by: NaturalOrder.less) }
    }

    /// One line per net with pads: its name, a tab and its pad names. The netlist hash is taken over this text,
    /// so it is unchanged when copper moves and changes when a connection is added, removed or renamed.
    public var netlistText: String {
        let pads = padsByNet
        return pads.keys.sorted(by: NaturalOrder.less).map { "\($0)\t\(pads[$0]!.joined(separator: " "))\n" }.joined()
    }
}
