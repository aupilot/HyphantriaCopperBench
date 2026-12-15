import Foundation

public struct ValidationIssue: LocalizedError, Equatable, Hashable, Sendable, CustomStringConvertible {
    public enum Code: String, Sendable {
        case duplicateID
        case duplicateLocalID
        case missingReference
        case invalidLogicalPort
        case invalidPinMapping
        case incompatibleSelection
        case invalidGeometry
        case invalidConstraint
    }

    public var code: Code
    public var object: String
    public var message: String

    public init(_ code: Code, object: String, message: String) {
        self.code = code; self.object = object; self.message = message
    }

    public var description: String { "\(code.rawValue) [\(object)]: \(message)" }
    public var errorDescription: String? { "\(message) (\(object))." }
}

public struct ProjectValidationError: LocalizedError, Equatable, Sendable, CustomStringConvertible {
    public let issues: [ValidationIssue]
    public init(issues: [ValidationIssue]) { self.issues = issues }
    public var description: String { issues.map(\.description).joined(separator: "\n") }
    public var errorDescription: String? { issues.compactMap(\.errorDescription).joined(separator: "\n") }
}

public extension Project {
    func validationIssues() -> [ValidationIssue] {
        var validator = ProjectValidator(project: self)
        return validator.run()
    }

    func validate() throws {
        let issues = validationIssues()
        if !issues.isEmpty { throw ProjectValidationError(issues: issues) }
    }

}

private struct ProjectValidator {
    let project: Project
    var issues: [ValidationIssue] = []
    var physical: Project?

    mutating func run() -> [ValidationIssue] {
        if project.usesSheetScopes {
            do { physical = try project.resolvedSheetHierarchy() }
            catch let error as SheetHierarchyError { add(.invalidConstraint, error.objectID, error.message) }
            catch { add(.invalidConstraint, "hierarchy", String(describing: error)) }
        }
        validatePersistentIDs()
        validateDevices()
        validatePackagesAndFootprints()
        validateParts()
        validateComponents()
        validateNets()
        validateSchematicGeometry()
        validatePCB()
        validateConstraints()
        issues.append(contentsOf: project.partMetadataIssues())
        issues.append(contentsOf: project.libraryGeometryIssues())
        issues.append(contentsOf: project.tunerIssues())
        issues.append(contentsOf: project.signalRequirementIssues())
        issues.append(contentsOf: project.assemblyVariantIssues())
        return issues
    }

    private let sheets: [SheetID: Sheet]
    private let components: [ComponentID: ComponentInstance]
    private let devices: [DeviceID: DeviceDefinition]
    private let parts: [PartID: PartDefinition]
    private let packages: [PackageID: PackageDefinition]
    private let footprints: [FootprintID: FootprintDefinition]
    private let nets: [NetID: Net]

    /// The copper check reads none of the library, so it can skip indexing it.
    init(project: Project, indexingLibrary: Bool = true) {
        self.project = project
        guard indexingLibrary else {
            sheets = [:]; components = [:]; devices = [:]; parts = [:]; packages = [:]; footprints = [:]; nets = [:]
            return
        }
        sheets = Dictionary(uniqueKeysWithValues: project.sheets.uniqueByID().map { ($0.id, $0) })
        components = Dictionary(uniqueKeysWithValues: project.components.uniqueByID().map { ($0.id, $0) })
        devices = Dictionary(uniqueKeysWithValues: project.devices.uniqueByID().map { ($0.id, $0) })
        parts = Dictionary(uniqueKeysWithValues: project.parts.uniqueByID().map { ($0.id, $0) })
        packages = Dictionary(uniqueKeysWithValues: project.packages.uniqueByID().map { ($0.id, $0) })
        footprints = Dictionary(uniqueKeysWithValues: project.footprints.uniqueByID().map { ($0.id, $0) })
        nets = Dictionary(uniqueKeysWithValues: project.nets.uniqueByID().map { ($0.id, $0) })
    }

