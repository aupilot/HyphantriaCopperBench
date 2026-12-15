import Foundation

// Altium's property records and PCB streams. Adapted from Hyphantria's `AltiumRecords.swift` and
// `AltiumPCBPrimitives.swift` (HyphantriaSerialization), reading only what CopperBench scores.

/// One `|KEY=VALUE|…` property record. Keys are upper-cased; a `%UTF8%KEY` entry carries a Unicode copy of `KEY`
/// and replaces it.
struct AltiumRecord: Sendable {
    private(set) var keys: [String] = []
    private var values: [String: String] = [:]

    init() {}

    /// Parses the bytes of one record, without its length prefix.
    init(bytes: some Collection<UInt8>) {
        var key: [UInt8] = [], value: [UInt8] = []
        var inValue = false
        var unicodeKeys = Set<String>()
        func flush() {
            defer { key.removeAll(keepingCapacity: true); value.removeAll(keepingCapacity: true); inValue = false }
            guard !key.isEmpty else { return }
            let name = String(decoding: key, as: UTF8.self)
            if name.uppercased().hasPrefix("%UTF8%") {
                let plain = String(name.dropFirst(6))
                unicodeKeys.insert(plain.uppercased())
                self[plain] = String(decoding: value, as: UTF8.self)
            } else if !unicodeKeys.contains(name.uppercased()) {
                self[name] = Self.decodeLegacy(value)
            }
        }
        for byte in bytes {
            switch byte {
            case 0: continue
            case UInt8(ascii: "|"): flush()
            case UInt8(ascii: "=") where !inValue: inValue = true
            default: if inValue { value.append(byte) } else { key.append(byte) }
            }
        }
        flush()
    }

    /// Altium writes non-Unicode text in the Windows ANSI code page.
    static func decodeLegacy(_ bytes: [UInt8]) -> String {
        if bytes.allSatisfy({ $0 < 0x80 }) { return String(decoding: bytes, as: UTF8.self) }
        return String(data: Data(bytes), encoding: .windowsCP1252) ?? String(decoding: bytes, as: UTF8.self)
    }

    subscript(key: String) -> String? {
        get { values[key.uppercased()] }
        set {
            let upper = key.uppercased()
            if values[upper] == nil, newValue != nil { keys.append(upper) }
            if newValue == nil { keys.removeAll { $0 == upper } }
            values[upper] = newValue
        }
    }

    /// The value with surrounding white space (Altium ends some records with a line break) removed; nil when empty.
    func text(_ key: String) -> String? {
        guard let v = self[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
        return v
    }

    func int(_ key: String) -> Int? { text(key).flatMap { Int($0) } }
    func double(_ key: String) -> Double? { text(key).flatMap { Double($0) } }
    func bool(_ key: String) -> Bool { ["T", "TRUE"].contains(text(key)?.uppercased() ?? "") }

    /// A PCB length such as `12.5mil`, `0.3mm` or a bare number of mils, in mils.
    func mils(_ key: String) -> Double? {
        guard let raw = text(key)?.lowercased() else { return nil }
        if raw.hasSuffix("mil") { return Double(raw.dropLast(3)) }
        if raw.hasSuffix("mm") { return Double(raw.dropLast(2)).map { $0 / 0.0254 } }
        if raw.hasSuffix("in") { return Double(raw.dropLast(2)).map { $0 * 1000 } }
        return Double(raw)
    }

    /// A length in nanometres.
    func nm(_ key: String) -> Int64? { mils(key).map { Int64(($0 * 25_400).rounded()) } }
}

/// A PCB coordinate in Altium's internal unit, 1/10 000 mil (2.54 nm).
struct AltiumPoint: Hashable, Sendable {
    var x: Int32
    var y: Int32
}

/// Fields every binary primitive starts with. Indices are 0-based positions in `Nets6`, `Polygons6` and
/// `Components6`; nil means none.
struct AltiumCommon: Sendable {
    /// Altium's V6 layer number: 1 top, 2–31 mid layers 1–30, 32 bottom, 33/34 overlays, 35/36 paste, 37/38 solder mask,
    /// 39–54 internal planes 1–16, 56 keep-out, 57–72 mechanical, 74 multi-layer.
    var layer: UInt8
    var flags: UInt16
    var net: Int?
    var polygon: Int?
    var component: Int?
}

struct AltiumTrack: Sendable {
    var common: AltiumCommon
    var start: AltiumPoint, end: AltiumPoint
    var width: Int32
}

struct AltiumArc: Sendable {
    var common: AltiumCommon
    var center: AltiumPoint
    var radius: Int32
    /// Degrees, counter-clockwise from +x; the arc runs counter-clockwise from start to end.
    var startAngle: Double, endAngle: Double
    var width: Int32
}

struct AltiumVia: Sendable {
    var common: AltiumCommon
    var position: AltiumPoint
    var diameter: Int32
    var holeSize: Int32
    var startLayer: UInt8, endLayer: UInt8
    var tentedTop: Bool { common.flags & 0x20 != 0 }
    var tentedBottom: Bool { common.flags & 0x40 != 0 }
}

struct AltiumFill: Sendable {
    var common: AltiumCommon
    var corner1: AltiumPoint, corner2: AltiumPoint
    var rotation: Double
}

struct AltiumPad: Sendable {
    /// Present on full-stack pads, slots, offset holes and rounded-rectangle pads.
    struct Stack: Sendable {
        /// Mid layers 1–29, each size and Altium shape code (mid layer 30 uses `midSize`).
        var innerSizes: [AltiumPoint]
        var innerShapes: [UInt8]
        /// 0 round, 1 square, 2 slot.
        var holeShape: UInt8
        var slotLength: Int32
        /// Pad offset from the hole, per layer (0 top, 1–30 mid, 31 bottom).
        var holeOffsets: [AltiumPoint]
        /// Per-layer shape overriding the basic one (9 = rounded rectangle), indexed as `holeOffsets`.
        var alternateShapes: [UInt8]
        /// Corner radius as a percentage of the shorter side, indexed as `holeOffsets`.
        var cornerRadiusPercent: [UInt8]
    }

