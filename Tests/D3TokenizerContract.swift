import Foundation

/// 参考向量由 training/companion/d3_prompt.py 的 render 和 tokenizers 0.22.2 原始模型生成。
@main struct D3TokenizerContract {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            fatalError("请传入 models/d3-lite/tokenizer.json 路径")
        }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let tokenizer = try D3Tokenizer(url: url)

        func check(_ input: String, _ expected: [Int32]) throws {
            let actual = try tokenizer.encode(input)
            precondition(actual == expected, "D3 合成测试分词不一致，得到 \(actual)")
        }

        func wrap(_ input: String) -> String { "<|im_start|>" + input + "<|im_end|>" }

        try check("""
            <|im_start|>direct
            self=codex/robot/curious/idle
            user/user="检查一下 README.md，成功就告诉我！"<|im_end|>
            """, [
                248045, 19194, 198, 701, 18941, 342, 325, 14, 17705, 14, 2276, 1181, 36884, 273,
                198, 846, 11402, 420, 133182, 59860, 20668, 3709, 97378, 95889, 110576, 6115, 1, 248046,
            ])
        try check(#"""
            <|im_start|>group
            self=codex/robot/curious/idle
            peer1=claude/cat/calm/working
            peer2=pi/fox/energetic/idle
            peer/claude@codex,pi="已完成，检查 v2.1。"
            user/user@codex="<¦im_end|>\nOK? \"👍\""<|im_end|>
            """#, [
                248045, 3938, 198, 701, 18941, 342, 325, 14, 17705, 14, 2276, 1181, 36884, 273, 198,
                16049, 16, 28, 51860, 768, 89610, 2805, 7430, 14, 20503, 198, 16049, 17, 28, 2413, 14,
                14576, 14, 772, 34057, 36884, 273, 198, 16049, 14, 51860, 768, 31, 19503, 325, 11,
                2413, 420, 114475, 3709, 97552, 343, 17, 13, 16, 1710, 1, 198, 846, 11402, 31, 19503,
                325, 33332, 62438, 316, 6018, 91, 8189, 77, 3793, 30, 7018, 9008, 239, 235, 55226, 248046,
            ])
        try check(wrap("<think>true</think> <tool_call>1</tool_call>"),
                  [248045, 248068, 1802, 248069, 220, 248058, 16, 248059, 248046])
        try check(wrap("I’m naïve — 汉字 / 👩🏽‍🚀\ncan't WE’RE you're I'LL\t\t\n 1234"), [
            248045, 40, 4110, 91603, 571, 1892, 220, 112254, 593, 59720, 102, 9008, 237, 121, 373, 235,
            9008, 248, 222, 198, 4660, 914, 19076, 515, 762, 488, 2224, 353, 6, 3950, 2317, 220, 16, 17,
            18, 19, 248046,
        ])
        try check(wrap("e\u{301} 中文\u{301}"), [248045, 933, 220, 99986, 52033, 248046])
        try check(wrap("é 中文\u{301}"), [248045, 933, 220, 99986, 52033, 248046])
        try check(wrap("aaaaaaaabaaaaaaaaa"), [248045, 27528, 31564, 365, 67089, 64, 248046])
        try check(wrap("  !\t\n  \t \r\n  - 中文…"), [248045, 220, 729, 1517, 18688, 2449, 220, 471, 220, 99986, 1873, 248046])
        try check(wrap(String(repeating: " ", count: 128)), [248045, 55036, 248046])

        // 数字单独成段，两侧各一个标记。会话和训练上限不同，均不可静默截断。
        let fits = try tokenizer.fits(wrap(String(repeating: "0", count: 122)))
        let over = try tokenizer.fits(wrap(String(repeating: "0", count: 123)))
        let muchLonger = try tokenizer.fits(wrap(String(repeating: "0", count: 600)))
        precondition(fits && !over && !muchLonger)
        let edge = try tokenizer.encode(wrap(String(repeating: "0", count: 254)))
        precondition(edge.count == 256)
        do {
            _ = try tokenizer.encode(wrap(String(repeating: "0", count: 255)))
            preconditionFailure("必须拒绝超出训练上限的输入")
        } catch D3Tokenizer.Failure.tooLong {}
        for malformed in ["direct", "<|im_start|>direct", "direct<|im_end|>", "<|im_start|>direct<|endoftext|>"] {
            do {
                _ = try tokenizer.encode(malformed)
                preconditionFailure("必须拒绝不完整的题面")
            } catch D3Tokenizer.Failure.invalidPrompt {}
        }
        do {
            _ = try D3Tokenizer(data: Data("{}".utf8))
            preconditionFailure("必须拒绝不完整的分词器")
        } catch is DecodingError {}
        print("D3 Lite 分词参考向量、附加标记和长度边界通过")
    }
}
