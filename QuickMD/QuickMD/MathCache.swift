import Foundation

/// A cache bounded by what it holds (v1.17, round 11).
///
/// Every entry carries a COST — an estimate of the bytes it keeps alive —
/// and once the entries cost more than `costLimit`, the least recently used
/// ones go, one at a time, until the rest fit. Never the whole cache at
/// once: the formula caches used to be emptied wholesale at a COUNT, so a
/// document with more formulas than that count emptied every cache at each
/// width of a resize (1 000 formulas over 10 widths: 144 s became 151 s,
/// nothing kept), and 500 formulas left 336 MB behind after their window
/// closed. `removeAll` is for the moments that let everything go: the last
/// document window closed, a memory-pressure event (`MathFormula.releaseCaches`).
///
/// An entry that alone costs more than the limit is not kept. Main thread
/// only, like the engine whose results it holds.
final class MathCache<Key: Hashable, Value> {
    /// The most the entries may cost together, in (estimated) bytes.
    let costLimit: Int
    /// What the entries cost together now.
    private(set) var totalCost = 0

    private final class Node {
        let key: Key
        var value: Value
        var cost: Int
        /// Toward the most recently used end; the dictionary owns the nodes.
        weak var newer: Node?
        /// Toward the least recently used end.
        weak var older: Node?

        init(key: Key, value: Value, cost: Int) {
            self.key = key
            self.value = value
            self.cost = cost
        }
    }

    private var nodes: [Key: Node] = [:]
    private weak var newest: Node?
    private weak var oldest: Node?

    init(costLimit: Int) {
        self.costLimit = costLimit
    }

    /// How many entries are kept.
    var count: Int { nodes.count }

    /// The value kept for `key`, which becomes the most recently used.
    func value(forKey key: Key) -> Value? {
        guard let node = nodes[key] else { return nil }
        moveToNewest(node)
        return node.value
    }

    /// Keeps `value` for `key` as the most recently used entry, then lets the
    /// least recently used go until the entries fit `costLimit`. A value that
    /// alone costs more is not kept (and replaces nothing).
    func insert(_ value: Value, forKey key: Key, cost: Int) {
        let cost = max(0, cost)
        guard cost <= costLimit else { return }
        if let node = nodes[key] {
            totalCost += cost - node.cost
            node.value = value
            node.cost = cost
            moveToNewest(node)
        } else {
            let node = Node(key: key, value: value, cost: cost)
            nodes[key] = node
            totalCost += cost
            link(asNewest: node)
        }
        while totalCost > costLimit, let victim = oldest {
            unlink(victim)
            nodes[victim.key] = nil
            totalCost -= victim.cost
        }
    }

    /// Lets every entry go.
    func removeAll() {
        nodes.removeAll()
        newest = nil
        oldest = nil
        totalCost = 0
    }

    #if DEBUG
    /// Tests: the keys from the least to the most recently used.
    var keysFromOldestForTesting: [Key] {
        var keys: [Key] = []
        var node = oldest
        while let current = node {
            keys.append(current.key)
            node = current.newer
        }
        return keys
    }
    #endif

    private func moveToNewest(_ node: Node) {
        guard node !== newest else { return }
        unlink(node)
        link(asNewest: node)
    }

    private func link(asNewest node: Node) {
        node.older = newest
        node.newer = nil
        newest?.newer = node
        newest = node
        if oldest == nil { oldest = node }
    }

    private func unlink(_ node: Node) {
        if let older = node.older { older.newer = node.newer } else { oldest = node.newer }
        if let newer = node.newer { newer.older = node.older } else { newest = node.older }
        node.newer = nil
        node.older = nil
    }
}
