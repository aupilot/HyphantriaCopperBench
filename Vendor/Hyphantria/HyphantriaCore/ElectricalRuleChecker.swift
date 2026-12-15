import Foundation
import CopperHash

/// Derived diagnostics, deliberately not Codable or stored in Project.
public struct ERCIssue: Hashable, Sendable, Identifiable {
    public enum Severity: String, Sendable { case error, warning }
    public enum Code: String, Codable, Sendable, CaseIterable {
        case invalidModel, duplicateReference, emptyReference, danglingPort
        case malformedNet, conflictingDrivers, outputToGround, connectedNoConnect, unknownElectricalType, detachedNetLabel
        case unlabelledNetPiece, duplicateNetName, conflictingNetLabels
        case unplacedComponentUnits, unconnectedSheetPort, disconnectedPCBCopper
    }
    public let severity: Severity
    public let code: Code
    public let message: String
    /// First object is the primary selection; additional objects provide context.
    public let objectIDs: [String]
    public let endpoint: NetEndpoint?
    /// The pins at fault, marked on the sheet when the issue is shown: the
    /// ground pins and their drivers, or the conflicting outputs.
    public var pins: [NetEndpoint] = []
    /// The instance containing a one-pin warning on a single source net.
    public var sheetInstancePath: [ComponentID]? = nil
    public var id: Self { self }
}

// MARK: - Waivers

/// An electrical check accepted as it is. A waiver with an anchor is drawn as a
/// marker on the sheet, at a pin or a net label, and moves and deletes with it;
/// one without is kept in the Checks list for issues that have no place on the
/// sheet. It holds while the circuit it was accepted against is unchanged:
/// rewiring brings the issue back, marked as out of date.
public struct ERCWaiver: Codable, Hashable, Sendable, Identifiable {
    public enum Anchor: Codable, Hashable, Sendable {
        case pin(NetEndpoint)
        case label(LabelID)
    }
    public var id: ERCWaiverID
    public var anchor: Anchor?
    /// The checks it silences at its anchor.
    public var codes: [ERCIssue.Code]
    /// Silences every check at its anchor, as Altium's No ERC does.
    public var coversAllChecks: Bool?
    /// A list waiver's issue, by its objects and message.
    public var objectIDs: [String]?
    public var message: String?
    public var reason: String?
    /// What the circuit around it was when it was accepted.
    public var fingerprint: String

}
