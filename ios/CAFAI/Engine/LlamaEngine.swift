import Foundation
import llama

enum LlamaError: LocalizedError {
    case modelLoadFailed
    case contextFailed
    case tokenizeFailed
    case decodeFailed
    case templateFailed

    var errorDescription: String? {
        switch self {
        case .modelLoadFailed: return "تعذّر تحميل النموذج. ربما الملف تالف أو أكبر من ذاكرة الجهاز."
        case .contextFailed: return "تعذّر تجهيز سياق النموذج (الذاكرة غير كافية)."
        case .tokenizeFailed: return "تعذّر تحويل النص إلى رموز."
        case .decodeFailed: return "توقف النموذج أثناء المعالجة."
        case .templateFailed: return "تعذّر تجهيز قالب المحادثة."
        }
    }
}

struct ChatTurn: Sendable {
    var role: String   // system | user | assistant
    var content: String
    var images: [Data] = []   // JPEG data for vision models (ignored on-device)
}

enum StopReason: String, Codable, Sendable {
    case eos = "اكتمل"
    case maxTokens = "بلغ الحد الأقصى"
    case contextFull = "امتلأ السياق"
    case cancelled = "أُوقف"
    case error = "خطأ"
}

struct GenerationResult: Sendable {
    var tokens: Int
    var promptTokens: Int
    var stop: StopReason
}

struct GenerationOptions: Sendable {
    var temperature: Float = 0.7
    var maxTokens: Int = 1024
}

