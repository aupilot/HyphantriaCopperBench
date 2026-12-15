import Foundation

public protocol QuantityDimension: Sendable {
    static var acceptedUnits: [String: Double] { get }
    /// Units read only as written, never with a multiplier prefix (inch, mil).
    static var unprefixedUnits: [String: Double] { get }
    static var allowsUnitlessEngineeringSuffix: Bool { get }
    static var canonicalUnit: String { get }
    static var canonicalScale: Double { get }
}

public extension QuantityDimension {
    static var unprefixedUnits: [String: Double] { [:] }
    static var allowsUnitlessEngineeringSuffix: Bool { false }
    static var canonicalScale: Double { 1 }
}

/// A physical quantity stored in its dimension's SI base unit.
public struct Quantity<Dimension: QuantityDimension>: Codable, Hashable, Sendable {
    public let siValue: Double

    public init(siValue: Double) {
        self.siValue = siValue
    }

    public init(parsing text: String) throws {
        self.siValue = try QuantityParser.parse(text, dimension: Dimension.self)
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        do { try self.init(parsing: text) }
        catch { throw DecodingError.dataCorruptedError(in: try decoder.singleValueContainer(), debugDescription: "Invalid physical value: \(text)") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        let scaled = siValue / Dimension.canonicalScale
        try container.encode(QuantityFormatter.number(scaled) + Dimension.canonicalUnit)
    }
}

public enum VoltageDimension: QuantityDimension { public static let acceptedUnits = ["v": 1.0]; public static let canonicalUnit = "V" }
public enum CurrentDimension: QuantityDimension { public static let acceptedUnits = ["a": 1.0]; public static let canonicalUnit = "A" }
public enum ResistanceDimension: QuantityDimension {
    public static let acceptedUnits = ["": 1.0, "r": 1.0, "ohm": 1.0, "Ω": 1.0]
    public static let allowsUnitlessEngineeringSuffix = true
    public static let canonicalUnit = "ohm"
}
public enum CapacitanceDimension: QuantityDimension { public static let acceptedUnits = ["f": 1.0]; public static let canonicalUnit = "F" }
public enum InductanceDimension: QuantityDimension { public static let acceptedUnits = ["h": 1.0]; public static let canonicalUnit = "H" }
/// Lengths also read the imperial units US mechanical drawings use ("0.500 in",
/// "20 mil", "0.1\""); they are stored in metres like any other length.
public enum LengthDimension: QuantityDimension {
    public static let acceptedUnits = ["m": 1.0]
    public static let unprefixedUnits: [String: Double] = [
        "in": 0.0254, "inch": 0.0254, "inches": 0.0254, "\"": 0.0254, "\u{2033}": 0.0254, "''": 0.0254,
        "mil": 25.4e-6, "mils": 25.4e-6, "thou": 25.4e-6
    ]
    public static let canonicalUnit = "mm"
    public static let canonicalScale = 1e-3
}
public enum PowerDimension: QuantityDimension { public static let acceptedUnits = ["w": 1.0]; public static let canonicalUnit = "W" }
public enum FrequencyDimension: QuantityDimension { public static let acceptedUnits = ["hz": 1.0]; public static let canonicalUnit = "Hz" }
public enum TimeDimension: QuantityDimension { public static let acceptedUnits = ["s": 1.0]; public static let canonicalUnit = "s" }
/// Ampere-hours are the conventional datasheet unit for cell capacity and gate
/// charge is quoted in coulombs; both are stored in coulombs.
public enum ChargeDimension: QuantityDimension {
    public static let acceptedUnits = ["c": 1.0, "ah": 3600.0]
    public static let canonicalUnit = "C"
}

public typealias Voltage = Quantity<VoltageDimension>
public typealias Current = Quantity<CurrentDimension>
public typealias Resistance = Quantity<ResistanceDimension>
public typealias Capacitance = Quantity<CapacitanceDimension>
public typealias Inductance = Quantity<InductanceDimension>
public typealias Length = Quantity<LengthDimension>
public typealias Power = Quantity<PowerDimension>
public typealias Frequency = Quantity<FrequencyDimension>
public typealias Time = Quantity<TimeDimension>
public typealias Charge = Quantity<ChargeDimension>

public struct Percentage: Codable, Hashable, Sendable {
    public let ratio: Double

