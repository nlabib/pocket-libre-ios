import Foundation
import whisper

/// Turns a second or more of speech into a voiceprint: 192 numbers that come
/// out alike for the same person and different for different people.
///
/// The model is CAM++ from 3D-Speaker (Apache 2.0), 14 MB and part of the app.
/// It runs on the CPU with ggml, which whisper.cpp already brings along.
final class VoiceprintModel {
    static let size = 192
    /// Too little to tell voices apart.
    static let shortest = 0.6

    private let gguf: OpaquePointer
    private let weights: OpaquePointer
    private let features = SpeechFeatures()
    private let backend: OpaquePointer
    private let allocator: OpaquePointer

    init(model: URL) throws {
        var context: OpaquePointer?
        var params = gguf_init_params()
        params.no_alloc = false
        let gguf = withUnsafeMutablePointer(to: &context) { pointer -> OpaquePointer? in
            params.ctx = pointer
            return gguf_init_from_file(model.path, params)
        }
        guard let gguf, let context else { throw SpeechEngineError.modelDidNotLoad }
        guard let backend = ggml_backend_cpu_init(),
              let allocator = ggml_gallocr_new(ggml_backend_get_default_buffer_type(backend)) else {
            ggml_free(context)
            gguf_free(gguf)
            throw SpeechEngineError.modelDidNotLoad
        }
        self.gguf = gguf
        self.backend = backend
        self.allocator = allocator
        weights = context
        ggml_backend_cpu_set_n_threads(backend, Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2))))
    }

    deinit {
        ggml_gallocr_free(allocator)
        ggml_backend_free(backend)
        ggml_free(weights)
        gguf_free(gguf)
    }

    /// The voiceprint of a clip of 16 kHz speech, scaled to length 1.
    func print(of samples: [Float]) -> [Float]? {
        let (mel, frames) = features.melFrames(samples)
        guard frames >= 40 else { return nil }
        // This holds only the plan; the allocator finds room for the numbers.
        let planSize = 4_096 * ggml_tensor_overhead() + ggml_graph_overhead_custom(4_096, false)
        guard let context = ggml_init(ggml_init_params(mem_size: planSize, mem_buffer: nil, no_alloc: true)) else { return nil }
        defer { ggml_free(context) }
        let net = Net(context: context, weights: weights)

        // One picture: time across, pitch down.
        guard let input = ggml_new_tensor_4d(context, GGML_TYPE_F32, Int64(frames), Int64(SpeechFeatures.bands), 1, 1) else { return nil }
        ggml_set_input(input)
        var x = net.relu(net.conv2d("in", input))
        for layer in 1...2 {
            for block in 0...1 {
                let name = "r\(layer).\(block)"
                let stride: Int32 = block == 0 ? 2 : 1
                var y = net.relu(net.conv2d(name + ".1", x, pitchStride: stride))
                y = net.conv2d(name + ".2", y)
                x = net.relu(ggml_add(context, y, block == 0 ? net.conv2d(name + ".s", x, pitchStride: stride, padding: 0) : x))
            }
        }
        x = net.relu(net.conv2d("out", x, pitchStride: 2))

        // From here on: time across, channels down.
        x = ggml_reshape_2d(context, x, Int64(frames), 320)
        x = net.relu(net.conv1d("t", x, stride: 2, padding: 2))
        let steps = Int(x.pointee.ne.0)
        guard let surroundings = ggml_new_tensor_2d(context, GGML_TYPE_F32, Int64(steps), Int64(steps)) else { return nil }
        ggml_set_input(surroundings)
        for (block, layers) in [(1, 12), (2, 24), (3, 16)] {
            let dilation: Int32 = block == 1 ? 1 : 2
            for layer in 1...layers {
                let name = "d\(block).\(layer)"
                let y = net.relu(net.conv1d(name + ".1", net.relu(net.norm(name + ".n", x))))
                let local = net.conv1d(name + ".l", y, padding: dilation, dilation: dilation)
                var mask = net.relu(net.conv1d(name + ".c1", ggml_mul_mat(context, surroundings, y)))
                mask = ggml_sigmoid(context, net.conv1d(name + ".c2", mask))
                x = ggml_concat(context, x, ggml_mul(context, local, mask), 1)
            }
            x = net.conv1d("x\(block)", net.relu(net.norm("x\(block).n", x)))
        }
        x = net.relu(net.norm("f.n", x))

        // Average and spread of every channel over time.
        let mean = ggml_mean(context, x)!
        let spread = ggml_sqrt(context, ggml_scale(context, ggml_sum_rows(context, ggml_sqr(context, ggml_sub(context, x, mean))),
                                                   1 / Float(max(steps - 1, 1))))
        x = net.conv1d("f", ggml_concat(context, mean, spread, 1))

        ggml_set_output(x)

        let graph = ggml_new_graph_custom(context, 4_096, false)
        ggml_build_forward_expand(graph, x)
        guard ggml_gallocr_alloc_graph(allocator, graph) else { return nil }
        let pixels = ggml_get_data_f32(input)!
        for frame in 0..<frames {
            for band in 0..<SpeechFeatures.bands {
                pixels[band * frames + frame] = mel[frame * SpeechFeatures.bands + band]
            }
        }
        Self.fillSurroundings(ggml_get_data_f32(surroundings)!, steps: steps)
        guard ggml_backend_graph_compute(backend, graph) == GGML_STATUS_SUCCESS else { return nil }
        let result = Array(UnsafeBufferPointer(start: ggml_get_data_f32(x), count: Self.size))
        return Voiceprint.normalized(result)
    }

    /// Averaging over the whole clip plus over each stretch of 100 steps, as one matrix.
    private static func fillSurroundings(_ matrix: UnsafeMutablePointer<Float>, steps: Int) {
        for row in 0..<steps {
            let from = row / 100 * 100
            let to = min(from + 100, steps)
            for column in 0..<steps {
                matrix[row * steps + column] = 1 / Float(steps) + (column >= from && column < to ? 1 / Float(to - from) : 0)
            }
        }
    }
}

