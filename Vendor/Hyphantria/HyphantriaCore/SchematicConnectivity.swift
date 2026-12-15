import Foundation

/// Deterministic domain commands for editing explicit schematic connectivity.
/// Geometry is deliberately separate from `Net.endpoints`: removing a wire does
/// not by itself disconnect logical ports. The editor follows a deletion with
/// `disconnectCutDrawing`, which updates the endpoints explicitly.
public extension Project {

    /// The rail name shown by a schematic supply symbol.
    func defaultSupplyName(for component: ComponentInstance) -> String? {
        switch component.device {
        case .generic(.ground): return "GND"
        case .generic(.power): return "VCC"
        default: return nil
        }
    }

}

public extension Project {

    /// `sheetID(of:)` for many endpoints, with components and devices indexed once.
    struct EndpointSheets {
        /// Each component's sheet, and for a chip drawn by unit each port's.
        private let sheets: [ComponentID: (placed: SheetID?, ports: [LogicalPortID: SheetID?])]
        public init(_ project: Project) {
            let devices = Dictionary(project.devices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var sheets: [ComponentID: (placed: SheetID?, ports: [LogicalPortID: SheetID?])] = [:]
            // By index: a component is large, and only a few of its fields are read.
            for index in project.components.indices where sheets[project.components[index].id] == nil {
                var ports: [LogicalPortID: SheetID?] = [:]
                if case .definition(let deviceID) = project.components[index].device, let device = devices[deviceID], device.units.count > 1 {
                    // A port belongs to the first unit that lists it.
                    for unit in device.units {
                        let sheet = project.components[index].placement(ofUnit: unit.id, in: device)?.sheetID
                        for port in unit.ports where ports[port.id] == nil { ports[port.id] = .some(sheet) }
                    }
                }
                sheets[project.components[index].id] = (project.components[index].schematicPlacement?.sheetID, ports)
            }
            self.sheets = sheets
        }
        public subscript(endpoint: NetEndpoint) -> SheetID? {
            guard let entry = sheets[endpoint.componentID] else { return nil }
            if let sheet = entry.ports[endpoint.portID] { return sheet }
            return entry.placed
        }
    }

}


// MARK: - Deleting drawing
