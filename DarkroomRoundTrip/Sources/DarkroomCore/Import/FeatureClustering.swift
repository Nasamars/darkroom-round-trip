import Foundation

/// Pure clustering of image feature vectors by distance.
///
/// Vectors are L2-normalized, so the Euclidean distance lies in 0…2. Two photos are
/// linked when their distance is ≤ `threshold`; clusters are the connected components
/// (single linkage). Photos without a vector stay alone. The result is deterministic:
/// members ascending, clusters ordered by their first member.
public enum FeatureClustering {
    /// Calibrated with Vision feature prints of the integration fixtures; see `ImportIntegrationTests`.
    public static let defaultThreshold: Float = 0.45

    public static func normalized(_ vector: [Float]) -> [Float]? {
        let norm = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm.isFinite, norm > 0 else { return nil }
        return vector.map { $0 / norm }
    }

    public static func distance(_ lhs: [Float], _ rhs: [Float]) -> Float? {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return nil }
        var sum: Float = 0
        for index in lhs.indices {
            let difference = lhs[index] - rhs[index]
            sum += difference * difference
        }
        return sum.squareRoot()
    }

    /// - Parameter vectors: one entry per photo, already normalized; `nil` = no vector.
    /// - Returns: clusters of indices into `vectors`.
    public static func cluster(_ vectors: [[Float]?], threshold: Float = defaultThreshold) -> [[Int]] {
        var parent = Array(vectors.indices)
        func root(_ index: Int) -> Int {
            var node = index
            while parent[node] != node {
                parent[node] = parent[parent[node]]
                node = parent[node]
            }
            return node
        }
        for i in vectors.indices {
            guard let a = vectors[i] else { continue }
            for j in vectors.indices where j > i {
                guard let b = vectors[j], let d = distance(a, b), d <= threshold else { continue }
                let (ri, rj) = (root(i), root(j))
                if ri != rj { parent[max(ri, rj)] = min(ri, rj) }
            }
        }
        var groups: [Int: [Int]] = [:]
        for index in vectors.indices { groups[root(index), default: []].append(index) }
        return groups.values.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }
}
