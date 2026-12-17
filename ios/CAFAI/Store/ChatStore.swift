import Foundation
import SwiftUI

struct Message: Identifiable, Codable, Hashable {
    var id = UUID()
    var role: String          // user | assistant
    var text: String
    var date = Date()
    var imageFile: String?    // file name in Documents/Images
    var source: String?       // "أونلاين" / "أوفلاين" label shown under the reply
}

struct Conversation: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String = "محادثة جديدة"
    var messages: [Message] = []
    var updated = Date()
}

enum ConnectionMode: String, CaseIterable, Identifiable {
    case auto, online, offline
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "تلقائي"
        case .online: return "أونلاين"
        case .offline: return "أوفلاين"
        }
    }
}

/// App-wide settings stored in UserDefaults (API key in the Keychain).
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    @AppStorage("systemPrompt") var systemPrompt: String = AppSettings.defaultPrompt
    @AppStorage("temperature") var temperature: Double = 0.7
    @AppStorage("contextSize") var contextSize: Int = 4096
    @AppStorage("maxTokens") var maxTokens: Int = 1024
    @AppStorage("thinking") var thinking: Bool = false

    @AppStorage("mode") var modeRaw: String = ConnectionMode.auto.rawValue
    @AppStorage("apiBase") var apiBase: String = "https://api.openai.com/v1"
    @AppStorage("onlineModel") var onlineModel: String = "gpt-4o-mini"
    @AppStorage("imageModel") var imageModel: String = "gpt-image-1"
    @Published var apiKey: String = Keychain.get("apiKey") {
        didSet { Keychain.set("apiKey", apiKey) }
    }

    var mode: ConnectionMode {
        get { ConnectionMode(rawValue: modeRaw) ?? .auto }
        set { modeRaw = newValue.rawValue }
    }

    var hasOnline: Bool { !apiKey.trimmingCharacters(in: .whitespaces).isEmpty && !apiBase.isEmpty }

    static let defaultPrompt = """
    أنت «كآف AI»، مساعد ذكي من تطوير كآف (iT CAF). \
    أجب بالعربية الفصحى الواضحة ما لم يكتب المستخدم بلغة أخرى، وكن دقيقًا ومختصرًا ومفيدًا. \
    استخدم Markdown عند الحاجة للقوائم والشيفرات.
    """
}

