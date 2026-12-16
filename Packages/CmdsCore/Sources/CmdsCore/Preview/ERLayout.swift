import Foundation

// MARK: - Layout

/// Layered layout (maps-detail.md section 5): longest-path layers from parent to child, a dummy point per layer a long
/// edge crosses, barycentre passes, orthogonal lines in the gaps between layers with their labels there.
struct ERLayout {
    struct Box { var x: Double; var y: Double; var w: Double; var h: Double }
    /// A relationship's line: points from the `from` entity's box to the `to` entity's box (a self relation: a loop).
    /// `label`: the centre of its label, `labelWidth` its width (18 px tall).
    struct Line {
        var relationship: Int
        var points: [(x: Double, y: Double)]
        var label: (x: Double, y: Double)
        var labelWidth: Double
    }

    var boxes: [Box]
    var lines: [Line]
    var width: Double
    var height: Double

    static let layerGap = 80.0
    static let slotGap = 40.0
    static let dummyWidth = 16.0
    static let trackStep = 20.0
    /// Room between line ends on one side of a box, so crow's feet do not overlap.
    static let portSpacing = 20.0
    /// How far a self relation's loop reaches out of its box.
    static let loopReach = 44.0
    /// Self loops on one box are stacked this far apart; each loop's two ends are `loopSpan` apart.
    static let loopStep = 36.0
    static let loopSpan = 20.0
    static let labelHeight = 18.0
    static let margin = 12.0

