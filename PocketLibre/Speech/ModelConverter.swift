import Foundation
import whisper

/// Rewrites the Bangla + English model from the form it's published in
/// (1.5 GB of half-precision weights) into the compact form whisper.cpp runs
/// (0.5 GB), on the phone. Doing it here means the app downloads straight
/// from the model's authors and nobody has to host a converted copy.
///
/// The result is byte-for-byte what whisper.cpp's own convert and quantize
/// tools produce, so it's checked against a known SHA-256.
enum ModelConverter {
    private struct Manifest: Decodable {
        struct Tensor: Decodable {
            let name: String
            let dims: [Int]
            /// The output format, as a `ggml_type`: 0 is f32, 1 is f16, 6 is q5_0.
            let type: Int32
            /// Where the half-precision values start in the published file.
            let offset: UInt64
        }
        let tensors: [Tensor]
    }

    static func convert(source: URL, header: URL, manifest: URL, to destination: URL,
                        progress: (Double) -> Void) throws {
        let tensors = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifest)).tensors
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? input.close(); try? output.close() }
        try output.write(contentsOf: Data(contentsOf: header))

        for (index, tensor) in tensors.enumerated() {
            try Task.checkCancellation()
            var head = Data()
            func append(_ value: Int32) { withUnsafeBytes(of: value.littleEndian) { head.append(contentsOf: $0) } }
            append(Int32(tensor.dims.count))
            append(Int32(tensor.name.utf8.count))
            append(tensor.type)
            tensor.dims.forEach { append(Int32($0)) }
            head.append(contentsOf: tensor.name.utf8)
            try output.write(contentsOf: head)

            let perRow = tensor.dims[0]
            let rows = tensor.dims.dropFirst().reduce(1, *)
            let batch = max(1, 1_000_000 / perRow)
            try input.seek(toOffset: tensor.offset)
            var done = 0
            while done < rows {
                let count = min(batch, rows - done)
                try autoreleasing {
                    let wanted = count * perRow * 2
                    guard let half = try input.read(upToCount: wanted), half.count == wanted else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    try output.write(contentsOf: encode(half, type: tensor.type, rows: count, perRow: perRow))
                }
                done += count
            }
            progress(Double(index + 1) / Double(tensors.count))
        }
    }

    private static func encode(_ half: Data, type: Int32, rows: Int, perRow: Int) -> Data {
        let format = ggml_type(rawValue: numericCast(type))
        if format == GGML_TYPE_F16 { return half }
        let count = rows * perRow
        var full = [Float](repeating: 0, count: count)
        half.withUnsafeBytes { raw in
            ggml_fp16_to_fp32_row(raw.bindMemory(to: ggml_fp16_t.self).baseAddress, &full, Int64(count))
        }
        if format == GGML_TYPE_F32 { return full.withUnsafeBytes { Data($0) } }
        var packed = Data(count: ggml_row_size(format, Int64(perRow)) * rows)
        packed.withUnsafeMutableBytes { raw in
            _ = ggml_quantize_chunk(format, full, raw.baseAddress, 0, Int64(rows), Int64(perRow), nil)
        }
        return packed
    }

    /// Frees each batch's buffers straight away, to keep memory low on a phone.
    private static func autoreleasing<T>(_ work: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: work)
        #else
        return try work()
        #endif
    }
}