    mutating func validatePersistentIDs() {
        let versions = project.devices.map { ($0.id.rawValue, $0.version) }
            + project.parts.map { ($0.id.rawValue, $0.version) }
            + project.packages.map { ($0.id.rawValue, $0.version) }
            + project.footprints.map { ($0.id.rawValue, $0.version) }
        for (id, version) in versions where version <= 0 || version >= Int.max {
            add(.invalidConstraint, id, "Definition versions must be positive integers below Int.max")
        }
        var seen: Set<String> = [project.id.rawValue]
        let groups: [[String]] = [
            project.sheets.map { $0.id.rawValue }, project.components.map { $0.id.rawValue },
            project.devices.map { $0.id.rawValue }, project.parts.map { $0.id.rawValue },
            project.packages.map { $0.id.rawValue }, project.footprints.map { $0.id.rawValue },
            project.nets.map { $0.id.rawValue }, project.wires.map { $0.id.rawValue },
            project.junctions.map { $0.id.rawValue }, project.labels.map { $0.id.rawValue },
            project.tracks.map { $0.id.rawValue }, project.vias.map { $0.id.rawValue },
            project.constraints.netClasses.map { $0.id.rawValue }, project.tuners.map { $0.id.rawValue },
            project.signalRequirements?.paths.map { $0.id.rawValue } ?? [],
            project.signalRequirements?.pairs.map { $0.id.rawValue } ?? [],
            project.signalRequirements?.groups.map { $0.id.rawValue } ?? [],
            project.constraints.impedanceProfiles?.map { $0.id.rawValue } ?? [],
            project.sheets.flatMap { ($0.stickyNotes ?? []).map { $0.id.rawValue } }
        ]
        for id in groups.joined() where !seen.insert(id).inserted {
            add(.duplicateID, id, "Persistent IDs must be unique within a project")
        }

        var placedComponents: Set<ComponentID> = []
        for placement in project.pcbPlacements where !placedComponents.insert(placement.componentID).inserted {
            add(.duplicateID, placement.componentID.rawValue, "A component may have only one PCB placement")
        }
    }

    mutating func validateDevices() {
        for device in project.devices {
            if GenericDeviceKind.typeKey(device.type) != "mechanical" && (device.units.isEmpty || device.units.contains(where: { $0.ports.isEmpty })) {
                add(.invalidLogicalPort, device.id.rawValue, "A device must contain units with logical ports")
            }
            // Unit IDs appear in the editor's per-unit selection identifiers, which
            // reserve `#`. A library that used it would make a channel unselectable.
            for unit in device.units where unit.id.rawValue.contains("#") {
                add(.invalidLogicalPort, device.id.rawValue, "Device unit ID ‘\(unit.id.rawValue)’ cannot contain ‘#’")
            }
            reportDuplicates(device.units.map { $0.id.rawValue }, owner: device.id.rawValue, kind: "device unit")
            reportDuplicates(device.units.flatMap(\.ports).map { $0.id.rawValue }, owner: device.id.rawValue, kind: "logical port")
            if let guidance = device.layoutGuidance {
                let ports = device.logicalPortIDs
                let named = guidance.rules.flatMap { $0.part.ports + $0.targetPorts } + guidance.arrangement.flatMap(\.part.ports)
                if let unknown = named.first(where: { !ports.contains($0) }) {
                    add(.invalidLogicalPort, device.id.rawValue, "Layout guidance names port \(unknown.rawValue), which the device does not have")
                }
                if (guidance.pages + guidance.rules.compactMap(\.page)).contains(where: { $0 <= 0 }) {
                    add(.invalidConstraint, device.id.rawValue, "Layout guidance page numbers must be positive")
                }
            }
        }
    }

    mutating func validateModel3D(_ model: Model3DReference?, owner: String) {
        if let model {
            if !Model3DReference.isSHA256(model.sha256) {
                add(.invalidGeometry, owner, "3D model must name its file by SHA-256 (64 lowercase hex digits)")
            }
            let offset = model.offset.map { [$0.x.siValue, $0.y.siValue, $0.z.siValue] } ?? []
            let rotation = model.rotationDegrees.map { [$0.x, $0.y, $0.z] } ?? []
            if !(offset + rotation).allSatisfy(\.isFinite) ||
                model.scale.map({ !$0.isFinite || $0 <= 0 }) == true {
                add(.invalidGeometry, owner, "3D model transform must be finite with positive scale")
            }
            if let score = model.alignment?.score, !(0...1).contains(score) {
                add(.invalidGeometry, owner, "3D model alignment score must be between 0 and 1")
            }
        }
    }


