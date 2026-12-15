import Foundation

public indirect enum YAMLValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([YAMLValue])
    case object([String: YAMLValue])
}

public enum YAMLError: Error, Equatable, Sendable, CustomStringConvertible {
    case syntax(line: Int, message: String)
    case unsupportedValue(String)
    case invalidRoot

    public var description: String {
        switch self {
        case .syntax(let line, let message): "YAML line \(line): \(message)"
        case .unsupportedValue(let value): "Unsupported YAML value: \(value)"
        case .invalidRoot: "The YAML document must contain a top-level mapping"
        }
    }
}

/// Parser and canonical writer for the deliberately small, Git-friendly YAML subset used by
/// Hyphantria. It rejects advanced YAML features (anchors, tags, and multiline scalars) instead
/// of interpreting them ambiguously.
public enum YAML {
    public static func parse(_ source: String) throws -> YAMLValue {
        var parser = YAMLParser(source: source)
        return try parser.parse()
    }

}

private struct YAMLLine {
    let number: Int
    let indentation: Int
    let content: String
}

private struct YAMLParser {
    private var lines: [YAMLLine] = []
    private var index = 0

    init(source: String) {
        for (offset, raw) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indentation = line.prefix { $0 == " " }.count
            if indentation < line.prefix(while: { $0 == " " || $0 == "\t" }).count { continue }
            lines.append(YAMLLine(number: offset + 1, indentation: indentation, content: String(line.dropFirst(indentation))))
        }
    }

    mutating func parse() throws -> YAMLValue {
        guard let first = lines.first else { return .object([:]) }
        guard first.indentation == 0 else { throw YAMLError.syntax(line: first.number, message: "Unexpected indentation") }
        let value = try parseBlock(indentation: 0)
        if index != lines.count { throw YAMLError.syntax(line: lines[index].number, message: "Unexpected content") }
        return value
    }

    mutating func parseBlock(indentation: Int) throws -> YAMLValue {
        guard index < lines.count else { return .null }
        return lines[index].content == "-" || lines[index].content.hasPrefix("- ")
            ? try parseArray(indentation: indentation)
            : try parseObject(indentation: indentation)
    }

    mutating func parseObject(indentation: Int, initial: [String: YAMLValue] = [:]) throws -> YAMLValue {
        var object = initial
        while index < lines.count, lines[index].indentation == indentation,
              lines[index].content != "-", !lines[index].content.hasPrefix("- ") {
            let line = lines[index]
            guard let colon = unquotedColon(in: line.content) else {
                throw YAMLError.syntax(line: line.number, message: "Expected a mapping entry")
            }
            let rawKey = String(line.content[..<colon]).trimmingCharacters(in: .whitespaces)
            let key = try parseKey(rawKey, line: line.number)
            guard object[key] == nil else { throw YAMLError.syntax(line: line.number, message: "Duplicate key \(key)") }
            let remainder = String(line.content[line.content.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            index += 1
            if remainder.isEmpty {
                if index < lines.count, lines[index].indentation > indentation {
                    object[key] = try parseBlock(indentation: lines[index].indentation)
                } else {
                    object[key] = .null
                }
            } else {
                object[key] = try parseScalar(remainder, line: line.number)
            }
        }
        return .object(object)
    }

    mutating func parseArray(indentation: Int) throws -> YAMLValue {
        var values: [YAMLValue] = []
        while index < lines.count, lines[index].indentation == indentation,
              (lines[index].content == "-" || lines[index].content.hasPrefix("- ")) {
            let line = lines[index]
            let remainder = String(line.content.dropFirst()).trimmingCharacters(in: .whitespaces)
            index += 1
            if remainder.isEmpty {
                guard index < lines.count, lines[index].indentation > indentation else {
                    values.append(.null); continue
                }
                values.append(try parseBlock(indentation: lines[index].indentation))
            } else if let colon = unquotedColon(in: remainder) {
                let rawKey = String(remainder[..<colon]).trimmingCharacters(in: .whitespaces)
                let key = try parseKey(rawKey, line: line.number)
                let rawValue = String(remainder[remainder.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                var initial: [String: YAMLValue] = [:]
                initial[key] = rawValue.isEmpty ? .null : try parseScalar(rawValue, line: line.number)
                if index < lines.count, lines[index].indentation > indentation {
                    let childIndent = lines[index].indentation
                    guard case .object(let rest) = try parseObject(indentation: childIndent) else { fatalError() }
                    for (childKey, childValue) in rest {
                        guard initial[childKey] == nil else { throw YAMLError.syntax(line: line.number, message: "Duplicate key \(childKey)") }
                        initial[childKey] = childValue
                    }
                }
                values.append(.object(initial))
            } else {
                values.append(try parseScalar(remainder, line: line.number))
            }
        }
        return .array(values)
    }

    func parseKey(_ source: String, line: Int) throws -> String {
        if source.hasPrefix("\"") {
            guard case .string(let value) = try parseScalar(source, line: line) else {
                throw YAMLError.syntax(line: line, message: "Invalid quoted key")
            }
            return value
        }
        guard !source.isEmpty else { throw YAMLError.syntax(line: line, message: "Empty mapping key") }
        return source
    }

    func parseScalar(_ source: String, line: Int) throws -> YAMLValue {
        if source == "null" || source == "~" { return .null }
        if source == "true" { return .bool(true) }
        if source == "false" { return .bool(false) }
        if source.hasPrefix("\"") {
            guard let data = source.data(using: .utf8),
                  let decoded = try? JSONSerialization.jsonObject(
                    with: data,
                    options: [.fragmentsAllowed]
                  ) as? String else {
                throw YAMLError.syntax(line: line, message: "Invalid quoted string")
            }
            return .string(decoded)
        }
        if source.hasPrefix("[") {
            guard source.hasSuffix("]") else { throw YAMLError.syntax(line: line, message: "Unclosed inline array") }
            let body = source.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
            if body.isEmpty { return .array([]) }
            return .array(try splitInline(body).map { try parseScalar($0, line: line) })
        }
        if source == "{}" { return .object([:]) }
        if Double(source) != nil { return .number(source) }
        if source.hasPrefix("&") || source.hasPrefix("*") || source.hasPrefix("!") || source == "|" || source == ">" {
            throw YAMLError.unsupportedValue(source)
        }
        return .string(source)
    }

    func splitInline(_ source: String) throws -> [String] {
        var result: [String] = [], start = source.startIndex, quoted = false, escaped = false
        for index in source.indices {
            let character = source[index]
            if escaped { escaped = false; continue }
            if character == "\\", quoted { escaped = true; continue }
            if character == "\"" { quoted.toggle(); continue }
            if character == ",", !quoted {
                result.append(String(source[start..<index]).trimmingCharacters(in: .whitespaces))
                start = source.index(after: index)
            }
        }
        guard !quoted else { throw YAMLError.unsupportedValue(source) }
        result.append(String(source[start...]).trimmingCharacters(in: .whitespaces))
        return result
    }

    func unquotedColon(in source: String) -> String.Index? {
        var quoted = false, escaped = false
        for index in source.indices {
            let character = source[index]
            if escaped { escaped = false; continue }
            if character == "\\", quoted { escaped = true; continue }
            if character == "\"" { quoted.toggle(); continue }
            if character == ":", !quoted { return index }
        }
        return nil
    }
}
