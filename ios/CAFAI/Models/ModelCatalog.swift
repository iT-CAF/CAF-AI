import Foundation

struct ModelInfo: Identifiable, Codable, Hashable {
    let id: String           // file name on disk
    let name: String
    let family: String
    let params: String
    let sizeGB: Double
    let ramGB: Double
    let arabic: Int          // 1-5
    let note: String
    let url: String
    var thinking: Bool = false

    var fileName: String { id }
}

enum ModelCatalog {
    /// Curated GGUF builds that run with llama.cpp on iPhone. Sizes are approximate download sizes.
    static let models: [ModelInfo] = [
        ModelInfo(id: "qwen2.5-0.5b-instruct-q4_k_m.gguf", name: "Qwen 2.5 · 0.5B", family: "Qwen 2.5", params: "0.5B",
                  sizeGB: 0.40, ramGB: 1, arabic: 2, note: "الأخف والأسرع، لأي آيفون",
                  url: "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf"),
        ModelInfo(id: "qwen2.5-1.5b-instruct-q4_k_m.gguf", name: "Qwen 2.5 · 1.5B", family: "Qwen 2.5", params: "1.5B",
                  sizeGB: 1.0, ramGB: 2, arabic: 3, note: "توازن ممتاز بين السرعة والجودة — موصى به",
                  url: "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf"),
        ModelInfo(id: "Qwen3-1.7B-Q4_K_M.gguf", name: "Qwen 3 · 1.7B", family: "Qwen 3", params: "1.7B",
                  sizeGB: 1.1, ramGB: 2.5, arabic: 3, note: "أحدث، ويدعم وضع التفكير",
                  url: "https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/main/Qwen3-1.7B-Q4_K_M.gguf", thinking: true),
        ModelInfo(id: "gemma-3-1b-it-Q4_K_M.gguf", name: "Gemma 3 · 1B", family: "Gemma 3", params: "1B",
                  sizeGB: 0.8, ramGB: 1.5, arabic: 3, note: "من Google، خفيف وجيد بالعربي",
                  url: "https://huggingface.co/unsloth/gemma-3-1b-it-GGUF/resolve/main/gemma-3-1b-it-Q4_K_M.gguf"),
        ModelInfo(id: "qwen2.5-3b-instruct-q4_k_m.gguf", name: "Qwen 2.5 · 3B", family: "Qwen 2.5", params: "3B",
                  sizeGB: 2.0, ramGB: 3.5, arabic: 4, note: "عربي أقوى — لآيفون 13 برو فما فوق",
                  url: "https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/resolve/main/qwen2.5-3b-instruct-q4_k_m.gguf"),
        ModelInfo(id: "Qwen3-4B-Q4_K_M.gguf", name: "Qwen 3 · 4B", family: "Qwen 3", params: "4B",
                  sizeGB: 2.5, ramGB: 4.5, arabic: 4, note: "الأذكى — لآيفون 15 برو / 16 فما فوق",
                  url: "https://huggingface.co/unsloth/Qwen3-4B-GGUF/resolve/main/Qwen3-4B-Q4_K_M.gguf", thinking: true),
    ]
}