    mutating func validatePackagesAndFootprints() {
        var placedPadNets: [PCBPadConnection]?
        for footprint in project.footprints {
            validateModel3D(footprint.model3d, owner: footprint.id.rawValue)
            for problem in footprint.mounting?.problems ?? [] {
                add(.invalidGeometry, footprint.id.rawValue, problem)
            }
            for problem in (footprint.keepouts ?? []).flatMap(\.problems) {
                add(.invalidGeometry, footprint.id.rawValue, problem)
            }
            reportDuplicates((footprint.keepouts ?? []).map(\.id), owner: footprint.id.rawValue, kind: "footprint keepout")

            reportDuplicates(footprint.pads.map { $0.id.rawValue }, owner: footprint.id.rawValue, kind: "footprint pad")
            for graphic in (footprint.graphics ?? []) + (footprint.defaultSilkscreen ?? []) + (footprint.editableSilkscreen ?? []) {
                if graphic.kind == .text && ((graphic.text ?? "").isEmpty || graphic.textHeight.map({ !$0.siValue.isFinite || $0.siValue <= 0 }) == true || ![FootprintLayer.topSilk, .bottomSilk].contains(graphic.layer)) {
                    add(.invalidGeometry, footprint.id.rawValue, "Footprint text needs content, positive height and a silkscreen layer")
                }
                if graphic.id.isEmpty
                    || (graphic.kind == .rectangle && (graphic.start.x == graphic.end.x || graphic.start.y == graphic.end.y))
                {
                    add(.invalidGeometry, footprint.id.rawValue, "Footprint artwork requires a stable ID and nonzero area")
                }
                if graphic.layer.isCopper { add(.invalidGeometry, footprint.id.rawValue, "Copper geometry must belong to a pad") }
                if graphic.kind == .region {
                    let edges = graphic.outline ?? []
                    let closed = !edges.isEmpty && edges.indices.allSatisfy { i in
                        let a = edges[i].end, b = edges[(i + 1) % edges.count].start
                        return hypot(a.x.siValue - b.x.siValue, a.y.siValue - b.y.siValue) <= 0.000002
                    }
                    if !closed || graphic.regionPoints.count < 3 || !graphic.regionPoints.allSatisfy(\.isFinite) {
                        add(.invalidGeometry, footprint.id.rawValue, "A footprint region needs a closed outline of finite edges")
                    }
                }
                if !graphic.start.isFinite || !graphic.end.isFinite || (graphic.kind != .text && graphic.start == graphic.end) || !graphic.width.siValue.isFinite
                    || graphic.width.siValue <= 0
                {
                    add(.invalidGeometry, footprint.id.rawValue, "Footprint artwork requires finite geometry and positive stroke width")
                }
            }
            reportDuplicates((footprint.graphics ?? []).map(\.id), owner: footprint.id.rawValue, kind: "footprint graphic")
            for pad in footprint.pads {
                if !pad.isElectrical && pad.packagePin != nil {
                    add(.invalidPinMapping, footprint.id.rawValue, "Mechanical pads and holes cannot have a package pin")
                }
                if pad.effectiveRole == .hole && (pad.kind != .throughHole || pad.drill?.plated != false) {
                    add(.invalidGeometry, footprint.id.rawValue, "A plain footprint hole must be unplated and through-hole")
                }
                if pad.shape == .custom, let expansion = pad.pasteExpansion, expansion.siValue != 0 {
                    add(
                        .invalidGeometry, footprint.id.rawValue,
                        "Custom pad paste uses its exact outline; draw separate apertures to change it")
                }
                if let expansion = pad.pasteExpansion,
                    !expansion.siValue.isFinite || min(pad.width.siValue, pad.height.siValue) + 2 * expansion.siValue <= 0
                {
                    add(.invalidGeometry, footprint.id.rawValue, "Paste expansion must leave a positive aperture")
                }
                for issue in pad.maskOpeningProblems(boardExpansion: project.constraints.effectiveSolderMaskExpansion) {
                    add(.invalidGeometry, footprint.id.rawValue, "Pad \(pad.id.rawValue): " + issue)
                }

                for issue in pad.geometryProblems { add(.invalidGeometry, footprint.id.rawValue, "Pad \(pad.id.rawValue): " + issue) }
                if let ratio = pad.cornerRadiusRatio, !ratio.isFinite || !(0...0.5).contains(ratio) {
                    add(.invalidGeometry, footprint.id.rawValue, "Pad corner radius ratio must be between 0 and 0.5")
                }
            }
            for pad in footprint.pads where pad.width.siValue <= 0 || pad.height.siValue <= 0 || !pad.width.siValue.isFinite || !pad.height.siValue.isFinite || !pad.position.isFinite {
                add(.invalidGeometry, footprint.id.rawValue, "Pad \(pad.id.rawValue) must have positive dimensions")
            }
            let packagesUsingFootprint = project.packages.filter { $0.compatibleFootprintIDs.contains(footprint.id) }
            // A net tie's pads join two nets on purpose.
            for (firstID, secondID) in footprint.isNetTie ? [] : footprint.contactingPadPairs() {
                guard let first = footprint.pads.first(where: { $0.id == firstID }),
                      let second = footprint.pads.first(where: { $0.id == secondID }) else { continue }
                // Mechanical copper acquires connectivity on the PCB. Genuine
                // conflicting nets are reported by board DRC, not library validation.
                if !first.isElectrical || !second.isElectrical { continue }
                let a = first.assignedPin, b = second.assignedPin
                if a == b { continue }
                // A logical port may own several physical pins. They are the same
                // electrical connection only if every orderable part using this
                // footprint maps the pair together.
                let users = project.parts.filter { part in
                    packagesUsingFootprint.contains { $0.id == part.packageID }
                }
                if !users.isEmpty && users.allSatisfy({ part in
                    part.pinMap.values.contains { pins in pins.contains(a) && pins.contains(b) }
                }) { continue }
                let placements = project.pcbPlacements.filter { $0.footprintID == footprint.id }
                if !placements.isEmpty && placedPadNets == nil { placedPadNets = PCBConnectivity.pads(in: physical ?? project) }
                if !placements.isEmpty && placements.allSatisfy({ placement in
                    let connections = (placedPadNets ?? []).filter { $0.componentID == placement.componentID }
                    guard let firstNet = connections.first(where: { $0.padID == firstID })?.netID,
                          let secondNet = connections.first(where: { $0.padID == secondID })?.netID else { return false }
                    return firstNet == secondNet
                }) { continue }
                add(.invalidGeometry, footprint.id.rawValue,
                    "Footprint \(footprint.name): pads \(firstID.rawValue) and \(secondID.rawValue) have overlapping copper on a shared layer but are not the same electrical connection")
            }
        }
        for package in project.packages {
            reportDuplicates(package.pins.map { $0.rawValue }, owner: package.id.rawValue, kind: "package pin")
            reportDuplicates(package.compatibleFootprintIDs.map { $0.rawValue }, owner: package.id.rawValue, kind: "compatible footprint")
            for footprintID in package.compatibleFootprintIDs {
                guard let footprint = footprints[footprintID] else {
                    add(.missingReference, package.id.rawValue, "Compatible footprint \(footprintID.rawValue) does not exist")
                    continue
                }
                // Several pads may share a pin, but every pin needs one.
                let pins = Set(package.pins.map(\.rawValue))
                let pads = Set(footprint.pads.filter(\.isElectrical).map { $0.assignedPin.rawValue })
                if pins != pads {
                    let uncovered = pins.subtracting(pads).sorted(), unknown = pads.subtracting(pins).sorted()
                    add(
                        .invalidPinMapping, package.id.rawValue,
                        "Footprint \(footprintID.rawValue) pad assignments must cover the package pin IDs"
                            + (uncovered.isEmpty ? "" : "; pins without a pad: " + uncovered.joined(separator: ", "))
                            + (unknown.isEmpty ? "" : "; pads on unknown pins: " + unknown.joined(separator: ", ")))
                }
            }
        }
    }

