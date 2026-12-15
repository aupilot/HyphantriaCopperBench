import Foundation

public struct TunerExpressionError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Arithmetic over named quantities, parsed once and evaluated many times.
///
/// The grammar is deliberately small: numbers, symbols, `+ - * / ^`, unary
/// minus, parentheses, `pi`, and the functions sqrt, exp, ln, log10, abs,
/// pow, min and max. Equations come from datasheets, through extraction or
/// typed by the engineer, so nothing here executes code: a name that is not a
/// declared symbol is an error, never a lookup anywhere else.
public indirect enum TunerExpression: Hashable, Sendable {
    public enum Operator: Character, Hashable, Sendable {
        case add = "+", subtract = "-", multiply = "*", divide = "/", power = "^"
    }

    public enum Function: String, CaseIterable, Hashable, Sendable {
        case sqrt, exp, ln, log10, abs, pow, min, max
        var arity: Int { self == .pow || self == .min || self == .max ? 2 : 1 }
    }

    case number(Double)
    case symbol(String)
    case negate(TunerExpression)
    case binary(Operator, TunerExpression, TunerExpression)
    case call(Function, [TunerExpression])

    /// Names that cannot be declared as symbols.
    public static let reservedNames: Set<String> = Set(Function.allCases.map(\.rawValue)).union(["pi"])

    public static func isValidSymbol(_ name: String) -> Bool {
        name.range(of: "^[A-Za-z][A-Za-z0-9_]*$", options: .regularExpression) != nil && !reservedNames.contains(name)
    }

    public init(parsing text: String) throws {
        var parser = try TunerExpressionParser(text)
        self = try parser.expression()
        try parser.finish()
    }

    public var symbols: Set<String> {
        switch self {
        case .number: []
        case .symbol(let name): [name]
        case .negate(let operand): operand.symbols
        case .binary(_, let a, let b): a.symbols.union(b.symbols)
        case .call(_, let arguments): arguments.reduce(into: []) { $0.formUnion($1.symbols) }
        }
    }

}

/// One equation, `left = right`. Nothing distinguishes an input from an output:
/// whichever symbol lacks a value is the one solved for.
public struct TunerRelation: Hashable, Sendable {
    public var left: TunerExpression
    public var right: TunerExpression

    public init(parsing text: String) throws {
        let parts = text.split(separator: "=", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            throw TunerExpressionError(parts.count == 1 ? "The equation needs one ‘=’" : "The equation can have only one ‘=’")
        }
        do { left = try TunerExpression(parsing: String(parts[0])) }
        catch let error as TunerExpressionError { throw TunerExpressionError("Left side: \(error.message)") }
        do { right = try TunerExpression(parsing: String(parts[1])) }
        catch let error as TunerExpressionError { throw TunerExpressionError("Right side: \(error.message)") }
    }

    public var symbols: Set<String> { left.symbols.union(right.symbols) }

}

private struct TunerExpressionParser {
    enum Token: Equatable {
        case number(Double), name(String), op(Character), open, close, comma
    }

    private var tokens: [Token] = []
    private var index = 0

    init(_ text: String) throws {
        var scalars = Array(text.unicodeScalars)[...]
        func isDigit(_ s: Unicode.Scalar?) -> Bool { s.map { ("0"..."9").contains($0) } ?? false }
        while let s = scalars.first {
            if CharacterSet.whitespacesAndNewlines.contains(s) { scalars.removeFirst(); continue }
            if isDigit(s) || (s == "." && isDigit(scalars.dropFirst().first)) {
                var literal = ""
                while let c = scalars.first, isDigit(c) || c == "." { literal.unicodeScalars.append(c); scalars.removeFirst() }
                // An exponent only when digits follow: `2e` alone is a number then a name.
                if let e = scalars.first, e == "e" || e == "E" {
                    var rest = scalars.dropFirst()
                    var exponent = String(e)
                    if let sign = rest.first, sign == "+" || sign == "-" { exponent.unicodeScalars.append(sign); rest = rest.dropFirst() }
                    if isDigit(rest.first) {
                        while let c = rest.first, isDigit(c) { exponent.unicodeScalars.append(c); rest = rest.dropFirst() }
                        literal += exponent
                        scalars = rest
                    }
                }
                guard let value = Double(literal), value.isFinite else { throw TunerExpressionError("Invalid number ‘\(literal)’") }
                tokens.append(.number(value))
            } else if CharacterSet.letters.contains(s) || s == "_" {
                var name = ""
                while let c = scalars.first, CharacterSet.alphanumerics.contains(c) || c == "_" {
                    name.unicodeScalars.append(c); scalars.removeFirst()
                }
                tokens.append(.name(name == "π" ? "pi" : name))
            } else {
                scalars.removeFirst()
                switch s {
                case "+": tokens.append(.op("+"))
                case "-", "−": tokens.append(.op("-"))
                case "*", "×", "·":
                    if s == "*", scalars.first == "*" { scalars.removeFirst(); tokens.append(.op("^")) }
                    else { tokens.append(.op("*")) }
                case "/", "÷": tokens.append(.op("/"))
                case "^": tokens.append(.op("^"))
                case "(": tokens.append(.open)
                case ")": tokens.append(.close)
                case ",": tokens.append(.comma)
                default: throw TunerExpressionError("Unexpected character ‘\(Character(s))’")
                }
            }
        }
        guard !tokens.isEmpty else { throw TunerExpressionError("The expression is empty") }
    }

