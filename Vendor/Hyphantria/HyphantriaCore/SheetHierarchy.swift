import Foundation
import Synchronization

/// Source circuits are stored once. This resolver supplies the physical circuit to
/// ERC, PCB and outputs, without making editable copies of a reusable sheet.
public enum SheetHierarchyLimits {
    public static let depth = 8
    public static let instances = 4_096
    public static let components = 10_000
    public static let nets = 50_000
}

public struct SheetHierarchyError: LocalizedError, Equatable, Sendable {
    public let objectID: String
    public let message: String
    /// For a duplicate Port name: the other Port on the sheet with that name.
    public let duplicateOf: String?
    public var errorDescription: String? { message }
    public init(_ objectID: String, _ message: String, duplicateOf: String? = nil) {
        self.objectID = objectID; self.message = message; self.duplicateOf = duplicateOf
    }
}

public extension ComponentInstance {
    var isSheetPort: Bool { device == .generic(.port) }
    var referencedSheetID: SheetID? { if case .sheet(let id) = device { return id }; return nil }
    var isHierarchySymbol: Bool { isSheetPort || referencedSheetID != nil }
    var sheetPortName: String { schematicText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? reference }
}

public extension Project {
    var usesSheetScopes: Bool {
        !isHierarchyResolved && (components.contains(where: \.isHierarchySymbol) || nets.contains { $0.sheetID != nil })
    }
    var localSheetIDs: Set<SheetID> {
        Set(components.compactMap { $0.isSheetPort ? $0.schematicPlacement?.sheetID : nil }).union(components.compactMap(\.referencedSheetID))
    }
    func sheetPorts(on id: SheetID) -> [ComponentInstance] {
        // Test in place: `filter` copies every (large) component to test it, and
        // this runs for each sheet symbol whenever its device is asked for.
        components.indices.filter { components[$0].isSheetPort && components[$0].schematicPlacement?.sheetID == id }
            .map { components[$0] }
            .sorted { $0.id.rawValue < $1.id.rawValue }
    }
    func sheetSymbolDevice(for id: SheetID) -> DeviceDefinition? {
        guard let sheet = sheets.first(where: { $0.id == id }) else { return nil }
        let ports = sheetPorts(on: id).map {
            LogicalPort(id: LogicalPortID(rawValue: $0.id.rawValue)!, name: $0.sheetPortName,
                        electricalType: .passive, connectionRequired: true)
        }
        return DeviceDefinition(id: DeviceID(rawValue: "dev_" + id.rawValue)!, name: sheet.name,
            type: "sheet_symbol", units: [DeviceUnit(id: DeviceUnitID(rawValue: "main")!, ports: ports)])
    }
    func logicalPorts(of component: ComponentInstance) -> Set<LogicalPortID> {
        if case .generic(let kind) = component.device { return kind.logicalPorts }
        return device(for: component)?.logicalPortIDs ?? []
    }
    /// An actual rail symbol or an explicitly typed rail defines a global power net.
    /// Labels use the rail's name regardless of the sheet on which it is drawn.
    var globalRailNetIDs: Set<NetID> {
        let symbols = Set(components.filter { $0.device == .generic(.power) || $0.device == .generic(.ground) }.map(\.id))
        var rails = Set(nets.filter { !$0.traits.isDisjoint(with: [.power, .ground]) || $0.endpoints.contains { symbols.contains($0.componentID) } }.map(\.id))
        let endpointNets = Dictionary(nets.flatMap { net in net.endpoints.map { ($0, net.id) } }, uniquingKeysWith: { a, _ in a })
        var parents: [NetID: Set<NetID>] = [:]
        for block in components {
            guard let target = block.referencedSheetID else { continue }
            for port in sheetPorts(on: target) {
                let inner = NetEndpoint(componentID: port.id, portID: LogicalPortID(rawValue: "1")!)
                let outer = NetEndpoint(componentID: block.id, portID: LogicalPortID(rawValue: port.id.rawValue)!)
                if let child = endpointNets[inner], let parent = endpointNets[outer] { parents[child, default: []].insert(parent) }
            }
        }
        // A rail exported by a child remains a rail on its parent's drawing.
        // Propagate outward only: connecting one copy's signal input to a rail
        // must not turn the source signal in every other copy into a global net.
        var pending = Array(rails)
        while let child = pending.popLast() {
            for parent in parents[child] ?? [] where rails.insert(parent).inserted { pending.append(parent) }
        }
        return rails
    }
    var globalRailNames: Set<String> {
        let rails = globalRailNetIDs
        return Set(nets.filter { rails.contains($0.id) }.compactMap(\.name))
    }
    /// Drop unnamed nets nothing uses: no pins, no wire, label or junction, and no board
    /// object, constraint, requirement, intent or tuner naming them. Edits that
    /// delete a net's last wire leave such records behind; ERC reports them as
    /// malformed nets with 0 endpoints. A named net is a deliberate declaration
    /// and stays (ERC still reports it). Runs on every commit via normalizeSheetNets.
    mutating func pruneUnusedNets() {
        var used = netIDsReferencedOutsideSchematic
        used.formUnion(wires.map(\.netID)); used.formUnion(labels.map(\.netID)); used.formUnion(junctions.map(\.netID))
        // Sheet copies point at their source net; keep a source another net still names.
        used.formUnion(nets.compactMap { $0.sourceNetID == $0.id ? nil : $0.sourceNetID })
        // Resolved hierarchy bookkeeping maps nets back to their sources.
        used.formUnion(hierarchyNetSources.keys); used.formUnion(hierarchyNetSources.values.joined())
        used.formUnion(hierarchyResolvedNetIDs.values)
        nets.removeAll { ($0.name ?? "").isEmpty && $0.endpoints.isEmpty && !used.contains($0.id) }
    }