    var common: AltiumCommon
    var name: String
    var position: AltiumPoint
    /// Top, mid and bottom sizes (x = width, y = height before rotation).
    var topSize: AltiumPoint, midSize: AltiumPoint, bottomSize: AltiumPoint
    var holeSize: Int32
    /// Altium shape codes: 1 round, 2 rectangle, 3 octagon.
    var topShape: UInt8, midShape: UInt8, bottomShape: UInt8
    var rotation: Double
    var plated: Bool
    /// 0 simple, 1 top–middle–bottom, 2 full stack.
    var stackMode: UInt8
    var stack: Stack?
    var tentedTop: Bool { common.flags & 0x20 != 0 }
    /// Copper on a signal layer, or a multi-layer or drilled pad. A pad on one mask or paste layer only is an opening.
    var isCopper: Bool { holeSize > 0 || (1...32).contains(common.layer) || common.layer == 74 }
}

struct AltiumText: Sendable {
    var common: AltiumCommon
    var isComment: Bool, isDesignator: Bool
    var text: String
}

struct AltiumRegion: Sendable {
    var common: AltiumCommon
    /// `KIND` (0 copper, 1 polygon cutout, 2 dashed outline, 4 cavity…), `ISBOARDCUTOUT`, `PADINDEX` and similar.
    var properties: AltiumRecord
    var outline: [(x: Double, y: Double)]
    var holes: [[(x: Double, y: Double)]]
    var isCopper: Bool { (properties.int("KIND") ?? 0) == 0 && !properties.bool("ISBOARDCUTOUT") }
}

/// Every binary primitive of a .PcbDoc, in stream order.
struct AltiumPrimitives: Sendable {
    var tracks: [AltiumTrack] = []
    var arcs: [AltiumArc] = []
    var vias: [AltiumVia] = []
    var fills: [AltiumFill] = []
    var pads: [AltiumPad] = []
    var texts: [AltiumText] = []
    var regions: [AltiumRegion] = []
}

/// Bounds-checked little-endian reads; a read past the end throws.
struct AltiumByteReader {
    let bytes: [UInt8]
    let context: String