    /// `sizes`: each entity's box (w, h) at least; `labelWidths`: each relationship's label width.
    init(_ diagram: ERDiagram, sizes: [(w: Double, h: Double)], labelWidths: [Int: Double] = [:]) {
        let n = diagram.entities.count
        let lr = diagram.leftToRight
        // Boxes long enough along a side for every line end there to keep its crow's foot apart, and for their self
        // loops; room after a box for its loops and their labels.
        var degree = [Int](repeating: 0, count: n)
        var loops = [[Int]](repeating: [], count: n)
        var widestLabel = 0.0
        for (r, rel) in diagram.relationships.enumerated() {
            if rel.from == rel.to {
                loops[rel.from].append(r)
            } else {
                degree[rel.from] += 1
                degree[rel.to] += 1
                widestLabel = max(widestLabel, labelWidths[r] ?? 0)
            }
        }
        var sizes = sizes
        var loopRoom = [Double](repeating: 0, count: n)
        for v in 0..<n {
            let least = Self.portSpacing * Double(degree[v] + 1)
            if lr { sizes[v].h = max(sizes[v].h, least) } else { sizes[v].w = max(sizes[v].w, least) }
            guard !loops[v].isEmpty else { continue }
            let stacked = Double(loops[v].count) * Self.loopStep + 8
            let labels = loops[v].map { labelWidths[$0] ?? 0 }.max() ?? 0
            if lr {
                // Loops below the box side by side; their labels below them, one row each, from the box's left edge.
                sizes[v].w = max(sizes[v].w, stacked, labels)
                loopRoom[v] = Self.loopReach + 6 + Double(loops[v].count) * (Self.labelHeight + 2)
            } else {
                // Loops right of the box one above the other; each label right of its loop.
                sizes[v].h = max(sizes[v].h, stacked)
                loopRoom[v] = Self.loopReach + 4 + labels + 6
            }
        }
        // Along: the axis within a layer (a self loop's room after the box); across: the layer axis.
        let along = (0..<n).map { (lr ? sizes[$0].h : sizes[$0].w) + loopRoom[$0] }
        let across = sizes.map { lr ? $0.w : $0.h }

        // Directed edges parent → child (self relations left out).
        var edges: [(parent: Int, child: Int, relationship: Int)] = []
        for (r, rel) in diagram.relationships.enumerated() where rel.from != rel.to {
            let fromParent = rel.fromEnd.isOne || !rel.toEnd.isOne
            edges.append(fromParent ? (rel.from, rel.to, r) : (rel.to, rel.from, r))
        }
        // Cycles: an edge that closes one (a back edge of a depth-first walk in entity order) is reversed for layout.
        var outgoing = [[Int]](repeating: [], count: n)
        for (e, edge) in edges.enumerated() { outgoing[edge.parent].append(e) }
        var state = [UInt8](repeating: 0, count: n)  // 0 new, 1 on the path, 2 done
        for root in 0..<n where state[root] == 0 {
            var stack: [(node: Int, next: Int)] = [(root, 0)]
            state[root] = 1
            while let top = stack.last {
                if top.next < outgoing[top.node].count {
                    stack[stack.count - 1].next += 1
                    let e = outgoing[top.node][top.next]
                    let child = edges[e].child
                    if state[child] == 1 {
                        edges[e] = (edges[e].child, edges[e].parent, edges[e].relationship)
                    } else if state[child] == 0 {
                        state[child] = 1
                        stack.append((child, 0))
                    }
                } else {
                    state[top.node] = 2
                    stack.removeLast()
                }
            }
        }
        // Longest-path layers (Kahn's order over the acyclic edges).
        var indegree = [Int](repeating: 0, count: n)
        var children = [[Int]](repeating: [], count: n)
        for edge in edges {
            indegree[edge.child] += 1
            children[edge.parent].append(edge.child)
        }
        var layer = [Int](repeating: 0, count: n)
        var queue = (0..<n).filter { indegree[$0] == 0 }
        var head = 0
        while head < queue.count {
            let v = queue[head]
            head += 1
            for c in children[v] {
                layer[c] = max(layer[c], layer[v] + 1)
                indegree[c] -= 1
                if indegree[c] == 0 { queue.append(c) }
            }
        }
        let connected = Set(edges.flatMap { [$0.parent, $0.child] })
        let lastLayer = connected.isEmpty ? 0 : (connected.map { layer[$0] }.max() ?? 0) + 1
        for v in 0..<n where !connected.contains(v) { layer[v] = lastLayer }
        let layerCount = (layer.max() ?? 0) + 1

        // Nodes: entities, then one dummy per layer crossed. Chains: each edge's nodes from parent to child.
        var nodeLayer = layer
        var nodeAlong = along
        var chains: [[Int]] = []
        for edge in edges {
            var chain = [edge.parent]
            for l in (layer[edge.parent] + 1)..<max(layer[edge.parent] + 1, layer[edge.child]) {
                nodeLayer.append(l)
                nodeAlong.append(Self.dummyWidth)
                chain.append(nodeLayer.count - 1)
            }
            chain.append(edge.child)
            chains.append(chain)
        }
        let nodeCount = nodeLayer.count
        var up = [[Int]](repeating: [], count: nodeCount)
        var down = [[Int]](repeating: [], count: nodeCount)
        for chain in chains {
            for (a, b) in zip(chain, chain.dropFirst()) {
                down[a].append(b)
                up[b].append(a)
            }
        }
        // Order within layers: first seen, then barycentre down and up.
        var layers = [[Int]](repeating: [], count: layerCount)
        for v in 0..<nodeCount { layers[nodeLayer[v]].append(v) }
        var position = [Double](repeating: 0, count: nodeCount)
        func renumber() { for row in layers { for (i, v) in row.enumerated() { position[v] = Double(i) } } }
        renumber()
        func sweep(_ order: [Int], _ neighbours: [[Int]]) {
            for l in order {
                let keyed = layers[l].enumerated().map { (i, v) -> (Double, Int, Int) in
                    let ns = neighbours[v]
                    let key = ns.isEmpty ? position[v] : ns.reduce(0) { $0 + position[$1] } / Double(ns.count)
                    return (key, i, v)
                }
                layers[l] = keyed.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }.map(\.2)
                for (i, v) in layers[l].enumerated() { position[v] = Double(i) }
            }
        }
        // By parents, by children, and by parents again last, so each layer ends ordered like the layer above it (a
        // long line from a parent stays on its parent's side rather than crossing its neighbours' lines).
        if layerCount > 1 {
            sweep(Array(1..<layerCount), up)
            sweep(Array((0..<(layerCount - 1)).reversed()), down)
            sweep(Array(1..<layerCount), up)
        }

        // Along coordinates: slots left to right, each layer centred on the widest.
        let rowLength = layers.map { row in row.reduce(0) { $0 + nodeAlong[$1] } + Double(max(0, row.count - 1)) * Self.slotGap }
        let widest = rowLength.max() ?? 0
        var start = [Double](repeating: 0, count: nodeCount)
        for (l, row) in layers.enumerated() {
            var a = (widest - rowLength[l]) / 2
            for v in row {
                start[v] = a
                a += nodeAlong[v] + Self.slotGap
            }
        }

