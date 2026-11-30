import Foundation

/// Hierarchical view of a flat 7zz listing. Folders missing from the listing
/// (common in zip and tar) are synthesized from their children's paths.
public final class ArchiveTree: @unchecked Sendable {
    public struct Node: Identifiable, Hashable, Sendable {
        /// Normalized path ("src/sub/file.txt"); "" is the root.
        public var id: String
        public var name: String
        public var isDirectory: Bool
        public var isSymlink: Bool
        public var size: UInt64
        public var packedSize: UInt64
        public var modified: Date?
        public var isEncrypted: Bool
        /// The path exactly as 7zz lists it (needed to select it for extraction).
        public var archivePath: String
        public var hasEntry: Bool
    }

    public private(set) var nodes: [String: Node] = [:]
    private var childIDs: [String: [String]] = [:]

    public init(entries: [ArchiveEntry]) {
        nodes[""] = Node(id: "", name: "", isDirectory: true, isSymlink: false, size: 0, packedSize: 0, modified: nil, isEncrypted: false, archivePath: "", hasEntry: false)
        for e in entries {
            let comps = PathSafety.components(of: e.path)
            guard !comps.isEmpty else { continue }
            // ensure parents
            var parent = ""
            for (i, c) in comps.enumerated() {
                let id = comps[0...i].joined(separator: "/")
                let isLast = i == comps.count - 1
                if nodes[id] == nil {
                    nodes[id] = Node(id: id, name: c, isDirectory: !isLast || e.isDirectory, isSymlink: false, size: 0, packedSize: 0,
                                     modified: nil, isEncrypted: false, archivePath: id, hasEntry: false)
                    childIDs[parent, default: []].append(id)
                }
                if isLast {
                    var n = nodes[id]!
                    n.isDirectory = e.isDirectory || (n.isDirectory && childIDs[id] != nil)
                    n.isSymlink = e.isSymlink
                    if !n.isDirectory { n.size = e.size ?? 0; n.packedSize = e.packedSize ?? 0 }
                    n.modified = e.modified
                    n.isEncrypted = e.isEncrypted
                    n.archivePath = e.path
                    n.hasEntry = true
                    nodes[id] = n
                }
                parent = id
            }
        }
        // Folder totals (post-order).
        func total(_ id: String) -> (UInt64, UInt64) {
            guard var n = nodes[id] else { return (0, 0) }
            guard n.isDirectory else { return (n.size, n.packedSize) }
            var s: UInt64 = 0, p: UInt64 = 0
            for c in childIDs[id] ?? [] { let t = total(c); s += t.0; p += t.1 }
            n.size = s; n.packedSize = p
            if n.modified == nil { n.modified = (childIDs[id] ?? []).compactMap { nodes[$0]?.modified }.max() }
            nodes[id] = n
            return (s, p)
        }
        _ = total("")
    }

    public var root: Node { nodes[""]! }

    public func node(_ id: String) -> Node? { nodes[id] }

    /// Folders first, then name (Finder-like, case-insensitive).
    public func children(of id: String) -> [Node] {
        (childIDs[id] ?? []).compactMap { nodes[$0] }.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Every node below `id` (not including it).
    public func descendants(of id: String) -> [Node] {
        var out: [Node] = []
        var stack = childIDs[id] ?? []
        while let c = stack.popLast() {
            if let n = nodes[c] { out.append(n) }
            stack.append(contentsOf: childIDs[c] ?? [])
        }
        return out
    }

    /// Case-insensitive name search across the whole archive.
    public func search(_ query: String) -> [Node] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return nodes.values.filter { !$0.id.isEmpty && $0.name.localizedCaseInsensitiveContains(q) }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    /// Path components for the breadcrumb.
    public static func breadcrumb(_ id: String) -> [String] { id.isEmpty ? [] : id.components(separatedBy: "/") }
}