/// Runs a GGUF model on-device through llama.cpp (Metal on iPhone).
/// All llama calls happen on this actor, so they are serialized.
actor LlamaEngine {
    static let shared = LlamaEngine()

    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var vocab: OpaquePointer?
    private var loadedPath: String?
    private var template: String?
    /// Tokens currently held in the KV cache (sequence 0), used to reuse the shared prefix between turns.
    private var cachedTokens: [llama_token] = []
    private var cancelled = false

    private(set) var contextSize: Int32 = 4096

    private init() {
        llama_backend_init()
    }

    var loadedModelPath: String? { loadedPath }

    func load(path: String, contextSize: Int32) throws {
        if loadedPath == path, self.contextSize == contextSize, context != nil { return }
        unload()

        var mparams = llama_model_default_params()
        #if targetEnvironment(simulator)
        mparams.n_gpu_layers = 0
        #else
        mparams.n_gpu_layers = 99
        #endif
        guard let m = llama_model_load_from_file(path, mparams) else { throw LlamaError.modelLoadFailed }

        let threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        var cparams = llama_context_default_params()
        cparams.n_ctx = UInt32(contextSize)
        cparams.n_batch = 512
        cparams.n_ubatch = 512
        cparams.n_threads = threads
        cparams.n_threads_batch = threads
        guard let c = llama_init_from_model(m, cparams) else {
            llama_model_free(m)
            throw LlamaError.contextFailed
        }

        model = m
        context = c
        vocab = llama_model_get_vocab(m)
        loadedPath = path
        self.contextSize = Int32(llama_n_ctx(c))
        if let t = llama_model_chat_template(m, nil) {
            template = String(cString: t)
        } else {
            template = nil
        }
        cachedTokens = []
    }

    func unload() {
        if let c = context { llama_free(c) }
        if let m = model { llama_model_free(m) }
        context = nil
        model = nil
        vocab = nil
        loadedPath = nil
        template = nil
        cachedTokens = []
    }

    func cancel() { cancelled = true }

    // MARK: - Prompt

    private func applyTemplate(_ turns: [ChatTurn]) throws -> String {
        // Keep C strings alive for the duration of the call.
        var cStrings: [UnsafeMutablePointer<CChar>] = []
        defer { cStrings.forEach { free($0) } }
        var messages: [llama_chat_message] = []
        for t in turns {
            let r = strdup(t.role)!
            let c = strdup(t.content)!
            cStrings.append(r); cStrings.append(c)
            messages.append(llama_chat_message(role: UnsafePointer(r), content: UnsafePointer(c)))
        }

        func run(_ tmpl: String?) -> String? {
            var size = 8192
            for _ in 0..<2 {
                var buf = [CChar](repeating: 0, count: size)
                let n: Int32 = messages.withUnsafeBufferPointer { msgs in
                    if let tmpl {
                        return tmpl.withCString { llama_chat_apply_template($0, msgs.baseAddress, msgs.count, true, &buf, Int32(size)) }
                    }
                    return llama_chat_apply_template(nil, msgs.baseAddress, msgs.count, true, &buf, Int32(size))
                }
                if n < 0 { return nil }
                if Int(n) <= size {
                    let bytes = buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }
                    return String(decoding: bytes, as: UTF8.self)
                }
                size = Int(n) + 1
            }
            return nil
        }

        if let out = run(template) { return out }
        if let out = run("chatml") { return out }
        throw LlamaError.templateFailed
    }

    private func tokenize(_ text: String, addSpecial: Bool) throws -> [llama_token] {
        guard let vocab else { throw LlamaError.tokenizeFailed }
        let utf8Count = Int32(text.utf8.count)
        var capacity = utf8Count + 16
        var tokens = [llama_token](repeating: 0, count: Int(capacity))
        var n = llama_tokenize(vocab, text, utf8Count, &tokens, capacity, addSpecial, true)
        if n < 0 {
            capacity = -n
            tokens = [llama_token](repeating: 0, count: Int(capacity))
            n = llama_tokenize(vocab, text, utf8Count, &tokens, capacity, addSpecial, true)
        }
        guard n >= 0 else { throw LlamaError.tokenizeFailed }
        return Array(tokens.prefix(Int(n)))
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        guard let vocab else { return [] }
        var buf = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        if n < 0 {
            buf = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        }
        guard n > 0 else { return [] }
        return buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }
    }

    /// Drops the oldest non-system turns until the prompt fits, leaving room for the answer.
    private func buildPromptTokens(_ turns: [ChatTurn], reserve: Int) throws -> [llama_token] {
        var turns = turns
        while true {
            let text = try applyTemplate(turns)
            let tokens = try tokenize(text, addSpecial: true)
            if tokens.count + reserve <= Int(contextSize) { return tokens }
            // remove the oldest turn after an optional system prompt, keep at least the last user turn
            let firstRemovable = (turns.first?.role == "system") ? 1 : 0
            if turns.count - firstRemovable <= 1 {
                return Array(tokens.suffix(Int(contextSize) - reserve))
            }
            turns.remove(at: firstRemovable)
        }
    }

    // MARK: - Generation

    /// Streams the assistant reply. `onText` gets UTF-8–complete chunks.
    @discardableResult
    func generate(turns: [ChatTurn], options: GenerationOptions, onText: @Sendable (String) -> Void) throws -> GenerationResult {
        guard let context, let vocab else { throw LlamaError.contextFailed }
        cancelled = false

        let reserve = min(options.maxTokens, Int(contextSize) / 2)
        let prompt = try buildPromptTokens(turns, reserve: reserve)

        // Reuse KV cache for the common prefix with the previous turn.
        let memory = llama_get_memory(context)
        var common = 0
        while common < cachedTokens.count, common < prompt.count, cachedTokens[common] == prompt[common] { common += 1 }
        if common == prompt.count { common = max(0, common - 1) } // need at least one token to decode for logits
        if common < cachedTokens.count {
            if !llama_memory_seq_rm(memory, 0, llama_pos(common), -1) {
                llama_memory_clear(memory, true)
                common = 0
            }
        }
        cachedTokens = Array(cachedTokens.prefix(common))

        // Feed the new part of the prompt in batches.
        let batchSize = 512
        var index = common
        while index < prompt.count {
            if cancelled { return GenerationResult(tokens: 0, promptTokens: prompt.count, stop: .cancelled) }
            let end = min(index + batchSize, prompt.count)
            var chunk = Array(prompt[index..<end])
            let rc = chunk.withUnsafeMutableBufferPointer { ptr in
                llama_decode(context, llama_batch_get_one(ptr.baseAddress, Int32(ptr.count)))
            }
            if rc != 0 {
                llama_memory_clear(memory, true)
                cachedTokens = []
                throw LlamaError.decodeFailed
            }
            cachedTokens.append(contentsOf: chunk)
            index = end
        }

        // Sampler chain.
        let sparams = llama_sampler_chain_default_params()
        guard let sampler = llama_sampler_chain_init(sparams) else { throw LlamaError.decodeFailed }
        defer { llama_sampler_free(sampler) }
        llama_sampler_chain_add(sampler, llama_sampler_init_penalties(64, 1.1, 0.0, 0.0))
        if options.temperature <= 0.01 {
            llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(sampler, llama_sampler_init_top_k(40))
            llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.95, 1))
            llama_sampler_chain_add(sampler, llama_sampler_init_min_p(0.05, 1))
            llama_sampler_chain_add(sampler, llama_sampler_init_temp(options.temperature))
            llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 0..<UInt32.max)))
        }

        var pending: [UInt8] = []
        var produced = 0
        var stop = StopReason.maxTokens
        while produced < options.maxTokens {
            if cancelled { stop = .cancelled; break }
            if cachedTokens.count >= Int(contextSize) - 1 { stop = .contextFull; break }

            var token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { stop = .eos; break }

            pending.append(contentsOf: piece(token))
            if let text = Self.takeValidUTF8(&pending), !text.isEmpty { onText(text) }

            let rc = llama_decode(context, llama_batch_get_one(&token, 1))
            if rc != 0 { stop = .error; break }
            cachedTokens.append(token)
            produced += 1
        }
        if !pending.isEmpty { onText(String(decoding: pending, as: UTF8.self)) }
        return GenerationResult(tokens: produced, promptTokens: prompt.count, stop: stop)
    }

    /// Returns the longest valid UTF-8 prefix and keeps an incomplete trailing sequence (Arabic letters are 2 bytes).
    private static func takeValidUTF8(_ bytes: inout [UInt8]) -> String? {
        if let s = String(bytes: bytes, encoding: .utf8) { bytes.removeAll(); return s }
        for cut in 1...min(3, bytes.count) {
            let head = Array(bytes.dropLast(cut))
            if let s = String(bytes: head, encoding: .utf8) {
                bytes = Array(bytes.suffix(cut))
                return s
            }
        }
        if bytes.count > 8 { // garbage — flush lossy
            let s = String(decoding: bytes, as: UTF8.self)
            bytes.removeAll()
            return s
        }
        return nil
    }
}