    mutating func validateParts() {
        for part in project.parts {
            validateModel3D(part.model3d, owner: part.id.rawValue)
            guard let device = devices[part.deviceID] else {
                add(.missingReference, part.id.rawValue, "Device \(part.deviceID.rawValue) does not exist")
                continue
            }
            guard let package = packages[part.packageID] else {
                add(.missingReference, part.id.rawValue, "Package \(part.packageID.rawValue) does not exist")
                continue
            }

            let devicePorts = device.logicalPortIDs
            if Set(part.pinMap.keys) != devicePorts {
                add(.invalidPinMapping, part.id.rawValue, "Pin map must contain every logical port exactly once")
            }
            let packagePins = Set(package.pins)
            var mappedPins: Set<PackagePinID> = []
            for (port, pins) in part.pinMap {
                if !devicePorts.contains(port) {
                    add(.invalidPinMapping, part.id.rawValue, "Unknown logical port \(port.rawValue)")
                }
                if pins.isEmpty {
                    add(.invalidPinMapping, part.id.rawValue, "Logical port \(port.rawValue) has no physical pin")
                }
                for pin in pins {
                    if !packagePins.contains(pin) {
                        add(.invalidPinMapping, part.id.rawValue, "Physical pin \(pin.rawValue) does not exist in \(package.id.rawValue)")
                    }
                    if !mappedPins.insert(pin).inserted {
                        add(.invalidPinMapping, part.id.rawValue, "Physical pin \(pin.rawValue) is mapped more than once")
                    }
                }
            }
        }
    }

