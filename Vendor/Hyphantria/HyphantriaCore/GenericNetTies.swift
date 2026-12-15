import Foundation

public extension FootprintDefinition {
    /// A net tie whose copper is all on one layer, so it can sit on any copper
    /// layer, inner ones included: Hyphantria's generic ties and imported ones alike.
    var isSingleLayerNetTie: Bool { isNetTie && pads.allSatisfy { !$0.hasCopper || $0.kind == .smd } }
}
