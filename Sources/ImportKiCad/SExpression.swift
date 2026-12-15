import Foundation

// A KiCad s-expression reader. Adapted from Hyphantria's `SExpression.swift` (HyphantriaSerialization), reading only.

/// A KiCad s-expression: a list, or an atom written bare (keywords, numbers) or quoted (strings).
indirect enum SExpr: Sendable {
    case atom(String, quoted: Bool)
    case list([SExpr])

    var items: [SExpr] { if case .list(let items) = self { items } else { [] } }
    var text: String? { if case .atom(let text, _) = self { text } else { nil } }
    /// The list's first atom: `pad` for `(pad "1" smd …)`.
    var head: String? { items.first?.text }

    /// Child lists with this head, in file order.
    func all(_ head: String) -> [SExpr] { items.filter { $0.head == head } }
    /// The first child list with this head.
    subscript(_ head: String) -> SExpr? { items.first { $0.head == head } }

    /// The atom at this position (1 = first argument).
    func string(_ index: Int = 1) -> String? { index < items.count ? items[index].text : nil }
    func double(_ index: Int = 1) -> Double? { string(index).flatMap(Double.init) }
    func int(_ index: Int = 1) -> Int? { string(index).flatMap { Int($0) } }
    /// Whether the atom at this position was quoted.
    func isQuoted(_ index: Int) -> Bool {
        guard index < items.count, case .atom(_, let quoted) = items[index] else { return false }
        return quoted
    }
    /// Atom arguments after the head; lists are skipped.
    var arguments: [String] { items.dropFirst().compactMap(\.text) }

    /// `(name "value")` → "value".
    func value(_ head: String) -> String? { self[head]?.string() }
    func number(_ head: String) -> Double? { self[head]?.double() }
    /// `(hide yes)`, `(locked)`, or a bare `hide` keyword among the arguments.
    func flag(_ name: String) -> Bool {
        if let list = self[name] { return list.items.count == 1 || ["yes", "true"].contains(list.string() ?? "") }
        return items.dropFirst().contains { $0.text == name }
    }
    /// `(at x y [angle])`.
    func point(_ head: String = "at") -> (x: Double, y: Double)? {
        guard let list = self[head], let x = list.double(1), let y = list.double(2) else { return nil }
        return (x, y)
    }
}

struct SExprError: Error, CustomStringConvertible {
    var message: String
    var offset: Int
    var description: String { "\(message) at byte \(offset)" }
}

enum SExprParser {
    /// Parses the file's first expression.
    static func parse(_ data: Data) throws -> SExpr {
        try data.withUnsafeBytes { raw in
            var parser = Parser(bytes: raw.bindMemory(to: UInt8.self))
            if raw.count >= 3, raw[0] == 0xEF, raw[1] == 0xBB, raw[2] == 0xBF { parser.index = 3 }
            parser.skipSpace()
            return try parser.expression()
        }
    }

    /// The head of the file's top-level list, read from its first bytes: `kicad_pcb`.
    static func topHead(_ data: Data) -> String? {
        let text = String(decoding: data.prefix(256), as: UTF8.self)
        let trimmed = text.drop { $0.isWhitespace || $0 == "\u{FEFF}" }
        guard trimmed.first == "(" else { return nil }
        return String(trimmed.dropFirst().prefix { !$0.isWhitespace && $0 != "(" && $0 != ")" })
    }

    private struct Parser {
        let bytes: UnsafeBufferPointer<UInt8>
        var index = 0

        mutating func skipSpace() {
            while index < bytes.count {
                let b = bytes[index]
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { index += 1 } else { break }
            }
        }

        mutating func expression() throws -> SExpr {
            guard index < bytes.count else { throw SExprError(message: "unexpected end of file", offset: index) }
            // An explicit stack, so deeply nested files cannot overflow the call stack.
            var stack: [[SExpr]] = []
            while true {
                skipSpace()
                guard index < bytes.count else { throw SExprError(message: "unclosed list", offset: index) }
                let b = bytes[index]
                if b == 0x28 { // (
                    index += 1
                    stack.append([])
                    continue
                }
                let element: SExpr
                if b == 0x29 { // )
                    index += 1
                    guard let finished = stack.popLast() else { throw SExprError(message: "unexpected ')'", offset: index - 1) }
                    element = .list(finished)
                } else if b == 0x22 { // "
                    element = .atom(try quoted(), quoted: true)
                } else {
                    element = .atom(bare(), quoted: false)
                }
                if stack.isEmpty { return element }
                stack[stack.count - 1].append(element)
            }
        }

        mutating func bare() -> String {
            let start = index
            while index < bytes.count {
                let b = bytes[index]
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x28 || b == 0x29 { break }
                index += 1
            }
            return String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<index]), as: UTF8.self)
        }

        mutating func quoted() throws -> String {
            let open = index
            index += 1
            let start = index
            var escaped = false
            while index < bytes.count, bytes[index] != 0x22 {
                if bytes[index] == 0x5C { escaped = true; index += 1 }
                index += 1
            }
            guard index < bytes.count else { throw SExprError(message: "unterminated string", offset: open) }
            let raw = UnsafeBufferPointer(rebasing: bytes[start..<index])
            index += 1
            guard escaped else { return String(decoding: raw, as: UTF8.self) }
            var out: [UInt8] = []
            out.reserveCapacity(raw.count)
            var i = 0
            while i < raw.count {
                let b = raw[i]
                if b == 0x5C, i + 1 < raw.count {
                    i += 1
                    switch raw[i] {
                    case 0x6E: out.append(0x0A) // n
                    case 0x74: out.append(0x09) // t
                    case 0x72: out.append(0x0D) // r
                    default: out.append(raw[i])
                    }
                } else {
                    out.append(b)
                }
                i += 1
            }
            return String(decoding: out, as: UTF8.self)
        }
    }
}