/// The handful of layer types CAM++ is made of.
private struct Net {
    typealias Tensor = UnsafeMutablePointer<ggml_tensor>
    let context: OpaquePointer
    let weights: OpaquePointer

    private func weight(_ name: String) -> Tensor {
        guard let tensor = ggml_get_tensor(weights, name) else { fatalError("The voice model lacks \(name)") }
        return tensor
    }

    func relu(_ x: Tensor) -> Tensor { ggml_relu(context, x) }

    func norm(_ name: String, _ x: Tensor) -> Tensor {
        ggml_add(context, ggml_mul(context, x, weight(name + ".a")), weight(name + ".b"))
    }

    func conv2d(_ name: String, _ x: Tensor, pitchStride: Int32 = 1, padding: Int32 = 1) -> Tensor {
        ggml_add(context, ggml_conv_2d(context, weight(name + ".w"), x, 1, pitchStride, padding, padding, 1, 1),
                 weight(name + ".b"))
    }

    func conv1d(_ name: String, _ x: Tensor, stride: Int32 = 1, padding: Int32 = 0, dilation: Int32 = 1) -> Tensor {
        let y = ggml_conv_1d(context, weight(name + ".w"), x, stride, padding, dilation)!
        // Layers without a bias are the dense, local and in-between ones.
        guard let bias = ggml_get_tensor(weights, name + ".b") else { return y }
        return ggml_add(context, y, bias)
    }
}

/// Kaldi-style log-mel features: 80 bands, 25 ms windows every 10 ms.
final class SpeechFeatures {
    static let bands = 80
    private static let window = 400
    private static let hop = 160
    private static let fft = 512