    /// Reads "5 %", "±5 %", "+/-5%" or "20 ppm".
    public init(parsing text: String) throws {
        var body = Self.normalizedSigns(text)
        if body.hasPrefix("±") { body = body.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines) }
        let scale: Double
        if body.hasSuffix("%") { scale = 100; body.removeLast() }
        else if body.lowercased().hasSuffix("ppm") { scale = 1_000_000; body.removeLast(3) }
        else { throw QuantityParseError.invalidSyntax(text) }
        guard let value = Double(body.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw QuantityParseError.invalidSyntax(text)
        }
        guard value.isFinite else { throw QuantityParseError.nonFiniteValue }
        ratio = value / scale
    }

    /// Trims, and spells datasheet signs one way: typographic minus and dashes as
    /// "-", "＋" as "+", and a leading "+/-" or "+-" as "±".
    static func normalizedSigns(_ text: String) -> String {
        var result = String(text.trimmingCharacters(in: .whitespacesAndNewlines).map { character -> Character in
            switch character {
            case "\u{2212}", "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{FE63}", "\u{FF0D}": "-"
            case "\u{FF0B}", "\u{FE62}": "+"
            default: character
            }
        })
        for spelling in ["+/-", "+-"] where result.hasPrefix(spelling) { result = "±" + result.dropFirst(spelling.count) }
        return result
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        do { try self.init(parsing: text) }
        catch { throw DecodingError.dataCorruptedError(in: try decoder.singleValueContainer(), debugDescription: "Invalid percentage: \(text)") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(QuantityFormatter.number(ratio * 100) + "%")
    }
}

/// A part's tolerance: how far below and how far above nominal it may lie, as
/// ratios. Written "5%" when the sides are equal and "-10%/+50%" when they are
/// not; parsing also reads "±5 %", "+/-5%", ppm, and the two limits in either
/// order ("+80 %/−20 %", "−20/+80 %").
public struct Tolerance: Codable, Hashable, Sendable {
    public let minus: Double
    public let plus: Double

    public init(minus: Double, plus: Double) { self.minus = minus; self.plus = plus }
    public init(symmetric ratio: Double) { self.init(minus: ratio, plus: ratio) }

    public var isSymmetric: Bool { minus == plus }
    /// The larger side, which "tolerance ≤ X" is checked against.
    public var worstCase: Double { max(minus, plus) }

    public init(parsing text: String) throws {
        // Limits are split at "/", ",", "~", " to ", or a space before a sign ("-20 % +80 %").
        let normalized = Percentage.normalizedSigns(text)
            .replacingOccurrences(of: #"\s+to\s+|~|\s+(?=[+-])"#, with: "/", options: .regularExpression)
        let limits = normalized.split { $0 == "/" || $0 == "," }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard limits.count == 2 else {
            let value = try Percentage(parsing: normalized)
            // One signed figure is half a tolerance, not a symmetric one.
            guard !normalized.hasPrefix("+"), !normalized.hasPrefix("-") else { throw QuantityParseError.invalidSyntax(text) }
            self.init(symmetric: value.ratio); return
        }
        // "-10/+50 %" states the unit once, for both limits.
        let unit = normalized.lowercased().hasSuffix("ppm") ? "ppm" : "%"
        var minus: Double?, plus: Double?, zero = false
        for limit in limits {
            let sign = limit.first!, digits = sign == "+" || sign == "-" ? String(limit.dropFirst()) : limit
            let value = try Percentage(parsing: digits.lowercased().hasSuffix("%") || digits.lowercased().hasSuffix("ppm") ? digits : digits + unit).ratio
            switch sign {
            case "-" where minus == nil && value >= 0: minus = value
            case "+" where plus == nil && value >= 0: plus = value
            // The other side may be written as an unsigned zero: "0/+50 %".
            case _ where value == 0 && !zero && (sign.isNumber || sign == "."): zero = true
            default: throw QuantityParseError.invalidSyntax(text)
            }
        }
        guard minus != nil || plus != nil else { throw QuantityParseError.invalidSyntax(text) }
        self.init(minus: minus ?? 0, plus: plus ?? 0)
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        do { try self.init(parsing: text) }
        catch { throw DecodingError.dataCorruptedError(in: try decoder.singleValueContainer(), debugDescription: "Invalid tolerance: \(text)") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        let text = isSymmetric ? QuantityFormatter.number(plus * 100) + "%"
            : "-" + QuantityFormatter.number(minus * 100) + "%/+" + QuantityFormatter.number(plus * 100) + "%"
        try container.encode(text)
    }
}

private enum QuantityFormatter {
    static func number(_ value: Double) -> String {
        if value == 0 { return "0" }
        return CanonicalNumberText.format(value)
    }
}

/// The existing 15-digit canonical spelling, shared by quantity and YAML encoding.
/// Repeated board coordinates and dimensions reuse their exact encoded text.
public enum CanonicalNumberText {
    private static let cache = Cache()
    public static func format(_ value: Double) -> String { cache.format(value) }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private let locale = Locale(identifier: "en_US_POSIX")
        private var values: [UInt64: String] = [:]

        func format(_ value: Double) -> String {
            // Bit-pattern keys preserve the distinction between +0 and -0.
            let key = value.bitPattern
            lock.lock()
            let cached = values[key]
            lock.unlock()
            if let cached { return cached }
            let text = String(format: "%.15g", locale: locale, value)
            lock.lock()
            if values.count >= 8192 { values.removeAll(keepingCapacity: true) }
            values[key] = text
            lock.unlock()
            return text
        }
    }
}

public enum QuantityParseError: LocalizedError, Equatable, Sendable {
    case invalidSyntax(String)
    case unsupportedUnit(String)
    case nonFiniteValue

