import Foundation

// Copied from Hyphantria's `CompoundFile.swift` (HyphantriaSerialization).

/// A read-only Microsoft Compound File Binary (OLE2) container, the format of
/// Altium's .SchDoc, .SchLib, .PcbDoc, .PcbLib and .IntLib files. Streams are
/// addressed by slash-separated paths such as `Board6/Data`.
struct CompoundFile: Sendable {
    struct Error: Swift.Error, CustomStringConvertible, Sendable {
        var description: String
        init(_ description: String) { self.description = description }
    }

    private struct Entry {
        var name: String
        var type: UInt8
        var left: UInt32, right: UInt32, child: UInt32
        var start: UInt32
        var size: UInt64
    }

    private static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    private static let noStream: UInt32 = 0xFFFF_FFFF
    private static let endOfChain: UInt32 = 0xFFFF_FFFE

    private let data: Data
    private let sectorSize: Int
    private let fat: [UInt32]
    private let miniFAT: [UInt32]
    private let miniStream: Data
    private let miniCutoff: UInt64
    private let entries: [Entry]
    /// Stream and storage paths in directory order, storages ending in "/".
    let paths: [String]
    private let pathIndex: [String: Int]

    static func isCompoundFile(_ data: Data) -> Bool {
        data.count >= 512 && Array(data.prefix(8)) == signature
    }

    init(data: Data) throws {
        guard Self.isCompoundFile(data) else { throw Error("Not a compound file.") }
        self.data = data
        let bytes = [UInt8](data)
        func u16(_ offset: Int) -> UInt16 { UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8 }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
        }
        let shift = Int(u16(30))
        guard shift == 9 || shift == 12 else { throw Error("Unsupported sector size 2^\(shift).") }
        let sectorSize = 1 << shift
        self.sectorSize = sectorSize
        let miniSectorSize = 1 << Int(u16(32))
        let fatSectorCount = Int(u32(44))
        let directoryStart = u32(48)
        miniCutoff = UInt64(u32(56))
        let miniFATStart = u32(60)
        var difatSector = u32(68)
        let sectorsInFile = (bytes.count - 512) / sectorSize + 1
        func sectorOffset(_ sector: UInt32) throws -> Int {
            guard Int(sector) < sectorsInFile else { throw Error("Sector \(sector) lies outside the file.") }
            return 512 + Int(sector) * sectorSize
        }

        var fatSectors: [UInt32] = (0..<109).map { u32(76 + $0 * 4) }.filter { $0 < Self.endOfChain }
        var guardCount = 0
        while difatSector < Self.endOfChain, fatSectors.count < fatSectorCount {
            let offset = try sectorOffset(difatSector)
            let perSector = sectorSize / 4 - 1
            fatSectors += (0..<perSector).map { u32(offset + $0 * 4) }.filter { $0 < Self.endOfChain }
            difatSector = u32(offset + perSector * 4)
            guardCount += 1
            guard guardCount <= sectorsInFile else { throw Error("The DIFAT chain loops.") }
        }
        var fat: [UInt32] = []
        fat.reserveCapacity(fatSectors.count * sectorSize / 4)
        for sector in fatSectors.prefix(fatSectorCount) {
            let offset = try sectorOffset(sector)
            for index in 0..<sectorSize / 4 { fat.append(u32(offset + index * 4)) }
        }
        self.fat = fat

        func chain(_ start: UInt32, in table: [UInt32]) throws -> [UInt32] {
            var result: [UInt32] = []
            var sector = start
            while sector < Self.endOfChain - 1 {
                guard Int(sector) < table.count, result.count <= table.count else { throw Error("A sector chain is broken or loops.") }
                result.append(sector)
                sector = table[Int(sector)]
            }
            return result
        }
        func read(_ start: UInt32) throws -> Data {
            var result = Data()
            for sector in try chain(start, in: fat) {
                let offset = try sectorOffset(sector)
                result.append(data[data.startIndex + offset ..< data.startIndex + min(offset + sectorSize, bytes.count)])
            }
            return result
        }