    mutating func validateComponents() {
        for component in project.components {
            validateModel3D(component.model3d, owner: component.id.rawValue)
            if let scale = component.symbolScale, scale != 0.5 && scale != 1 {
                add(.invalidGeometry, component.id.rawValue, "Symbol scale must be 0.5 (compact) or 1 (legacy)")
            }
            let componentPorts: Set<LogicalPortID>
            switch component.device {
            case .sheet: componentPorts = project.logicalPorts(of: component)
            case .generic(let kind): componentPorts = kind.logicalPorts
            case .definition(let id):
                guard let device = devices[id] else {
                    add(.missingReference, component.id.rawValue, "Device \(id.rawValue) does not exist")
                    continue
                }
                componentPorts = device.logicalPortIDs
            }

            for port in component.intentionallyUnconnectedPorts ?? [] where !componentPorts.contains(port) {
                add(.missingReference, component.id.rawValue, "Intentionally unconnected port \(port.rawValue) does not exist")
            }
            if let sheetID = component.schematicPlacement?.sheetID, sheets[sheetID] == nil {
                add(.missingReference, component.id.rawValue, "Schematic sheet \(sheetID.rawValue) does not exist")
            }
            validateUnitPlacements(component)
            if let packageID = component.selectedPackageID {
                if case .generic(let kind) = component.device, kind.isStandardPassive || kind == .testPoint || kind == .netTie {
                    if let package = packages[packageID] {
                        let expected = kind == .testPoint ? ["1"] : ["1", "2"]
                        if Set(package.pins.map(\.rawValue)) != Set(expected) {
                            add(.invalidPinMapping, component.id.rawValue, "Generic \(kind.title.lowercased()) packages require physical pins \(expected.joined(separator: " and "))")
                        }
                    } else { add(.missingReference, component.id.rawValue, "Assigned package does not exist") }
                } else { add(.incompatibleSelection, component.id.rawValue, "Independent package assignment is limited to generic chip passives, testpoints and net ties") }
                if let partID = component.selectedPartID, let part = parts[partID], part.packageID != packageID {
                    add(.incompatibleSelection, component.id.rawValue, "Selected part must use the assigned package")
                }
            }
            guard let selectedPartID = component.selectedPartID else { continue }
            guard let part = parts[selectedPartID] else {
                add(.missingReference, component.id.rawValue, "Selected part \(selectedPartID.rawValue) does not exist")
                continue
            }
            guard let selectedDevice = devices[part.deviceID] else { continue }
            if project.polarizedCapacitorPortMapping(for: component, part: part) != nil { continue }
            if case .generic(let kind) = component.device, GenericDeviceKind.recognized(selectedDevice.type) != kind {
                add(.incompatibleSelection, component.id.rawValue, "Selected part must be a \(kind.title.lowercased())")
            }
            if case .definition(let componentDeviceID) = component.device, componentDeviceID != part.deviceID {
                add(.incompatibleSelection, component.id.rawValue, "Selected part uses a different logical device")
            } else if selectedDevice.logicalPortIDs != componentPorts {
                add(.incompatibleSelection, component.id.rawValue, "Selected part's logical ports do not match the component")
            }
        }
        validatePlacementIntents()
    }

    /// Partially placed multi-unit components are valid; ERC reports missing symbols.
    mutating func validateUnitPlacements(_ component: ComponentInstance) {
        let id = component.id.rawValue
        guard case .definition(let deviceID) = component.device, let device = devices[deviceID] else {
            if component.unitPlacements?.isEmpty == false {
                add(.incompatibleSelection, id, "Per-unit placements require a multi-unit library device")
            }
            return
        }
        let unitIDs = Set(device.units.map(\.id.rawValue))
        for (rawUnit, placement) in component.unitPlacements ?? [:] {
            if !unitIDs.contains(rawUnit) {
                add(.missingReference, id, "Placed unit \(rawUnit) is not part of device \(deviceID.rawValue)")
            }
            if ComponentInstance.primaryUnitID(of: device)?.rawValue == rawUnit {
                add(.duplicateLocalID, id, "Unit \(rawUnit) is placed by the component's own placement; remove the duplicate entry")
            }
            if sheets[placement.sheetID] == nil {
                add(.missingReference, id, "Schematic sheet \(placement.sheetID.rawValue) does not exist")
            }
            if !placement.position.x.isFinite || !placement.position.y.isFinite || !placement.rotationDegrees.isFinite {
                add(.invalidGeometry, id, "Unit \(rawUnit) needs a finite placement")
            }
        }
        // Any subset of a multi-unit device may be placed, including secondary
        // units alone after copying or cutting the primary symbol.
    }