        // Ports: ends on one side of a box spread along it, ordered by where the line goes.
        // Segments: per gap (after layer l), each chain step gets its own track.
        struct Step { var chain: Int; var upper: Int; var lower: Int }
        var steps = [[Step]](repeating: [], count: max(0, layerCount - 1))
        for (c, chain) in chains.enumerated() {
            for (a, b) in zip(chain, chain.dropFirst()) { steps[nodeLayer[a]].append(Step(chain: c, upper: a, lower: b)) }
        }
        // The middle of what a node shows (an entity's box, without its loop's room).
        func centre(_ v: Int) -> Double { v < n ? start[v] + (nodeAlong[v] - loopRoom[v]) / 2 : start[v] + nodeAlong[v] / 2 }
        func side(_ v: Int) -> Double { v < n ? nodeAlong[v] - loopRoom[v] : nodeAlong[v] }
        var lowerPort: [Int: [Int: Double]] = [:]  // node → (chain → along) on its far side (towards later layers)
        var upperPort: [Int: [Int: Double]] = [:]
        for v in 0..<n {
            let below = chains.indices.filter { chains[$0].first == v }.sorted { centre(chains[$0][1]) < centre(chains[$1][1]) }
            for (k, c) in below.enumerated() { lowerPort[v, default: [:]][c] = start[v] + side(v) * Double(k + 1) / Double(below.count + 1) }
            let above = chains.indices.filter { chains[$0].last == v }
                .sorted { centre(chains[$0][chains[$0].count - 2]) < centre(chains[$1][chains[$1].count - 2]) }
            for (k, c) in above.enumerated() { upperPort[v, default: [:]][c] = start[v] + side(v) * Double(k + 1) / Double(above.count + 1) }
        }
        func portAlong(_ v: Int, chain: Int, lower: Bool) -> Double {
            v >= n ? centre(v) : ((lower ? lowerPort : upperPort)[v]?[chain] ?? centre(v))
        }

        // Across coordinates: layers as thick as their thickest box; gaps as wide as their tracks need.
        var thickness = [Double](repeating: Self.dummyWidth, count: layerCount)
        for v in 0..<n { thickness[layer[v]] = max(thickness[layer[v]], across[v]) }
        // Tracks keep `edge` from either layer: 30 px for the crow's feet, and with `direction LR` (labels across a
        // track) half the widest label too, so no label reaches a box.
        let trackMargin = lr ? max(30, widestLabel / 2 + 6) : 30
        let gap = steps.map { max(Self.layerGap, 2 * trackMargin + Double(max(0, $0.count - 1)) * Self.trackStep) }
        var layerStart = [Double](repeating: 0, count: layerCount)
        for l in 1..<max(1, layerCount) { layerStart[l] = layerStart[l - 1] + thickness[l - 1] + gap[l - 1] }

        let m = Self.margin
        func point(_ a: Double, _ b: Double) -> (x: Double, y: Double) { lr ? (b + m, a + m) : (a + m, b + m) }