    /// Keep each sheet's saved connectivity separate even when its names currently
    /// resolve globally. This makes automatic localization reversible and lossless.
    mutating func normalizeSheetNets() {
        pruneUnusedNets()
        guard usesSheetScopes else { return }
        // Indexed once: asking `device(for:)` per endpoint rebuilt every sheet block's
        // device from all components. Only nets change below, so the index stays valid.
        let endpointSheets = EndpointSheets(self)
        func owner(_ endpoint: NetEndpoint) -> SheetID? { endpointSheets[endpoint] }
        let wireSheets = Dictionary(grouping: wires, by: \.netID).mapValues { Set($0.map(\.sheetID)) }
        let labelSheets = Dictionary(grouping: labels, by: \.netID).mapValues { Set($0.map(\.sheetID)) }
        let junctionSheets = Dictionary(grouping: junctions, by: \.netID).mapValues { Set($0.map(\.sheetID)) }
        struct Key: Hashable { let net: NetID; let sheet: SheetID }
        var replacements: [Key: NetID] = [:]
        var result: [Net] = []
        for net in nets {
            var owners = wireSheets[net.id, default: []].union(labelSheets[net.id, default: []]).union(junctionSheets[net.id, default: []])
            owners.formUnion(net.endpoints.compactMap(owner))
            if let sheet = net.sheetID { owners.insert(sheet) }
            let sorted = owners.sorted { $0.rawValue < $1.rawValue }
            if sorted.isEmpty { result.append(net); continue }
            for (i, sheet) in sorted.enumerated() {
                var copy = net
                copy.id = i == 0 ? net.id : NetID(rawValue: hierarchyID(net.id.rawValue, path: [sheet.rawValue]))!
                copy.sheetID = sheet
                copy.sourceNetID = net.sourceNetID ?? net.id
                copy.endpoints = Set(net.endpoints.filter { owner($0) == sheet })
                replacements[Key(net: net.id, sheet: sheet)] = copy.id
                result.append(copy)
            }
        }
        for i in wires.indices { wires[i].netID = replacements[Key(net: wires[i].netID, sheet: wires[i].sheetID)] ?? wires[i].netID }
        for i in labels.indices { labels[i].netID = replacements[Key(net: labels[i].netID, sheet: labels[i].sheetID)] ?? labels[i].netID }
        for i in junctions.indices { junctions[i].netID = replacements[Key(net: junctions[i].netID, sheet: junctions[i].sheetID)] ?? junctions[i].netID }
        remapStickyNoteNets { sheet, net in replacements[Key(net: net, sheet: sheet)] ?? net }
        if signalRequirements != nil {
            for i in signalRequirements!.paths.indices {
                for j in signalRequirements!.paths[i].sections.indices {
                    let section = signalRequirements!.paths[i].sections[j]
                    if let sheet = section.source.flatMap(owner) ?? section.destination.flatMap(owner) {
                        signalRequirements!.paths[i].sections[j].netID = replacements[Key(net: section.netID, sheet: sheet)] ?? section.netID
                    }
                }
            }
        }
        constraints.netAssignments = constraints.netAssignments.flatMap { assignment in
            let ids = Set(replacements.filter { $0.key.net == assignment.netID }.values)
            return (ids.isEmpty ? [assignment.netID] : ids.sorted { $0.rawValue < $1.rawValue }).map { id in
                var copy = assignment; copy.netID = id; return copy
            }
        }
        for i in components.indices {
            guard let sheet = components[i].schematicPlacement?.sheetID else { continue }
            components[i].intent.placement = components[i].intent.placement.map { intent in
                var copy = intent
                copy.kind = intent.kind.mapped(component: { $0 }, net: { replacements[Key(net: $0, sheet: sheet)] ?? $0 }) ?? intent.kind
                return copy
            }
        }
        nets = result
        // Differential companions belong to the same source sheet.
        for i in nets.indices {
            if let sheet = nets[i].sheetID, let pair = nets[i].routingIntent?.differentialPairNetID {
                nets[i].routingIntent?.differentialPairNetID = replacements[Key(net: pair, sheet: sheet)] ?? pair
            }
        }
    }

