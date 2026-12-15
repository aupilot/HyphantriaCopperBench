import HyphantriaCore
#if canImport(Darwin)
import CoreFoundation
#endif
import Foundation

enum YAMLCodable {
    static func encode<T: Encodable>(_ value: T) throws -> YAMLValue {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return try fromFoundation(JSONSerialization.jsonObject(with: data))
    }

    static func decode<T: Decodable>(_ type: T.Type, from value: YAMLValue) throws -> T {
        let data = try JSONSerialization.data(
            withJSONObject: foundationValue(value, convertingKeysForModel: true),
            options: [.sortedKeys]
        )
        let decoder = JSONDecoder()
        return try decoder.decode(type, from: data)
    }

    private static func fromFoundation(_ value: Any) throws -> YAMLValue {
        if value is NSNull { return .null }
        if let string = value as? String { return .string(string) }
        #if !canImport(Darwin)
        // CopperBench: no CFBoolean outside Apple platforms; Linux Foundation hands back Swift Bools.
        if type(of: value) == Bool.self, let bool = value as? Bool { return .bool(bool) }
        #endif
        if let number = value as? NSNumber {
            #if canImport(Darwin)
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            #endif
            return .number(stableNumber(number.doubleValue))
        }
        if let array = value as? [Any] { return .array(try array.map(fromFoundation)) }
        if let object = value as? [String: Any] {
            return .object(try object.mapValues(fromFoundation))
        }
        throw YAMLError.unsupportedValue(String(describing: value))
    }

    private static func foundationValue(_ value: YAMLValue, convertingKeysForModel: Bool = false, preservingKeys: Bool = false) -> Any {
        switch value {
        case .null: NSNull()
        case .bool(let value): value
        case .number(let value): NSNumber(value: Double(value)!)
        case .string(let value): value
        case .array(let values):
            values.map { foundationValue($0, convertingKeysForModel: convertingKeysForModel) }
        case .object(let object):
            Dictionary(uniqueKeysWithValues: object.map { key, value in
                let modelKey = convertingKeysForModel && !preservingKeys ? snakeCaseToModelKey(key) : key
                // Pin-map keys are stable logical identifiers, not Swift field
                // names (for example EN_UVLO must survive decoding verbatim).
                // Unit placement/label dictionaries and a variant's overrides are also keyed by
                // stable identifiers (cmp_tdeagbjm must not become cmpTdeagbjm), but their
                // values still contain model fields such as sheet_id.
                let unitMap = ["unit_placements", "unit_reference_label_offsets", "unit_value_label_offsets", "mechanical_pad_nets",
                               "population_overrides", "part_overrides", "requirement_overrides"].contains(key)
                return (modelKey, foundationValue(value,
                    convertingKeysForModel: convertingKeysForModel && key != "pin_map" && key != "source_pin_numbers" && key != "pin_map_override",
                    preservingKeys: unitMap))
            })
        }
    }

    /// Foundation's `.convertFromSnakeCase` maps `sheet_id` to `sheetId`, which
    /// does not match Swift properties that deliberately use the `ID` acronym.
    private static func snakeCaseToModelKey(_ key: String) -> String {
        // Swift synthesizes associated-value keys such as _0 for enum payloads.
        if key.hasPrefix("_") { return key }
        let words = key.split(separator: "_", omittingEmptySubsequences: false)
        guard let first = words.first else { return key }
        return String(first) + words.dropFirst().map { word in
            switch word.lowercased() {
            case "id": "ID"
            case "ids": "IDs"
            default: word.prefix(1).uppercased() + word.dropFirst()
            }
        }.joined()
    }

    private static func stableNumber(_ value: Double) -> String {
        CanonicalNumberText.format(value)
    }
}