    public var errorDescription: String? {
        switch self {
        case .invalidSyntax(let text): "“\(text)” is not a readable value."
        case .unsupportedUnit(let unit): "“\(unit)” is not a unit this value can be given in."
        case .nonFiniteValue: "The value is not a finite number."
        }
    }
}

private enum QuantityParser {
    /// Multiplier prefixes are matched with their case intact, because `m` and
    /// `M` differ by nine orders of magnitude: 16 MHz is not 16 mHz, and 4.7
    /// Mohm is not 4.7 milliohm. Prefixes with no ambiguous counterpart stay
    /// permissive about case, so every spelling that worked before still does.
    private static let prefixes: [String: Double] = [
        "p": 1e-12, "P": 1e-12, "n": 1e-9, "N": 1e-9,
        "u": 1e-6, "U": 1e-6, "µ": 1e-6, "μ": 1e-6,
        "m": 1e-3,
        "k": 1e3, "K": 1e3,
        "M": 1e6, "meg": 1e6, "Meg": 1e6, "MEG": 1e6,
        "g": 1e9, "G": 1e9
    ]

    static func parse<Dimension: QuantityDimension>(
        _ source: String,
        dimension: Dimension.Type
    ) throws -> Double {
        let compact = source
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
        guard !compact.isEmpty else { throw QuantityParseError.invalidSyntax(source) }

        var numericEnd = compact.startIndex
        var hasDigit = false
        var inExponent = false
        for index in compact.indices {
            let character = compact[index]
            if character.isNumber {
                hasDigit = true
                numericEnd = compact.index(after: index)
            } else if character == "." || ((character == "+" || character == "-") && (index == compact.startIndex || inExponent)) {
                numericEnd = compact.index(after: index)
                inExponent = false
            } else if (character == "e" || character == "E") && hasDigit {
                numericEnd = compact.index(after: index)
                inExponent = true
            } else {
                break
            }
        }

        guard hasDigit, let number = Double(compact[..<numericEnd]), number.isFinite else {
            throw QuantityParseError.invalidSyntax(source)
        }

        let rawSuffix = String(compact[numericEnd...])
        let suffix = rawSuffix.lowercased()
        if Dimension.allowsUnitlessEngineeringSuffix, let scale = prefixes[rawSuffix] {
            return number * scale
        }

        if let scale = Dimension.unprefixedUnits[suffix] { return number * scale }
        // The unit itself stays case-insensitive; only its prefix does not.
        for unit in Dimension.acceptedUnits.keys.sorted(by: { $0.count > $1.count }) {
            let name = unit.lowercased()
            if suffix == name {
                return number * Dimension.acceptedUnits[unit]!
            }
            guard suffix.hasSuffix(name) else { continue }
            let prefix = String(rawSuffix.dropLast(name.count))
            if let prefixScale = prefixes[prefix] {
                return number * prefixScale * Dimension.acceptedUnits[unit]!
            }
        }
        throw QuantityParseError.unsupportedUnit(rawSuffix)
    }
}
