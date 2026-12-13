import Testing
@testable import HermesCore

/// Ported from Hermes Desktop `lib/model-status-label.test.ts`: the same ids must read the same on every surface.
@Suite("Model display names")
struct ModelDisplayNameTests {
    private func name(_ model: String) -> String { ModelDisplayName.displayName(model) }
    private func parts(_ model: String) -> ModelDisplayName.Parts { ModelDisplayName.parts(model) }

    @Test func stripsDatePinsAndDotsAnthropicVersions() {
        #expect(name("claude-opus-4-5-20251101") == "Opus 4.5")
        #expect(name("anthropic/claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(name("claude-fable-5-1") == "Fable 5.1")
    }

    @Test func contextWindowSuffixBecomesATag() {
        #expect(parts("claude-sonnet-5[1m]") == .init(name: "Sonnet 5", tag: "1M"))
        #expect(parts("claude-fable-5-1[1m]") == .init(name: "Fable 5.1", tag: "1M"))
        #expect(!name("claude-opus-5[1m]").contains("["))
    }

    @Test func localGGUFIdsGetACleanNameAndQuantTag() {
        #expect(parts("Qwen3.6-27B-UD-Q4_K_XL") == .init(name: "Qwen3.6 27B", tag: "Q4"))
        #expect(parts("Nemotron-3-Nano-30B-A3B-UD-Q4_K_XL") == .init(name: "Nemotron 3 Nano 30B A3B", tag: "Q4"))
        #expect(parts("Qwen3-4B-Instruct-2507-UD-Q8_K_XL") == .init(name: "Qwen3 4B", tag: "Q8"))
        #expect(parts("some-model-Q6_K") == .init(name: "Some Model", tag: "Q6"))
        #expect(parts("anthropic/claude-opus-4.8-fast").tag == "Fast")
    }

    @Test func keepsVendorCasingTheIdDoesNotCarry() {
        #expect(name("glm-5.2") == "GLM 5.2")
        #expect(name("zai-org/glm-5.1") == "GLM 5.1")
        #expect(name("deepseek-v4-flash") == "DeepSeek V4 Flash")
        #expect(name("minimax/minimax-01") == "MiniMax 01")
        #expect(name("xiaomi/mimo-v2.5") == "MiMo V2.5")
        #expect(name("ernie-5.1") == "ERNIE 5.1")
        #expect(name("baai/bge-m3") == "BGE M3")
        #expect(name("openai") == "OpenAI")
    }

    @Test func capitalisesParameterCounts() {
        #expect(name("qwen3-32b") == "Qwen3 32B")
        #expect(name("qwen/qwen3.5-35b-a3b") == "Qwen3.5 35B A3B")
        #expect(name("meta/llama-3.1-8b-instruct") == "Llama 3.1 8B Instruct")
        #expect(name("llama-3.1-8b-instruct-fp8") == "Llama 3.1 8B Instruct FP8")
        #expect(name("gemma-4-26b-a4b-it") == "Gemma 4 26B A4B IT")
        #expect(name("nemotron-nano-12b-v2-vl") == "Nemotron Nano 12B V2 VL")
    }

    @Test func titleCasesGeminiNames() {
        #expect(name("gemini-2.5-pro") == "Gemini 2.5 Pro")
        #expect(name("gemini-2.0-flash") == "Gemini 2.0 Flash")
        #expect(name("google/gemini-2.5-flash-lite") == "Gemini 2.5 Flash Lite")
    }

    @Test func flashAliasAndFullIdStayDistinct() {
        #expect(parts("deepseek-flash") == .init(name: "DeepSeek", tag: "Flash"))
        #expect(parts("deepseek-v4.1-flash") == .init(name: "DeepSeek V4.1", tag: "Flash"))
        #expect(parts("deepseek-v4.1") == .init(name: "DeepSeek V4.1", tag: ""))
    }