@MainActor
final class ChatStore: ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var currentID: UUID?
    @Published var isGenerating = false
    @Published var status: String?
    @Published var errorText: String?

    private let settings = AppSettings.shared
    private var generationTask: Task<Void, Never>?

    nonisolated private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("conversations.json")
    }

    nonisolated static var imagesDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        load()
        if conversations.isEmpty { newConversation() }
        if currentID == nil { currentID = conversations.first?.id }
    }

    var current: Conversation? { conversations.first { $0.id == currentID } }

    private var currentIndex: Int? { conversations.firstIndex { $0.id == currentID } }

    func newConversation() {
        if let c = current, c.messages.isEmpty { return }
        let c = Conversation()
        conversations.insert(c, at: 0)
        currentID = c.id
        save()
    }

    func select(_ id: UUID) { currentID = id }

    func delete(_ ids: [UUID]) {
        conversations.removeAll { ids.contains($0.id) }
        if conversations.isEmpty { conversations = [Conversation()] }
        if !conversations.contains(where: { $0.id == currentID }) { currentID = conversations.first?.id }
        save()
    }

    func clearAll() {
        conversations = [Conversation()]
        currentID = conversations.first?.id
        save()
    }

    /// Whether the next request should go online, given the mode, the key and the connection.
    func useOnline(hasLocalModel: Bool) -> Bool {
        switch settings.mode {
        case .online: return true
        case .offline: return false
        case .auto: return settings.hasOnline && NetworkMonitor.shared.isOnline
        }
    }

    static func looksLikeImageRequest(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        let starts = ["ارسم", "أرسم", "ولد صورة", "ولّد صورة", "سو صورة", "سوي صورة", "صمم صورة", "اصنع صورة",
                      "أنشئ صورة", "انشئ صورة", "draw ", "generate an image", "generate image", "create an image", "/image", "/صورة"]
        return starts.contains { t.hasPrefix($0) }
    }

    // MARK: Chat

    func send(_ text: String, model: ModelInfo?, modelPath: URL?, imageMode: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenerating, let idx = currentIndex else { return }
        let online = useOnline(hasLocalModel: model != nil)
        let wantsImage = imageMode || Self.looksLikeImageRequest(trimmed)

        if !online && !wantsImage && model == nil {
            errorText = settings.hasOnline
                ? "لا يوجد إنترنت ولا نموذج محلي. نزّل نموذجًا من صفحة «النماذج» ليعمل بدون إنترنت."
                : "نزّل نموذجًا من صفحة «النماذج»، أو أضف مفتاح API من الإعدادات للعمل أونلاين."
            return
        }
        if online && !settings.hasOnline {
            errorText = OnlineError.noKey.errorDescription
            return
        }

        errorText = nil
        conversations[idx].messages.append(Message(role: "user", text: trimmed))
        if conversations[idx].messages.count == 1 {
            conversations[idx].title = String(trimmed.prefix(40))
        }
        conversations[idx].messages.append(Message(role: "assistant", text: "", source: online ? "أونلاين" : "أوفلاين"))
        conversations[idx].updated = Date()
        let convID = conversations[idx].id
        let assistantID = conversations[idx].messages.last!.id
        save()

        if wantsImage {
            runImage(prompt: trimmed, online: online, model: model, modelPath: modelPath, conv: convID, msg: assistantID)
        } else {
            let turns = buildTurns(idx: idx, localModel: online ? nil : model)
            runChat(turns: turns, online: online, model: model, modelPath: modelPath, conv: convID, msg: assistantID)
        }
    }

    private func buildTurns(idx: Int, localModel: ModelInfo?) -> [ChatTurn] {
        var turns: [ChatTurn] = []
        let sys = settings.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sys.isEmpty { turns.append(ChatTurn(role: "system", content: sys)) }
        let history = conversations[idx].messages.dropLast().filter { $0.imageFile == nil }
        for (i, m) in history.enumerated() {
            var content = m.role == "assistant" ? Self.stripThinking(m.text) : m.text
            if let lm = localModel, lm.thinking, i == history.count - 1, m.role == "user" {
                content += settings.thinking ? " /think" : " /no_think"
            }
            turns.append(ChatTurn(role: m.role, content: content))
        }
        return turns
    }

    private func runChat(turns: [ChatTurn], online: Bool, model: ModelInfo?, modelPath: URL?, conv: UUID, msg: UUID) {
        let temperature = settings.temperature
        let maxTokens = settings.maxTokens
        let ctx = Int32(settings.contextSize)
        let client = OnlineClient(baseURL: settings.apiBase, apiKey: settings.apiKey)
        let onlineModel = settings.onlineModel
        isGenerating = true
        status = online ? "جارٍ الاتصال…" : "جارٍ تحميل النموذج…"

        generationTask = Task { [weak self] in
            let buffer = StreamBuffer()
            let flusher = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    let chunk = buffer.take()
                    if !chunk.isEmpty {
                        self?.status = nil
                        self?.append(chunk, conv: conv, msg: msg)
                    }
                }
            }
            do {
                if online {
                    try await client.streamChat(model: onlineModel, turns: turns, temperature: temperature,
                                                maxTokens: maxTokens) { buffer.add($0) }
                } else if let modelPath {
                    let engine = LlamaEngine.shared
                    try await engine.load(path: modelPath.path, contextSize: ctx)
                    await MainActor.run { self?.status = nil }
                    let options = GenerationOptions(temperature: Float(temperature), maxTokens: maxTokens)
                    try await engine.generate(turns: turns, options: options) { buffer.add($0) }
                }
            } catch is CancellationError {
            } catch let e as URLError where e.code == .cancelled {
            } catch {
                await MainActor.run { self?.errorText = error.localizedDescription }
            }
            flusher.cancel()
            let rest = buffer.take()
            await MainActor.run {
                if !rest.isEmpty { self?.append(rest, conv: conv, msg: msg) }
                self?.isGenerating = false
                self?.status = nil
                self?.finish(conv: conv, msg: msg)
            }
        }
    }

    private func runImage(prompt: String, online: Bool, model: ModelInfo?, modelPath: URL?, conv: UUID, msg: UUID) {
        let client = OnlineClient(baseURL: settings.apiBase, apiKey: settings.apiKey)
        let imageModel = settings.imageModel
        let ctx = Int32(settings.contextSize)
        isGenerating = true
        status = online ? "جارٍ رسم الصورة أونلاين…" : "جارٍ رسم الصورة على الجهاز…"

        generationTask = Task { [weak self] in
            do {
                let data: Data
                if online {
                    data = try await client.generateImage(model: imageModel, prompt: prompt)
                } else {
                    var englishPrompt = prompt
                    // Image Playground works best in English: translate with the local model when available.
                    if Self.containsArabic(prompt), let modelPath {
                        await MainActor.run { self?.status = "أترجم الوصف…" }
                        englishPrompt = (try? await Self.translate(prompt, modelPath: modelPath, ctx: ctx)) ?? prompt
                        await MainActor.run { self?.status = "جارٍ رسم الصورة على الجهاز…" }
                    }
                    data = try await OfflineImage.generate(prompt: englishPrompt)
                }
                let file = UUID().uuidString + ".png"
                try data.write(to: Self.imagesDir.appendingPathComponent(file))
                await MainActor.run { self?.setImage(file, conv: conv, msg: msg) }
            } catch is CancellationError {
            } catch {
                await MainActor.run { self?.errorText = error.localizedDescription }
            }
            await MainActor.run {
                self?.isGenerating = false
                self?.status = nil
                self?.finish(conv: conv, msg: msg)
            }
        }
    }

    nonisolated static func containsArabic(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
    }

    nonisolated static func translate(_ text: String, modelPath: URL, ctx: Int32) async throws -> String {
        let engine = LlamaEngine.shared
        try await engine.load(path: modelPath.path, contextSize: ctx)
        let buffer = StreamBuffer()
        let turns = [
            ChatTurn(role: "system", content: "Translate the user's image request into a short, vivid English image description. Reply with the description only. /no_think"),
            ChatTurn(role: "user", content: text),
        ]
        try await engine.generate(turns: turns, options: GenerationOptions(temperature: 0.2, maxTokens: 120)) { buffer.add($0) }
        let out = stripThinking(buffer.take()).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
        return out.isEmpty ? text : out
    }

    func stop() {
        generationTask?.cancel()
        Task { await LlamaEngine.shared.cancel() }
    }

    func regenerate(model: ModelInfo?, modelPath: URL?) {
        guard !isGenerating, let idx = currentIndex else { return }
        var msgs = conversations[idx].messages
        if msgs.last?.role == "assistant" { msgs.removeLast() }
        guard let lastUser = msgs.last, lastUser.role == "user" else { return }
        msgs.removeLast()
        conversations[idx].messages = msgs
        send(lastUser.text, model: model, modelPath: modelPath)
    }

    private func append(_ text: String, conv: UUID, msg: UUID) {
        guard let ci = conversations.firstIndex(where: { $0.id == conv }),
              let mi = conversations[ci].messages.firstIndex(where: { $0.id == msg }) else { return }
        conversations[ci].messages[mi].text += text
    }

    private func setImage(_ file: String, conv: UUID, msg: UUID) {
        guard let ci = conversations.firstIndex(where: { $0.id == conv }),
              let mi = conversations[ci].messages.firstIndex(where: { $0.id == msg }) else { return }
        conversations[ci].messages[mi].imageFile = file
    }

    private func finish(conv: UUID, msg: UUID) {
        if let ci = conversations.firstIndex(where: { $0.id == conv }),
           let mi = conversations[ci].messages.firstIndex(where: { $0.id == msg }) {
            let m = conversations[ci].messages[mi]
            let t = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty && m.imageFile == nil { conversations[ci].messages[mi].text = "…" }
            else { conversations[ci].messages[mi].text = t }
        }
        save()
    }

    nonisolated static func stripThinking(_ s: String) -> String {
        guard let start = s.range(of: "<think>") else { return s }
        if let end = s.range(of: "</think>", range: start.upperBound..<s.endIndex) {
            return (String(s[..<start.lowerBound]) + String(s[end.upperBound...])).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(s[..<start.lowerBound])
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let list = try? JSONDecoder().decode([Conversation].self, from: data) else { return }
        conversations = list
        currentID = list.first?.id
    }

    func save() {
        let list = conversations
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(list) {
                try? data.write(to: ChatStore.fileURL, options: .atomic)
            }
        }
    }
}

/// Thread-safe text accumulator between the engine and the UI.
final class StreamBuffer: @unchecked Sendable {
    private var text = ""
    private let lock = NSLock()
    func add(_ s: String) { lock.lock(); text += s; lock.unlock() }
    func take() -> String { lock.lock(); defer { lock.unlock() }; let t = text; text = ""; return t }
}