    func check(_ offset: Int, _ count: Int) throws {
        guard offset >= 0, offset + count <= bytes.count else {
            throw CompoundFile.Error("\(context): field at byte \(offset) lies past the record's \(bytes.count) bytes.")
        }
    }
    func u8(_ o: Int) throws -> UInt8 { try check(o, 1); return bytes[o] }
    func u16(_ o: Int) throws -> UInt16 { try check(o, 2); return UInt16(bytes[o]) | UInt16(bytes[o + 1]) << 8 }
    func u32(_ o: Int) throws -> UInt32 { try check(o, 4); return AltiumPCBDocument.u32(bytes, o) }
    func i32(_ o: Int) throws -> Int32 { Int32(bitPattern: try u32(o)) }
    func f64(_ o: Int) throws -> Double {
        try check(o, 8)
        var raw: UInt64 = 0
        for i in 0..<8 { raw |= UInt64(bytes[o + i]) << (8 * i) }
        return Double(bitPattern: raw)
    }
    func point(_ o: Int) throws -> AltiumPoint { AltiumPoint(x: try i32(o), y: try i32(o + 4)) }
    func doublePoint(_ o: Int) throws -> (x: Double, y: Double) { (try f64(o), try f64(o + 8)) }
    func common() throws -> AltiumCommon {
        func index(_ value: UInt16) -> Int? { value == 0xFFFF ? nil : Int(value) }
        return AltiumCommon(layer: try u8(0), flags: try u16(1), net: index(try u16(3)), polygon: index(try u16(5)), component: index(try u16(7)))
    }
}

/// A .PcbDoc: property streams (`Board6`, `Components6`, …) and binary primitive streams (`Tracks6`, `Pads6`, …).
struct AltiumPCBDocument: Sendable {
    let file: CompoundFile

    init(data: Data) throws { file = try CompoundFile(data: data) }

    static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    /// The property records of a storage such as `Components6`; empty when absent. Each record is a 32-bit
    /// little-endian length and its bytes; `Rules6` puts a two-byte kind before each length.
    func properties(_ storage: String) throws -> [AltiumRecord] {
        let path = storage + "/Data"
        guard file.contains(path) else { return [] }
        let bytes = [UInt8](try file.stream(path))
        let kindBytes = storage == "Rules6" ? 2 : 0
        var records: [AltiumRecord] = []
        var offset = 0
        while offset + kindBytes + 4 <= bytes.count {
            offset += kindBytes
            let length = Int(Self.u32(bytes, offset))
            offset += 4
            guard offset + length <= bytes.count else { throw CompoundFile.Error("\(storage): a record runs past the end of the stream.") }
            records.append(AltiumRecord(bytes: bytes[offset ..< offset + length]))
            offset += length
        }
        return records
    }

    /// Splits a primitive stream into records of `subrecords` length-prefixed parts, each record led by a type byte.
    func binaryRecords(_ storage: String, subrecords: Int) throws -> [[[UInt8]]] {
        let path = storage + "/Data"
        guard file.contains(path) else { return [] }
        let bytes = [UInt8](try file.stream(path))
        var records: [[[UInt8]]] = []
        var offset = 0
        while offset < bytes.count {
            offset += 1
            var parts: [[UInt8]] = []
            for _ in 0..<subrecords {
                guard offset + 4 <= bytes.count else { throw CompoundFile.Error("\(storage): record \(records.count) is truncated.") }
                let length = Int(Self.u32(bytes, offset))
                offset += 4
                guard offset + length <= bytes.count else { throw CompoundFile.Error("\(storage): record \(records.count) runs past the stream.") }
                parts.append(Array(bytes[offset ..< offset + length]))
                offset += length
            }
            records.append(parts)
        }
        return records
    }

