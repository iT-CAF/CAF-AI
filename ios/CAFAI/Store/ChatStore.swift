import Foundation
import SwiftUI
import UIKit

struct Message: Identifiable, Codable, Hashable {
    var id = UUID()
    var role: String          // user | assistant
    var text: String
    var date = Date()
    var imageFile: String?    // generated image, file name in Documents/Images
    var source: String?       // "أونلاين" / "أوفلاين"
    var attachments: [Attachment]?
    var model: String?        // model display name used for the reply
    var stats: GenerationStats?
}

struct Conversation: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String = "محادثة جديدة"
    var messages: [Message] = []
    var updated = Date()
    var presetID: String?
    var summary: String?          // rolling summary of older messages (context compaction)
    var summarizedCount: Int?     // how many leading messages the summary covers

    var markdown: String {
        messages.map { m in
            let who = m.role == "user" ? "**أنت**" : "**كآف AI**" + (m.model.map { " (\($0))" } ?? "")
            return "\(who):\n\n\(ChatStore.stripThinking(m.text))"
        }.joined(separator: "\n\n---\n\n")
    }
}

/// App-wide settings stored in UserDefaults.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    @AppStorage("systemPrompt") var systemPrompt: String = AppSettings.defaultPrompt
    @AppStorage("temperature") var temperature: Double = 0.7
    @AppStorage("contextSize") var contextSize: Int = 4096
    @AppStorage("maxTokens") var maxTokens: Int = 2048
    @AppStorage("thinking") var thinking: Bool = false
    @AppStorage("haptics") var haptics: Bool = true
    @AppStorage("overflowPolicy") var overflowRaw: String = OverflowPolicy.summarize.rawValue
    @AppStorage("remoteContext") var remoteContext: Int = 32000
    @AppStorage("showStats") var showStats: Bool = true
    @AppStorage("defaultPreset") var defaultPreset: String = "assistant"

    var overflowPolicy: OverflowPolicy { OverflowPolicy(rawValue: overflowRaw) ?? .summarize }

    static let defaultPrompt = Preset.base
}

