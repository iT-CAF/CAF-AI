import Foundation
import SwiftUI

/// How a provider generates images.
enum ImageAPI: String, Codable, CaseIterable, Identifiable {
    case openAI      // POST {base}/images/generations
    case nvidia      // POST https://ai.api.nvidia.com/v1/genai/{model}
    case none
    var id: String { rawValue }
}

/// An OpenAI-compatible service with its own API key (stored in the Keychain).
struct Provider: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var baseURL: String
    var imageAPI: ImageAPI = .openAI
    var imageBaseURL: String = ""
    var models: [String] = []          // chat / vision models
    var imageModels: [String] = []
    var icon: String = "sparkles"
    var keyURL: String = ""            // where to get a key

    var apiKey: String { Keychain.get("key-\(id.uuidString)") }
    var hasKey: Bool { !apiKey.isEmpty }
}

/// A specific model: on-device GGUF or a provider's model.
struct ModelRef: Hashable, Codable, RawRepresentable {
    enum Kind: String, Codable { case local, remote, appleImage }
    var kind: Kind
    var providerID: UUID?
    var model: String

    init(kind: Kind, providerID: UUID? = nil, model: String) {
        self.kind = kind; self.providerID = providerID; self.model = model
    }

    init?(rawValue: String) {
        let p = rawValue.components(separatedBy: "::")
        guard p.count == 3, let k = Kind(rawValue: p[0]) else { return nil }
        kind = k
        providerID = UUID(uuidString: p[1])
        model = p[2]
    }

    var rawValue: String { "\(kind.rawValue)::\(providerID?.uuidString ?? "-")::\(model)" }

    static let appleImage = ModelRef(kind: .appleImage, model: "Image Playground")
}

enum ProviderPresets {
    static func all() -> [Provider] {
        [
            Provider(name: "NVIDIA (مجاني)", baseURL: "https://integrate.api.nvidia.com/v1", imageAPI: .nvidia,
                     imageBaseURL: "https://ai.api.nvidia.com/v1/genai",
                     models: ["moonshotai/kimi-k3.1-pro", "deepseek-ai/deepseek-v4.1-flash", "nvidia/nemotron-3.5-super-vl", "meta/llama-4-maverick-17b-128e-instruct"],
                     imageModels: ["black-forest-labs/flux.1-schnell", "black-forest-labs/flux.1-dev", "black-forest-labs/flux-3-image-klein"],
                     icon: "cpu", keyURL: "https://build.nvidia.com"),
            Provider(name: "OpenAI", baseURL: "https://api.openai.com/v1", imageAPI: .openAI,
                     models: ["gpt-4o-mini", "gpt-4o", "gpt-4.1"], imageModels: ["gpt-image-1", "dall-e-3"],
                     icon: "circle.hexagongrid", keyURL: "https://platform.openai.com/api-keys"),
            Provider(name: "Google Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", imageAPI: .none,
                     models: ["gemini-2.5-flash", "gemini-2.5-pro"],
                     icon: "diamond", keyURL: "https://aistudio.google.com/apikey"),
            Provider(name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", imageAPI: .none,
                     models: ["openai/gpt-4o-mini", "anthropic/claude-sonnet-4", "google/gemini-2.5-flash"],
                     icon: "arrow.triangle.branch", keyURL: "https://openrouter.ai/keys"),
            Provider(name: "Groq", baseURL: "https://api.groq.com/openai/v1", imageAPI: .none,
                     models: ["llama-3.3-70b-versatile", "meta-llama/llama-4-scout-17b-16e-instruct"],
                     icon: "bolt", keyURL: "https://console.groq.com/keys"),
            Provider(name: "DeepSeek", baseURL: "https://api.deepseek.com/v1", imageAPI: .none,
                     models: ["deepseek-chat", "deepseek-reasoner"],
                     icon: "water.waves", keyURL: "https://platform.deepseek.com/api_keys"),
            Provider(name: "كآف AI على الكمبيوتر", baseURL: "http://192.168.1.5:3737/v1", imageAPI: .openAI,
                     models: ["auto"], imageModels: ["auto"], icon: "desktopcomputer", keyURL: ""),
            Provider(name: "مخصص", baseURL: "https://", imageAPI: .openAI, icon: "slider.horizontal.3"),
        ]
    }
}

@MainActor
final class ProviderStore: ObservableObject {
    static let shared = ProviderStore()

    @Published var providers: [Provider] = [] { didSet { persist() } }
    @AppStorage("chatModel") private var chatRaw: String = ""
    @AppStorage("imageModel2") private var imageRaw: String = ""
    @AppStorage("fallbackLocal") var fallbackLocal: Bool = true

