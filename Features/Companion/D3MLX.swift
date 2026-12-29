import Foundation
import MLX

/// 仅在 D3Engine 隔离域内访问。权重在首次使用时转换，跨题只保留常量。
final class D3MLX {
    private let source: D3Archive
    private var weights: [Int: Projection] = [:]
    private var constants: [Int: MLXArray] = [:]

    private struct Projection {
        let weight, scales, biases: MLXArray
        let bits, group: Int
    }

    init(source: D3Archive) { self.source = source }

    private func floats(_ index: Int, _ shape: Int...) throws -> MLXArray {
        if let value = constants[index] { return value }
        let bytes = try source.tensor(index, bytes: 4 * shape.reduce(1, *))
        let value = MLXArray(bytes, shape, dtype: .float32)
        constants[index] = value
        return value
    }

    private func linear(_ x: MLXArray, _ index: Int, _ rows: Int, bits: Int = 8) throws -> MLXArray {
        let matrix: Projection
        if let cached = weights[index] {
            matrix = cached
        } else {
            let columns = x.dim(-1)
            let packed = try source.packed(index, count: rows * columns, bits: bits)
            let weight = MLXArray(packed, [rows, columns * bits / 32])
            let scales: MLXArray
            let group = bits == 4 ? 32 : 128
            let shape = [rows, columns / group]
            if bits == 4 {
                let raw = try source.tensor(index + 1, bytes: rows * columns / group * 2)
                scales = MLXArray(raw, shape, dtype: .float16).asType(.float32)
            } else {
                let raw = try source.rowScales(index, rows: rows)
                let perRow = MLXArray(raw, [rows, 1], dtype: .float32)
                scales = broadcast(perRow, to: shape)
            }
            let biases = scales * Float(-(1 << (bits - 1)))
            matrix = Projection(weight: weight, scales: scales, biases: biases, bits: bits, group: group)
            weights[index] = matrix
        }
        return quantizedMM(x, matrix.weight, scales: matrix.scales, biases: matrix.biases,
                           groupSize: matrix.group, bits: matrix.bits)
    }

    private func rms(_ x: MLXArray) -> MLXArray {
        x * rsqrt((x * x).mean(axis: -1, keepDims: true) + Float(1e-6))
    }

    private func silu(_ x: MLXArray) -> MLXArray { x * sigmoid(x) }

    private func attention(_ x: MLXArray, base: Int) throws -> MLXArray {
        let n = x.dim(0)
        let cosines = try floats(37, 128, 1, 256)[0..<n]
        let sines = try floats(38, 128, 1, 256)[0..<n]
        func rotate(_ z: MLXArray) -> MLXArray {
            let turned = concatenated([z[0..., 0..., 32..<64], z[0..., 0..., 0..<32], z[0..., 0..., 64...]], axis: 2)
            return z * cosines + turned * sines
        }

        let qg = try linear(x, base + 2, 4096).reshaped(n, 8, 512)
        let q = try rms(qg[0..., 0..., 0..<256]) * floats(base + 16, 256)
        let gate = sigmoid(qg[0..., 0..., 256...])
        let k = try rms(linear(x, base + 22, 512).reshaped(n, 2, 256)) * floats(base + 33, 256)
        let v = try linear(x, base + 35, 512).reshaped(n, 2, 256)
        let keys = repeated(rotate(k), count: 4, axis: 1)
        let values = repeated(v, count: 4, axis: 1)
        // D3 的六层全注意力是双向的。这里仅包含真实 token，不填充，也不加因果遮罩。
        let scores = matmul(rotate(q).transposed(1, 0, 2), keys.transposed(1, 2, 0))
        let p = softmax(scores * Float(0.0625), axis: -1)
        let mixed = matmul(p, values.transposed(1, 0, 2)).transposed(1, 0, 2)
        return try linear((mixed * gate).reshaped(n, 2048), base + 66, 1024)
    }