    private let shape: [Float]
    private let filters: [(first: Int, weights: [Float])]
    private let twiddles: [(Float, Float)]
    private let reversed: [Int]

    init() {
        shape = (0..<Self.window).map {
            Float(pow(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(Self.window - 1)), 0.85))
        }
        func mel(_ hertz: Double) -> Double { 1127 * log(1 + hertz / 700) }
        let low = mel(20), step = (mel(8_000) - mel(20)) / Double(Self.bands + 1)
        filters = (0..<Self.bands).map { band in
            let left = low + Double(band) * step, center = left + step, right = center + step
            var first: Int?
            var weights: [Float] = []
            for bin in 0..<Self.fft / 2 {
                let m = mel(Double(bin) * 16_000 / Double(Self.fft))
                guard m > left, m < right else { continue }
                if first == nil { first = bin }
                weights.append(Float(m <= center ? (m - left) / step : (right - m) / step))
            }
            return (first ?? 0, weights)
        }
        twiddles = (0..<Self.fft / 2).map {
            let angle = -2 * Double.pi * Double($0) / Double(Self.fft)
            return (Float(cos(angle)), Float(sin(angle)))
        }
        let bits = Self.fft.trailingZeroBitCount
        reversed = (0..<Self.fft).map { index in
            (0..<bits).reduce(0) { $0 | ((index >> $1) & 1) << (bits - 1 - $1) }
        }
    }

    /// Row per 10 ms, with each band's average taken out so that the
    /// microphone and room count for less.
    func melFrames(_ samples: [Float]) -> (values: [Float], frames: Int) {
        guard samples.count >= Self.window else { return ([], 0) }
        let frames = 1 + (samples.count - Self.window) / Self.hop
        var values = [Float](repeating: 0, count: frames * Self.bands)
        var real = [Float](repeating: 0, count: Self.fft)
        var imaginary = real
        var frame = [Float](repeating: 0, count: Self.window)
        samples.withUnsafeBufferPointer { audio in
            for index in 0..<frames {
                let start = index * Self.hop
                var mean: Float = 0
                for i in 0..<Self.window {
                    frame[i] = audio[start + i] * 32_768
                    mean += frame[i]
                }
                mean /= Float(Self.window)
                for i in 0..<Self.fft { real[i] = 0; imaginary[i] = 0 }
                var previous = frame[0] - mean
                for i in 0..<Self.window {
                    let value = frame[i] - mean
                    real[reversed[i]] = (value - 0.97 * previous) * shape[i]
                    previous = value
                }
                transform(&real, &imaginary)
                for (band, filter) in filters.enumerated() {
                    var energy: Float = 0
                    for (offset, weight) in filter.weights.enumerated() {
                        let bin = filter.first + offset
                        energy += weight * (real[bin] * real[bin] + imaginary[bin] * imaginary[bin])
                    }
                    values[index * Self.bands + band] = log(max(energy, 1.19e-7))
                }
            }
        }
        for band in 0..<Self.bands {
            var sum: Float = 0
            for index in 0..<frames { sum += values[index * Self.bands + band] }
            let mean = sum / Float(frames)
            for index in 0..<frames { values[index * Self.bands + band] -= mean }
        }
        return (values, frames)
    }

    /// In-place FFT of bit-reversed input.
    private func transform(_ real: inout [Float], _ imaginary: inout [Float]) {
        var half = 1
        while half < Self.fft {
            let stride = Self.fft / (2 * half)
            for start in Swift.stride(from: 0, to: Self.fft, by: 2 * half) {
                for k in 0..<half {
                    let (c, s) = twiddles[k * stride]
                    let a = start + k, b = a + half
                    let r = real[b] * c - imaginary[b] * s
                    let i = real[b] * s + imaginary[b] * c
                    real[b] = real[a] - r
                    imaginary[b] = imaginary[a] - i
                    real[a] += r
                    imaginary[a] += i
                }
            }
            half *= 2
        }
    }
}