@MainActor
final class ChatStore: ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var currentID: UUID?
    @Published var isGenerating = false
    @Published var status: String?
    @Published var errorText: String?

    private let settings = AppSettings.shared
    private let providers = ProviderStore.shared
    private let localModels = ModelManager.shared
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
        var c = Conversation()
        c.presetID = settings.defaultPreset
        conversations.insert(c, at: 0)
        currentID = c.id
        save()
    }

    func select(_ id: UUID) { currentID = id }

    var currentPreset: Preset { Preset.find(current?.presetID ?? settings.defaultPreset) }

    func setPreset(_ id: String) {
        guard let i = currentIndex else { return }
        conversations[i].presetID = id
        save()
    }

    /// System prompt + temperature for the current conversation.
    private var effectivePrompt: (String, Double) {
        let p = currentPreset
        if p.id == "assistant" { return (settings.systemPrompt, settings.temperature) }
        return (p.prompt, p.temperature)
    }

    /// Context window of the route that will answer next.
    var contextLimit: Int {
        if case .local? = try? chatRoute(needsVision: false) { return settings.contextSize }
        return settings.remoteContext
    }

    /// Approximate tokens the current conversation occupies (like LM Studio's context meter).
    var contextUsed: Int {
        guard let c = current else { return 0 }
        let start = c.summarizedCount ?? 0
        var total = TokenEstimator.estimate(effectivePrompt.0) + TokenEstimator.estimate(c.summary ?? "")
        for m in c.messages.dropFirst(start) where m.imageFile == nil {
            total += TokenEstimator.estimate(Self.stripThinking(m.text))
            for a in m.attachments ?? [] {
                total += TokenEstimator.estimate(a.text ?? "") + a.images.count * 800
            }
        }
        return total
    }

    func rename(_ id: UUID, to title: String) {
        if let i = conversations.firstIndex(where: { $0.id == id }) { conversations[i].title = title; save() }
    }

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

    static func looksLikeImageRequest(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        let starts = ["ارسم", "أرسم", "ولد صورة", "ولّد صورة", "سو صورة", "سوي صورة", "صمم صورة", "اصنع صورة",
                      "أنشئ صورة", "انشئ صورة", "draw ", "generate an image", "generate image", "create an image", "/image", "/صورة"]
        return starts.contains { t.hasPrefix($0) }
    }

    // MARK: Routing

    private enum ChatRoute { case local(ModelInfo), remote(Provider, String) }
    private enum ImageRoute { case apple, remote(Provider, String) }

    private func chatRoute(needsVision: Bool) throws -> ChatRoute {
        let online = NetworkMonitor.shared.isOnline
        let localFallback = localModels.activeModel
        if let ref = providers.chatModel {
            switch ref.kind {
            case .remote:
                if let p = providers.provider(ref.providerID), p.hasKey {
                    if online || !providers.fallbackLocal || localFallback == nil || needsVision { return .remote(p, ref.model) }
                }
            case .local:
                if let m = localModels.installed.first(where: { $0.id == ref.model }) {
                    if needsVision, let r = firstRemote() { return r }
                    return .local(m)
                }
            case .appleImage: break
            }
        }
        if needsVision, let r = firstRemote() { return r }
        if online, let r = firstRemote() { return r }
        if let m = localFallback { return .local(m) }
        throw RouteError.noModel
    }

    private func firstRemote() -> ChatRoute? {
        guard let first = providers.remoteChatModels.first else { return nil }
        return .remote(first.provider, first.model)
    }

    private func imageRoute() throws -> ImageRoute {
        let online = NetworkMonitor.shared.isOnline
        if let ref = providers.imageModel {
            if ref.kind == .appleImage { return .apple }
            if ref.kind == .remote, let p = providers.provider(ref.providerID), p.hasKey {
                if online || !OfflineImage.isSupported { return .remote(p, ref.model) }
                return .apple
            }
        }
        if online, let first = providers.remoteImageModels.first { return .remote(first.provider, first.model) }
        if OfflineImage.isSupported { return .apple }
        throw RouteError.noImageModel
    }

    enum RouteError: LocalizedError {
        case noModel, noImageModel, localVision
        var errorDescription: String? {
            switch self {
            case .noModel: return "أضف مزوّدًا ومفتاح API من «المزوّدون»، أو نزّل نموذجًا محليًا من «النماذج»."
            case .noImageModel: return "لتوليد الصور: أضف مزوّدًا يدعم الصور (NVIDIA أو OpenAI)، أو استخدم جهازًا يدعم Apple Intelligence."
            case .localVision: return "النماذج المحلية لا تقرأ الصور. أضف مزوّدًا أونلاين لفهم الصور والفيديو."
            }
        }
    }

    // MARK: Chat

    func send(_ text: String, attachments: [Attachment] = [], imageMode: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!trimmed.isEmpty || !attachments.isEmpty), !isGenerating, let idx = currentIndex else { return }
        let wantsImage = (imageMode || Self.looksLikeImageRequest(trimmed)) && attachments.isEmpty
        let needsVision = attachments.contains { !$0.images.isEmpty }
        errorText = nil

        do {
            if wantsImage {
                let route = try imageRoute()
                let (source, name): (String, String) = {
                    switch route {
                    case .apple: return ("أوفلاين", "Image Playground")
                    case .remote(_, let m): return ("أونلاين", ProviderStore.shortName(m))
                    }
                }()
                let (conv, msg) = appendPair(idx: idx, text: trimmed, attachments: [], source: source, model: name)
                runImage(prompt: trimmed, route: route, conv: conv, msg: msg)
            } else {
                let route = try chatRoute(needsVision: needsVision)
                if case .local = route, needsVision { throw RouteError.localVision }
                let (source, name): (String, String) = {
                    switch route {
                    case .local(let m): return ("أوفلاين", m.name)
                    case .remote(_, let m): return ("أونلاين", ProviderStore.shortName(m))
                    }
                }()
                let (conv, msg) = appendPair(idx: idx, text: trimmed, attachments: attachments, source: source, model: name)
                let local: ModelInfo? = { if case .local(let m) = route { return m } else { return nil } }()
                let turns = buildTurns(idx: idx, localModel: local)
                runChat(turns: turns, route: route, conv: conv, msg: msg)
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func appendPair(idx: Int, text: String, attachments: [Attachment], source: String, model: String) -> (UUID, UUID) {
        conversations[idx].messages.append(Message(role: "user", text: text, attachments: attachments.isEmpty ? nil : attachments))
        if conversations[idx].messages.count == 1 {
            let t = text.isEmpty ? (attachments.first?.name ?? "مرفق") : text
            conversations[idx].title = String(t.prefix(40))
        }
        conversations[idx].messages.append(Message(role: "assistant", text: "", source: source, model: model))
        conversations[idx].updated = Date()
        // Move the conversation to the top.
        if idx != 0 { let c = conversations.remove(at: idx); conversations.insert(c, at: 0) }
        let c = conversations[0]
        save()
        return (c.id, c.messages.last!.id)
    }

    private func buildTurns(idx: Int, localModel: ModelInfo?) -> [ChatTurn] {
        guard let conv = current else { return [] }
        var turns: [ChatTurn] = []
        var sys = effectivePrompt.0.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = DateFormatter(); f.locale = Locale(identifier: "ar"); f.dateStyle = .full
        sys += "\n\nتاريخ اليوم: \(f.string(from: Date()))."
        if let summary = conv.summary, !summary.isEmpty {
            sys += "\n\nملخص ما سبق من هذه المحادثة (للسياق):\n\(summary)"
        }
        turns.append(ChatTurn(role: "system", content: sys))
        let skip = min(conv.summarizedCount ?? 0, max(conv.messages.count - 2, 0))
        let history = Array(conv.messages.dropFirst(skip).dropLast().filter { $0.imageFile == nil })
        let lastUserIndex = history.lastIndex { $0.role == "user" }
        for (i, m) in history.enumerated() {
            var content = m.role == "assistant" ? Self.stripThinking(m.text) : m.text
            var images: [Data] = []
            for a in m.attachments ?? [] {
                switch a.kind {
                case .document:
                    content += "\n\n[ملف مرفق: \(a.name)]\n```\n\(a.text ?? "")\n```"
                case .video:
                    content += "\n\n[فيديو مرفق: \(a.name) — هذه \(a.images.count) لقطات مرتبة زمنيًا منه]"
                    fallthrough
                case .image:
                    // Send pictures only with the latest user message to keep requests small.
                    if localModel == nil, i == lastUserIndex {
                        images += a.images.compactMap { AttachmentProcessor.data($0) }
                    } else if a.kind == .image {
                        content += "\n\n[صورة مرفقة سابقًا: \(a.name)]"
                    }
                }
            }
            if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !images.isEmpty {
                content = "صف هذه الصورة بالتفصيل."
            }
            if let lm = localModel, lm.thinking, m.role == "user", i == lastUserIndex {
                content += settings.thinking ? " /think" : " /no_think"
            }
            turns.append(ChatTurn(role: m.role, content: content, images: images))
        }
        return turns
    }

    private func runChat(turns: [ChatTurn], route: ChatRoute, conv: UUID, msg: UUID) {
        let temperature = effectivePrompt.1
        let maxTokens = settings.maxTokens
        let ctx = Int32(settings.contextSize)
        let policy = settings.overflowPolicy
        isGenerating = true
        switch route {
        case .local: status = "جارٍ تحميل النموذج…"
        case .remote(let p, _): status = "جارٍ الاتصال بـ \(p.name)…"
        }
        let modelPath: URL? = { if case .local(let m) = route { return localModels.path(for: m) } else { return nil } }()
        let remote: (OnlineClient, String)? = { if case .remote(let p, let m) = route { return (OnlineClient(provider: p), m) } else { return nil } }()
        let window = modelPath != nil ? settings.contextSize : settings.remoteContext
        let budget = max(512, window - min(maxTokens, window / 2))

        generationTask = Task { [weak self] in
            var turns = turns
            // Context overflow handling (LM Studio-style policies).
            if TokenEstimator.estimate(turns) > budget {
                if policy == .summarize, let self,
                   await self.compact(conv: conv, remote: remote, modelPath: modelPath, ctx: ctx) {
                    turns = await MainActor.run { self.rebuildTurns(conv: conv, localPath: modelPath) } ?? turns
                }
                turns = ContextBuilder.fit(turns, budget: budget, policy: policy == .truncateMiddle ? .truncateMiddle : .rolling)
            }
            let buffer = StreamBuffer()
            let flusher = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    let chunk = buffer.take()
                    if !chunk.isEmpty {
                        self?.status = nil
                        self?.append(chunk, conv: conv, msg: msg)
                    }
                }
            }
            let started = Date()
            var stats = GenerationStats()
            do {
                if let remote {
                    let r = try await remote.0.streamChat(model: remote.1, turns: turns, temperature: temperature,
                                                          maxTokens: maxTokens) { buffer.add($0) }
                    stats.tokens = r.tokens; stats.promptTokens = r.promptTokens; stats.stop = r.stop.rawValue
                } else if let modelPath {
                    let engine = LlamaEngine.shared
                    try await engine.load(path: modelPath.path, contextSize: ctx)
                    await MainActor.run { self?.status = "يقرأ السياق…" }
                    let options = GenerationOptions(temperature: Float(temperature), maxTokens: maxTokens)
                    let r = try await engine.generate(turns: turns, options: options) { buffer.add($0) }
                    stats.tokens = r.tokens; stats.promptTokens = r.promptTokens; stats.stop = r.stop.rawValue
                }
            } catch is CancellationError {
                stats.stop = StopReason.cancelled.rawValue
            } catch let e as URLError where e.code == .cancelled {
                stats.stop = StopReason.cancelled.rawValue
            } catch {
                stats.stop = StopReason.error.rawValue
                await MainActor.run { self?.errorText = error.localizedDescription }
            }
            stats.duration = Date().timeIntervalSince(started)
            stats.firstToken = buffer.firstAt.map { $0.timeIntervalSince(started) } ?? stats.duration
            flusher.cancel()
            let rest = buffer.take()
            let final = stats
            await MainActor.run {
                if !rest.isEmpty { self?.append(rest, conv: conv, msg: msg) }
                self?.setStats(final, conv: conv, msg: msg)
                self?.isGenerating = false
                self?.status = nil
                self?.finish(conv: conv, msg: msg)
            }
        }
    }

    private func rebuildTurns(conv: UUID, localPath: URL?) -> [ChatTurn]? {
        guard currentID == conv, let idx = currentIndex else { return nil }
        let local = localPath.flatMap { p in localModels.installed.first { localModels.path(for: $0) == p } }
        return buildTurns(idx: idx, localModel: local)
    }

    /// Summarizes older messages into `Conversation.summary`, keeping the latest exchanges verbatim.
    private func compact(conv: UUID, remote: (OnlineClient, String)?, modelPath: URL?, ctx: Int32) async -> Bool {
        guard let ci = conversations.firstIndex(where: { $0.id == conv }) else { return false }
        let c = conversations[ci]
        let keep = 6
        let from = c.summarizedCount ?? 0
        let upTo = c.messages.count - 2 - keep          // exclude the new pair and recent turns
        guard upTo > from else { return false }
        status = "أُلخّص المحادثة الطويلة للحفاظ على السياق…"
        var transcript = ""
        for m in c.messages[from..<upTo] where m.imageFile == nil {
            transcript += (m.role == "user" ? "المستخدم: " : "المساعد: ") + Self.stripThinking(m.text) + "\n\n"
        }
        let limit = modelPath != nil ? Int(ctx) * 2 : 60_000
        if transcript.count > limit { transcript = String(transcript.suffix(limit)) }
        let turns = [
            ChatTurn(role: "system", content: "لخّص المحادثة التالية في نقاط عربية موجزة تحفظ الحقائق والقرارات والأسماء والأرقام والتفضيلات وما طلبه المستخدم. لا تضف شيئًا غير موجود. /no_think"),
            ChatTurn(role: "user", content: (c.summary.map { "الملخص السابق:\n\($0)\n\n" } ?? "") + "المحادثة:\n" + transcript),
        ]
        var summary = ""
        do {
            if let remote {
                summary = try await remote.0.complete(model: remote.1, turns: turns, maxTokens: 700)
            } else if let modelPath {
                let engine = LlamaEngine.shared
                try await engine.load(path: modelPath.path, contextSize: ctx)
                let buffer = StreamBuffer()
                try await engine.generate(turns: turns, options: GenerationOptions(temperature: 0.2, maxTokens: 500)) { buffer.add($0) }
                summary = Self.stripThinking(buffer.take()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } catch {
            DevLog.add("تلخيص السياق ✗", error.localizedDescription, ok: false)
            return false
        }
        guard !summary.isEmpty, let i = conversations.firstIndex(where: { $0.id == conv }) else { return false }
        conversations[i].summary = summary
        conversations[i].summarizedCount = upTo
        DevLog.add("تلخيص السياق ✓", "لُخّصت \(upTo - from) رسالة", ok: true)
        save()
        return true
    }

    private func setStats(_ stats: GenerationStats, conv: UUID, msg: UUID) {
        guard let ci = conversations.firstIndex(where: { $0.id == conv }),
              let mi = conversations[ci].messages.firstIndex(where: { $0.id == msg }) else { return }
        conversations[ci].messages[mi].stats = stats
    }

    private func runImage(prompt: String, route: ImageRoute, conv: UUID, msg: UUID) {
        let ctx = Int32(settings.contextSize)
        let localPath = localModels.activeModel.map { localModels.path(for: $0) }
        let translator: (OnlineClient, String)? = {
            guard NetworkMonitor.shared.isOnline else { return nil }
            if let ref = providers.chatModel, ref.kind == .remote, let p = providers.provider(ref.providerID), p.hasKey {
                return (OnlineClient(provider: p), ref.model)
            }
            return providers.remoteChatModels.first.map { (OnlineClient(provider: $0.provider), $0.model) }
        }()
        isGenerating = true
        status = "جارٍ رسم الصورة…"

        generationTask = Task { [weak self] in
            let started = Date()
            do {
                let data: Data
                switch route {
                case .remote(let p, let model):
                    var finalPrompt = prompt
                    // Image models (FLUX, SD…) understand English far better than Arabic.
                    if Self.containsArabic(prompt), let translator {
                        await MainActor.run { self?.status = "أحسّن وصف الصورة…" }
                        let turns = [
                            ChatTurn(role: "system", content: "You are a prompt engineer for image models. Rewrite the user's request as one vivid, detailed English image prompt (subject, style, lighting, composition). Reply with the prompt only."),
                            ChatTurn(role: "user", content: prompt),
                        ]
                        if let out = try? await translator.0.complete(model: translator.1, turns: turns, maxTokens: 200), !out.isEmpty {
                            finalPrompt = out.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                        } else if let localPath {
                            finalPrompt = (try? await Self.translate(prompt, modelPath: localPath, ctx: ctx)) ?? prompt
                        }
                        await MainActor.run { self?.status = "جارٍ رسم الصورة…" }
                    } else if Self.containsArabic(prompt), let localPath {
                        finalPrompt = (try? await Self.translate(prompt, modelPath: localPath, ctx: ctx)) ?? prompt
                    }
                    DevLog.add("وصف الصورة", finalPrompt, ok: true)
                    data = try await OnlineClient.generateImage(provider: p, model: model, prompt: finalPrompt)
                case .apple:
                    var englishPrompt = prompt
                    if Self.containsArabic(prompt), let localPath {
                        await MainActor.run { self?.status = "أترجم الوصف…" }
                        englishPrompt = (try? await Self.translate(prompt, modelPath: localPath, ctx: ctx)) ?? prompt
                        await MainActor.run { self?.status = "جارٍ رسم الصورة على الجهاز…" }
                    }
                    data = try await OfflineImage.generate(prompt: englishPrompt)
                }
                let file = UUID().uuidString + ".png"
                try data.write(to: Self.imagesDir.appendingPathComponent(file))
                let elapsed = Date().timeIntervalSince(started)
                await MainActor.run {
                    self?.setImage(file, conv: conv, msg: msg)
                    self?.setStats(GenerationStats(firstToken: elapsed, duration: elapsed, stop: "صورة"), conv: conv, msg: msg)
                }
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

    func regenerate() {
        guard !isGenerating, let idx = currentIndex else { return }
        var msgs = conversations[idx].messages
        if msgs.last?.role == "assistant" { msgs.removeLast() }
        guard let lastUser = msgs.last, lastUser.role == "user" else { return }
        msgs.removeLast()
        conversations[idx].messages = msgs
        send(lastUser.text, attachments: lastUser.attachments ?? [])
    }

    /// Edits a user message and regenerates everything after it.
    func editAndResend(_ id: UUID, text: String) {
        guard !isGenerating, let idx = currentIndex,
              let mi = conversations[idx].messages.firstIndex(where: { $0.id == id }) else { return }
        let original = conversations[idx].messages[mi]
        conversations[idx].messages.removeSubrange(mi...)
        if let n = conversations[idx].summarizedCount, n > mi {
            conversations[idx].summary = nil; conversations[idx].summarizedCount = nil
        }
        send(text, attachments: original.attachments ?? [])
    }

    func deleteMessage(_ id: UUID) {
        guard !isGenerating, let idx = currentIndex else { return }
        conversations[idx].messages.removeAll { $0.id == id }
        save()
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
            conversations[ci].updated = Date()
        }
        if settings.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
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
    private var first: Date?
    private let lock = NSLock()
    func add(_ s: String) {
        lock.lock()
        if first == nil, !s.isEmpty { first = Date() }
        text += s
        lock.unlock()
    }
    var firstAt: Date? { lock.lock(); defer { lock.unlock() }; return first }
    func take() -> String { lock.lock(); defer { lock.unlock() }; let t = text; text = ""; return t }
}