        boxes = (0..<n).map { v in
            let p = point(start[v], layerStart[layer[v]])
            return Box(x: p.x, y: p.y, w: sizes[v].w, h: sizes[v].h)
        }
        var builtLines: [Int: Line] = [:]
        // Tracks within each gap, sorted by along position so neighbouring lines cross less.
        var track: [String: Double] = [:]
        for (l, list) in steps.enumerated() {
            let sorted = list.sorted { centre($0.upper) + centre($0.lower) < centre($1.upper) + centre($1.lower) }
            let top = layerStart[l] + thickness[l]
            let span = gap[l] - 2 * trackMargin
            for (k, step) in sorted.enumerated() {
                let offset = sorted.count == 1 ? gap[l] / 2 : trackMargin + span * Double(k) / Double(sorted.count - 1)
                track["\(step.chain)-\(step.upper)"] = top + offset
            }
        }
        for (c, chain) in chains.enumerated() {
            let edge = edges[c]
            var pts: [(Double, Double)] = []  // (along, across)
            var tracks: [(from: Double, to: Double, at: Double)] = []
            for (i, (a, b)) in zip(chain, chain.dropFirst()).enumerated() {
                let fromAlong = i == 0 ? portAlong(a, chain: c, lower: true) : centre(a)
                let toAlong = b == chain.last! ? portAlong(b, chain: c, lower: false) : centre(b)
                let fromAcross = a < n ? layerStart[nodeLayer[a]] + across[a] : layerStart[nodeLayer[a]]
                let y = track["\(c)-\(a)"] ?? fromAcross
                if i == 0 { pts.append((fromAlong, fromAcross)) } else { pts.append((fromAlong, layerStart[nodeLayer[a]] + thickness[nodeLayer[a]])) }
                pts.append((fromAlong, y))
                pts.append((toAlong, y))
                tracks.append((fromAlong, toAlong, y))
                if b == chain.last! { pts.append((toAlong, layerStart[nodeLayer[b]])) }
            }
            // Points run from the relationship's `from` entity.
            let rel = diagram.relationships[edge.relationship]
            if rel.from != edge.parent { pts.reverse() }
            let mapped = pts.map { point($0.0, $0.1) }
            // The label on the line's longest piece in a gap, where no box is.
            let piece = tracks.max { abs($0.to - $0.from) < abs($1.to - $1.from) } ?? (0, 0, 0)
            builtLines[edge.relationship] = Line(relationship: edge.relationship, points: mapped,
                                                 label: point((piece.from + piece.to) / 2, piece.at),
                                                 labelWidth: labelWidths[edge.relationship] ?? 0)
        }
        // Self loops: each its own place on the box's far side, its label beside it (TB) or in its own row below (LR).
        for v in 0..<n where !loops[v].isEmpty {
            let box = boxes[v]
            let reach = Self.loopReach
            let stacked = Double(loops[v].count) * Self.loopStep - 8
            for (k, r) in loops[v].enumerated() {
                let w = labelWidths[r] ?? 0
                let points: [(x: Double, y: Double)]
                let label: (x: Double, y: Double)
                if lr {
                    let x1 = box.x + (box.w - stacked) / 2 + Double(k) * Self.loopStep, x2 = x1 + Self.loopSpan, y = box.y + box.h
                    points = [(x1, y), (x1, y + reach), (x2, y + reach), (x2, y)]
                    label = (box.x + w / 2, y + reach + 6 + Double(k) * (Self.labelHeight + 2) + Self.labelHeight / 2)
                } else {
                    let y1 = box.y + (box.h - stacked) / 2 + Double(k) * Self.loopStep, y2 = y1 + Self.loopSpan, x = box.x + box.w
                    points = [(x, y1), (x + reach, y1), (x + reach, y2), (x, y2)]
                    label = (x + reach + 4 + w / 2, (y1 + y2) / 2)
                }
                builtLines[r] = Line(relationship: r, points: points, label: label, labelWidth: w)
            }
        }
        lines = diagram.relationships.indices.compactMap { builtLines[$0] }
        let alongEnd = widest + 2 * m
        let acrossEnd = (layerStart.last ?? 0) + (thickness.last ?? 0) + 2 * m
        width = lr ? acrossEnd : alongEnd
        height = lr ? alongEnd : acrossEnd
    }
}

// MARK: - Arranged by hand (#878)

/// Where the person dragged an entity's box (its top-left corner, in the drawing's coordinates). Kept by the app per
/// file and diagram, by entity name; the Mermaid text is not changed.
public struct ERPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }

    /// Coordinates a stored point may have (a corrupt or hostile file must not make a drawing huge).
    public static let range = 0.0...20_000.0
    public var isValid: Bool { x.isFinite && y.isFinite && Self.range.contains(x) && Self.range.contains(y) }
}

