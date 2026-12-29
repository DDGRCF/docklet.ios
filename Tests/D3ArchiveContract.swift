import Foundation

@main struct D3ArchiveContract {
    static func main() throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let archive = try D3Archive(verified: Data(contentsOf: source, options: .alwaysMapped))
        let tokenizer = try D3Tokenizer(data: archive.tokenizer())
        if CommandLine.arguments.count == 3 {
            try archive.tokenizer().write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .withoutOverwriting)
        }
        let ids = try tokenizer.encode("<|im_start|>direct\nself=codex/cat/curious/idle\nuser/user=\"你好\"<|im_end|>")
        let rows = try archive.embeddings(ids)
        precondition(rows.count == ids.count * 1024 && rows.allSatisfy(\.isFinite))
        for i in 0..<24 {
            let start = 56 + 529 * (i / 4) + 144 * (i % 4)
            let full = i % 4 == 3
            let post = start + (full ? 76 : 123)
            _ = try archive.tensor(start, bytes: 4096)
            _ = try archive.tensor(post, bytes: 4096)
            let projections = full ? [(2, 4096), (22, 512), (35, 512), (66, 1024)] : [(2, 6144), (106, 2048), (113, 1024)]
            for (offset, out) in projections {
                _ = try archive.rowScales(start + offset, rows: out)
                _ = try archive.tensor(start + offset, bytes: out * (out == 1024 ? 2048 : 1024))
            }
            for offset in [2, 7] {
                _ = try archive.tensor(post + offset, bytes: 3584 * 512)
                _ = try archive.tensor(post + offset + 1, bytes: 3584 * 64)
            }
            _ = try archive.rowScales(post + 11, rows: 1024)
            _ = try archive.tensor(post + 11, bytes: 3584 * 1024)
        }
        for (id, bits, n) in [(58, 8, 6144), (181, 4, 3584)] {
            let signed = try archive.tensor(id, bytes: n * 1024 * bits / 8)
            let converted = try archive.packed(id, count: n * 1024, bits: bits)
            converted.withUnsafeBytes { raw in
                precondition(zip(signed, raw).allSatisfy { $0 ^ $1 == (bits == 4 ? 0x88 : 0x80) })
            }
        }
        _ = try archive.tensor(3246, bytes: 37 * 1024 * 4)
        print("D3 archive contract passed")
    }
}
