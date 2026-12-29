import Foundation

/// 与 d3_train.dataset 的 add_special_tokens=False 对齐。加载后只保留字节映射、合并表和附加标记。
struct D3Tokenizer: Sendable {
    enum Failure: Error {
        case invalidTokenizer, invalidPrompt, tooLong
    }

    private struct Definition: Decodable {
        struct Added: Decodable {
            let id: Int32
            let content: String
            let single_word, lstrip, rstrip, normalized: Bool
        }

        struct Sequence: Decodable {
            struct Step: Decodable {
                let type: String
                let pattern: [String: String]?
                let behavior: String?
                let invert, add_prefix_space, use_regex: Bool?
            }
            let type: String
            let pretokenizers: [Step]
        }

        struct Model: Decodable {
            let type: String
            let vocab: [String: Int32]
            let merges: [String]
            let ignore_merges, byte_fallback: Bool
            let continuing_subword_prefix, end_of_word_suffix: String
        }

        let normalizer: [String: String]
        let pre_tokenizer: Sequence
        let added_tokens: [Added]
        let model: Model
    }

    private struct Rule: Sendable {
        let rank: Int
        let id: Int32
    }

    private static let trainingLimit = 256
    private static let sessionLimit = 124
    // 原始词表中最长符号占 128 个输入字节，含连续空格。
    private static let maximumSymbolBytes = 128
    private static let splitPattern = #"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?[\p{L}\p{M}]+|\p{N}| ?[^\s\p{L}\p{M}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"#

    private let added: [String: Int32]
    private let markers: NSRegularExpression
    private let words: NSRegularExpression
    private let bytes: [Int32]
    private let rules: [UInt64: Rule]

    init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    init(data: Data) throws {
        guard data.count <= 16 * 1024 * 1024 else { throw Failure.invalidTokenizer }
        let definition = try JSONDecoder().decode(Definition.self, from: data)
        let steps = definition.pre_tokenizer.pretokenizers
        let model = definition.model
        guard definition.normalizer["type"] == "NFC", definition.pre_tokenizer.type == "Sequence",
              steps.count == 2, steps[0].type == "Split", steps[0].behavior == "Isolated", steps[0].invert == false,
              steps[0].pattern?["Regex"] == Self.splitPattern, steps[1].type == "ByteLevel",
              steps[1].add_prefix_space == false, steps[1].use_regex == false,
              model.type == "BPE", !model.ignore_merges, !model.byte_fallback,
              model.continuing_subword_prefix.isEmpty, model.end_of_word_suffix.isEmpty,
              model.vocab.count == 248044, model.merges.count == 247587,
              definition.added_tokens.count == 26 else { throw Failure.invalidTokenizer }
        var tokens: [String: Int32] = [:]
        for (index, token) in definition.added_tokens.enumerated() {
            guard token.id == 248044 + Int32(index), !token.content.isEmpty, token.content.utf8.count <= 128,
                  !token.single_word, !token.lstrip, !token.rstrip, !token.normalized,
                  tokens.updateValue(token.id, forKey: token.content) == nil else { throw Failure.invalidTokenizer }
        }
        guard tokens["<|im_start|>"] == 248045, tokens["<|im_end|>"] == 248046 else {
            throw Failure.invalidTokenizer
        }
        added = tokens
        let alternatives = tokens.keys.sorted { $0.utf8.count > $1.utf8.count }
            .map { NSRegularExpression.escapedPattern(for: $0) }
        markers = try NSRegularExpression(pattern: alternatives.joined(separator: "|"))
        words = try NSRegularExpression(pattern: Self.splitPattern)

        var seen = [Bool](repeating: false, count: model.vocab.count)
        for id in model.vocab.values {
            guard seen.indices.contains(Int(id)), !seen[Int(id)] else { throw Failure.invalidTokenizer }
            seen[Int(id)] = true
        }
        // ByteLevel 的可见字节直接映射为同值标量，其余从 U+0100 依次补齐。
        var extra = 256
        var alphabet = [Int32]()
        for byte in 0...255 {
            let visible = (33...126).contains(byte) || (161...172).contains(byte) || (174...255).contains(byte)
            guard let scalar = Unicode.Scalar(visible ? byte : extra), let id = model.vocab[String(scalar)] else {
                throw Failure.invalidTokenizer
            }
            alphabet.append(id)
            if !visible { extra += 1 }
        }
        bytes = alphabet

        var table = [UInt64: Rule](minimumCapacity: model.merges.count)
        for (rank, pair) in model.merges.enumerated() {
            if rank.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard let space = pair.firstIndex(of: " ") else { throw Failure.invalidTokenizer }
            let left = String(pair[..<space])
            let right = String(pair[pair.index(after: space)...])
            guard let a = model.vocab[left], let b = model.vocab[right], let id = model.vocab[left + right],
                  table.updateValue(Rule(rank: rank, id: id), forKey: Self.key(a, b)) == nil else {
                throw Failure.invalidTokenizer
            }
        }
        rules = table
    }

