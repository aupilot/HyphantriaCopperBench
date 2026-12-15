import Foundation
import HyphantriaCore

public struct ProjectFileReferences: Codable, Equatable, Sendable {
    public var schematic: String
    public var pcb: String
    public var parts: String
    public var footprints: String
    public var constraints: String

    public static let standard = Self(
        schematic: "schematic.yaml", pcb: "pcb.yaml", parts: "parts.yaml",
        footprints: "footprints.yaml", constraints: "constraints.yaml"
    )

    public init(schematic: String, pcb: String, parts: String, footprints: String, constraints: String) {
        self.schematic = schematic; self.pcb = pcb; self.parts = parts
        self.footprints = footprints; self.constraints = constraints
    }

    public func validate() throws {
        for path in [schematic, pcb, parts, footprints, constraints] {
            let components = NSString(string: path).pathComponents
            guard !path.isEmpty, !NSString(string: path).isAbsolutePath,
                  !components.contains(".."), path != "project.yaml" else {
                throw ProjectCodecError.unsafeDocumentPath(path)
            }
        }
    }
}

public struct ProjectWorkspace: Equatable, Sendable {
    public static let schemaVersion = "0.1"
    public var project: Project
    public var files: ProjectFileReferences
    /// Unknown top-level fields retained per canonical file name.
    public var preservedFields: [String: [String: YAMLValue]]
    /// Document assets (`docs/<sha256>.pdf`) travel with the workspace for atomic import and undo.
    /// They are separate package files, never embedded in canonical YAML.
    public var assets: [String: Data]
    /// Referenced 3D model files, xz-compressed (`ModelArchive`), by the SHA-256 of their
    /// original bytes. Saving writes them as they are, so it never compresses again.
    public var models: [String: Data]
    /// How models built from a drawing were made (JSON), by the same SHA-256; saved beside them.
    public var modelRecipes: [String: Data]

    public init(project: Project, files: ProjectFileReferences = .standard, preservedFields: [String: [String: YAMLValue]] = [:],
                assets: [String: Data] = [:], models: [String: Data] = [:], modelRecipes: [String: Data] = [:]) {
        self.project = project; self.files = files; self.preservedFields = preservedFields; self.assets = assets
        self.models = models; self.modelRecipes = modelRecipes
    }
}

public enum ProjectCodecError: Error, Equatable, Sendable, CustomStringConvertible {
    case incorrectFormat(file: String, expected: String, actual: String)
    case unsupportedVersion(String)
    case unsafeDocumentPath(String)
    case missingDocument(String)

    public var description: String {
        switch self {
        case .incorrectFormat(let file, let expected, let actual): "\(file) has format \(actual); expected \(expected)"
        case .unsupportedVersion(let version): "Unsupported project schema version \(version)"
        case .unsafeDocumentPath(let path): "Project document path must be relative and remain inside the project: \(path)"
        case .missingDocument(let path): "Missing project document: \(path)"
        }
    }
}

public enum ProjectCodec {

    public static func decode(_ files: [String: String], validating: Bool = true) throws -> ProjectWorkspace {
        guard let metadataSource = files["project.yaml"] else { throw ProjectCodecError.missingDocument("project.yaml") }
        let metadataValue = try YAML.parse(metadataSource)
        let metadata = try YAMLCodable.decode(ProjectMetadataDocument.self, from: metadataValue)
        try validateHeader(metadata, file: "project.yaml", format: "eda-project")
        try metadata.documents.validate()

        let schematic: SchematicDocument = try decodeDocument(files, path: metadata.documents.schematic, format: "eda-schematic")
        let parts: PartsDocument = try decodeDocument(files, path: metadata.documents.parts, format: "eda-parts")
        let footprints: FootprintsDocument = try decodeDocument(files, path: metadata.documents.footprints, format: "eda-footprints")
        let pcb: PCBDocument = try decodeDocument(files, path: metadata.documents.pcb, format: "eda-pcb")
        let constraints: ConstraintsDocument = try decodeDocument(files, path: metadata.documents.constraints, format: "eda-constraints")

        var project = Project(
            id: metadata.project.id, name: metadata.project.name,
            sheets: schematic.sheets, components: schematic.components,
            devices: parts.devices, parts: parts.parts, packages: parts.packages,
            footprints: footprints.footprints, nets: schematic.nets, wires: schematic.wires,
            junctions: schematic.junctions, labels: schematic.labels, tuners: schematic.tuners ?? [],
            passiveDefaults: metadata.passiveDefaults, pcbBoard: pcb.board, pcbPlacements: pcb.placements, tracks: pcb.tracks, vias: pcb.vias, polygons: pcb.polygons,
            holes: pcb.holes, fiducials: pcb.fiducials,
            constraints: constraints.constraints, signalRequirements: schematic.signalRequirements,
            suppressedLayoutIntents: schematic.layoutIntentSuppressions
        )
        project.graphics = pcb.graphics
        project.pcbCheckWaivers = pcb.checkWaivers
        project.ercWaivers = schematic.ercWaivers
        project.localLibraryDefinitionIDs = metadata.localLibraryDefinitionIDs
        project.assemblyVariants = metadata.assemblyVariants
        project.releases = metadata.releases
        project.reconnectTuners()
        if validating { try project.validate() }

        let known: [String: Set<String>] = [
            "project.yaml": ["format", "version", "project", "documents", "passive_defaults", "local_library_definition_ids", "assembly_variants", "releases"],
            metadata.documents.schematic: ["format", "version", "sheets", "components", "nets", "wires", "junctions", "labels", "tuners", "signal_requirements", "layout_intent_suppressions", "erc_waivers"],
            metadata.documents.parts: ["format", "version", "devices", "parts", "packages"],
            metadata.documents.footprints: ["format", "version", "footprints"],
            metadata.documents.pcb: ["format", "version", "board", "placements", "tracks", "vias", "polygons", "holes", "fiducials", "graphics", "check_waivers"],
            metadata.documents.constraints: ["format", "version", "pcb", "net_classes", "net_assignments", "impedance_profiles", "auto_layout"],
        ]
        var preserved: [String: [String: YAMLValue]] = [:]
        for (path, keys) in known {
            guard let source = files[path], case .object(let object) = try YAML.parse(source) else { continue }
            preserved[path] = object.filter { !keys.contains($0.key) }
        }
        return ProjectWorkspace(project: project, files: metadata.documents, preservedFields: preserved)
    }

