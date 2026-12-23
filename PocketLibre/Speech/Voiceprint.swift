import Foundation

/// Arithmetic on voiceprints. They all have length 1, so how alike two voices
/// are is just their dot product: 1 is the same, around 0 is unrelated.
enum Voiceprint {
    static func normalized(_ vector: [Float]) -> [Float] {
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard length > 0 else { return vector }
        return vector.map { $0 / length }
    }

    static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return -1 }
        var sum: Float = 0
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                for i in 0..<a.count { sum += a[i] * b[i] }
            }
        }
        return sum
    }

    /// The middle of several voiceprints, counting longer clips for more.
    static func average(_ prints: [(vector: [Float], weight: Double)]) -> [Float]? {
        guard var sum = prints.first?.vector.map({ _ in Float(0) }) else { return nil }
        for (vector, weight) in prints where vector.count == sum.count {
            for i in sum.indices { sum[i] += vector[i] * Float(weight) }
        }
        return normalized(sum)
    }
}

extension Voiceprint {
    // Stored as raw bytes, which is a tenth of the size of numbers written out.
    static func data(_ vector: [Float]) -> Data { vector.withUnsafeBytes { Data($0) } }

    static func vector(_ data: Data) -> [Float] {
        var vector = [Float](repeating: 0, count: data.count / MemoryLayout<Float>.size)
        _ = vector.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return vector
    }
}