    /// `WideStrings6`: Unicode texts referenced by index from `Texts6`.
    func wideStrings() throws -> [Int: String] {
        guard file.contains("WideStrings6/Data") else { return [:] }
        let bytes = [UInt8](try file.stream("WideStrings6/Data"))
        var result: [Int: String] = [:]
        var offset = 0
        while offset + 8 <= bytes.count {
            let index = Int(Self.u32(bytes, offset))
            var length = Int(Self.u32(bytes, offset + 4))
            offset += 8
            // Older files give empty strings a length of 2 but write no terminator.
            if length == 2, offset + 2 > bytes.count || bytes[offset] != 0 || bytes[offset + 1] != 0 { length = 0 }
            guard offset + length <= bytes.count else { break }
            var units: [UInt16] = stride(from: offset, to: offset + length - 1, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
            while units.last == 0 { units.removeLast() }
            result[index] = String(decoding: units, as: UTF16.self)
            offset += length
        }
        return result
    }

    func primitives() throws -> AltiumPrimitives {
        var result = AltiumPrimitives()
        for record in try binaryRecords("Tracks6", subrecords: 1) {
            let r = AltiumByteReader(bytes: record[0], context: "Tracks6")
            result.tracks.append(.init(common: try r.common(), start: try r.point(13), end: try r.point(21), width: try r.i32(29)))
        }
        for record in try binaryRecords("Arcs6", subrecords: 1) {
            let r = AltiumByteReader(bytes: record[0], context: "Arcs6")
            result.arcs.append(.init(common: try r.common(), center: try r.point(13), radius: try r.i32(21),
                                     startAngle: try r.f64(25), endAngle: try r.f64(33), width: try r.i32(41)))
        }
        for record in try binaryRecords("Vias6", subrecords: 1) {
            let r = AltiumByteReader(bytes: record[0], context: "Vias6")
            result.vias.append(.init(common: try r.common(), position: try r.point(13), diameter: try r.i32(21),
                                     holeSize: try r.i32(25), startLayer: try r.u8(29), endLayer: try r.u8(30)))
        }
        for record in try binaryRecords("Fills6", subrecords: 1) {
            let r = AltiumByteReader(bytes: record[0], context: "Fills6")
            result.fills.append(.init(common: try r.common(), corner1: try r.point(13), corner2: try r.point(21), rotation: try r.f64(29)))
        }
        for record in try binaryRecords("Pads6", subrecords: 6) {
            result.pads.append(try Self.pad(record))
        }
        let wide = try wideStrings()
        for record in try binaryRecords("Texts6", subrecords: 2) {
            let r = AltiumByteReader(bytes: record[0], context: "Texts6")
            let ascii = record[1].isEmpty ? "" : Self.pascalString(record[1])
            let unicode = record[0].count >= 119 ? wide[Int(try r.u32(115))] : nil
            result.texts.append(.init(common: try r.common(), isComment: try r.u8(40) != 0, isDesignator: try r.u8(41) != 0, text: unicode ?? ascii))
        }
        // Regions6 holds every region with arcs already flattened; ShapeBasedRegions6 repeats them with arcs.
        for record in try binaryRecords("Regions6", subrecords: 1) {
            result.regions.append(try Self.region(record[0]))
        }
        return result
    }

    static func pascalString(_ bytes: [UInt8]) -> String {
        guard let length = bytes.first.map(Int.init), length + 1 <= bytes.count else { return "" }
        return AltiumRecord.decodeLegacy(Array(bytes[1 ..< 1 + length]))
    }

    static func pad(_ record: [[UInt8]]) throws -> AltiumPad {
        let r = AltiumByteReader(bytes: record[4], context: "Pads6")
        var pad = AltiumPad(
            common: try r.common(), name: pascalString(record[0]), position: try r.point(13),
            topSize: try r.point(21), midSize: try r.point(29), bottomSize: try r.point(37), holeSize: try r.i32(45),
            topShape: try r.u8(49), midShape: try r.u8(50), bottomShape: try r.u8(51), rotation: try r.f64(52),
            plated: try r.u8(60) != 0, stackMode: try r.u8(62))
        if !record[5].isEmpty {
            let s = AltiumByteReader(bytes: record[5], context: "Pads6 stack")
            pad.stack = .init(
                innerSizes: try (0..<29).map { AltiumPoint(x: try s.i32($0 * 4), y: try s.i32(116 + $0 * 4)) },
                innerShapes: try (0..<29).map { try s.u8(232 + $0) },
                holeShape: try s.u8(262), slotLength: try s.i32(263),
                holeOffsets: try (0..<32).map { AltiumPoint(x: try s.i32(275 + $0 * 4), y: try s.i32(403 + $0 * 4)) },
                alternateShapes: try (0..<32).map { try s.u8(532 + $0) },
                cornerRadiusPercent: try (0..<32).map { try s.u8(564 + $0) })
        }
        return pad
    }

    /// A polygonal region: common fields, a hole count at 14, properties at 18, then the outline and each hole as
    /// counted lists of double-precision points.
    static func region(_ bytes: [UInt8]) throws -> AltiumRegion {
        let r = AltiumByteReader(bytes: bytes, context: "Regions6")
        let holeCount = Int(try r.u16(14))
        let length = Int(try r.u32(18))
        try r.check(22, length)
        let properties = AltiumRecord(bytes: bytes[22 ..< 22 + length])
        var offset = 22 + length
        let count = Int(try r.u32(offset))
        offset += 4
        let outline = try (0..<count).map { try r.doublePoint(offset + $0 * 16) }
        offset += count * 16
        var holes: [[(x: Double, y: Double)]] = []
        for _ in 0..<holeCount {
            let n = Int(try r.u32(offset))
            offset += 4
            holes.append(try (0..<n).map { try r.doublePoint(offset + $0 * 16) })
            offset += n * 16
        }
        guard offset == bytes.count else { throw CompoundFile.Error("Regions6: \(bytes.count - offset) unread bytes after region geometry.") }
        return .init(common: try r.common(), properties: properties, outline: outline, holes: holes)
    }
}