    private static func decodeDocument<T: Decodable & DocumentHeader>(_ files: [String: String], path: String, format: String) throws -> T {
        guard let source = files[path] else { throw ProjectCodecError.missingDocument(path) }
        let document = try YAMLCodable.decode(T.self, from: YAML.parse(source))
        try validateHeader(document, file: path, format: format)
        return document
    }

    private static func validateHeader<T: DocumentHeader>(_ document: T, file: String, format: String) throws {
        guard document.format == format else { throw ProjectCodecError.incorrectFormat(file: file, expected: format, actual: document.format) }
        guard document.version == ProjectWorkspace.schemaVersion else { throw ProjectCodecError.unsupportedVersion(document.version) }
    }

}

private protocol DocumentHeader: Codable { var format: String { get }; var version: String { get } }
private struct ProjectHeader: Codable { var id: ProjectID; var name: String }
private struct ProjectMetadataDocument: DocumentHeader { var format: String; var version: String; var project: ProjectHeader; var documents: ProjectFileReferences; var passiveDefaults: PassiveDefaults?; var localLibraryDefinitionIDs: [String]?; var assemblyVariants: [AssemblyVariant]?; var releases: [ProjectRelease]? }
private struct SchematicDocument: DocumentHeader { var format: String; var version: String; var sheets: [Sheet]; var components: [ComponentInstance]; var nets: [Net]; var wires: [Wire]; var junctions: [Junction]; var labels: [Label]; var tuners: [Tuner]?; var signalRequirements: SignalRequirements?; var layoutIntentSuppressions: [String]?; var ercWaivers: [ERCWaiver]? }
private struct PartsDocument: DocumentHeader { var format: String; var version: String; var devices: [DeviceDefinition]; var parts: [PartDefinition]; var packages: [PackageDefinition] }
private struct FootprintsDocument: DocumentHeader { var format: String; var version: String; var footprints: [FootprintDefinition] }
private struct PCBDocument: DocumentHeader { var format: String; var version: String; var board: PCBBoard?; var placements: [PCBPlacement]; var tracks: [Track]; var vias: [Via]; var polygons: [PCBPolygon]?; var holes: [PCBMountingHole]?; var fiducials: [PCBFiducial]?; var graphics: [PCBGraphic]?; var checkWaivers: [PCBCheckWaiver]? }
private struct ConstraintsDocument: DocumentHeader {
    struct PCB: Codable {
        var viaTypes: [ViaType]?
        var dfm: DFMRules?
        var solderMaskExpansion: Length?
        var designatorHeight: Length?
        var allowedTemperatureRise: Double?
    }

    var format: String
    var version: String
    var pcb: PCB?
    var impedanceProfiles: [PCBImpedanceProfile]?
    var netClasses: [NetClass]
    var netAssignments: [NetAssignment]
    var autoLayout: AutoLayoutSettings?

    var constraints: ConstraintSet {
        var result = ConstraintSet(
            viaTypes: pcb?.viaTypes ?? [],
            dfm: pcb?.dfm,
            solderMaskExpansion: pcb?.solderMaskExpansion,
            designatorHeight: pcb?.designatorHeight,
            netClasses: netClasses,
            netAssignments: netAssignments, impedanceProfiles: impedanceProfiles,
            allowedTemperatureRise: pcb?.allowedTemperatureRise
        )
        result.autoLayout = autoLayout
        return result
    }

    private enum CodingKeys: String, CodingKey { case format, version, pcb, netClasses, netAssignments, impedanceProfiles, autoLayout }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decode(String.self, forKey: .format)
        version = try container.decode(String.self, forKey: .version)
        pcb = try container.decodeIfPresent(PCB.self, forKey: .pcb)
        impedanceProfiles = try container.decodeIfPresent([PCBImpedanceProfile].self, forKey: .impedanceProfiles)
        netClasses = try container.decodeIfPresent([NetClass].self, forKey: .netClasses) ?? []
        netAssignments = try container.decodeIfPresent([NetAssignment].self, forKey: .netAssignments) ?? []
        autoLayout = try container.decodeIfPresent(AutoLayoutSettings.self, forKey: .autoLayout)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(format, forKey: .format)
        try container.encode(version, forKey: .version)
        try container.encodeIfPresent(pcb, forKey: .pcb)
        try container.encodeIfPresent(impedanceProfiles, forKey: .impedanceProfiles)
        if !netClasses.isEmpty { try container.encode(netClasses, forKey: .netClasses) }
        if !netAssignments.isEmpty { try container.encode(netAssignments, forKey: .netAssignments) }
        try container.encodeIfPresent(autoLayout, forKey: .autoLayout)
    }
}
