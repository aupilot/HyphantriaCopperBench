// Physical copper connectivity: which pads of each net are joined by copper of that net.
// Unrouted connections follow the usual ratsnest definition: a net whose pads fall into
// k separate copper groups needs k − 1 more connections.

public struct NetConnectivity: Sendable {
    public var net: String
    /// Pad names in each copper group, sorted; groups sorted by their first pad.
    public var groups: [[String]]
    public var pads: Int { groups.reduce(0) { $0 + $1.count } }
    public var unrouted: Int { max(0, groups.count - 1) }
}

public struct ConnectivityResult: Sendable {
    /// Nets with at least one pad, sorted by name.
    public var nets: [NetConnectivity]
    public var unroutedConnections: Int { nets.reduce(0) { $0 + $1.unrouted } }
    public var unroutedNets: Int { nets.filter { $0.unrouted > 0 }.count }
}

public enum Connectivity {
    /// Gap allowed between copper that counts as touching: source coordinates round to 1 nm.
    public static let defaultTolerance: Int64 = 2

    public static func analyze(_ board: Board, tolerance: Int64 = defaultTolerance) -> ConnectivityResult {
        var graph = Graph(tolerance: tolerance)
        var padsByNet: [String: [(name: String, node: Int)]] = [:]

        // A pad is one terminal: its lands on several layers belong to one pin.
        for pad in board.pads {
            guard let net = pad.net else { continue }
            let node = graph.newNode()
            padsByNet[net, default: []].append((pad.name, node))
            for shape in pad.shapes {
                for layer in shape.layers { graph.add(node, net: net, layer: layer, .shape(shape.shape)) }
            }
        }
        for segment in board.tracks {
            guard let net = segment.net else { continue }
            graph.add(graph.newNode(), net: net, layer: segment.layer, .shape(segment.shape))
        }
        for via in board.vias {
            guard let net = via.net else { continue }
            let node = graph.newNode()
            for layer in via.layers { graph.add(node, net: net, layer: layer, .shape(via.shape)) }
        }
        for zone in board.zones {
            guard let net = zone.net else { continue }
            for island in zone.fill { graph.add(graph.newNode(), net: net, layer: zone.layer, .region(island)) }
        }
        for feature in board.otherCopper {
            guard let net = feature.net else { continue }
            if feature.joinsLayers {
                let node = graph.newNode()
                for layer in feature.layers { graph.add(node, net: net, layer: layer, .shape(feature.shape)) }
            } else {
                for layer in feature.layers { graph.add(graph.newNode(), net: net, layer: layer, .shape(feature.shape)) }
            }
        }

        graph.connect()

        var nets: [NetConnectivity] = []
        for (net, pads) in padsByNet {
            var groups: [Int: [String]] = [:]
            for pad in pads { groups[graph.root(pad.node), default: []].append(pad.name) }
            let sorted = groups.values.map { $0.sorted(by: NaturalOrder.less) }.sorted { NaturalOrder.less($0[0], $1[0]) }
            nets.append(.init(net: net, groups: sorted))
        }
        nets.sort { NaturalOrder.less($0.net, $1.net) }
        return .init(nets: nets)
    }
}

private enum Geom {
    case shape(Shape)
    case region(Region)
}

private struct Piece {
    let node: Int
    let geom: Geom
    let box: Box
}

private struct LayerKey: Hashable {
    let net: String
    let layer: String
}

private struct Graph {
    let tolerance: Int64
    var parent: [Int] = []
    var pieces: [LayerKey: [Piece]] = [:]

    init(tolerance: Int64) { self.tolerance = tolerance }

    mutating func newNode() -> Int {
        parent.append(parent.count)
        return parent.count - 1
    }

    mutating func add(_ node: Int, net: String, layer: String, _ geom: Geom) {
        let box: Box?
        switch geom {
        case .shape(let shape): box = shape.box
        case .region(let region): box = region.box
        }
        guard let box else { return }
        pieces[LayerKey(net: net, layer: layer), default: []].append(Piece(node: node, geom: geom, box: box))
    }

    mutating func root(_ node: Int) -> Int {
        var r = node
        while parent[r] != r { r = parent[r] }
        var n = node
        while parent[n] != r { let next = parent[n]; parent[n] = r; n = next }
        return r
    }

    mutating func union(_ a: Int, _ b: Int) {
        let ra = root(a), rb = root(b)
        if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
    }

    /// Sweep each net's pieces on each layer along x and join the ones whose copper touches.
    mutating func connect() {
        for key in pieces.keys.sorted(by: { ($0.net, $0.layer) < ($1.net, $1.layer) }) {
            let list = pieces[key]!.sorted { ($0.box.minX, $0.node) < ($1.box.minX, $1.node) }
            var active: [Piece] = []
            for piece in list {
                let reach = piece.box.grown(by: tolerance)
                active.removeAll { $0.box.maxX < reach.minX }
                for other in active where other.box.intersects(reach) && root(other.node) != root(piece.node) {
                    if touches(piece.geom, other.geom) { union(piece.node, other.node) }
                }
                active.append(piece)
            }
        }
    }

    func touches(_ a: Geom, _ b: Geom) -> Bool {
        switch (a, b) {
        case (.shape(let x), .shape(let y)): Geometry.touches(x, y, tolerance: tolerance)
        case (.shape(let x), .region(let y)), (.region(let y), .shape(let x)): Geometry.touches(x, y, tolerance: tolerance)
        case (.region(let x), .region(let y)): Geometry.touches(x, y, tolerance: tolerance)
        }
    }
}