    mutating func validateNets() {
        var connectedEndpoints: [NetEndpoint: NetID] = [:]
        for net in project.nets {
            for endpoint in net.endpoints {
                guard let component = components[endpoint.componentID] else {
                    add(.missingReference, net.id.rawValue, "Component \(endpoint.componentID.rawValue) does not exist")
                    continue
                }
                let validPorts: Set<LogicalPortID>
                switch component.device {
                case .sheet: validPorts = project.logicalPorts(of: component)
                case .generic(let kind): validPorts = kind.logicalPorts
                case .definition(let deviceID): validPorts = devices[deviceID]?.logicalPortIDs ?? []
                }
                if !validPorts.contains(endpoint.portID) {
                    add(.invalidLogicalPort, net.id.rawValue, "Port \(endpoint.portID.rawValue) is not part of \(component.id.rawValue)'s logical device")
                }
                if let previousNet = connectedEndpoints.updateValue(net.id, forKey: endpoint), previousNet != net.id {
                    add(.invalidLogicalPort, net.id.rawValue, "Endpoint is already connected to \(previousNet.rawValue)")
                }
            }
            if let pairID = net.routingIntent?.differentialPairNetID, nets[pairID] == nil {
                add(.missingReference, net.id.rawValue, "Differential pair net \(pairID.rawValue) does not exist")
            }
        }
    }

    mutating func validateSchematicGeometry() {
        for wire in project.wires {
            validateSheetAndNet(owner: wire.id.rawValue, sheetID: wire.sheetID, netID: wire.netID)
            if wire.points.count < 2 { add(.invalidGeometry, wire.id.rawValue, "A wire needs at least two points") }
        }
        for junction in project.junctions { validateSheetAndNet(owner: junction.id.rawValue, sheetID: junction.sheetID, netID: junction.netID) }
        for label in project.labels { validateSheetAndNet(owner: label.id.rawValue, sheetID: label.sheetID, netID: label.netID) }
    }