    /// Reject recursive references and excessive expansion before allocating copies.
    /// Counts use saturated arithmetic and memoization, so an exponential input is
    /// cheap to reject even if it could otherwise produce millions of components.
    func validateSheetHierarchy() throws {
        guard usesSheetScopes else { return }
        let sheetIDs = Set(sheets.map(\.id))
        let children = Dictionary(grouping: components.filter { $0.referencedSheetID != nil }, by: { $0.schematicPlacement?.sheetID })
        for block in components where block.referencedSheetID != nil {
            guard let target = block.referencedSheetID, sheetIDs.contains(target), let parent = block.schematicPlacement?.sheetID, sheetIDs.contains(parent) else {
                throw SheetHierarchyError(block.id.rawValue, "Sheet symbol \(block.reference) references a missing sheet or has no placement.")
            }
            guard !sheetPorts(on: target).isEmpty else {
                let name = sheets.first { $0.id == target }!.name
                throw SheetHierarchyError(target.rawValue, "Sheet \(name) must have at least one Port to be reused. Add a Port before placing sheet instances, or remove all its instances before deleting its last Port.")
            }
        }
        for port in components where port.isSheetPort {
            guard let sheet = port.schematicPlacement?.sheetID, sheetIDs.contains(sheet) else { throw SheetHierarchyError(port.id.rawValue, "A Port must be placed on an existing source sheet.") }
        }
        for sheet in sheets {
            var ports: [String: ComponentID] = [:]
            for port in sheetPorts(on: sheet.id) {
                guard !port.sheetPortName.isEmpty else { throw SheetHierarchyError(port.id.rawValue, "A Port needs a name.") }
                if let other = ports[port.sheetPortName.lowercased()] {
                    throw SheetHierarchyError(port.id.rawValue, "The name ‘\(port.sheetPortName)’ already exists.", duplicateOf: other.rawValue)
                }
                ports[port.sheetPortName.lowercased()] = port.id
            }
            var names: Set<String> = []
            for block in children[sheet.id] ?? [] {
                let name = block.reference.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, names.insert(name.lowercased()).inserted else {
                    throw SheetHierarchyError(block.id.rawValue, "Sheet instance names must be nonempty and unique on \(sheet.name).")
                }
            }
        }
        let referenced = Set(components.compactMap(\.referencedSheetID))
        for c in components where c.schematicPlacement.map({ referenced.contains($0.sheetID) }) == true {
            if c.unitPlacements?.values.contains(where: { $0.sheetID != c.schematicPlacement?.sheetID }) == true {
                throw SheetHierarchyError(c.id.rawValue, "A reusable sheet must contain every placed unit of \(c.reference)'s package.")
            }
            if let d = device(for: c), !c.missingUnitIDs(in: d).isEmpty {
                throw SheetHierarchyError(c.id.rawValue, "Place all units of \(c.reference) before reusing its sheet.")
            }
        }
        // Also reject a package whose primary unit is outside the reused sheet.
        for c in components where c.unitPlacements?.values.contains(where: { referenced.contains($0.sheetID) && $0.sheetID != c.schematicPlacement?.sheetID }) == true {
            throw SheetHierarchyError(c.id.rawValue, "Reusable sheets cannot share units of \(c.reference)'s package with other sheets.")
        }
        struct Count { var depth: Int; var instances: Int; var components: Int; var nets: Int }
        let ownComponents = Dictionary(grouping: components.filter { !$0.isHierarchySymbol }, by: { $0.schematicPlacement?.sheetID }).mapValues(\.count)
        let ownNets = Dictionary(grouping: nets, by: \.sheetID).mapValues(\.count)
        var memo: [SheetID: Count] = [:], visiting: Set<SheetID> = []
        func capped(_ a: Int, _ b: Int, _ cap: Int) -> Int { min(cap + 1, a + min(cap + 1, b)) }
        func count(_ id: SheetID) throws -> Count {
            if visiting.contains(id) { throw SheetHierarchyError(id.rawValue, "Circular sheet reference involving \(sheets.first { $0.id == id }?.name ?? id.rawValue).") }
            if let cached = memo[id] { return cached }
            if visiting.count > SheetHierarchyLimits.depth { throw SheetHierarchyError(id.rawValue, "Sheet reuse allows at most eight nested sheet-symbol levels beneath a top-level sheet.") }
            visiting.insert(id)
            var result = Count(depth: 0, instances: 1, components: ownComponents[id, default: 0], nets: ownNets[id, default: 0])
            for child in children[id] ?? [] {
                let sub = try count(child.referencedSheetID!)
                result.depth = max(result.depth, sub.depth + 1)
                result.instances = capped(result.instances, sub.instances, SheetHierarchyLimits.instances)
                result.components = capped(result.components, sub.components, SheetHierarchyLimits.components)
                result.nets = capped(result.nets, sub.nets, SheetHierarchyLimits.nets)
            }
            visiting.remove(id); memo[id] = result
            return result
        }
        // Check disconnected cycles as well as roots.
        for sheet in sheets { _ = try count(sheet.id) }
        var total = Count(depth: 0, instances: 0, components: ownComponents[nil, default: 0], nets: ownNets[nil, default: 0])
        for root in sheets where !referenced.contains(root.id) {
            let c = memo[root.id]!
            total.depth = max(total.depth, c.depth)
            total.instances = capped(total.instances, c.instances, SheetHierarchyLimits.instances)
            total.components = capped(total.components, c.components, SheetHierarchyLimits.components)
            total.nets = capped(total.nets, c.nets, SheetHierarchyLimits.nets)
        }
        if total.depth > SheetHierarchyLimits.depth { throw SheetHierarchyError("hierarchy", "Sheet reuse allows at most eight nested sheet-symbol levels beneath a top-level sheet.") }
        if total.instances > SheetHierarchyLimits.instances || total.components > SheetHierarchyLimits.components || total.nets > SheetHierarchyLimits.nets {
            throw SheetHierarchyError("hierarchy", "Expanded circuit exceeds the limit of \(SheetHierarchyLimits.instances) sheet instances, \(SheetHierarchyLimits.components) components or \(SheetHierarchyLimits.nets) nets. Reduce repeated circuitry.")
        }
    }

