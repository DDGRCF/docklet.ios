import Foundation

/// 仅解释经整包 SHA-256 校验的第 3269 步产物。LiteRT-LM 中的计算图不在设备上执行。
struct D3Archive {
    static let length = 687_128_601
    static let digest = "fe57f2e3e3bef895b93c4d0d6b202a074ac70cc648285a1ecad31eea2ab1d270"
    static let source = URL(string: "https://huggingface.co/DDGRCF/Docklet-D3-Lite-Social-LiteRT-LM/resolve/f5d030977a912d24c2a72aeb360de5d3bb61cb04/d3.litertlm")!

    enum Failure: Error { case invalid, unavailable }
    private let data: Data
    private let tensors: Int
    private let buffers: Int

    // TFLite Model → 首个 subgraph (prefill_128) → tensor、buffer 与量化参数。
    // FlatBuffers 的表字段通过带符号的 vtable 偏移定位，向量的首个字是元素个数。
    init(verified data: Data) throws {
        guard data.count == Self.length, data.starts(with: "LITERTLM".utf8),
              data[16388..<16392].elementsEqual("TFL3".utf8) else { throw Failure.invalid }
        let model = try data.target(16384)
        let graphs = try data.vector(model, 2)
        let graph = try data.element(graphs, 0)
        tensors = try data.vector(graph, 0)
        buffers = try data.vector(model, 4)
        guard try data.word(tensors) == 3258 else { throw Failure.invalid }
        self.data = data
    }

    func tokenizer() throws -> Data {
        // 当前包第二段为 8 字节原始长度和 zlib 压缩的 Hugging Face JSON。
        let start = try data.word(0x100), end = try data.word(0xf8)
        guard start >= 0, start + 8 < end, end <= data.count,
              try data.word(start) == 12_807_982 else { throw Failure.invalid }
        var size: uLong = 12_807_982
        var output = Data(count: Int(size))
        let status = output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                uncompress(dst.bindMemory(to: UInt8.self).baseAddress, &size,
                           src.bindMemory(to: UInt8.self).baseAddress! + start + 8, uLong(end - start - 8))
            }
        }
        guard status == Z_OK, size == output.count else { throw Failure.invalid }
        return output
    }

    func tensor(_ index: Int, bytes: Int) throws -> Data {
        let tensor = try data.element(tensors, index)
        let buffer = try data.element(buffers, data.word(data.field(tensor, 2)))
        let vector = try data.vector(buffer, 0)
        guard try data.word(vector) == bytes, vector + 4 + bytes <= data.count else { throw Failure.invalid }
        return data[(vector + 4)..<(vector + 4 + bytes)]
    }

    func rowScales(_ index: Int, rows: Int) throws -> Data {
        let tensor = try data.element(tensors, index)
        let quant = try data.vector(tensor, 4)
        let scales = try data.vector(quant, 2)
        guard try data.word(scales) == rows, scales + 4 + rows * 4 <= data.count else { throw Failure.invalid }
        return data[(scales + 4)..<(scales + 4 + rows * 4)]
    }

    // 只解当前题用到的词向量，不在 GPU 常驻 2.54 亿个嵌入权重。
    func embeddings(_ ids: [Int32]) throws -> [Float] {
        let table = try tensor(41, bytes: 248320 * 1024)
        let scales = try tensor(46, bytes: 248320 * 4)
        var result: [Float] = []
        result.reserveCapacity(ids.count * 1024)
        try table.withUnsafeBytes { raw in
            let signed = raw.bindMemory(to: Int8.self)
            try scales.withUnsafeBytes { weights in
                for id in ids {
                    let i = Int(id)
                    guard (0..<248320).contains(i) else { throw Failure.invalid }
                    let scale = weights.loadUnaligned(fromByteOffset: i * 4, as: Float.self)
                    for j in (i * 1024)..<((i + 1) * 1024) { result.append(Float(signed[j]) * scale) }
                }
            }
        }
        return result
    }

    // 有符号补码转成 MLX 的无符号仿射量化。每个数只翻转最高位，不再次舍入。
    func packed(_ index: Int, count: Int, bits: Int) throws -> [UInt32] {
        let bytes = try tensor(index, bytes: count * bits / 8)
        let sign: UInt32 = bits == 4 ? 0x88888888 : 0x80808080
        return bytes.withUnsafeBytes { raw in raw.bindMemory(to: UInt32.self).map { $0 ^ sign } }
    }
}

private extension Data {
    func word(_ at: Int) throws -> Int {
        guard at >= 0, at + 4 <= count else { throw D3Archive.Failure.invalid }
        return withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: at, as: Int32.self)) }
    }

    func short(_ at: Int) throws -> Int {
        guard at >= 0, at + 2 <= count else { throw D3Archive.Failure.invalid }
        return withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: at, as: UInt16.self)) }
    }

    func target(_ at: Int) throws -> Int { try at + word(at) }
    func element(_ vector: Int, _ i: Int) throws -> Int {
        guard i >= 0, try i < word(vector) else { throw D3Archive.Failure.invalid }
        return try target(vector + 4 + 4 * i)
    }
    func field(_ table: Int, _ i: Int) throws -> Int {
        let vtable = try table - word(table)
        guard try short(vtable) >= 6 + 2 * i else { throw D3Archive.Failure.invalid }
        let offset = try short(vtable + 4 + 2 * i)
        guard offset > 0 else { throw D3Archive.Failure.invalid }
        return table + offset
    }
    func vector(_ table: Int, _ i: Int) throws -> Int { try target(field(table, i)) }
}