    mutating func validatePCB() {
        let project = physical ?? self.project
        let components = Dictionary(project.components.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let nets = Dictionary(project.nets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        reportDuplicates(project.pcbPolygons.map { $0.id.rawValue }, owner: "polygons", kind: "polygon")
        for polygon in project.pcbPolygons {
            do { try polygon.validate(in: project) }
            catch { add(.invalidGeometry, polygon.id.rawValue, String(describing: error)) }
        }
        if let board = project.pcbBoard {
            reportDuplicates(board.layers, owner: "board", kind: "layer")
            if project.copperLayers.count > 16 { add(.invalidGeometry, "board", "Boards support at most 16 copper layers") }
            if let stackup = board.stackup {
                for problem in stackup.problems(copperLayers: project.copperLayers) { add(.invalidGeometry, "board", problem) }
            }
            if !board.layers.contains("T.Cu") || (project.copperLayers.count > 1 && !board.layers.contains("B.Cu")) || !board.layers.contains("Edge.Cuts") || board.layers.contains(where: { $0.isEmpty }) {
                add(.invalidGeometry, "board", "Board requires T.Cu and Edge.Cuts layers, plus B.Cu for multilayer boards")
            }
            if !board.outline.boundary.isEmpty {
                if board.outline.layer != PCBPolygon.outlineLayer || board.outline.netID != nil {
                    add(.invalidGeometry, "board", "The outline must be a netless polygon on Edge.Cuts")
                }
                do { try board.outline.validateGeometry() }
                catch { add(.invalidGeometry, "board", "Board outline: " + String(describing: error)) }
            }
        }

        for placement in project.pcbPlacements {
            for (rawPad, net) in placement.mechanicalPadNets ?? [:] {
                if nets[net] == nil { add(.missingReference, placement.componentID.rawValue, "Mechanical pad net \(net.rawValue) does not exist") }
                if footprints[placement.footprintID]?.pads.contains(where: { $0.id.rawValue == rawPad && $0.effectiveRole == .mechanical }) != true {
                    add(.invalidPinMapping, placement.componentID.rawValue, "Explicit pad nets may only name mechanical copper pads in this footprint")
                }
            }
            if let layer = placement.copperLayer {
                if footprints[placement.footprintID]?.isSingleLayerNetTie != true {
                    add(.incompatibleSelection, placement.componentID.rawValue, "Only a net tie can sit on an inner copper layer")
                } else if layer == "T.Cu" || layer == "B.Cu" || !project.copperLayers.contains(layer) {
                    add(.missingReference, placement.componentID.rawValue, "\(layer) is not an inner copper layer of this board")
                }
            }
            if placement.referenceLabelRotationDegrees?.isFinite == false {
                add(.invalidGeometry, placement.componentID.rawValue, "Designator rotation must be finite")
            }
            if placement.referenceLabelOffset.map({ !$0.isFinite }) == true {
                add(.invalidGeometry, placement.componentID.rawValue, "Designator offset must be finite")
            }
            if let height = placement.referenceLabelHeight, !height.siValue.isFinite || height.siValue <= 0 {
                add(.invalidGeometry, placement.componentID.rawValue, "Designator height must be finite and positive")
            }
            if !placement.position.isFinite || !placement.rotationDegrees.isFinite {
                add(.invalidGeometry, placement.componentID.rawValue, "Placement coordinates and rotation must be finite")
            }
            if let component = components[placement.componentID], (component.selectedPartID != nil || component.selectedPackageID != nil),
               !project.compatibleFootprints(of: component).contains(where: { $0.id == placement.footprintID }) {
                add(.incompatibleSelection, placement.componentID.rawValue, "Placed footprint is incompatible with the selected package; remove placement before changing package")
            }
            if components[placement.componentID] == nil { add(.missingReference, placement.componentID.rawValue, "Placed component does not exist") }
            if footprints[placement.footprintID] == nil { add(.missingReference, placement.componentID.rawValue, "Footprint \(placement.footprintID.rawValue) does not exist") }
        }
        validateCopper(in: project, nets: nets)
        reportDuplicates(project.pcbHoles.map { $0.id.rawValue }, owner: "holes", kind: "mounting hole")
        for hole in project.pcbHoles {
            for problem in hole.problems(in: project) { add(.invalidGeometry, hole.id.rawValue, problem) }
        }
        reportDuplicates(project.pcbFiducials.map { $0.id.rawValue }, owner: "fiducials", kind: "fiducial")
        for fiducial in project.pcbFiducials {
            for problem in fiducial.problems { add(.invalidGeometry, fiducial.id.rawValue, problem) }
        }
        reportDuplicates(project.pcbGraphics.map { $0.id.rawValue }, owner: "graphics", kind: "board graphic")
        for graphic in project.pcbGraphics {
            for problem in graphic.problems(in: project) { add(.invalidGeometry, graphic.id.rawValue, problem) }
        }
    }

    mutating func validateCopper(in project: Project, nets: [NetID: Net]) {
        let copperLayers = Set(project.copperLayers)
        for track in project.tracks {
            if let width = track.padBridge?.widthOverride, !width.siValue.isFinite || width.siValue <= 0 {
                add(.invalidGeometry, track.id.rawValue, "A pad connection's width override must be finite and positive")
            }
            if let bulges = track.bulges, bulges.count != track.points.count || !bulges.allSatisfy({ $0.isFinite && abs($0) < 1e6 }) {
                add(.invalidGeometry, track.id.rawValue, "Track arcs need one finite bulge per vertex")
            }
            if nets[track.netID] == nil { add(.missingReference, track.id.rawValue, "Net \(track.netID.rawValue) does not exist") }
            if !track.width.siValue.isFinite || track.width.siValue <= 0 || track.points.count < 2 || !track.points.allSatisfy(\.isFinite) || zip(track.points, track.points.dropFirst()).contains(where: { $0 == $1 }) || !copperLayers.contains(track.layer) { add(.invalidGeometry, track.id.rawValue, "A track needs finite positive width, distinct consecutive finite points and an existing copper layer") }
        }
        for via in project.vias {
            if nets[via.netID] == nil { add(.missingReference, via.id.rawValue, "Net \(via.netID.rawValue) does not exist") }
            if !via.position.isFinite { add(.invalidGeometry, via.id.rawValue, "A via needs a finite position") }
            if let type = project.viaType(of: via), !type.isValid || type.id != via.typeID {
                add(.invalidGeometry, via.id.rawValue, "Via padstack must be valid and match its type ID")
            }
            if let type = project.viaType(of: via), !type.tentedTop || !type.tentedBottom,
               type.diameter.siValue + 2 * project.constraints.effectiveSolderMaskExpansion.siValue <= 0 {
                add(.invalidGeometry, via.id.rawValue, "Solder-mask expansion must leave a positive via opening")
            }
            if project.viaType(of: via) == nil { add(.missingReference, via.id.rawValue, "Via type \(via.typeID.rawValue) does not exist") }
        }
    }

    mutating func validateConstraints() {
        let project = physical ?? self.project
        let components = Dictionary(project.components.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let nets = Dictionary(project.nets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for type in project.constraints.viaTypes where !type.isValid {
            add(.invalidConstraint, type.id.rawValue, "Via type diameter must be greater than its positive drill diameter")
        }
        reportDuplicates(project.constraints.viaTypes.map { $0.id.rawValue }, owner: "constraints", kind: "via type")
        if let rise = project.constraints.allowedTemperatureRise, !rise.isFinite || rise <= 0 {
            add(.invalidConstraint, "constraints", "The allowed temperature rise must be finite and positive")
        }
        if let dfm = project.constraints.dfm, !dfm.isValid {
            add(.invalidConstraint, "constraints", "Design rules must be finite and positive")
        }
        if let expansion = project.constraints.solderMaskExpansion, !expansion.siValue.isFinite {
            add(.invalidConstraint, "constraints", "Solder-mask expansion must be finite")
        }
        if let height = project.constraints.designatorHeight, !height.siValue.isFinite || height.siValue <= 0 {
            add(.invalidConstraint, "constraints", "Designator height must be finite and positive")
        }
        for rule in project.constraints.netClasses {
            if !rule.trackWidth.isValid(allowingZero: false) || !rule.clearance.isValid(allowingZero: true) {
                add(.invalidConstraint, rule.id.rawValue, "Net class requires positive finite widths and nonnegative finite clearances, each preferred value at least its minimum")
            }
        }
        reportDuplicates(project.constraints.netClasses.map { $0.id.rawValue }, owner: "constraints", kind: "net class")
        let classIDs = Set(project.constraints.netClasses.map(\.id))
        var assignedNets: Set<NetID> = []
        for assignment in project.constraints.netAssignments {
            if nets[assignment.netID] == nil { add(.missingReference, "constraints", "Net \(assignment.netID.rawValue) does not exist") }
            if !classIDs.contains(assignment.netClassID) { add(.missingReference, "constraints", "Net class \(assignment.netClassID.rawValue) does not exist") }
            if !assignedNets.insert(assignment.netID).inserted { add(.invalidConstraint, "constraints", "Net \(assignment.netID.rawValue) has multiple class assignments") }
        }
    }

    mutating func validateSheetAndNet(owner: String, sheetID: SheetID, netID: NetID) {
        if sheets[sheetID] == nil { add(.missingReference, owner, "Sheet \(sheetID.rawValue) does not exist") }
        if nets[netID] == nil { add(.missingReference, owner, "Net \(netID.rawValue) does not exist") }
    }

    mutating func validatePlacementIntents() {
        for owner in project.components {
            for intent in owner.intent.placement {
                if let problem = intent.kind.shapeProblem { add(.invalidConstraint, owner.id.rawValue, problem) }
                for reference in intent.kind.componentReferences {
                    validateIntentComponent(owner: owner.id, componentID: reference.component, portIDs: reference.ports)
                }
                for netID in intent.kind.netReferences where nets[netID] == nil {
                    add(.missingReference, owner.id.rawValue, "Placement intent net \(netID.rawValue) does not exist")
                }
                if let page = intent.provenance?.page, page <= 0 { add(.invalidConstraint, owner.id.rawValue, "Source page must be positive") }
            }
        }
    }

    mutating func validateIntentComponent(owner: ComponentID, componentID: ComponentID, portIDs: [LogicalPortID]) {
        guard let target = components[componentID] else {
            add(.missingReference, owner.rawValue, "Placement intent component \(componentID.rawValue) does not exist")
            return
        }
        let available: Set<LogicalPortID>
        switch target.device {
        case .sheet: available = project.logicalPorts(of: target)
        case .generic(let kind): available = kind.logicalPorts
        case .definition(let deviceID): available = devices[deviceID]?.logicalPortIDs ?? []
        }
        for portID in portIDs where !available.contains(portID) {
            add(.invalidLogicalPort, owner.rawValue, "Placement intent port \(portID.rawValue) is not part of \(componentID.rawValue)'s logical device")
        }
    }

    mutating func reportDuplicates(_ values: [String], owner: String, kind: String) {
        var seen: Set<String> = []
        for value in values where !seen.insert(value).inserted {
            add(.duplicateLocalID, owner, "Duplicate \(kind) ID \(value)")
        }
    }

    mutating func add(_ code: ValidationIssue.Code, _ object: String, _ message: String) {
        issues.append(ValidationIssue(code, object: object, message: message))
    }
}

private protocol IdentifiedValue { associatedtype ID: Hashable; var id: ID { get } }
extension Sheet: IdentifiedValue {}
extension ComponentInstance: IdentifiedValue {}
extension DeviceDefinition: IdentifiedValue {}
extension PartDefinition: IdentifiedValue {}
extension PackageDefinition: IdentifiedValue {}
extension FootprintDefinition: IdentifiedValue {}
extension Net: IdentifiedValue {}

private extension Array where Element: IdentifiedValue {
    func uniqueByID() -> [Element] {
        var seen: Set<Element.ID> = []
        return filter { seen.insert($0.id).inserted }
    }
}