    /// 完整训练题面包含 im_start 和 im_end，不补齐、不截断，也不追加 LiteRT 解码标记。
    func encode(_ prompt: String) throws -> [Int32] {
        try encode(prompt, limit: Self.trainingLimit)
    }

    /// D3 端侧的 128 个位置预留 4 个给运行时，供会话裁剪时直接判断。
    func fits(_ prompt: String) throws -> Bool {
        do {
            _ = try encode(prompt, limit: Self.sessionLimit)
            return true
        } catch Failure.tooLong { return false }
    }

    private func encode(_ prompt: String, limit: Int) throws -> [Int32] {
        try Task.checkCancellation()
        guard prompt.utf8.count <= limit * Self.maximumSymbolBytes * 4 else { throw Failure.tooLong }
        var result = [Int32]()
        result.reserveCapacity(limit)
        // 所有附加标记都要求 normalized=false，必须先从原文取出，再对普通正文做 NFC。
        try Self.split(prompt, by: markers) { segment, matched in
            if matched {
                guard let token = added[segment] else { throw Failure.invalidTokenizer }
                guard result.count < limit else { throw Failure.tooLong }
                result.append(token)
            } else {
                try Self.split(segment.precomposedStringWithCanonicalMapping, by: words) { word, _ in
                    let room = limit - result.count
                    guard word.utf8.count <= room * Self.maximumSymbolBytes else { throw Failure.tooLong }
                    let ids = try merge(word)
                    guard ids.count <= room else { throw Failure.tooLong }
                    result.append(contentsOf: ids)
                }
            }
        }
        guard result.first == 248045, result.last == 248046 else { throw Failure.invalidPrompt }
        return result
    }

    /// 正则按 Unicode 标量拆分，可能落在 Swift Character 内，按 UTF-16 范围取出每段。
    private static func split(_ text: String, by regex: NSRegularExpression,
                              visit: (String, Bool) throws -> Void) throws {
        let value = text as NSString
        var offset = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: value.length)) {
            if offset < match.range.location {
                try visit(value.substring(with: NSRange(location: offset, length: match.range.location - offset)), false)
            }
            try visit(value.substring(with: match.range), true)
            offset = NSMaxRange(match.range)
        }
        if offset < value.length { try visit(value.substring(from: offset), false) }
    }

    private static func key(_ left: Int32, _ right: Int32) -> UInt64 {
        (UInt64(left) << 32) | UInt64(right)
    }

    /// 优先合并 rank 最小的相邻对，同级从左向右。词表 ID 与合并顺序并不一致。
    private func merge(_ word: String) throws -> [Int32] {
        var ids = word.utf8.map { bytes[Int($0)] }
        guard ids.count > 1 else { return ids }
        let count = ids.count
        var before = (0..<count).map { $0 - 1 }
        var after = (0..<count).map { $0 + 1 }
        var pending = Candidates()

        func rule(at index: Int) -> Rule? {
            guard index >= 0, ids[index] >= 0, after[index] < count else { return nil }
            return rules[Self.key(ids[index], ids[after[index]])]
        }
        func schedule(_ index: Int) {
            if let rule = rule(at: index) { pending.insert((rule.rank, index)) }
        }

        for i in ids.indices { schedule(i) }
        while let (rank, left) = pending.pop() {
            guard let current = rule(at: left), current.rank == rank else { continue }
            try Task.checkCancellation()
            let right = after[left]
            ids[left] = current.id
            ids[right] = -1
            after[left] = after[right]
            if after[left] < count { before[after[left]] = left }
            schedule(before[left])
            schedule(left)
        }
        return ids.filter { $0 >= 0 }
    }

    /// 堆中只保存优先级和原始位置，相邻对改变时旧条目在弹出时失效。
    private struct Candidates {
        private var heap: [(Int, Int)] = []

        mutating func insert(_ pair: (Int, Int)) {
            var child = heap.count
            heap.append(pair)
            while child > 0 {
                let parent = (child - 1) / 2
                if heap[parent] <= pair { break }
                heap[child] = heap[parent]
                child = parent
            }
            heap[child] = pair
        }

        mutating func pop() -> (Int, Int)? {
            guard let first = heap.first else { return nil }
            let last = heap.removeLast()
            guard !heap.isEmpty else { return first }
            var root = 0
            while 2 * root + 1 < heap.count {
                var child = 2 * root + 1
                if child + 1 < heap.count && heap[child + 1] < heap[child] { child += 1 }
                if last <= heap[child] { break }
                heap[root] = heap[child]
                root = child
            }
            heap[root] = last
            return first
        }
    }
}