    private static let key = "providers.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let list = try? JSONDecoder().decode([Provider].self, from: data) {
            providers = list
        }
        migrateLegacyKey()
        repairImageSettings()
    }

    /// Fixes image settings saved by older builds (e.g. an NVIDIA provider with an OpenAI image model).
    private func repairImageSettings() {
        let flux = ["black-forest-labs/flux.1-schnell", "black-forest-labs/flux.1-dev", "black-forest-labs/flux-3-image-klein"]
        var changed = false
        var list = providers
        for i in list.indices where list[i].imageAPI == .nvidia {
            if list[i].imageBaseURL.trimmingCharacters(in: .whitespaces).isEmpty {
                list[i].imageBaseURL = "https://ai.api.nvidia.com/v1/genai"; changed = true
            }
            let valid = list[i].imageModels.filter { $0.contains("/") }
            let merged = valid + flux.filter { !valid.contains($0) }
            if merged != list[i].imageModels { list[i].imageModels = merged; changed = true }
        }
        if changed { providers = list }
        if let ref = imageModel, ref.kind == .remote,
           let p = provider(ref.providerID), !p.imageModels.contains(ref.model) {
            imageModel = p.imageModels.first.map { ModelRef(kind: .remote, providerID: p.id, model: $0) }
        }
    }

    /// Earlier builds stored a single key + base URL; turn it into a provider.
    private func migrateLegacyKey() {
        let legacy = Keychain.get("apiKey")
        guard !legacy.isEmpty else { return }
        let d = UserDefaults.standard
        let base = d.string(forKey: "apiBase") ?? "https://api.openai.com/v1"
        let chat = d.string(forKey: "onlineModel") ?? "gpt-4o-mini"
        let image = d.string(forKey: "imageModel") ?? "gpt-image-1"
        let p = Provider(name: base.contains("nvidia") ? "NVIDIA" : "مزوّدي", baseURL: base,
                         imageAPI: base.contains("nvidia") ? .nvidia : .openAI,
                         imageBaseURL: base.contains("nvidia") ? "https://ai.api.nvidia.com/v1/genai" : "",
                         models: [chat], imageModels: [image])
        providers.append(p)
        Keychain.set("key-\(p.id.uuidString)", legacy)
        Keychain.set("apiKey", "")
        if chatModel == nil { chatModel = ModelRef(kind: .remote, providerID: p.id, model: chat) }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(providers) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    func provider(_ id: UUID?) -> Provider? { providers.first { $0.id == id } }

    func add(_ p: Provider) { providers.append(p) }

    func update(_ p: Provider) {
        if let i = providers.firstIndex(where: { $0.id == p.id }) { providers[i] = p }
    }

    func remove(_ p: Provider) {
        Keychain.set("key-\(p.id.uuidString)", "")
        providers.removeAll { $0.id == p.id }
        if chatModel?.providerID == p.id { chatRaw = "" }
        if imageModel?.providerID == p.id { imageRaw = "" }
    }

    func setKey(_ key: String, for p: Provider) {
        Keychain.set("key-\(p.id.uuidString)", key.trimmingCharacters(in: .whitespacesAndNewlines))
        objectWillChange.send()
    }

    var chatModel: ModelRef? {
        get { ModelRef(rawValue: chatRaw) }
        set { chatRaw = newValue?.rawValue ?? ""; objectWillChange.send() }
    }

    var imageModel: ModelRef? {
        get { ModelRef(rawValue: imageRaw) }
        set { imageRaw = newValue?.rawValue ?? ""; objectWillChange.send() }
    }

    struct RemoteModel: Identifiable {
        let provider: Provider
        let model: String
        var id: String { provider.id.uuidString + "/" + model }
        var ref: ModelRef { ModelRef(kind: .remote, providerID: provider.id, model: model) }
    }

    /// All selectable remote chat models.
    var remoteChatModels: [RemoteModel] {
        providers.filter(\.hasKey).flatMap { p in p.models.map { RemoteModel(provider: p, model: $0) } }
    }

    var remoteImageModels: [RemoteModel] {
        providers.filter { $0.hasKey && $0.imageAPI != .none }.flatMap { p in p.imageModels.map { RemoteModel(provider: p, model: $0) } }
    }

    func displayName(_ ref: ModelRef?) -> String {
        guard let ref else { return "اختر نموذجًا" }
        switch ref.kind {
        case .local: return ModelCatalog.models.first { $0.id == ref.model }?.name ?? (ref.model as NSString).deletingPathExtension
        case .appleImage: return "Image Playground (على الجهاز)"
        case .remote: return Self.shortName(ref.model)
        }
    }

    static func shortName(_ model: String) -> String {
        model.components(separatedBy: "/").last ?? model
    }

    /// Fetches the provider's model list from GET /models.
    func fetchModels(for p: Provider) async throws -> [String] {
        var base = p.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/models") else { throw OnlineError.badURL }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        if p.hasKey { req.setValue("Bearer \(p.apiKey)", forHTTPHeaderField: "Authorization") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 200
        if status >= 400 { throw OnlineError.http(status, String(decoding: data.prefix(200), as: UTF8.self)) }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["data"] as? [[String: Any]] else { return [] }
        return list.compactMap { $0["id"] as? String }.sorted()
    }
}