    mutating func finish() throws {
        if index < tokens.count { throw TunerExpressionError("Unexpected \(describe(tokens[index]))") }
    }

    // expression := term (('+' | '-') term)*
    mutating func expression() throws -> TunerExpression {
        var result = try term()
        while let op = peekOperator(["+", "-"]) {
            index += 1
            result = .binary(op == "+" ? .add : .subtract, result, try term())
        }
        return result
    }

    // term := unary (('*' | '/') unary)*
    mutating func term() throws -> TunerExpression {
        var result = try unary()
        while let op = peekOperator(["*", "/"]) {
            index += 1
            result = .binary(op == "*" ? .multiply : .divide, result, try unary())
        }
        return result
    }

    // unary := ('-' | '+') unary | power. Binding looser than `^` makes -2^2 = -4.
    mutating func unary() throws -> TunerExpression {
        if let op = peekOperator(["-", "+"]) {
            index += 1
            let operand = try unary()
            return op == "-" ? .negate(operand) : operand
        }
        return try power()
    }

    // power := primary ('^' unary)?, right-associative through `unary`.
    mutating func power() throws -> TunerExpression {
        let base = try primary()
        guard peekOperator(["^"]) != nil else { return base }
        index += 1
        return .binary(.power, base, try unary())
    }

    mutating func primary() throws -> TunerExpression {
        guard index < tokens.count else { throw TunerExpressionError("The expression ends too early") }
        let token = tokens[index]; index += 1
        switch token {
        case .number(let value): return .number(value)
        case .open:
            let inner = try expression()
            try expect(.close, "Missing ‘)’")
            return inner
        case .name(let name):
            if index < tokens.count, tokens[index] == .open {
                guard let function = TunerExpression.Function(rawValue: name) else {
                    throw TunerExpressionError("Unknown function ‘\(name)’")
                }
                index += 1
                var arguments = [try expression()]
                while index < tokens.count, tokens[index] == .comma { index += 1; arguments.append(try expression()) }
                try expect(.close, "Missing ‘)’ after the arguments of \(name)")
                guard arguments.count == function.arity else {
                    throw TunerExpressionError("\(name) takes \(function.arity) argument\(function.arity == 1 ? "" : "s")")
                }
                return .call(function, arguments)
            }
            if name == "pi" { return .number(.pi) }
            if TunerExpression.Function(rawValue: name) != nil { throw TunerExpressionError("\(name) needs parentheses") }
            return .symbol(name)
        default:
            throw TunerExpressionError("Unexpected \(describe(token))")
        }
    }

    private func peekOperator(_ accepted: Set<Character>) -> Character? {
        guard index < tokens.count, case .op(let op) = tokens[index], accepted.contains(op) else { return nil }
        return op
    }

    private mutating func expect(_ token: Token, _ message: String) throws {
        guard index < tokens.count, tokens[index] == token else { throw TunerExpressionError(message) }
        index += 1
    }

    private func describe(_ token: Token) -> String {
        switch token {
        case .number(let value): "number \(value)"
        case .name(let name): "‘\(name)’"
        case .op(let op): "‘\(op)’"
        case .open: "‘(’"
        case .close: "‘)’"
        case .comma: "‘,’"
        }
    }
}
