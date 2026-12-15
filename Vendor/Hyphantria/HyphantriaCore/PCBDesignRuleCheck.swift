import Foundation
import CopperHash

/// A waiver applies only while the referenced geometry and checking rules are unchanged.
public struct PCBCheckWaiver: Codable, Hashable, Sendable, Identifiable {
    public enum Reference: Codable, Hashable, Sendable {
        case component(ComponentID), pad(ComponentID, FootprintPadID), track(TrackID), segment(TrackID, Int)
        case via(ViaID), polygon(PolygonID), hole(MountingHoleID), fiducial(FiducialID), graphic(PCBGraphicID)
        case net(NetID), profile(ImpedanceProfileID)
    }
    public let id: String
    public let summary: String
    public var reason: String?
    public let references: [Reference]
    public let fingerprint: String
    private let signal: Bool
    /// A courtyard overlap waiver depends only on where its two parts sit and on
    /// their courtyards: rerouting, pours and unrelated rule edits keep it.
    private let courtyard: Bool?
    /// A reference-gap waiver also depends on the pours on its reference layers.
    private let referencePlanes: Bool?

}

