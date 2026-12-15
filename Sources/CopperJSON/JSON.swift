/// A JSON value with a byte-stable writer: keys sorted by Unicode scalar value, numbers
/// rounded to a fixed number of decimals and printed without platform formatting.
public indirect enum JSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    /// A real number rounded to `decimals` places; trailing zeros are not printed.
    case number(Double, decimals: Int)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    public static func mm(_ nanometres: Int64) -> JSON { .number(Double(nanometres) / 1_000_000, decimals: 3) }
    public static func score(_ value: Double) -> JSON { .number(value, decimals: 2) }
    public static func int(_ value: Int) -> JSON { .int(Int64(value)) }
    public static func optional(_ value: String?) -> JSON { value.map(JSON.string) ?? .null }

    public subscript(key: String) -> JSON? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var int: Int64? { if case .int(let i) = self { return i }; return nil }
    public var double: Double? {
        switch self {
        case .int(let i): Double(i)
        case .number(let d, _): d
        default: nil
        }
    }
    public var array: [JSON]? { if case .array(let a) = self { return a }; return nil }
    public var object: [String: JSON]? { if case .object(let o) = self { return o }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var isNull: Bool { self == .null }

    /// Two-space indented text ending in a newline. Arrays of scalars stay on one line.
    public func serialized() -> String {
        var out = ""
        write(to: &out, indent: 0)
        out += "\n"
        return out
    }

    /// The same value without the given top-level keys (for comparing runs).
    public func removing(_ keys: Set<String>) -> JSON {
        guard case .object(let fields) = self else { return self }
        return .object(fields.filter { !keys.contains($0.key) })
    }

    private var isScalar: Bool {
        switch self {
        case .array, .object: false
        default: true
        }
    }

    private func write(to out: inout String, indent: Int) {
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .int(let i): out += String(i)
        case .number(let d, let decimals): out += Self.format(d, decimals: decimals)
        case .string(let s): Self.quote(s, into: &out)
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            if items.allSatisfy(\.isScalar) {
                out += "["
                for (i, item) in items.enumerated() {
                    if i > 0 { out += ", " }
                    item.write(to: &out, indent: indent)
                }
                out += "]"
                return
            }
            out += "[\n"
            for (i, item) in items.enumerated() {
                out += String(repeating: "  ", count: indent + 1)
                item.write(to: &out, indent: indent + 1)
                out += i == items.count - 1 ? "\n" : ",\n"
            }
            out += String(repeating: "  ", count: indent) + "]"
        case .object(let fields):
            if fields.isEmpty { out += "{}"; return }
            let keys = fields.keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) { $0.value < $1.value } }
            // A small object of scalars (a metric, a location) stays on one line.
            if fields.count <= 6, fields.values.allSatisfy(\.isScalar) {
                var line = "{"
                for (i, key) in keys.enumerated() {
                    if i > 0 { line += ", " }
                    Self.quote(key, into: &line)
                    line += ": "
                    fields[key]!.write(to: &line, indent: indent)
                }
                line += "}"
                if line.count <= 120 { out += line; return }
            }
            out += "{\n"
            for (i, key) in keys.enumerated() {
                out += String(repeating: "  ", count: indent + 1)
                Self.quote(key, into: &out)
                out += ": "
                fields[key]!.write(to: &out, indent: indent + 1)
                out += i == keys.count - 1 ? "\n" : ",\n"
            }
            out += String(repeating: "  ", count: indent) + "}"
        }
    }

    /// Rounds half away from zero at `decimals` places using integer arithmetic for the digits.
    public static func format(_ value: Double, decimals: Int) -> String {
        guard value.isFinite else { return "null" }
        var scale: Double = 1
        for _ in 0..<decimals { scale *= 10 }
        let scaled = (value * scale).rounded(.toNearestOrAwayFromZero)
        guard abs(scaled) < 9e18 else { return "null" }
        let n = Int64(scaled)
        if n == 0 { return "0" }
        let digits = String(n.magnitude)
        var whole: Substring, fraction: Substring
        if decimals == 0 {
            whole = Substring(digits); fraction = ""
        } else {
            let padded = String(repeating: "0", count: max(0, decimals + 1 - digits.count)) + digits
            whole = padded.dropLast(decimals); fraction = padded.suffix(decimals)
        }
        while fraction.last == "0" { fraction = fraction.dropLast() }
        return (n < 0 ? "-" : "") + whole + (fraction.isEmpty ? "" : "." + fraction)
    }

    static func quote(_ s: String, into out: inout String) {
        out += "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    let hex = String(scalar.value, radix: 16)
                    out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }
}