    func resolvedSheetHierarchy() throws -> Project {
        guard usesSheetScopes else { return self }
        // One edit resolves the same design several times (PCB reconcile, variant
        // pruning, the physical project). Unchanged arrays compare by storage, so
        // checking the last answer costs far less than expanding again.
        if let last = Self.lastResolution.withLock({ $0 }), last.source == self { return last.resolved }
        var source = self
        source.normalizeSheetNets()
        try source.validateSheetHierarchy()
        let resolved = try SheetHierarchyResolver(source: source).resolve()
        Self.lastResolution.withLock { $0 = (self, resolved) }
        return resolved
    }
    private static let lastResolution = Mutex<(source: Project, resolved: Project)?>(nil)
}

private func hierarchyID(_ base: String, path: [String]) -> String {
    path.isEmpty ? base : base + "__" + path.map { "\($0.utf8.count)_\($0)" }.joined(separator: "_")
}

private func hierarchyChannelName(_ index: Int) -> String {
    var number = index + 1, name = ""
    repeat {
        number -= 1
        name = String(UnicodeScalar(65 + number % 26)!) + name
        number /= 26
    } while number > 0
    return name
}

private struct SheetHierarchyResolver {
    let source: Project
    struct Occurrence { let sheet: SheetID; let path: [ComponentID]; let names: [String]; let displaySheet: SheetID }
    func resolve() throws -> Project {
        var result = source
        result.isHierarchyResolved = true
        result.components = []; result.nets = []; result.wires = []; result.labels = []; result.junctions = []; result.sheets = []
        result.tuners = []; result.signalRequirements = nil
        let bySheet = Dictionary(grouping: source.components, by: { $0.schematicPlacement?.sheetID })
        let netsBySheet = Dictionary(grouping: source.nets, by: \.sheetID)
        let wiresBySheet = Dictionary(grouping: source.wires, by: \.sheetID)
        let labelsBySheet = Dictionary(grouping: source.labels, by: \.sheetID)
        let junctionsBySheet = Dictionary(grouping: source.junctions, by: \.sheetID)
        let endpointNets = Dictionary(source.nets.flatMap { net in net.endpoints.map { ($0, net.id) } }, uniquingKeysWith: { a, _ in a })
        let referenced = Set(source.components.compactMap(\.referencedSheetID))
        var occurrences: [Occurrence] = []
        func expand(_ sheet: SheetID, path: [ComponentID], names: [String]) {
            let display = SheetID(rawValue: hierarchyID(sheet.rawValue, path: path.map(\.rawValue)))!
            occurrences.append(.init(sheet: sheet, path: path, names: names, displaySheet: display))
            for block in (bySheet[sheet] ?? []).sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
                if let target = block.referencedSheetID { expand(target, path: path + [block.id], names: names + [block.reference]) }
            }
        }
        for sheet in source.sheets.sorted(by: { $0.id.rawValue < $1.id.rawValue }) where !referenced.contains(sheet.id) { expand(sheet.id, path: [], names: []) }
        struct NetKey: Hashable { let source: NetID; let path: [ComponentID] }
        struct ComponentKey: Hashable { let source: ComponentID; let path: [ComponentID] }
        var netIDs: [NetKey: NetID] = [:], componentIDs: [ComponentKey: ComponentID] = [:]
        var aliases: [NetID: NetID] = [:], globalNames: [String: NetID] = [:], localNames: [String: NetID] = [:]
        let railNames = source.globalRailNames
        let railIDs = source.globalRailNetIDs
        let localSheets = source.localSheetIDs
        // Expansion is ordered by stable sheet/component IDs. Names and saved
        // array order therefore cannot change a channel's display suffix.
        // Reserve global names so a local alias cannot impersonate a global net.
        let globalDisplayNames = Set(source.nets.filter { net in
            guard let sheet = net.sheetID else { return true }
            return railIDs.contains(net.id) || net.name.map(railNames.contains) == true || !localSheets.contains(sheet)
        }.compactMap(\.name))
        var channels: [SheetID: String] = [:], channelIndex = 0
        for o in occurrences where localSheets.contains(o.sheet) {
            let names = (netsBySheet[o.sheet] ?? []).filter {
                !railIDs.contains($0.id) && $0.name.map(railNames.contains) != true
            }.compactMap(\.name)
            var channel: String
            repeat {
                channel = hierarchyChannelName(channelIndex)
                channelIndex += 1
            } while names.contains(where: { globalDisplayNames.contains($0 + "_" + channel) })
            channels[o.displaySheet] = channel
        }
        result.hierarchyNetDisplayNames = [:]
        func root(_ id: NetID) -> NetID {
            var current = id
            while let next = aliases[current], next != current { current = next }
            return current
        }
        func join(_ a: NetID, _ b: NetID) { let a = root(a), b = root(b); if a != b { aliases[b] = a } }
        for o in occurrences {
            result.hierarchySheetPaths[o.displaySheet] = o.path
            result.hierarchySheetSources[o.displaySheet] = o.sheet
            let suffix = o.names.isEmpty ? "" : "_" + o.names.joined(separator: "_")
            result.sheets.append(Sheet(id: o.displaySheet, name: o.names.isEmpty ? source.sheets.first { $0.id == o.sheet }!.name : o.names.joined(separator: " / ")))
            for var c in bySheet[o.sheet] ?? [] where !c.isHierarchySymbol {
                let original = c.id
                c.id = ComponentID(rawValue: hierarchyID(c.id.rawValue, path: o.path.map(\.rawValue)))!
                componentIDs[ComponentKey(source: original, path: o.path)] = c.id
                result.hierarchyComponentSources[c.id] = original
                result.hierarchyComponentPaths[c.id] = o.path
                c.reference += suffix
                c.schematicPlacement?.sheetID = o.displaySheet
                c.unitPlacements = c.unitPlacements?.mapValues { p in
                    var p = p
                    // Unreferenced multi-sheet devices retain their other root placements.
                    if p.sheetID == o.sheet { p.sheetID = o.displaySheet }
                    return p
                }
                result.components.append(c)
            }
            for var net in (netsBySheet[o.sheet] ?? []).sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
                let original = net.id
                net.id = NetID(rawValue: hierarchyID(net.id.rawValue, path: o.path.map(\.rawValue)))!
                netIDs[NetKey(source: original, path: o.path)] = net.id
                result.hierarchyNetSources[net.id] = [original]
                net.sheetID = o.displaySheet
                net.endpoints = Set(net.endpoints.compactMap { e in
                    componentIDs[ComponentKey(source: e.componentID, path: o.path)].map { NetEndpoint(componentID: $0, portID: e.portID) }
                })
                let isRail = railIDs.contains(original) || net.name.map(railNames.contains) == true
                let global = isRail || !localSheets.contains(o.sheet)
                if global {
                    let key = net.name.map { "name:" + $0 } ?? "identity:" + (net.sourceNetID ?? original).rawValue
                    if let existing = globalNames[key] { join(existing, net.id) } else { globalNames[key] = net.id }
                } else if let name = net.name {
                    let key = hierarchyID(name, path: [o.displaySheet.rawValue])
                    if let existing = localNames[key] { join(existing, net.id) } else { localNames[key] = net.id }
                    net.name = (o.names.isEmpty ? source.sheets.first { $0.id == o.sheet }!.name : o.names.joined(separator: "/")) + "/" + name
                    result.hierarchyNetDisplayNames[net.id] = name + "_" + channels[o.displaySheet]!
                }
                result.nets.append(net)
            }
        }
        for c in source.components where c.schematicPlacement == nil && !c.isHierarchySymbol {
            result.components.append(c); result.hierarchyComponentSources[c.id] = c.id; result.hierarchyComponentPaths[c.id] = []
        }
        // Devices can have units on several unreferenced root sheets.
        let rootComponents = Dictionary(result.components.filter { result.hierarchyComponentPaths[$0.id]?.isEmpty == true }.map { ($0.id, $0.id) }, uniquingKeysWith: { a, _ in a })
        for o in occurrences where o.path.isEmpty {
            for net in netsBySheet[o.sheet] ?? [] {
                guard let id = netIDs[NetKey(source: net.id, path: o.path)], let index = result.nets.firstIndex(where: { $0.id == id }) else { continue }
                for endpoint in net.endpoints where rootComponents[endpoint.componentID] != nil {
                    result.nets[index].endpoints.insert(endpoint)
                }
            }
        }
        for o in occurrences {
            let path = o.path.map(\.rawValue)
            func mapped(_ id: NetID) -> NetID? { netIDs[NetKey(source: id, path: o.path)] }
            for var wire in wiresBySheet[o.sheet] ?? [] {
                guard let net = mapped(wire.netID) else { continue }
                wire.id = WireID(rawValue: hierarchyID(wire.id.rawValue, path: path))!; wire.sheetID = o.displaySheet; wire.netID = net
                result.wires.append(wire)
            }
            for var label in labelsBySheet[o.sheet] ?? [] {
                guard let net = mapped(label.netID) else { continue }
                label.id = LabelID(rawValue: hierarchyID(label.id.rawValue, path: path))!; label.sheetID = o.displaySheet; label.netID = net
                result.labels.append(label)
            }
            for var junction in junctionsBySheet[o.sheet] ?? [] {
                guard let net = mapped(junction.netID) else { continue }
                junction.id = JunctionID(rawValue: hierarchyID(junction.id.rawValue, path: path))!; junction.sheetID = o.displaySheet; junction.netID = net
                result.junctions.append(junction)
            }
            // Sheet-symbol terminal IDs are source Port IDs, independent of names.
            for block in bySheet[o.sheet] ?? [] {
                guard let target = block.referencedSheetID else { continue }
                for port in source.sheetPorts(on: target) {
                    let external = NetEndpoint(componentID: block.id, portID: LogicalPortID(rawValue: port.id.rawValue)!)
                    let internalEndpoint = NetEndpoint(componentID: port.id, portID: LogicalPortID(rawValue: "1")!)
                    if let parent = endpointNets[external], let child = endpointNets[internalEndpoint],
                       let parentID = mapped(parent), let childID = netIDs[NetKey(source: child, path: o.path + [block.id])] {
                        join(parentID, childID)
                    }
                }
            }
        }
        var merged: [NetID: Net] = [:], order: [NetID] = []
        var netSources: [NetID: Set<NetID>] = [:]
        for net in result.nets {
            let id = root(net.id)
            netSources[id, default: []].formUnion(result.hierarchyNetSources[net.id, default: []])
            if merged[id] == nil { var first = net; first.id = id; merged[id] = first; order.append(id) }
            else {
                merged[id]!.endpoints.formUnion(net.endpoints)
                merged[id]!.traits.formUnion(net.traits)
                if merged[id]!.routingIntent == nil { merged[id]!.routingIntent = net.routingIntent }
            }
        }
        result.nets = order.compactMap { merged[$0] }
        result.hierarchyNetDisplayNames = result.hierarchyNetDisplayNames.filter { merged[$0.key] != nil }
        result.hierarchyNetSources = netSources
        for (key, id) in netIDs {
            result.hierarchyResolvedNetIDs[hierarchyID(key.source.rawValue, path: key.path.map(\.rawValue))] = root(id)
        }
        for i in result.wires.indices { result.wires[i].netID = root(result.wires[i].netID) }
        for i in result.junctions.indices { result.junctions[i].netID = root(result.junctions[i].netID) }
        let names = Dictionary(result.nets.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for i in result.labels.indices {
            result.labels[i].netID = root(result.labels[i].netID)
            if let name = names[result.labels[i].netID] ?? nil { result.labels[i].text = name }
        }
        for i in result.nets.indices {
            if let pair = result.nets[i].routingIntent?.differentialPairNetID {
                // Find a companion occurrence that belongs to this same instance.
                if let original = result.hierarchyNetSources[result.nets[i].id]?.first,
                   let occurrence = occurrences.first(where: { netIDs[NetKey(source: original, path: $0.path)].map(root) == result.nets[i].id }),
                   let companion = netIDs[NetKey(source: pair, path: occurrence.path)] {
                    result.nets[i].routingIntent?.differentialPairNetID = root(companion)
                }
            }
        }
        // Source-local placement intent must refer to the corresponding physical instance.
        for i in result.components.indices {
            let path = result.hierarchyComponentPaths[result.components[i].id, default: []]
            func c(_ id: ComponentID) -> ComponentID { componentIDs[ComponentKey(source: id, path: path)] ?? id }
            func n(_ id: NetID) -> NetID { netIDs[NetKey(source: id, path: path)].map(root) ?? id }
            result.components[i].intent.placement = result.components[i].intent.placement.map { value in
                var value = value
                value.kind = value.kind.mapped(component: c, net: n) ?? value.kind
                return value
            }
        }
        // Tuners and routing requirements inherit the same occurrence identity.
        let sourceComponents = Dictionary(source.components.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sourceNets = Dictionary(source.nets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var requirements = SignalRequirements()
        for o in occurrences {
            let ids = o.path.map(\.rawValue)
            func component(_ id: ComponentID) -> ComponentID? {
                componentIDs[ComponentKey(source: id, path: o.path)] ?? componentIDs[ComponentKey(source: id, path: [])]
            }
            func net(_ id: NetID) -> NetID? {
                (netIDs[NetKey(source: id, path: o.path)] ?? netIDs[NetKey(source: id, path: [])]).map(root)
            }
            func endpoint(_ e: NetEndpoint?) -> NetEndpoint? {
                e.flatMap { e in component(e.componentID).map { NetEndpoint(componentID: $0, portID: e.portID) } }
            }
            for var tuner in source.tuners {
                let owner = tuner.components.flatMap(\.componentIDs).first.flatMap { sourceComponents[$0]?.schematicPlacement?.sheetID }
                guard owner == o.sheet else { continue }
                tuner.id = TunerID(rawValue: hierarchyID(tuner.id.rawValue, path: ids))!
                if !o.names.isEmpty { tuner.name += "_" + o.names.joined(separator: "_") }
                for i in tuner.components.indices {
                    tuner.components[i].componentID = tuner.components[i].componentID.flatMap(component)
                    for j in tuner.components[i].members.indices {
                        tuner.components[i].members[j].componentID = tuner.components[i].members[j].componentID.flatMap(component)
                    }
                }
                result.tuners.append(tuner)
            }
            for var signal in source.signalRequirements?.paths ?? [] {
                guard signal.sections.first.flatMap({ sourceNets[$0.netID]?.sheetID }) == o.sheet else { continue }
                let original = signal.id
                signal.id = SignalPathID(rawValue: hierarchyID(original.rawValue, path: ids))!
                result.hierarchySignalSources[signal.id] = original
                if !o.names.isEmpty { signal.name += "_" + o.names.joined(separator: "_") }
                signal.sections = signal.sections.compactMap { section in
                    net(section.netID).map { SignalPathSection(netID: $0, source: endpoint(section.source), destination: endpoint(section.destination)) }
                }
                requirements.paths.append(signal)
            }
        }
        let signalIDs = Set(requirements.paths.map(\.id))
        for o in occurrences {
            let ids = o.path.map(\.rawValue)
            func signal(_ id: SignalPathID) -> SignalPathID? {
                let candidate = SignalPathID(rawValue: hierarchyID(id.rawValue, path: ids))!
                return signalIDs.contains(candidate) ? candidate : (signalIDs.contains(id) ? id : nil)
            }
            func owner(_ id: SignalPathID) -> SheetID? {
                source.signalRequirements?.paths.first { $0.id == id }?.sections.first.flatMap { sourceNets[$0.netID]?.sheetID }
            }
            for var pair in source.signalRequirements?.pairs ?? [] {
                guard owner(pair.positive) == o.sheet, let positive = signal(pair.positive), let negative = signal(pair.negative) else { continue }
                let original = pair.id
                pair.id = DifferentialPairID(rawValue: hierarchyID(original.rawValue, path: ids))!
                result.hierarchyPairSources[pair.id] = original
                pair.positive = positive; pair.negative = negative
                if !o.names.isEmpty { pair.name += "_" + o.names.joined(separator: "_") }
                requirements.pairs.append(pair)
            }
            for var group in source.signalRequirements?.groups ?? [] {
                guard group.members.first.flatMap(owner) == o.sheet else { continue }
                let original = group.id
                group.id = SignalGroupID(rawValue: hierarchyID(original.rawValue, path: ids))!
                result.hierarchyGroupSources[group.id] = original
                group.members = group.members.compactMap(signal)
                if !o.names.isEmpty { group.name += "_" + o.names.joined(separator: "_") }
                requirements.groups.append(group)
            }
        }
        // Unplaced definitions and ownerless nets remain root-level design data.
        // They must survive projection even though they have no sheet occurrence.
        let copiedTuners = Set(result.tuners.map(\.id))
        result.tuners += source.tuners.filter { tuner in
            !copiedTuners.contains(tuner.id) && tuner.components.flatMap(\.componentIDs).first.flatMap { sourceComponents[$0]?.schematicPlacement?.sheetID } == nil
        }
        for path in source.signalRequirements?.paths ?? [] where path.sections.first.flatMap({ sourceNets[$0.netID]?.sheetID }) == nil {
            requirements.paths.append(path); result.hierarchySignalSources[path.id] = path.id
        }
        let retainedPaths = Set(requirements.paths.map(\.id))
        for pair in source.signalRequirements?.pairs ?? [] where !requirements.pairs.contains(where: { $0.id == pair.id }) && retainedPaths.contains(pair.positive) && retainedPaths.contains(pair.negative) {
            requirements.pairs.append(pair); result.hierarchyPairSources[pair.id] = pair.id
        }
        for group in source.signalRequirements?.groups ?? [] where !requirements.groups.contains(where: { $0.id == group.id }) && group.members.allSatisfy(retainedPaths.contains) {
            requirements.groups.append(group); result.hierarchyGroupSources[group.id] = group.id
        }
        result.signalRequirements = requirements.paths.isEmpty ? nil : requirements
        var assignments: [NetID: NetAssignment] = [:]
        for assignment in source.constraints.netAssignments {
            let occurrences = netIDs.filter { $0.key.source == assignment.netID }.map { root($0.value) }
            if occurrences.isEmpty { assignments[assignment.netID] = assignment }
            else {
                for id in occurrences { var copy = assignment; copy.netID = id; assignments[id] = copy }
            }
        }
        result.constraints.netAssignments = assignments.values.sorted { $0.netID.rawValue < $1.netID.rawValue }
        result.nets += source.nets.filter { $0.sheetID == nil }
        // Supply symbols remain in the resolved circuit for ERC, but never receive a package.
        return result
    }
}