    // 从零状态展开 gated_delta_update。T 严格下三角，T^n 为零。
    // (I - T)^-1 = (I + T)(I + T²)(I + T⁴)…，避免每个 token 单独调度一次 GPU。
    private func delta(q: MLXArray, k: MLXArray, v: MLXArray,
                       beta: MLXArray, decay: MLXArray) -> MLXArray {
        let prefix = decay.cumsum(axis: 1)
        let distance = prefix.expandedDimensions(axis: 2) - prefix.expandedDimensions(axis: 1)
        let retention = tril(exp(minimum(distance, Float(0))))
        let keys = k.transposed(0, 2, 1)
        let rate = beta.expandedDimensions(axis: 2)
        var power = -tril(matmul(k, keys) * retention * rate, k: -1)
        var values = v * rate
        var stride = 1
        while stride < q.dim(1) {
            values = values + matmul(power, values)
            stride *= 2
            if stride < q.dim(1) { power = matmul(power, power) }
        }
        return matmul(matmul(q, keys) * retention, values)
    }

    private func recurrent(_ x: MLXArray, base: Int) throws -> MLXArray {
        let n = x.dim(0)
        let input = try linear(x, base + 2, 6144)
        let padded = concatenated([MLXArray.zeros([3, 6144], dtype: .float32), input], axis: 0)
        let kernel = try floats(base + 8, 4, 6144)
        var conv = padded[0..<n] * kernel[0]
        for j in 1..<4 { conv = conv + padded[j..<(n + j)] * kernel[j] }
        let qkv = silu(conv).reshaped(n, 3, 16, 128).transposed(1, 2, 0, 3)
        func normalized(_ z: MLXArray) -> MLXArray {
            z * rsqrt((z * z).sum(axis: -1, keepDims: true) + Float(1e-6))
        }
        let q = normalized(qkv[0]) * (1 / Float(128).squareRoot())
        let k = normalized(qkv[1])
        let beta = try sigmoid(matmul(x, floats(base + 16, 16, 1024).transposed()))
        let a = try matmul(x, floats(base + 22, 16, 1024).transposed()) + floats(base + 24, 16)
        let positive = maximum(a, Float(0)) + log1p(exp(-abs(a)))
        // 导出图中这一常量已经是 -exp(A_log)。
        let decay = try positive * floats(base + 34, 16)
        let y = delta(q: q, k: k, v: qkv[2], beta: beta.transposed(), decay: decay.transposed())
        let h = try rms(y.transposed(1, 0, 2)) * floats(base + 104, 128)
        let gate = try silu(linear(x, base + 106, 2048))
        return try linear(h.reshaped(n, 2048) * gate, base + 113, 1024)
    }

    func predict(_ ids: [Int32]) throws -> (intent: Int, expression: Int) {
        guard (2...124).contains(ids.count) else { throw D3Scene.Error.tooLong }
        return try MLX.withError {
            var x = try MLXArray(source.embeddings(ids), [ids.count, 1024])
            for i in 0..<24 {
                try Task.checkCancellation()
                // 固定摘要的 prefill 图每组有三层 DeltaNet 和一层全注意力。
                let base = 56 + 529 * (i / 4) + 144 * (i % 4)
                let full = i % 4 == 3
                let post = base + (full ? 76 : 123)
                let input = try rms(x) * floats(base, 1024)
                let mixed = try full ? attention(input, base: base) : recurrent(input, base: base)
                x = x + mixed
                let a = try rms(x) * floats(post, 1024)
                let gate = try silu(linear(a, post + 2, 3584, bits: 4))
                let up = try linear(a, post + 7, 3584, bits: 4)
                x = try x + linear(gate * up, post + 11, 1024)
                eval(x)
            }
            let last = try rms(x[ids.count - 1]) * floats(3237, 1024)
            let scores = try matmul(floats(3246, 37, 1024), rms(last)).asArray(Float.self)
            guard scores.count == 37, scores.allSatisfy(\.isFinite) else { throw D3Archive.Failure.invalid }
            func best(_ range: Range<Int>) -> Int {
                range.reduce(range.lowerBound) { scores[$1] > scores[$0] ? $1 : $0 } - range.lowerBound
            }
            return (best(0..<24), best(24..<37))
        }
    }
}