        let directory = [UInt8](try read(directoryStart))
        var entries: [Entry] = []
        for base in stride(from: 0, to: directory.count - 127, by: 128) {
            func d16(_ o: Int) -> UInt16 { UInt16(directory[base + o]) | UInt16(directory[base + o + 1]) << 8 }
            func d32(_ o: Int) -> UInt32 {
                UInt32(directory[base + o]) | UInt32(directory[base + o + 1]) << 8 | UInt32(directory[base + o + 2]) << 16 | UInt32(directory[base + o + 3]) << 24
            }
            let nameLength = min(Int(d16(64)), 64)
            let units = stride(from: 0, to: max(nameLength - 2, 0), by: 2).map { d16($0) }
            let size = UInt64(d32(120)) | (shift == 12 ? UInt64(d32(124)) << 32 : 0)
            entries.append(Entry(name: String(decoding: units, as: UTF16.self), type: directory[base + 66],
                                 left: d32(68), right: d32(72), child: d32(76), start: d32(116), size: size))
        }
        guard let root = entries.first, root.type == 5 else { throw Error("The compound file has no root entry.") }
        self.entries = entries
        miniStream = root.size > 0 ? try read(root.start).prefix(Int(root.size)) : Data()
        var miniFAT: [UInt32] = []
        if miniFATStart < Self.endOfChain {
            let raw = [UInt8](try read(miniFATStart))
            for offset in stride(from: 0, to: raw.count - 3, by: 4) {
                miniFAT.append(UInt32(raw[offset]) | UInt32(raw[offset + 1]) << 8 | UInt32(raw[offset + 2]) << 16 | UInt32(raw[offset + 3]) << 24)
            }
        }
        self.miniFAT = miniFAT
        guard miniSectorSize == 64 else { throw Error("Unsupported mini sector size \(miniSectorSize).") }

        var paths: [String] = []
        var index: [String: Int] = [:]
        var visited = Set<UInt32>()
        func walk(_ id: UInt32, prefix: String) {
            guard id != Self.noStream, Int(id) < entries.count, visited.insert(id).inserted else { return }
            let entry = entries[Int(id)]
            walk(entry.left, prefix: prefix)
            let path = prefix + entry.name
            if entry.type == 1 {
                paths.append(path + "/"); index[path + "/"] = Int(id)
                walk(entry.child, prefix: path + "/")
            } else if entry.type == 2 {
                paths.append(path); index[path] = Int(id)
            }
            walk(entry.right, prefix: prefix)
        }
        walk(root.child, prefix: "")
        self.paths = paths
        pathIndex = index
    }

    init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    /// Names of the streams and storages directly inside `storage` ("" for the root).
    func children(of storage: String) -> [String] {
        let prefix = storage.isEmpty || storage.hasSuffix("/") ? storage : storage + "/"
        return paths.compactMap { path in
            guard path.hasPrefix(prefix), path != prefix else { return nil }
            let rest = path.dropFirst(prefix.count)
            let trimmed = rest.hasSuffix("/") ? rest.dropLast() : rest
            return trimmed.contains("/") ? nil : String(rest)
        }
    }

    func contains(_ path: String) -> Bool { pathIndex[path] != nil }

    func stream(_ path: String) throws -> Data {
        guard let id = pathIndex[path], entries[id].type == 2 else { throw Error("No stream \(path).") }
        let entry = entries[id]
        let size = Int(entry.size)
        guard size > 0 else { return Data() }
        var result = Data()
        result.reserveCapacity(size)
        if entry.size < miniCutoff {
            var sector = entry.start
            var count = 0
            while sector < Self.endOfChain - 1, result.count < size {
                let offset = Int(sector) * 64
                guard Int(sector) < miniFAT.count, offset + 64 <= miniStream.count, count <= miniFAT.count else {
                    throw Error("The mini stream chain of \(path) is broken.")
                }
                result.append(miniStream[miniStream.startIndex + offset ..< miniStream.startIndex + offset + 64])
                sector = miniFAT[Int(sector)]
                count += 1
            }
        } else {
            var sector = entry.start
            var count = 0
            while sector < Self.endOfChain - 1, result.count < size {
                let offset = 512 + Int(sector) * sectorSize
                guard Int(sector) < fat.count, offset < data.count, count <= fat.count else {
                    throw Error("The sector chain of \(path) is broken.")
                }
                result.append(data[data.startIndex + offset ..< data.startIndex + min(offset + sectorSize, data.count)])
                sector = fat[Int(sector)]
                count += 1
            }
        }
        guard result.count >= size else { throw Error("The stream \(path) is truncated.") }
        return result.prefix(size)
    }
}
