import Foundation

/// Lays a project out as one compact block per module, the way the Groups view gathers each module, instead of one
/// tall column per module.
///
/// Inside a block, nodes fill a grid row by row in the order of a breadth-first walk over the links within the module,
/// so a file sits next to its declarations and a caller next to its callees. Blocks are about square and are packed in
/// shelves, largest first, into an area about as wide as it is tall.
enum ModuleBlockLayout {
    struct Item: Equatable, Sendable {
        let id: String
        let module: String
    }

    /// Where the first block starts, and the space between blocks, in world points.
    static let origin = CGPoint(x: 70, y: 100)
    static let gap: CGFloat = 180

    /// - Parameters:
    ///   - items: the nodes to place, in a stable order (the order of the map).
    ///   - links: links between item ids; links that leave a module do not change its order.
    ///   - cell: the room one node takes, including the space around it.
    /// - Returns: each node's top-left point and each module's block, in world points.
    static func layout(_ items: [Item], links: [(String, String)], cell: CGSize)
        -> (positions: [String: CGPoint], blocks: [String: CGRect]) {
        // Modules in order of first appearance, with their items.
        var moduleOrder: [String] = []
        var members: [String: [Int]] = [:]
        for (offset, item) in items.enumerated() {
            if members[item.module] == nil { moduleOrder.append(item.module) }
            members[item.module, default: []].append(offset)
        }
        // Links within a module, both ways, by item offset.
        var indexByID: [String: Int] = [:]
        for (offset, item) in items.enumerated() where indexByID[item.id] == nil { indexByID[item.id] = offset }
        var neighbors: [Int: [Int]] = [:]
        for (from, to) in links {
            guard let a = indexByID[from], let b = indexByID[to], a != b, items[a].module == items[b].module else { continue }
            neighbors[a, default: []].append(b)
            neighbors[b, default: []].append(a)
        }
        for key in neighbors.keys { neighbors[key]?.sort() }

        // Each module's walk order and grid size.
        struct Block {
            let module: String
            let order: [Int]
            let columns: Int
            let size: CGSize
        }
        var blocks: [Block] = []
        for module in moduleOrder {
            let indices = members[module]!
            var visited = Set<Int>()
            var order: [Int] = []
            order.reserveCapacity(indices.count)
            for start in indices where !visited.contains(start) {
                visited.insert(start)
                var queue = [start]
                var cursor = 0
                while cursor < queue.count {
                    let current = queue[cursor]
                    cursor += 1
                    order.append(current)
                    for next in neighbors[current] ?? [] where visited.insert(next).inserted { queue.append(next) }
                }
            }
            let count = order.count
            let columns = max(1, Int((Double(count) * cell.height / cell.width).squareRoot().rounded(.up)))
            let rows = (count + columns - 1) / columns
            blocks.append(Block(module: module, order: order, columns: columns,
                                size: CGSize(width: CGFloat(columns) * cell.width, height: CGFloat(rows) * cell.height)))
        }

        // Shelves, tallest blocks first, wrapping at a width that keeps the whole map about square.
        let sorted = blocks.sorted { ($0.size.height, $1.module) > ($1.size.height, $0.module) }
        let area = blocks.reduce(0) { $0 + ($1.size.width + gap) * ($1.size.height + gap) }
        let widest = blocks.map(\.size.width).max() ?? 0
        let rowWidth = max(widest, area.squareRoot() * 1.15)
        var positions: [String: CGPoint] = [:]
        positions.reserveCapacity(items.count)
        var frames: [String: CGRect] = [:]
        var x = origin.x, y = origin.y, shelfHeight: CGFloat = 0
        for block in sorted {
            if x > origin.x && x - origin.x + block.size.width > rowWidth {
                x = origin.x
                y += shelfHeight + gap
                shelfHeight = 0
            }
            frames[block.module] = CGRect(origin: CGPoint(x: x, y: y), size: block.size)
            for (slot, item) in block.order.enumerated() {
                let column = slot % block.columns, row = slot / block.columns
                positions[items[item].id] = CGPoint(x: x + CGFloat(column) * cell.width, y: y + CGFloat(row) * cell.height)
            }
            x += block.size.width + gap
            shelfHeight = max(shelfHeight, block.size.height)
        }
        return (positions, frames)
    }
}