extension ERLayout {
    /// The layout with the boxes in `fixed` (entity index → top-left) moved there and every line drawn again between
    /// the boxes as they now stand: out of the facing sides, with one bend halfway (a self loop moves with its box).
    mutating func arrange(_ fixed: [Int: ERPoint], diagram: ERDiagram) {
        guard !fixed.isEmpty else { return }
        let m = Self.margin
        var moved = boxes
        for (v, p) in fixed where moved.indices.contains(v) && p.isValid {
            moved[v].x = max(m, p.x)
            moved[v].y = max(m, p.y)
        }
        // Self loops and their labels follow their box.
        lines = lines.map { line in
            let rel = diagram.relationships[line.relationship]
            guard rel.from == rel.to else { return line }
            let dx = moved[rel.from].x - boxes[rel.from].x, dy = moved[rel.from].y - boxes[rel.from].y
            var copy = line
            copy.points = line.points.map { ($0.x + dx, $0.y + dy) }
            copy.label = (line.label.x + dx, line.label.y + dy)
            return copy
        }
        boxes = moved

        enum Side { case top, bottom, left, right }
        // Which sides a line leaves and enters by: vertical when the boxes are apart vertically more than across.
        func sides(_ a: Box, _ b: Box) -> (Side, Side) {
            let gapDown = b.y - (a.y + a.h), gapUp = a.y - (b.y + b.h)
            let gapRight = b.x - (a.x + a.w), gapLeft = a.x - (b.x + b.w)
            let vertical = max(gapDown, gapUp), horizontal = max(gapRight, gapLeft)
            if vertical >= 24 && vertical >= horizontal || horizontal < 24 && vertical > horizontal {
                return gapDown >= gapUp ? (.bottom, .top) : (.top, .bottom)
            }
            return gapRight >= gapLeft ? (.right, .left) : (.left, .right)
        }
        func centre(_ b: Box) -> (x: Double, y: Double) { (b.x + b.w / 2, b.y + b.h / 2) }
        // Ends per box side, ordered by where the other box is, spread along the side.
        struct End { var line: Int; var start: Bool; var toward: Double }
        var ends: [String: [End]] = [:]
        var chosen: [Int: (Side, Side)] = [:]
        for (i, line) in lines.enumerated() {
            let rel = diagram.relationships[line.relationship]
            guard rel.from != rel.to else { continue }
            let a = boxes[rel.from], b = boxes[rel.to]
            let s = sides(a, b)
            chosen[i] = s
            let horizontalSide = { (side: Side) in side == .top || side == .bottom }
            ends["\(rel.from)-\(s.0)", default: []].append(End(line: i, start: true, toward: horizontalSide(s.0) ? centre(b).x : centre(b).y))
            ends["\(rel.to)-\(s.1)", default: []].append(End(line: i, start: false, toward: horizontalSide(s.1) ? centre(a).x : centre(a).y))
        }
        var port: [String: (x: Double, y: Double)] = [:]  // "line-start|end" → point
        for (key, list) in ends {
            let parts = key.split(separator: "-")
            guard let v = Int(parts[0]) else { continue }
            let box = boxes[v]
            let sorted = list.sorted { $0.toward < $1.toward }
            for (k, end) in sorted.enumerated() {
                let t = Double(k + 1) / Double(sorted.count + 1)
                let p: (x: Double, y: Double)
                switch parts[1] {
                case "top": p = (box.x + box.w * t, box.y)
                case "bottom": p = (box.x + box.w * t, box.y + box.h)
                case "left": p = (box.x, box.y + box.h * t)
                default: p = (box.x + box.w, box.y + box.h * t)
                }
                port["\(end.line)-\(end.start)"] = p
            }
        }
        for (i, s) in chosen {
            guard let p = port["\(i)-true"], let q = port["\(i)-false"] else { continue }
            let vertical = s.0 == .top || s.0 == .bottom
            let points: [(x: Double, y: Double)]
            let label: (x: Double, y: Double)
            if vertical {
                let mid = (p.y + q.y) / 2
                points = [p, (p.x, mid), (q.x, mid), q]
                label = ((p.x + q.x) / 2, mid)
            } else {
                let mid = (p.x + q.x) / 2
                points = [p, (mid, p.y), (mid, q.y), q]
                label = (mid, (p.y + q.y) / 2)
            }
            lines[i].points = points
            lines[i].label = label
        }
        // The drawing grows to hold everything (boxes never go above or left of the margin).
        var right = 0.0, bottom = 0.0
        for b in boxes { right = max(right, b.x + b.w); bottom = max(bottom, b.y + b.h) }
        for line in lines {
            for p in line.points { right = max(right, p.x); bottom = max(bottom, p.y) }
            right = max(right, line.label.x + line.labelWidth / 2)
            bottom = max(bottom, line.label.y + Self.labelHeight / 2)
        }
        // Labels stay inside the drawing.
        for i in lines.indices {
            lines[i].label.x = max(lines[i].label.x, lines[i].labelWidth / 2 + 2)
            lines[i].label.y = max(lines[i].label.y, Self.labelHeight / 2 + 2)
        }
        width = right + m
        height = bottom + m
    }
}