    @Test func variantTagStaysInTheNameSoDistinctIdsNeverCollapse() {
        #expect(name("anthropic/claude-opus-4.8-fast") == "Opus 4.8 Fast")
        #expect(name("deepseek/deepseek-v4-pro-thinking") == "DeepSeek V4 Pro Thinking")
        #expect(name("gpt-5.5-preview") == "GPT-5.5 Preview")
        #expect(name("claude-opus-5") == "Opus 5")
        #expect(name("claude-opus-5") != name("claude-opus-5-thinking"))
        #expect(name("Qwen3.6-27B-UD-Q4_K_XL") == "Qwen3.6 27B Q4")
        #expect(name("claude-sonnet-5[1m]") == "Sonnet 5 1M")
    }

    @Test func pillShowsTheHeaderNameAndASpeedMode() {
        #expect(ModelDisplayName.pillLabel("openai/gpt-5.5", fastMode: true) == "GPT-5.5 · Fast")
        #expect(ModelDisplayName.pillLabel("openai/gpt-5.5", fastMode: true, serviceTier: "ultrafast") == "GPT-5.5 · Ultrafast")
        #expect(ModelDisplayName.pillLabel("anthropic/claude-opus-4.8-fast") == "Opus 4.8 Fast")
        #expect(ModelDisplayName.pillLabel("anthropic/claude-opus-4.8-fast") == name("anthropic/claude-opus-4.8-fast"))
        #expect(ModelDisplayName.pillLabel("openai/gpt-5.5") == "GPT-5.5")
        #expect(ModelDisplayName.pillLabel("") == "No model")
    }

    @Test func pillPartsSplitTheNameFromTheSpeedMode() {
        let fast = ModelDisplayName.pillParts("openai/gpt-5.5", fastMode: true)
        #expect(fast.name == "GPT-5.5" && fast.mode == "Fast")
        let ultra = ModelDisplayName.pillParts("openai/gpt-5.5", fastMode: true, serviceTier: "ultrafast")
        #expect(ultra.name == "GPT-5.5" && ultra.mode == "Ultrafast")
        let tagged = ModelDisplayName.pillParts("anthropic/claude-opus-4.8-fast")
        #expect(tagged.name == "Opus 4.8 Fast" && tagged.mode == nil, "a variant tag belongs to the name")
        #expect(ModelDisplayName.pillParts("").mode == nil)
    }

    @Test func pillRidesTheSameVariantTagsAsTheCatalogRows() {
        #expect(ModelDisplayName.pillLabel("gemini-2.5-flash") == "Gemini 2.5 Flash")
        #expect(ModelDisplayName.pillLabel("deepseek-v4.1-flash") == "DeepSeek V4.1 Flash")
        #expect(ModelDisplayName.pillLabel("qwen3.8-flash") == "Qwen3.8 Flash")
        #expect(ModelDisplayName.pillLabel("gemini-2.5") == "Gemini 2.5")
        #expect(ModelDisplayName.pillLabel("deepseek-v4.1") == "DeepSeek V4.1")
    }

    @Test func variantAndQuantAgreeInEitherOrder() {
        #expect(ModelDisplayName.variantTag("Qwen3.6-27B-flash-Q4_K_XL") == "Flash")
        #expect(ModelDisplayName.variantTag("Qwen3.6-27B-Q4_K_XL-flash") == "Flash")
        #expect(parts("Qwen3.6-27B-flash-Q4_K_XL") == .init(name: "Qwen3.6 27B", tag: "Flash Q4"))
        #expect(parts("Qwen3.6-27B-Q4_K_XL-flash") == .init(name: "Qwen3.6 27B", tag: "Flash Q4"))
        #expect(ModelDisplayName.pillLabel("Qwen3.6-27B-flash-Q4_K_XL") == "Qwen3.6 27B Flash")
        #expect(ModelDisplayName.pillLabel("Qwen3.6-27B-Q4_K_XL-flash") == "Qwen3.6 27B Flash")
        #expect(parts("Qwen3.6-27B-Q8_0") == .init(name: "Qwen3.6 27B", tag: "Q8"))
        #expect(ModelDisplayName.pillLabel("Qwen3.6-27B-Q8_0") == "Qwen3.6 27B")
    }

    @Test func routedIdsFromTheLiveHostRead() {
        // Ids the live /api/model/options and session.info return.
        #expect(name("nous/welcome") == "Welcome")
        #expect(name("anthropic/claude-opus-4.6") == "Opus 4.6")
        #expect(name("claude-sonnet-4-6") == "Sonnet 4.6")
    }
}
