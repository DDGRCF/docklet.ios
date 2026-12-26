#include "decision.h"
#include <llama.h>
#include <array>
#include <cmath>
#include <limits>
#include <memory>
#include <string>


constexpr int budget = 1024;
constexpr int max_choices = 24;

struct AvatarEngine {
    std::array<char, 16384> metadata{};
    llama_model *model = nullptr;
    llama_context *ctx = nullptr;
    llama_batch_ext *batch = nullptr;
    std::array<std::array<llama_token, 2>, max_choices> codes{};

    ~AvatarEngine() {
        if (batch) llama_batch_ext_free(batch);
        if (ctx) llama_free(ctx);
        if (model) llama_model_free(model);
    }

    bool load(const char *base) {
        static const bool initialized = [] {
            llama_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
            llama_backend_init();
            return true;
        }();
        (void) initialized;
        auto mp = llama_model_default_params();
        mp.n_gpu_layers = 0;
        mp.load_mode = LLAMA_LOAD_MODE_MMAP;
        model = llama_model_load_from_file(base, mp);
        if (!model) return false;
        auto cp = llama_context_default_params();
        // D1 需要一次读完整条非因果输入，不能把问题拆到下一个微批次。
        cp.n_ctx = cp.n_batch = cp.n_ubatch = budget;
        cp.n_threads = cp.n_threads_batch = 4;
        ctx = llama_init_from_model(model, cp);
        if (!ctx) return false;
        batch = llama_batch_ext_init(ctx);
        if (!batch) return false;
        auto *vocab = llama_model_get_vocab(model);
        for (int i = 0; i < max_choices; i++) {
            const char code[] = {' ', char('A' + i)};
            auto &group = codes[i];
            if (llama_tokenize(vocab, code + 1, 1, &group[0], 1, false, false) != 1) return false;
            if (llama_tokenize(vocab, code, 2, &group[1], 1, false, false) != 1) group[1] = group[0];
        }
        return true;
    }

    int predict(const std::string &prompt, int choices) {
        // 意图可选 A–X，目标与幅度仅 A–M。只读取当前题的候选。
        if (choices != max_choices && choices != 13) return -1;
        std::array<llama_token, budget> tokens;
        int n = llama_tokenize(llama_model_get_vocab(model), prompt.data(), prompt.size(),
                               tokens.data(), budget, false, true);
        if (n < -budget) return -2;
        if (n <= 0) return -1;
        llama_batch_ext_clear(batch);
        for (int i = 0; i < n; ++i) {
            if (llama_batch_ext_add_token(batch, 0, tokens[i]) != i) return -1;
            const llama_pos pos = i;
            if (!llama_batch_ext_set_pos(batch, i, &pos)) return -1;
        }
        if (!llama_batch_ext_set_output_logits(batch, n - 1, true) ||
            llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0) return -1;
        const auto *logits = llama_get_logits_ith(ctx, n - 1);
        if (!logits) return -1;
        // 与 System One 单选相同，每个选项包含带、不带前导空格的编码。
        float best = -std::numeric_limits<float>::infinity();
        int selected = -1;
        for (int i = 0; i < choices; ++i) {
            for (auto token : codes[i]) {
                float score = logits[token];
                if (!std::isfinite(score)) return -1;
                if (score > best) {
                    best = score;
                    selected = i;
                }
            }
        }
        return selected;
    }
};

AvatarEngine *avatar_open(const char *path) {
    try {
        auto engine = std::make_unique<AvatarEngine>();
        if (!path || !engine->load(path)) return nullptr;
        auto &data = engine->metadata;
        const auto n = llama_model_meta_val_str(engine->model, "docklet.questions", data.data(), data.size());
        if (n <= 0 || static_cast<size_t>(n) >= data.size()) return nullptr;
        data[n] = 0;
        return engine.release();
    } catch (...) { return nullptr; }
}

void avatar_close(AvatarEngine *engine) { delete engine; }

const char *avatar_questions(AvatarEngine *engine) {
    return engine ? engine->metadata.data() : nullptr;
}

int avatar_choose(AvatarEngine *engine, const char *prompt, int choices) {
    try {
        if (engine && prompt) return engine->predict(prompt, choices);
    } catch (...) {}
    return -1;
}
