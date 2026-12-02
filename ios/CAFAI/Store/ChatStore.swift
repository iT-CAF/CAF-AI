import Foundation
import SwiftUI

struct Message: Identifiable, Codable, Hashable {
    var id = UUID()
    var role: String          // user | assistant
    var text: String
    var date = Date()
}

struct Conversation: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String = "محادثة جديدة"
    var messages: [Message] = []
    var updated = Date()
}

/// App-wide settings stored in UserDefaults.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    @AppStorage("systemPrompt") var systemPrompt: String = AppSettings.defaultPrompt
    @AppStorage("temperature") var temperature: Double = 0.7
    @AppStorage("contextSize") var contextSize: Int = 4096
    @AppStorage("maxTokens") var maxTokens: Int = 1024
    @AppStorage("thinking") var thinking: Bool = false

    static let defaultPrompt = """
    أنت «كآف AI»، مساعد ذكي يعمل بالكامل على جهاز المستخدم دون إنترنت، من تطوير كآف (iT CAF). \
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

    init() {
        load()
        if conversations.isEmpty { newConversation() }
        if currentID == nil { currentID = conversations.first?.id }
    }

    var current: Conversation? {
        get { conversations.first { $0.id == currentID } }
    }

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

    // MARK: Chat

    func send(_ text: String, model: ModelInfo?, modelPath: URL?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenerating, let idx = currentIndex else { return }
        guard let model, let modelPath else {
            errorText = "نزّل نموذجًا أولًا من صفحة «النماذج»."
            return
        }
        errorText = nil
        conversations[idx].messages.append(Message(role: "user", text: trimmed))
        if conversations[idx].messages.count == 1 {
            conversations[idx].title = String(trimmed.prefix(40))
        }
        conversations[idx].messages.append(Message(role: "assistant", text: ""))
        conversations[idx].updated = Date()
        let convID = conversations[idx].id
        let assistantID = conversations[idx].messages.last!.id
        save()

        var turns: [ChatTurn] = []
        let sys = settings.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sys.isEmpty { turns.append(ChatTurn(role: "system", content: sys)) }
        let history = conversations[idx].messages.dropLast()
        for (i, m) in history.enumerated() {
            var content = m.role == "assistant" ? Self.stripThinking(m.text) : m.text
            if model.thinking && i == history.count - 1 && m.role == "user" {
                content += settings.thinking ? " /think" : " /no_think"
            }
            turns.append(ChatTurn(role: m.role, content: content))
        }

        let options = GenerationOptions(temperature: Float(settings.temperature), maxTokens: settings.maxTokens)
        let ctx = Int32(settings.contextSize)
        isGenerating = true
        status = "جارٍ تحميل النموذج…"

        generationTask = Task { [weak self] in
            let engine = LlamaEngine.shared
            do {
                try await engine.load(path: modelPath.path, contextSize: ctx)
                await MainActor.run { self?.status = nil }
                let buffer = StreamBuffer()
                // Flush streamed text to the UI a few times per second.
                let flusher = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 60_000_000)
                        let chunk = buffer.take()
                        if !chunk.isEmpty { self?.append(chunk, conv: convID, msg: assistantID) }
                    }
                }
                try await engine.generate(turns: turns, options: options) { text in buffer.add(text) }
                flusher.cancel()
                let rest = buffer.take()
                await MainActor.run {
                    if !rest.isEmpty { self?.append(rest, conv: convID, msg: assistantID) }
                }
            } catch {
                await MainActor.run { self?.errorText = error.localizedDescription }
            }
            await MainActor.run {
                self?.isGenerating = false
                self?.status = nil
                self?.finish(conv: convID, msg: assistantID)
            }
        }
    }

    func stop() {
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

    private func finish(conv: UUID, msg: UUID) {
        if let ci = conversations.firstIndex(where: { $0.id == conv }),
           let mi = conversations[ci].messages.firstIndex(where: { $0.id == msg }) {
            let t = conversations[ci].messages[mi].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { conversations[ci].messages[mi].text = "…" }
            else { conversations[ci].messages[mi].text = t }
        }
        save()
    }

    static func stripThinking(_ s: String) -> String {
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
